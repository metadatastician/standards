#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# test_apply_base_ruleset.sh -- scripts/apply-base-ruleset.sh must shape each
# repository's Base ruleset as owner ruling O8 says, and touch nothing else.
#
#   1. report only (the default) writes nothing;
#   2. linear_history_ready=true: Base keeps required_linear_history, squash only;
#   3. linear_history_ready=false: Base drops it and allows merge (D216);
#   4. unknown, and map/property conflict: HOLD, and no ruleset is even read;
#   5. the live bypass list is carried verbatim, and so are the live required
#      contexts and every other rule; a missing canon rule is reported, not added;
#   6. 007 and forks are never read past the name / never written;
#   7. no Base + canon bypass actors: create refused (O-10) unless allowed;
#      an allowed create on an endpoint that ignores ?dry-run=true makes ONE Base;
#   8. a second --apply writes nothing (idempotent);
#   9. a rule elsewhere that keeps linear history in force is reported;
#  10. a report-only class (shared-joshua) is held even with --apply, and a
#      stale map class cannot lift it (a class conflict holds);
#  11. a disabled Base that already matches is DISABLED, never CONVERGED.
#
# No network: `gh` is a stateful stub (GH=...). Each repository is one JSON file;
# writes change it, so read-backs see what was written. Fixtures start from the
# live canon, so a canon edit cannot leave the test stale.
# SC2015: pass/bad always return 0, so `A && pass || bad` never runs both.
# SC2016: the single-quoted $b is a jq variable, not a shell one.
# shellcheck disable=SC2015,SC2016
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="$here/scripts/apply-base-ruleset.sh"
canon="$here/config/rulesets/base.json"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

state="$tmp/state"; mkdir -p "$state"
export STUB_STATE="$state" STUB_LOG="$tmp/gh.log"
: > "$STUB_LOG"

# ── Fixtures ──────────────────────────────────────────────────────────────
base=$(jq -c '. + {id: 0, source_type: "Repository", source: "x"}' "$canon")
mk() { # owner/name owner-type jq-filter
  jq -n --argjson b "$base" --arg r "$1" --arg t "$2" '
    {meta: {full_name: $r, fork: false, archived: false, default_branch: "main", owner: {type: $t}},
     props: [], rulesets: [], next_id: 500, ignore_dryrun: false}' | jq --argjson b "$base" "$3" \
    > "$state/${1/\//__}.json"
}
# A Base that has drifted the other way from what O8 wants for each repo.
mk me/linear User '.rulesets = [$b + {id: 11}
  | .rules |= map(select(.type != "required_linear_history" and .type != "required_signatures"))
  | (.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods) = ["merge", "squash", "rebase"]]'
mk org1/merges Organization '.props = [{property_name: "linear_history_ready", value: "false"}]
  | .rulesets = [$b + {id: 21, bypass_actors: [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"},
                                               {actor_id: 777, actor_type: "Integration", bypass_mode: "pull_request"}]}
     | (.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks) = [{context: "ci/build"}],
     {id: 22, name: "Optimus-Extras", source_type: "Repository", source: "x", target: "branch", enforcement: "active",
      conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}, bypass_actors: [],
      rules: [{type: "required_linear_history"}]}]'
mk org1/unknown Organization '.rulesets = [$b + {id: 31}]'
mk org1/conflict Organization '.props = [{property_name: "linear_history_ready", value: "false"}] | .rulesets = [$b + {id: 41}]'
mk hyperpolymath/007 User '.rulesets = [$b + {id: 51}]'
mk me/forked User '.meta.fork = true | .rulesets = [$b + {id: 61}]'
mk me/bare User '.'
mk me/sloppy User '.ignore_dryrun = true'
mk org1/joshua Organization '.props = [{property_name: "linear_history_ready", value: "true"}, {property_name: "estate_class", value: "shared-joshua"}]
  | .rulesets = [$b + {id: 81} | .rules |= map(select(.type != "required_linear_history"))]'

