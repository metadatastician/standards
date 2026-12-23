#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# test_probe_ruleset_dry_run.sh -- scripts/probe-ruleset-dry-run.sh must measure
# dry-run honestly and leave nothing behind. Cases:
#
#   1. without --run nothing is written;
#   2. an endpoint that honours dry-run reads HONOURED / VALIDATES, and exactly one
#      probe is created and then deleted;
#   3. an endpoint that ignores dry-run reads IGNORED for POST and PUT, never creates a
#      second probe, and still cleans up;
#   4. a write refused before GitHub (proxy 403) is BLOCKED / UNMEASURED, not a verdict;
#      a failed request (500 on the dry-run POST, 403 on a dry-run PUT) is UNMEASURED, never
#      HONOURED or VALIDATES; a list that fails after the real POST still cleans up;
#      an unreadable history gives HONOURED-RULES-ONLY, never HONOURED or IGNORED?;
#      a read that fails mid-probe is FAIL with no verdict, and the EXIT trap still
#      removes the probe; a DELETE that leaves the probe listed is FAIL;
#   5. an existing Probe-DryRun refuses the run; --cleanup deletes an inert one and
#      refuses one that is not inert;
#   6. an existing target branch, or 007, refuses;
#   7. no other ruleset is ever written or deleted.
#
# No network: `gh` is a stateful stub (GH=...). Modes via STUB_DRYRUN=honour|ignore
# and STUB_BLOCK=1.
# SC2015: pass/bad always return 0. SC2016: $vars inside single quotes are jq's.
# shellcheck disable=SC2015,SC2016
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="$here/scripts/probe-ruleset-dry-run.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

export STUB_STATE="$tmp/state.json" STUB_LOG="$tmp/gh.log"
other='{"id": 7, "name": "Base", "source_type": "Repository", "target": "branch", "enforcement": "active",
        "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
        "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}],
        "rules": [{"type": "deletion"}]}'
reset() { # extra-rulesets-json refs-json
  jq -n --argjson o "$other" --argjson x "${1:-[]}" --argjson refs "${2:-[]}" \
    '{rulesets: ([$o] + $x), refs: $refs, next_id: 100, history: {}}' > "$STUB_STATE"
  rm -f "$STUB_STATE.put" "$STUB_STATE.posted"
  : > "$STUB_LOG"
}

cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
[ "$1" = api ] || exit 99
shift; method=GET path="" input="" inc=0
while [ $# -gt 0 ]; do case $1 in
  -X) method=$2; shift 2 ;; --input) input=$2; shift 2 ;; -i) inc=1; shift ;; *) path=$1; shift ;; esac; done
query=""; case $path in *\?*) query=${path#*\?}; path=${path%%\?*} ;; esac
f=$STUB_STATE
upd() { jq "$@" "$f" > "$f.t" && mv "$f.t" "$f"; }
reply() { # status json
  if [ "$inc" = 1 ]; then printf 'HTTP/2.0 %s X\n\n%s\n' "$1" "$2"; else printf '%s\n' "$2"; fi
  case $1 in 2??) exit 0 ;; *) [ "$inc" = 1 ] || echo "gh: (HTTP $1)" >&2; exit 1 ;; esac
}
dry=0; case $query in *dry-run=true*) dry=1 ;; esac
[ "${STUB_DRYRUN:-honour}" = ignore ] && dry=0
if [ "$method" != GET ] && [ "${STUB_BLOCK:-0}" = 1 ]; then reply 403 '{"message":"Write access not permitted through this proxy"}'; fi
IFS=/ read -r _ _ _ a b c <<<"$path"
case "$method $a $c" in
  "GET rulesets ")
    if [ -z "$b" ] && [ "${STUB_LIST_FAIL_AFTER_POST:-0}" = 1 ] && [ -e "$f.posted" ]; then rm -f "$f.posted"; reply 500 '{"message":"boom"}'; fi
    if [ -n "$b" ] && [ "${STUB_GET_FAIL:-0}" = 1 ] && [ -e "$f.put" ]; then rm -f "$f.put"; reply 500 '{"message":"boom"}'; fi
    if [ -z "$b" ]; then reply 200 "$(jq -c '[.rulesets[] | {id, name, source_type, enforcement}]' "$f")"; fi
    j=$(jq -c --argjson i "$b" '.rulesets[] | select(.id == $i)' "$f"); [ -n "$j" ] || reply 404 '{"message":"Not Found"}'
    reply 200 "$j" ;;
  "GET rulesets history")
    if [ "${STUB_HISTORY_FAIL:-0}" = all ] || { [ "${STUB_HISTORY_FAIL:-0}" = after-put ] && [ -e "$f.put" ]; }; then reply 403 '{"message":"Forbidden"}'; fi
   reply 200 "$(jq -c --arg i "$b" '[range(.history[$i] // 0)]' "$f")" ;;
  "GET git "*) reply 200 "$(jq -c '[.refs[] | select(startswith("refs/heads/probe-dryrun"))]' "$f")" ;;
  "POST rulesets ")
    if [ "$dry" = 1 ] && [ -n "${STUB_DRYPOST_STATUS:-}" ]; then reply "$STUB_DRYPOST_STATUS" '{"message":"server error"}'; fi
    [ "$dry" = 1 ] && reply 200 '{}'
    : > "$f.posted"
    upd --slurpfile bd "$input" '.rulesets += [$bd[0] + {id: .next_id, source_type: "Repository"}] | .history[(.next_id|tostring)] = 1 | .next_id += 1'
    reply 201 "$(jq -c '.rulesets[-1]' "$f")" ;;
  "PUT rulesets ")
    : > "$f.put"
    if [ "$dry" = 1 ] && [ "${STUB_DRYPUT_DENY:-0}" = 1 ]; then reply 403 '{"message":"Resource not accessible by integration"}'; fi
    if jq -e 'any(.rules[]; .type == "probe_invalid_rule_type")' "$input" >/dev/null; then reply 422 '{"message":"Invalid rule"}'; fi
    [ "$dry" = 1 ] && reply 200 '{}'
    upd --argjson i "$b" --slurpfile bd "$input" '.rulesets |= map(if .id == $i then . + $bd[0] else . end) | .history[($i|tostring)] += 1'
    reply 200 '{}' ;;
  "DELETE rulesets ")
    [ "${STUB_DELETE_NOOP:-0}" = 1 ] || upd --argjson i "$b" '.rulesets |= map(select(.id != $i))'
    reply 204 '' ;;
  *) echo "stub: unhandled $method $path" >&2; exit 99 ;;
