#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# test_plan_org_rulesets.sh -- scripts/plan-org-rulesets.sh renders org ruleset
# bodies and never calls GitHub. Cases:
#   1. bodies exclude third-party and out-of-scope by property, and the vault
#      class from Branch-Floor (D50);
#   2. an EXISTING org ruleset never gets a ring condition (no narrowing);
#      a NEW one does, at stage canary;
#   3. live bypass actors are carried verbatim (never added, never removed) and
#      reported BYPASS-HELD;
#   4. a canon with bypass actors and no live object is refused;
#   5. the user account (per-repo arm) is refused;
#   6. gate-change-approved anywhere in a ruleset is refused;
#   7. it makes no gh call at all;
#   8. an existing ruleset keeps its live coverage of report-only classes: a
#      class-list include gains them, an added property condition that would
#      drop them is HELD-COVERAGE, and live coverage that cannot be read by
#      class (repository names or ids) is HELD-COVERAGE, never guessed; a
#      class the live ruleset excludes stays excluded.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="$here/scripts/plan-org-rulesets.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }
mkdir -p "$tmp/bin"; printf '#!/bin/sh\necho "gh $*" >> "%s/gh.log"; exit 1\n' "$tmp" > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
run() { set +e; bash "$script" "$@" > "$tmp/out" 2> "$tmp/err"; rc=$?; set -e; }

echo "1-2. exclusions and no narrowing"
# Live objects for the four existing rulesets, zero bypass (the canon shape).
mkdir -p "$tmp/live0"
for c in branch-floor tag-floor require-signed-commits require-linear-history; do
  jq ". + {id: 1}" "$here/config/rulesets/$c.json" > "$tmp/live0/$(jq -r .name "$here/config/rulesets/$c.json").json"
done
# The live Branch-Floor already carries the D50 vault exclusion.
jq '.conditions.repository_property = {include: [], exclude: [{name: "estate_area", property_values: ["gcrypt-vault"], source: "custom"}]}' \
  "$tmp/live0/Branch-Floor.json" > "$tmp/x.json" && mv "$tmp/x.json" "$tmp/live0/Branch-Floor.json"
run --owner metadatastician --out "$tmp/o" --stage canary --live "$tmp/live0"
[ "$rc" -eq 0 ] && pass "exit 0" || bad "exit $rc: $(cat "$tmp/err")"
bf="$tmp/o/metadatastician/Branch-Floor.json"
jq -e '.conditions.repository_property.exclude | any(.name=="estate_class" and (.property_values|index("out-of-scope")) and (.property_values|index("third-party")))' "$bf" >/dev/null \
  && pass "third-party and out-of-scope excluded" || bad "class exclusion missing"
jq -e '.conditions.repository_property.exclude | any(.name=="estate_area" and (.property_values|index("gcrypt-vault")))' "$bf" >/dev/null \
  && pass "gcrypt vault excluded from Branch-Floor" || bad "vault exclusion missing"
jq -e '.conditions.repository_property.include | any(.name=="settings_ring") | not' "$bf" >/dev/null \
  && pass "existing ruleset has no ring condition" || bad "existing ruleset narrowed to a ring"
grep -q $'^UPDATE-NO-NARROW\tmetadatastician\tBranch-Floor' "$tmp/out" && pass "UPDATE-NO-NARROW reported" || bad "no UPDATE-NO-NARROW row"
jq '.rulesets[0].existing_org_ruleset = null' "$here/config/settings/properties/org-rulesets.json" > "$tmp/plan-new.json"
PLAN="$tmp/plan-new.json" run --owner metadatastician --out "$tmp/n" --stage canary
jq -e '.conditions.repository_property.include | any(.name=="settings_ring" and .property_values==["canary"])' "$tmp/n/metadatastician/Branch-Floor.json" >/dev/null \
  && pass "new ruleset gated on the canary ring" || bad "new ruleset not gated"
jq -e '.conditions.repository_property.exclude | any(.name=="estate_class" and (.property_values|index("shared-joshua")))' "$tmp/n/metadatastician/Branch-Floor.json" >/dev/null \
  && pass "new ruleset excludes the report-only class shared-joshua" || bad "new ruleset would start applying to shared-joshua"