mk org1/stale Organization '.props = [{property_name: "linear_history_ready", value: "true"}, {property_name: "estate_class", value: "shared-joshua"}]
  | .rulesets = [$b + {id: 91} | .rules |= map(select(.type != "required_linear_history"))]'
mk me/off User '.rulesets = [$b + {id: 95, enforcement: "disabled"}]'

cat > "$tmp/map.json" <<'JSON'
{"repos": {
  "me/linear":       {"class": "sole-mpl", "linear_history_ready": true},
  "org1/conflict":   {"class": "sole-mpl", "linear_history_ready": true},
  "me/forked":       {"class": "sole-mpl", "linear_history_ready": true},
  "hyperpolymath/007": {"class": "sole-mpl", "linear_history_ready": true},
  "me/bare":         {"class": "sole-mpl", "linear_history_ready": true},
  "me/sloppy":       {"class": "sole-mpl", "linear_history_ready": false},
  "org1/stale":      {"class": "sole-mpl", "linear_history_ready": true},
  "me/off":          {"class": "sole-mpl", "linear_history_ready": true},
  "org1/unknown":    {"class": "sole-mpl"}
}}
JSON
printf '%s\n' me/linear org1/merges org1/unknown org1/conflict hyperpolymath/007 me/forked me/bare org1/joshua org1/stale me/off > "$tmp/repos"

cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
# Stateful gh stub: api only. Logs every call.
echo "$*" >> "$STUB_LOG"
[ "$1" = api ] || { echo "stub: unexpected $*" >&2; exit 99; }
shift; method=GET path="" input=""
while [ $# -gt 0 ]; do case $1 in
  -X|--method) method=$2; shift 2 ;; --input) input=$2; shift 2 ;; --paginate) shift ;; *) path=$1; shift ;; esac; done
query=""; case $path in *\?*) query=${path#*\?}; path=${path%%\?*} ;; esac
IFS=/ read -r _ o r sub id rest <<<"$path"
f="$STUB_STATE/${o}__${r}.json"
[ -f "$f" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
upd() { jq "$@" "$f" > "$f.t" && mv "$f.t" "$f"; }
dry=0; case $query in *dry-run=true*) [ "$(jq -r .ignore_dryrun "$f")" = true ] || dry=1 ;; esac
case "$method $sub" in
  "GET ")              jq .meta "$f" ;;
  "GET properties")
    [ "$(jq -r .meta.owner.type "$f")" = Organization ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    jq .props "$f" ;;
  "GET rulesets")
    if [ -z "$id" ]; then jq '[.rulesets[] | {id, name, source_type, target, enforcement}]' "$f"
    else jq -e --argjson i "$id" '.rulesets[] | select(.id == $i)' "$f" || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }; fi ;;
  "GET rules")
    jq '[.rulesets[] | select(.enforcement == "active") | .id as $i | .rules[] | {type, ruleset_id: $i}]' "$f" ;;
  "PUT rulesets")
    [ "$dry" = 1 ] && { echo '{}'; exit 0; }
    upd --argjson i "$id" --slurpfile b "$input" '.rulesets |= map(if .id == $i then . + $b[0] else . end)'
    jq --argjson i "$id" '.rulesets[] | select(.id == $i)' "$f" ;;
  "POST rulesets")
    [ "$dry" = 1 ] && { echo '{}'; exit 0; }
    upd --slurpfile b "$input" '.rulesets += [$b[0] + {id: .next_id, source_type: "Repository", source: "x"}] | .next_id += 1'
    jq '.rulesets[-1]' "$f" ;;
  *) echo "stub: unhandled $method $path" >&2; exit 99 ;;
esac
STUB
chmod +x "$tmp/gh"
export GH="$tmp/gh"

run() { "$script" --backup-dir "$tmp/backups" "$@" 2>"$tmp/stderr"; }
row() { awk -F'\t' -v r="$1" '$1 == r' "$tmp/out"; }
state_of() { row "$1" | cut -f2; }
rs() { jq -c --argjson i "$2" '.rulesets[] | select(.id == $i)' "$state/${1/\//__}.json"; }
writes() { grep -cE -- '-X (PUT|POST)' "$STUB_LOG" || true; }
aspects() { jq -cS '{linear: any(.rules[]; .type == "required_linear_history"),
  methods: ([.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods[]] | sort)}'; }