esac
STUB
chmod +x "$tmp/gh"
export GH="$tmp/gh"

run() { rc=0; "$script" "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
verdict() { awk -F'\t' -v k="$1" '$1 == "VERDICT" && $2 == k {print $3}' "$tmp/out"; }
writes() { grep -cE -- '-X (POST|PUT|DELETE)' "$STUB_LOG" || true; }
left() { jq '[.rulesets[] | select(.name == "Probe-DryRun")] | length' "$STUB_STATE"; }
other_intact() { [ "$(jq -c '.rulesets[] | select(.id == 7)' "$STUB_STATE")" = "$(jq -c . <<<"$other")" ] \
  && ! grep -qE -- '-X (PUT|DELETE) repos/o/r/rulesets/7' "$STUB_LOG"; }

echo "1. plan only"
reset; run --repo o/r
[ "$rc" = 0 ] && [ "$(writes)" = 0 ] && pass "no write without --run" || bad "plan wrote or failed (rc=$rc): $(cat "$STUB_LOG")"

echo "2. endpoint honours dry-run"
reset; STUB_DRYRUN=honour run --repo o/r --run
[ "$rc" = 0 ] && pass "exit 0" || bad "rc=$rc: $(cat "$tmp/out" "$tmp/err")"
grep -q '^HONOURED:' <<<"$(verdict post-dry-run)" && pass "POST HONOURED" || bad "post: $(verdict post-dry-run)"
grep -q '^HONOURED:' <<<"$(verdict put-dry-run)" && pass "PUT HONOURED" || bad "put: $(verdict put-dry-run)"
grep -q '^VALIDATES' <<<"$(verdict validation)" && pass "validation seen" || bad "val: $(verdict validation)"
[ "$(grep -cE -- '-X POST repos/o/r/rulesets$|-X POST repos/o/r/rulesets ' "$STUB_LOG")" = 1 ] && pass "exactly one real POST" || bad "real POSTs: $(grep -- '-X POST' "$STUB_LOG")"
[ "$(left)" = 0 ] && pass "probe removed" || bad "$(left) probe(s) left"
other_intact && pass "other ruleset untouched" || bad "other ruleset written"

echo "3. endpoint ignores dry-run"
reset; STUB_DRYRUN=ignore run --repo o/r --run
[ "$rc" = 0 ] && pass "exit 0" || bad "rc=$rc: $(cat "$tmp/out" "$tmp/err")"
grep -q '^IGNORED' <<<"$(verdict post-dry-run)" && pass "POST IGNORED" || bad "post: $(verdict post-dry-run)"
grep -q '^IGNORED' <<<"$(verdict put-dry-run)" && pass "PUT IGNORED" || bad "put: $(verdict put-dry-run)"
[ "$(grep -cE -- '-X POST' "$STUB_LOG")" = 1 ] && pass "no second POST after an ignored dry-run" || bad "POSTs: $(grep -- '-X POST' "$STUB_LOG")"
[ "$(left)" = 0 ] && pass "probe removed" || bad "$(left) probe(s) left"
other_intact && pass "other ruleset untouched" || bad "other ruleset written"

echo "4. write blocked before GitHub"
reset; STUB_BLOCK=1 run --repo o/r --run
[ "$rc" = 1 ] && grep -q $'^1-post-dry-run\tBLOCKED' "$tmp/out" && grep -q '^UNMEASURED' <<<"$(verdict post-dry-run)" \
  && pass "BLOCKED, verdict UNMEASURED, exit 1" || bad "blocked: rc=$rc $(cat "$tmp/out")"
[ "$(left)" = 0 ] && pass "nothing created" || bad "created under a block"

echo "4b. a read fails mid-probe"
reset; STUB_GET_FAIL=1 run --repo o/r --run
[ "$rc" = 1 ] && grep -q $'^3-put-dry-run\tFAIL' "$tmp/out" && [ -z "$(verdict put-dry-run)" ] \
  && pass "unreadable ruleset gives FAIL, no verdict" || bad "mid-fail: rc=$rc $(cat "$tmp/out")"
[ "$(left)" = 0 ] && pass "EXIT trap removed the probe" || bad "$(left) probe(s) left after a mid-probe failure"

echo "4c. a DELETE that does not delete"
reset; STUB_DELETE_NOOP=1 run --repo o/r --run
[ "$rc" = 1 ] && grep -q $'^delete\tFAIL\truleset 100 still listed' "$tmp/out" \
  && pass "a probe still listed after DELETE is FAIL, exit 1" || bad "noop delete: rc=$rc $(cat "$tmp/out")"

echo "4d. a failed request is never evidence"
reset; STUB_DRYPOST_STATUS=500 run --repo o/r --run
grep -q '^UNMEASURED' <<<"$(verdict post-dry-run)" && pass "a 500 on the dry-run POST is UNMEASURED, not HONOURED" || bad "post 500: $(verdict post-dry-run)"
[ "$(left)" = 0 ] && pass "probe removed" || bad "$(left) probe(s) left"
reset; STUB_DRYPUT_DENY=1 run --repo o/r --run
grep -q '^UNMEASURED' <<<"$(verdict put-dry-run)" && pass "a 403 on the dry-run PUT is UNMEASURED, not HONOURED" || bad "put 403: $(verdict put-dry-run)"
grep -q '^UNMEASURED' <<<"$(verdict validation)" && pass "a 403 on the invalid PUT is UNMEASURED, not VALIDATES" || bad "val 403: $(verdict validation)"
[ "$(left)" = 0 ] && pass "probe removed" || bad "$(left) probe(s) left"

echo "4f. unreadable history is not evidence"
for mode in all after-put; do
  reset; STUB_HISTORY_FAIL=$mode run --repo o/r --run
  grep -q '^HONOURED-RULES-ONLY:' <<<"$(verdict put-dry-run)" \
    && pass "history unreadable ($mode): HONOURED-RULES-ONLY, not HONOURED or IGNORED?" || bad "history $mode: $(verdict put-dry-run)"
  [ "$(left)" = 0 ] && pass "probe removed" || bad "$(left) probe(s) left"
done

echo "4e. the re-list after the real POST fails"
reset; STUB_LIST_FAIL_AFTER_POST=1 run --repo o/r --run
[ "$(left)" = 0 ] && pass "the id from the POST response lets cleanup remove the probe" || bad "$(left) probe(s) left; rc=$rc $(cat "$tmp/out")"

echo "5. leftover probe"
inert='[{"id": 50, "name": "Probe-DryRun", "source_type": "Repository", "target": "branch", "enforcement": "disabled",
         "conditions": {"ref_name": {"include": ["refs/heads/probe-dryrun-nonexistent"], "exclude": []}},
         "bypass_actors": [], "rules": [{"type": "deletion"}]}]'