jq -e '.conditions.repository_property.exclude | any(.name=="estate_class" and (.property_values|index("shared-joshua"))) | not' "$bf" >/dev/null \
  && pass "existing ruleset keeps its live coverage of shared-joshua (no removal)" || bad "existing ruleset would strip protection from shared-joshua"

echo "3. bypass actors held"
mkdir -p "$tmp/live"; cp "$tmp/live0"/*.json "$tmp/live/"; jq '.bypass_actors = [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"}]' "$tmp/live0/Branch-Floor.json" > "$tmp/live/Branch-Floor.json"
run --owner metadatastician --out "$tmp/l" --live "$tmp/live"
[ "$(jq -c '.bypass_actors' "$tmp/l/metadatastician/Branch-Floor.json")" = '[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]' ] \
  && pass "live bypass kept verbatim" || bad "live bypass changed"
grep -q $'^BYPASS-HELD\tmetadatastician\tBranch-Floor' "$tmp/out" && pass "BYPASS-HELD reported" || bad "no BYPASS-HELD"
[ "$(jq '.bypass_actors|length' "$tmp/l/metadatastician/Tag-Floor.json")" -eq 0 ] && pass "no actor added elsewhere" || bad "actor added"

echo "3b. an existing ruleset without its live object is not rendered"
run --owner metadatastician --out "$tmp/nl"
[ "$rc" -eq 0 ] && grep -q $'^NEEDS-LIVE\tmetadatastician\tBranch-Floor' "$tmp/out" && [ ! -e "$tmp/nl/metadatastician/Branch-Floor.json" ] \
  && pass "NEEDS-LIVE, no body" || bad "rendered without live: rc=$rc $(cat "$tmp/out")"
mkdir -p "$tmp/live1"; cp "$tmp/live0/Tag-Floor.json" "$tmp/live1/"
run --owner metadatastician --out "$tmp/nl1" --live "$tmp/live1"
grep -q $'^NEEDS-LIVE\tmetadatastician\tBranch-Floor' "$tmp/out" && [ -e "$tmp/nl1/metadatastician/Tag-Floor.json" ] \
  && pass "a missing live file holds only that ruleset" || bad "partial live dir mishandled"

echo "4. bypassable canon refused"
jq '.bypass_actors = [{actor_id: 9, actor_type: "Integration", bypass_mode: "always"}]' "$here/config/rulesets/branch-floor.json" > "$tmp/bp.json"
jq --arg f "$(realpath --relative-to="$here" "$tmp/bp.json")" '.rulesets = [.rulesets[0] | .canon = $f | .existing_org_ruleset = null]' \
  "$here/config/settings/properties/org-rulesets.json" > "$tmp/plan-bp2.json"
PLAN="$tmp/plan-bp2.json" run --owner metadatastician --out "$tmp/b"
[ "$rc" -eq 2 ] && grep -q "bypass actors" "$tmp/err" && pass "bypassable canon refused" || bad "bypassable canon accepted ($rc)"

echo "5. user account refused"
run --owner hyperpolymath --out "$tmp/u"; [ "$rc" -eq 2 ] && pass "per-repo arm refused" || bad "user account rendered ($rc)"

echo "6. gate-change-approved refused"
jq '.rulesets[0].note = "gate-change-approved"' "$here/config/settings/properties/org-rulesets.json" > "$tmp/plan-g.json"
PLAN="$tmp/plan-g.json" run --owner metadatastician --out "$tmp/g"; [ "$rc" -eq 2 ] && pass "refused" || bad "accepted ($rc)"

echo "7. no GitHub call"
[ ! -s "$tmp/gh.log" ] && pass "gh never called" || bad "gh called: $(cat "$tmp/gh.log")"
echo "8. an existing ruleset keeps its live coverage of report-only classes"
# live0 objects have no repository selector: they cover the whole organisation.
rm -rf "$tmp/o"; run --owner metadatastician --out "$tmp/o" --stage canary --live "$tmp/live0"
rsc="$tmp/o/metadatastician/Require-Signed-Commits.json"
jq -e '.conditions.repository_property.include | any(.name=="estate_class" and (.property_values|index("shared-joshua")))' "$rsc" >/dev/null \
  && pass "class-list include keeps shared-joshua, which the live ruleset covers" || bad "Require-Signed-Commits drops shared-joshua: $(jq -c .conditions "$rsc")"
grep -q $'^HELD-COVERAGE\tmetadatastician\tRequire-Linear-History' "$tmp/out" && [ ! -e "$tmp/o/metadatastician/Require-Linear-History.json" ] \
  && pass "an added property condition that would drop a covered report-only class is held, no body" || bad "Require-Linear-History rendered though it drops shared-joshua"
# A live ruleset that already leaves the class out: nothing to keep.
mkdir -p "$tmp/live8"; cp "$tmp/live0"/*.json "$tmp/live8/"
jq '.conditions.repository_property = {include: [{name: "estate_class", property_values: ["sole-mpl","palimpsest"], source: "custom"}], exclude: []}' \
  "$tmp/live0/Require-Signed-Commits.json" > "$tmp/live8/Require-Signed-Commits.json"
run --owner metadatastician --out "$tmp/o8" --stage canary --live "$tmp/live8"
jq -e '.conditions.repository_property.include | any(.name=="estate_class" and (.property_values|index("shared-joshua"))) | not' "$tmp/o8/metadatastician/Require-Signed-Commits.json" >/dev/null \
  && pass "a class the live ruleset leaves out is not added" || bad "report-only class added where the live ruleset never covered it"
# Live coverage that cannot be read by class is refused, never guessed.
jq '.conditions.repository_name = {include: ["alpha","beta"], exclude: []}' "$tmp/live0/Tag-Floor.json" > "$tmp/live8/Tag-Floor.json"
run --owner metadatastician --out "$tmp/o9" --stage canary --live "$tmp/live8"
grep -q $'^HELD-COVERAGE\tmetadatastician\tTag-Floor' "$tmp/out" && [ ! -e "$tmp/o9/metadatastician/Tag-Floor.json" ] \
  && pass "live coverage by repository name: held, no body" || bad "name-selected live ruleset rendered: $(cat "$tmp/out")"


# A live ruleset that explicitly excludes the class keeps that exclusion.
mkdir -p "$tmp/live10"; cp "$tmp/live0"/*.json "$tmp/live10/"
jq '.conditions.repository_property = {include: [], exclude: [{name: "estate_class", property_values: ["shared-joshua"], source: "custom"}]}' \
  "$tmp/live0/Tag-Floor.json" > "$tmp/live10/Tag-Floor.json"
run --owner metadatastician --out "$tmp/o10" --stage canary --live "$tmp/live10"
jq -e '.conditions.repository_property.exclude | any(.name=="estate_class" and any(.property_values[]; . == "shared-joshua"))' "$tmp/o10/metadatastician/Tag-Floor.json" >/dev/null \
  && pass "a live exclusion of a report-only class is kept" || bad "Tag-Floor would start covering shared-joshua: $(jq -c .conditions "$tmp/o10/metadatastician/Tag-Floor.json")"


# A live exclusion on another property the render would drop: held.
jq '.conditions.repository_property = {include: [], exclude: [{name: "estate_area", property_values: ["product"], source: "custom"}]}' \
  "$tmp/live0/Tag-Floor.json" > "$tmp/live10/Tag-Floor.json"
run --owner metadatastician --out "$tmp/o11" --stage canary --live "$tmp/live10"
grep -q $'^HELD-COVERAGE\tmetadatastician\tTag-Floor' "$tmp/out" && [ ! -e "$tmp/o11/metadatastician/Tag-Floor.json" ] \
  && pass "a live area exclusion the render would drop: held, no body" || bad "Tag-Floor rendered without the live product exclusion"
# The same kind of exclusion that the render keeps (Branch-Floor's vault) is fine.
jq '.conditions.repository_property = {include: [], exclude: [{name: "estate_area", property_values: ["gcrypt-vault"], source: "custom"}]}' \
  "$tmp/live0/Branch-Floor.json" > "$tmp/live10/Branch-Floor.json"
run --owner metadatastician --out "$tmp/o12" --stage canary --live "$tmp/live10"
[ -e "$tmp/o12/metadatastician/Branch-Floor.json" ] && ! grep -q $'^HELD-COVERAGE\tmetadatastician\tBranch-Floor' "$tmp/out" \
  && pass "a live exclusion the render keeps is not held" || bad "Branch-Floor held though its vault exclusion is kept"


# An exclusion the render ADDS (the vault) that the live ruleset lacks would
# take the floor from part of a covered report-only class: held.
jq 'del(.conditions.repository_property)' "$tmp/live0/Branch-Floor.json" > "$tmp/live10/Branch-Floor.json"
run --owner metadatastician --out "$tmp/o13" --stage canary --live "$tmp/live10"
grep -q $'^HELD-COVERAGE\tmetadatastician\tBranch-Floor' "$tmp/out" && [ ! -e "$tmp/o13/metadatastician/Branch-Floor.json" ] \
  && pass "an added area exclusion over covered report-only repos: held, no body" || bad "Branch-Floor rendered with a new vault exclusion over shared-joshua"


# A ref selector the render changes (live ~ALL, canon ~DEFAULT_BRANCH) would
# take the rule off other branches of covered report-only repos: held.
cp "$tmp/live0"/*.json "$tmp/live10/"
jq '.conditions.ref_name = {include: ["~ALL"], exclude: []}' "$tmp/live0/Require-Signed-Commits.json" > "$tmp/live10/Require-Signed-Commits.json"
run --owner metadatastician --out "$tmp/o14" --stage canary --live "$tmp/live10"
grep -q $'^HELD-COVERAGE\tmetadatastician\tRequire-Signed-Commits' "$tmp/out" && [ ! -e "$tmp/o14/metadatastician/Require-Signed-Commits.json" ] \
  && pass "a changed ref selector over covered report-only repos: held, no body" || bad "Require-Signed-Commits rendered with ~DEFAULT_BRANCH over a live ~ALL"


# Any change to what the rule does over covered report-only repos is held:
# enforcement (live disabled, canon active) and the rules themselves.
cp "$tmp/live0"/*.json "$tmp/live10/"
jq '.enforcement = "disabled"' "$tmp/live0/Tag-Floor.json" > "$tmp/live10/Tag-Floor.json"
jq '.rules = (.rules[:-1])' "$tmp/live0/Require-Signed-Commits.json" > "$tmp/live10/Require-Signed-Commits.json"
run --owner metadatastician --out "$tmp/o15" --stage canary --live "$tmp/live10"
grep -q $'^HELD-COVERAGE\tmetadatastician\tTag-Floor\t.*enforcement' "$tmp/out" && [ ! -e "$tmp/o15/metadatastician/Tag-Floor.json" ] \
  && pass "an enforcement change over covered report-only repos: held" || bad "Tag-Floor rendered active over a live disabled ruleset"
grep -q $'^HELD-COVERAGE\tmetadatastician\tRequire-Signed-Commits\t.*rules' "$tmp/out" && [ ! -e "$tmp/o15/metadatastician/Require-Signed-Commits.json" ] \
  && pass "a rule change over covered report-only repos: held" || bad "Require-Signed-Commits rendered with different rules"



# A changed ruleset target (live branch, canon tag) moves the rules from one ref
# kind to the other: held over covered report-only repos, like any other change.
cp "$tmp/live0"/*.json "$tmp/live10/"
jq '.target = "branch"' "$tmp/live0/Tag-Floor.json" > "$tmp/live10/Tag-Floor.json"
run --owner metadatastician --out "$tmp/o16" --stage canary --live "$tmp/live10"
grep -q $'^HELD-COVERAGE\tmetadatastician\tTag-Floor\t.*target' "$tmp/out" && [ ! -e "$tmp/o16/metadatastician/Tag-Floor.json" ] \
  && pass "a target change over covered report-only repos: held" || bad "Tag-Floor rendered as a tag ruleset over a live branch one"

[ "$fail" -eq 0 ] && echo "ALL PASS" || { echo "FAILURES"; exit 1; }