echo "1. report only"
cp -r "$state" "$tmp/state0"
rc=0; run --repos "$tmp/repos" --class-map "$tmp/map.json" > "$tmp/out" || rc=$?
[ "$(writes)" = 0 ] && pass "no PUT or POST in report mode" || bad "report mode wrote: $(grep -E -- '-X' "$STUB_LOG")"
diff -r "$state" "$tmp/state0" >/dev/null && pass "state unchanged" || bad "state changed in report mode"
[ "$(state_of me/linear)" = WOULD-UPDATE ] && pass "me/linear WOULD-UPDATE" || bad "me/linear: $(row me/linear)"
[ "$(state_of org1/merges)" = WOULD-UPDATE ] && pass "org1/merges WOULD-UPDATE" || bad "org1/merges: $(row org1/merges)"
[ "$rc" = 0 ] && pass "report exits 0" || bad "report exit $rc: $(cat "$tmp/stderr")"

echo "2-6, 9, 10. --apply"
: > "$STUB_LOG"
rc=0; run --repos "$tmp/repos" --class-map "$tmp/map.json" --apply > "$tmp/out" || rc=$?
[ "$rc" = 0 ] && pass "apply exits 0" || { bad "apply exit $rc"; cat "$tmp/out" "$tmp/stderr"; }

[ "$(state_of me/linear)" = UPDATED ] && pass "me/linear UPDATED" || bad "me/linear: $(row me/linear)"
[ "$(rs me/linear 11 | aspects)" = '{"linear":true,"methods":["squash"]}' ] \
  && pass "linear repo: required_linear_history kept, squash only" || bad "me/linear body: $(rs me/linear 11 | aspects)"
rs me/linear 11 | jq -e 'any(.rules[]; .type == "required_signatures") | not' >/dev/null \
  && pass "missing canon rule not added" || bad "required_signatures was added to me/linear"
grep -q 'canon-gap (reported, not written): required_signatures' <<<"$(row me/linear)" \
  && pass "missing canon rule reported" || bad "canon-gap not reported: $(row me/linear)"

[ "$(state_of org1/merges)" = UPDATED ] && pass "org1/merges UPDATED" || bad "org1/merges: $(row org1/merges)"
[ "$(rs org1/merges 21 | aspects)" = '{"linear":false,"methods":["merge","squash"]}' ] \
  && pass "merge-history repo: required_linear_history dropped, merge allowed" || bad "org1/merges body: $(rs org1/merges 21 | aspects)"
[ "$(rs org1/merges 21 | jq -c .bypass_actors)" = "$(jq -c '.rulesets[0].bypass_actors' "$tmp/state0/org1__merges.json")" ] \
  && pass "live bypass list kept verbatim (not replaced by canon)" || bad "bypass changed: $(rs org1/merges 21 | jq -c .bypass_actors)"
rs org1/merges 21 | jq -e '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] == ["ci/build"]' >/dev/null \
  && pass "live required contexts kept" || bad "required contexts lost"
[ "$(rs org1/merges 22)" = "$(jq -c '.rulesets[1]' "$tmp/state0/org1__merges.json")" ] \
  && pass "other ruleset untouched" || bad "Optimus-Extras was written"
grep -q 'still in force from ruleset(s) 22' <<<"$(row org1/merges)" \
  && pass "linear history in force elsewhere is reported" || bad "elsewhere not reported: $(row org1/merges)"
ls "$tmp/backups"/org1__merges.21.json >/dev/null 2>&1 && pass "backup written before PUT" || bad "no backup"

[ "$(state_of org1/unknown)" = HOLD ] && pass "unknown held" || bad "org1/unknown: $(row org1/unknown)"
[ "$(state_of org1/conflict)" = HOLD ] && grep -q 'conflict:map=true/property=false' <<<"$(row org1/conflict)" \
  && pass "map/property conflict held" || bad "org1/conflict: $(row org1/conflict)"