reset "$inert"; run --repo o/r --run
[ "$rc" = 2 ] && [ "$(writes)" = 0 ] && pass "existing probe refuses the run" || bad "rc=$rc writes=$(writes)"
run --repo o/r --cleanup
[ "$rc" = 0 ] && [ "$(left)" = 0 ] && pass "--cleanup removes an inert leftover" || bad "cleanup rc=$rc left=$(left)"
reset "$(jq -c '.[0].enforcement = "active"' <<<"$inert")"; run --repo o/r --cleanup
[ "$rc" = 1 ] && [ "$(left)" = 1 ] && ! grep -q -- '-X DELETE' "$STUB_LOG" \
  && pass "--cleanup refuses a non-inert Probe-DryRun" || bad "non-inert cleanup rc=$rc left=$(left)"

echo "6. refusals"
reset '[]' '["refs/heads/probe-dryrun-nonexistent"]'; run --repo o/r --run
[ "$rc" = 2 ] && [ "$(writes)" = 0 ] && pass "existing target branch refuses" || bad "branch rc=$rc"
reset; run --repo o/007 --run
[ "$rc" = 2 ] && [ ! -s "$STUB_LOG" ] && pass "007 refused before any call" || bad "007 rc=$rc"

[ "$fail" = 0 ] && echo "ALL PASS" || { echo "FAILURES"; exit 1; }
