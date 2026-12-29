#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# spine/verify-required-checks-live.sh -- run the REAL census against metadatastician/standards
# (readable from any session bound to it) and assert the facts that must hold, recomputing the
# admin-bypass fact INDEPENDENTLY from the raw ruleset detail. READ-ONLY (GET only).
# Needs a working `gh`. A refusal is a FAILURE here, never a skip.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
R=metadatastician/standards
# The recorded copy of the ruleset. It is found by NAME: a restored ruleset gets a new id.
WANT="${RC_WANT:-$HERE/../../config/rulesets/repo/standards-main-review-and-secret-scanning.json}"
NAME=$(jq -er .name "$WANT") || { echo "cannot read the recorded ruleset: $WANT" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS+1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL+1)); }
printf '%s\n' "$R" > "$T/list"
RC_CACHE="$T/cache" RC_PACE="${RC_PACE:-0.3}" "$HERE/census-required-checks.sh" "$T/list" "$T/o.jsonl" "$T/o.tsv" || bad "census failed to run"
rec=$(grep -c . "$T/o.jsonl" 2>/dev/null || echo 0)
[ "$rec" -eq 1 ] && ok "one record" || bad "records: $rec"
j() { jq -r "$1" "$T/o.jsonl"; }
[ "$(j .class)" = REQUIRED ] && ok "class REQUIRED" || bad "class $(j .class) error=$(j .error)"
ids=$(gh api "repos/$R/rulesets?includes_parents=false&per_page=100" | jq -r --arg n "$NAME" '.[] | select(.name == $n) | .id')
n=$(grep -c . <<<"$ids")
[ "$n" -eq 1 ] && ok "one ruleset named '$NAME'" || bad "$n rulesets named '$NAME'"
ID=$(head -n1 <<<"$ids")
[ "$(j ".required_checks_rulesets|map(.id)|index(${ID:-0})!=null")" = true ] && ok "required checks come from ruleset $ID" || bad "ruleset ${ID:-(none)} not the source"
[ "$(j '.required_contexts|sort|join("|")')" = 'scan / gitleaks|scan / rust-secrets|scan / shell-secrets' ] && ok "the three scan / ... contexts" || bad "contexts: $(j '.required_contexts|join("|")')"
[ "$(j .ci_gate)" = false ] && ok "CI / gate is NOT required" || bad "ci_gate $(j .ci_gate)"
[ "$(j .merge_queue)" = false ] && ok "no merge_queue rule" || bad "merge_queue $(j .merge_queue)"
[ "$(j .classic_protection)" = false ] && ok "no classic protection" || bad "classic_protection $(j .classic_protection)"
# independent recompute of admin bypass: raw ruleset detail, a different expression from the classifier
raw="$T/cache/$R/ruleset-$ID.json"
if [ -s "$raw" ]; then
  F='{name, target, enforcement, conditions, bypass_actors, rules}'
  if diff <(jq -S "$F" "$WANT") <(jq -S ".body | $F" "$raw"); then ok "live ruleset matches the recorded copy"; else bad "live ruleset differs from the recorded copy"; fi
  want=$(jq -r '[.body.bypass_actors[]? | select((.actor_type=="RepositoryRole" and .actor_id==5) or .actor_type=="OrganizationAdmin")] | length > 0' "$raw")
  [ "$(j .admin_bypass)" = "$want" ] && ok "admin_bypass ($want) matches an independent recompute from the raw ruleset" || bad "admin_bypass $(j .admin_bypass) != recompute $want"
else bad "raw ruleset detail not captured"; fi
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