grep -qE 'org1/(unknown|conflict)/rulesets' "$STUB_LOG" && bad "held repo's rulesets were read" || pass "held repos: no ruleset read"
[ "$(state_of org1/joshua)" = HOLD ] && [ "$(rs org1/joshua 81 | aspects)" = "$(jq -c '.rulesets[0]' "$tmp/state0/org1__joshua.json" | aspects)" ] \
  && pass "report-only class held under --apply" || bad "org1/joshua: $(row org1/joshua)"

[ "$(state_of org1/stale)" = HOLD ] && grep -q 'class conflict: map=sole-mpl, live estate_class=shared-joshua' <<<"$(row org1/stale)" \
  && [ "$(rs org1/stale 91)" = "$(jq -c '.rulesets[0]' "$tmp/state0/org1__stale.json")" ] \
  && pass "stale map class cannot lift a live report-only class" || bad "org1/stale: $(row org1/stale)"
[ "$(state_of me/off)" = DISABLED ] && pass "disabled Base matching canon is DISABLED, not CONVERGED" || bad "me/off: $(row me/off)"
[ "$(state_of hyperpolymath/007)" = SKIP ] && pass "007 SKIP" || bad "007: $(row hyperpolymath/007)"
grep -q '007' "$STUB_LOG" && bad "007 was read" || pass "007 never read"
[ "$(state_of me/forked)" = SKIP ] && ! grep -q 'me/forked/' "$STUB_LOG" && pass "fork skipped, rulesets never read" || bad "fork: $(row me/forked)"
[ "$(state_of me/bare)" = HOLD-BYPASS ] && ! grep -q 'POST.*me/bare' "$STUB_LOG" \
  && pass "no Base + canon bypass: create refused (O-10)" || bad "me/bare: $(row me/bare)"
grep -qE -- '-X (PUT|POST) .*\?dry-run=true' "$STUB_LOG" && pass "dry-run before write" || bad "no dry-run call"

echo "8. idempotent second --apply"
: > "$STUB_LOG"
run --repos "$tmp/repos" --class-map "$tmp/map.json" --apply > "$tmp/out" || true
[ "$(writes)" = 0 ] && pass "second run writes nothing" || bad "second run wrote: $(grep -E -- '-X' "$STUB_LOG")"
[ "$(state_of me/linear)" = CONVERGED ] && [ "$(state_of org1/merges)" = CONVERGED ] \
  && pass "both now CONVERGED" || bad "second run: $(cut -f1,2 "$tmp/out" | tr '\n' ' ')"

echo "7. allowed create, endpoint ignores dry-run"
printf 'me/sloppy\n' > "$tmp/repos2"
: > "$STUB_LOG"
rc=0; run --repos "$tmp/repos2" --class-map "$tmp/map.json" --apply --allow-canon-bypass > "$tmp/out" || rc=$?
n=$(jq '[.rulesets[] | select(.name == "Base")] | length' "$state/me__sloppy.json")
[ "$n" = 1 ] && pass "exactly one Base created" || bad "$n Base rulesets after create"
[ "$(state_of me/sloppy)" = CREATED ] && [ "$rc" = 0 ] && pass "CREATED and verified" || bad "me/sloppy: $(row me/sloppy) rc=$rc"
[ "$(jq -c '.rulesets[0]' "$state/me__sloppy.json" | aspects)" = '{"linear":false,"methods":["merge","squash"]}' ] \
  && pass "created body is O8-shaped for lhr=false" || bad "created body wrong"

echo "kill switch"
SETTINGS_APPLY_KILL=1 run --repos "$tmp/repos" --class-map "$tmp/map.json" --apply > "$tmp/out" || true
grep -q $'^-\tKILLED' "$tmp/out" && pass "kill switch reported" || bad "no KILLED row"

[ "$fail" = 0 ] && echo "ALL PASS" || { echo "FAILURES"; exit 1; }
