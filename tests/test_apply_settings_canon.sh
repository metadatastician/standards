#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# test_apply_settings_canon.sh -- scripts/apply-settings-canon.sh must bring a
# repository to config/settings/repo.json and nothing else. Cases:
#
#   1. report only: drift is reported and NOTHING is written;
#   2. --apply: a drifted repo reads back as canon; an armed PR is disarmed
#      BEFORE the setting goes off; secret_scanning lands BEFORE push
#      protection; a repo-only Actions pattern is kept (never prune);
#   3. a private repo gets N/A for secret scanning and no secret-scanning write;
#   4. forks, archived repos and 007 are never read or written;
#   5. a rejected write and a write that does not read back are FAIL (exit 1),
#      and the run carries on with the next repository;
#   6. an org-governed Actions policy is GOVERNED, never escalated to the org;
#   7. a second --apply on a compliant repo writes nothing (idempotent);
#   8. a read that fails stops the run with exit 2 before any write, even when
#      an earlier repository in the same run has drift waiting to be written;
#   9. a successful write of `false` reads back as FIXED and the run exits 0
#      (jq's `//` treats false as absent, which once turned every such write
#      into a FAIL);
#  10. a repository with Actions switched off gets HOLD and no Actions write,
#      and stays off;
#  11. an armed pull request that cannot be disarmed blocks that repository's
#      allow_auto_merge switch, while its other settings still go through;
#  12. an Actions pattern added to a repository between the planning read and
#      the write is kept: the union is built from a read made at apply time.
#
# No network: `gh` is a stateful stub on PATH. Each repository is one JSON
# file; writes change it, so read-backs see what was written. The fixtures are
# built FROM the live canon, so a canon edit cannot leave the test stale.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="$here/scripts/apply-settings-canon.sh"
canon="$here/config/settings/repo.json"
allow="$here/config/settings/actions-allowlist.json"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

state="$tmp/state"; mkdir -p "$state" "$tmp/bin"
export STUB_STATE="$state" STUB_LOG="$tmp/gh.log"
# Pacing off in the stub: the rate-limit and pause paths are covered by
# tests/test_apply_settings_layers.sh.
export RATE_FLOOR=0 WRITE_PAUSE=0

# ── Fixtures, derived from the canon ─────────────────────────────────────
flat=$(jq -c '.repo | with_entries(select((.value|type) != "object"))' "$canon")
sa_on=$(jq -c '.repo.security_and_analysis' "$canon")
wf=$(jq -c '.actions_workflow_permissions | {default_workflow_permissions, can_approve_pull_request_reviews}' "$canon")
sel=$(jq -c '{github_owned_allowed, verified_allowed, patterns_allowed}' "$allow")
mk() { # mk owner/name jq-filter-applied-to-a-compliant-repo
  jq -n --argjson f "$flat" --argjson sa "$sa_on" --argjson wf "$wf" --argjson sel "$sel" --arg r "$1" '
    {live: ($f + {full_name: $r, private: false, fork: false, archived: false, security_and_analysis: $sa}),
     va: true, asf: true, wf: $wf,
     perms: {enabled: true, allowed_actions: "selected", sha_pinning_required: true},
     sel: $sel, prs: [], governed: false, reject_patch: false, ignore_patch: false,
     reject_disarm: false}' \
  | jq "$2" > "$state/${1/\//__}.json"
}
first_pattern=$(jq -r '.patterns_allowed[0]' "$allow")
mk me/drifty '.live.allow_auto_merge = (.live.allow_auto_merge | not)
  | .live.delete_branch_on_merge = false
  | .live.security_and_analysis.secret_scanning.status = "disabled"
  | .live.security_and_analysis.secret_scanning_push_protection.status = "disabled"
  | .va = false | .asf = false
  | .wf = {default_workflow_permissions: "write", can_approve_pull_request_reviews: true}
  | .sel.patterns_allowed = ((.sel.patterns_allowed[1:]) + ["local/only@*"])
  | .prs = [{number: 1, autoMergeRequest: {mergeMethod: "SQUASH"}}, {number: 2, autoMergeRequest: null}]'
mk me/clean '.'
mk me/priv '.live.private = true | .live.security_and_analysis = {dependabot_security_updates: {status: "enabled"}}
  | .live.allow_auto_merge = (.live.allow_auto_merge | not)'
mk me/forked '.live.fork = true | .live.allow_auto_merge = (.live.allow_auto_merge | not)'
mk me/old '.live.archived = true | .live.allow_auto_merge = (.live.allow_auto_merge | not)'
mk org1/007 '.live.allow_auto_merge = (.live.allow_auto_merge | not)'
mk org1/gov '.perms.allowed_actions = "all" | .governed = true'
mk org1/broken '.live.delete_branch_on_merge = false | .reject_patch = true'
mk org1/sticky '.live.delete_branch_on_merge = false | .ignore_patch = true'
# Every drifted key here has a canon value of false or "read", so a wrong
# read-back of `false` cannot hide behind another repository's failure.
mk me/solo '.live.allow_auto_merge = true | .live.allow_merge_commit = true
  | .wf = {default_workflow_permissions: "write", can_approve_pull_request_reviews: true}
  | .prs = [{number: 7, autoMergeRequest: {mergeMethod: "SQUASH"}}]'
mk me/off '.perms.enabled = false | .perms.allowed_actions = "all"
  | .sel.patterns_allowed = ["local/only@*"]
  | .wf = {default_workflow_permissions: "write", can_approve_pull_request_reviews: true}'
mk org1/stuck '.live.allow_auto_merge = true | .live.delete_branch_on_merge = false
  | .reject_disarm = true | .prs = [{number: 9, autoMergeRequest: {mergeMethod: "SQUASH"}}]'

cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Stateful gh stub. Logs every call; reads and writes $STUB_STATE/<o>__<r>.json.
echo "$*" >> "$STUB_LOG"
f() { echo "$STUB_STATE/${1/\//__}.json"; }
upd() { local file; file=$(f "$1"); jq "$2" "$file" > "$file.t" && mv "$file.t" "$file"; }
out() { if [ -n "$jqx" ]; then jq -r "$jqx"; else cat; fi; }
jqx=""
if [ "$1" = pr ]; then
  sub=$2; shift 2; n=""; repo=""
  while [ $# -gt 0 ]; do case $1 in -R) repo=$2; shift 2 ;; --jq) jqx=$2; shift 2 ;;
    --json|--state|--limit) shift 2 ;; --disable-auto) shift ;; *) n=$1; shift ;; esac; done
  case $sub in
    list) jq -c '.prs' "$(f "$repo")" | out ;;
    merge)
      [ "$(jq -r .reject_disarm "$(f "$repo")")" = true ] && { echo "gh: disarm refused (HTTP 403)" >&2; exit 1; }
      upd "$repo" "(.prs[] | select(.number == $n) | .autoMergeRequest) = null" ;;
    view) jq -c ".prs[] | select(.number == $n) | {autoMergeRequest}" "$(f "$repo")" | out ;;
  esac
  exit 0
fi
[ "$1" = api ] || { echo "stub: unexpected $*" >&2; exit 99; }
shift; method=GET inc=0 path="" input="" fields=()
while [ $# -gt 0 ]; do case $1 in
  -X) method=$2; shift 2 ;; -i) inc=1; shift ;; --jq) jqx=$2; shift 2 ;; --paginate|--silent) shift ;;
  --input) input=$2; shift 2 ;; -f|-F) fields+=("$2"); shift 2 ;; *) path=$1; shift ;; esac; done
body='{}'
if [ -n "$input" ]; then if [ "$input" = - ]; then body=$(cat); else body=$(cat "$input"); fi; fi
for kv in "${fields[@]}"; do k=${kv%%=*} v=${kv#*=}
  case $v in true|false|[0-9]*) body=$(jq -c --arg k "$k" --argjson v "$v" '.[$k]=$v' <<<"$body") ;;
    *) body=$(jq -c --arg k "$k" --arg v "$v" '.[$k]=$v' <<<"$body") ;; esac; done
case "$method $path" in
  "GET user") echo '{"login":"me"}' | out ;;
  "GET rate_limit")
    [ "${STUB_RATE:-5000}" = fail ] && { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    jq -n --argjson n "${STUB_RATE:-5000}" '{resources: {core: {remaining: $n}}}' | out ;;
  "GET user/memberships/orgs")
    echo '[{"state":"active","role":"admin","organization":{"login":"org1"}},{"state":"active","role":"member","organization":{"login":"other"}}]' | out ;;
  "GET user/repos?"*|"GET orgs/"*"/repos?"*)
    o=me; case $path in orgs/*) o=${path#orgs/}; o=${o%%/*} ;; esac
    for s in "$STUB_STATE/${o}__"*.json; do jq -c '.live' "$s"; done | jq -s -c . | out ;;
  "GET orgs/"*|"PUT orgs/"*|*" enterprises/"*) echo "stub: escalation attempted: $method $path" >&2; exit 98 ;;
  *)
    rest=${path#repos/}; o=${rest%%/*}; rest=${rest#*/}; n=${rest%%/*}; sub=""
    [ "$rest" != "$n" ] && sub=${rest#*/}
    r="$o/$n"; file=$(f "$r")
    [ -f "$file" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    case "$method $sub" in
      "GET ") jq -c '.live' "$file" | out ;;
      "GET pulls?state=open&per_page=100")
        jq -c '[.prs[] | {number, auto_merge: .autoMergeRequest}]' "$file" | out
        # A later page that fails: the first page has been printed already and
        # `gh api --paginate` then exits non-zero.
        if [ "$(jq -r '.pulls_fail // false' "$file")" = true ]; then
          echo "gh: Server Error (HTTP 502)" >&2; exit 1
        fi ;;
      "PATCH ")
        [ "$(jq -r .reject_patch "$file")" = true ] && { echo "gh: Must have admin rights (HTTP 403)" >&2; exit 1; }
        [ "$(jq -r .ignore_patch "$file")" = true ] && { echo '{}'; exit 0; }
        upd "$r" ".live = (.live * $body)" ;;
      "GET vulnerability-alerts")
        if [ "$(jq -r .va "$file")" = true ]; then printf 'HTTP/2.0 204 No Content\n'
        else printf 'HTTP/2.0 404 Not Found\n'; echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
      "PUT vulnerability-alerts") upd "$r" '.va = true' ;;
      "GET automated-security-fixes")
        if [ "$(jq -r .va "$file")" != true ]; then printf 'HTTP/2.0 404 Not Found\n'; exit 1; fi
        printf 'HTTP/2.0 200 OK\nContent-Type: application/json\n\n'; jq -c '{enabled: .asf, paused: false}' "$file" ;;
      "PUT automated-security-fixes") upd "$r" '.asf = true' ;;
      "GET actions/permissions/workflow") jq -c '.wf' "$file" | out ;;
      "PUT actions/permissions/workflow") upd "$r" ".wf = (.wf * $body)" ;;
      "GET actions/permissions") jq -c '.perms' "$file" | out ;;
      "PUT actions/permissions")
        [ "$(jq -r .governed "$file")" = true ] && {
          echo "gh: Actions policy is set at the organization or enterprise level (HTTP 409)" >&2; exit 1; }
        upd "$r" ".perms = (.perms * $body)" ;;
      "GET actions/permissions/selected-actions")
        jq -c '.sel' "$file" | out
        # Someone else adds a pattern just after this read (once).
        late=$(jq -r '.late_pattern // empty' "$file")
        if [ -n "$late" ]; then
          upd "$r" "(.sel.patterns_allowed += [\"$late\"]) | .late_pattern = null"
        fi ;;
      "PUT actions/permissions/selected-actions") upd "$r" ".sel = $body" ;;
      "GET contents/.machine_readable/descriptiles/AGENTIC.deed")
        d=$(jq -r '.deed // empty' "$file")
        if [ -z "$d" ]; then printf 'HTTP/2.0 404 Not Found\n'; echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi
        printf 'HTTP/2.0 200 OK\nContent-Type: application/json\n\n'
        jq -nc --arg c "$(printf '%s' "$d" | base64 -w0)" '{content: $c, encoding: "base64"}' ;;
      *) echo "stub: unhandled $method $path" >&2; exit 97 ;;
    esac ;;
esac
STUB
chmod +x "$tmp/bin/gh"
run() { set +e; out=$(PATH="$tmp/bin:$PATH" bash "$script" "$@" 2>"$tmp/err"); rc=$?; set -e; }
writes() { grep -cE '^api -X (PATCH|PUT)|^pr merge' "$STUB_LOG" || true; }
rows() { printf '%s\n' "$out" | awk -F'\t' -v s="$1" -v r="$2" '$1==s && $2==r'; }
live() { jq -r "$2" "$state/${1/\//__}.json"; }
canon_am=$(jq -r '.repo.allow_auto_merge | tostring' "$canon")

echo "1. report only"
: > "$STUB_LOG"; run
[ "$rc" -eq 0 ] && pass "exit 0" || bad "exit $rc ($(cat "$tmp/err"))"
[ "$(writes)" -eq 0 ] && pass "no write in report mode" || bad "report mode wrote: $(grep -E '^api -X|^pr merge' "$STUB_LOG")"
if [ "$canon_am" = false ]; then
  # Paging itself is gh's job and a stub cannot prove it. What the script
  # controls is that it asks for every page.
  grep -qE '^api --paginate repos/me/drifty/pulls\?state=open&per_page=100 ' "$STUB_LOG" \
    && pass "the open-PR census asks gh for every page (--paginate)" || bad "the open-PR census is not paginated"
fi
_q=$(rows DRIFT me/drifty || :); grep -q $'\tallow_auto_merge\t'"$canon_am" <<<"$_q" && pass "allow_auto_merge drift reported" || bad "allow_auto_merge drift missing"
_q=$(rows DRIFT me/drifty || :); grep -q 'actions.patterns_allowed' <<<"$_q" && pass "missing canon pattern reported" || bad "missing pattern not reported"
[ -z "$(rows DRIFT me/clean)$(rows ARMED me/clean)" ] && pass "compliant repo has no rows" || bad "clean repo reported: $(rows DRIFT me/clean)"

echo "4. skips"
if grep -qE 'repos/(me/forked|me/old|org1/007)' "$STUB_LOG"; then bad "a fork, archived repo or 007 was read"
else pass "fork, archived and 007 never read"; fi

echo "9. a write of false reads back as FIXED"
: > "$STUB_LOG"; run --apply --repo me/solo
[ "$rc" -eq 0 ] && pass "exit 0 on a clean single-repository apply" || bad "exit $rc, expected 0: $(rows FAIL me/solo | tr '\t' ' ')"
[ -z "$(rows FAIL me/solo)" ] && pass "no FAIL row" || bad "FAIL rows: $(rows FAIL me/solo | tr '\t' ' ')"
if [ "$canon_am" = false ]; then
  _q=$(rows FIXED me/solo || :); grep -q $'\tallow_auto_merge=false' <<<"$_q" && pass "allow_auto_merge=false is FIXED" || bad "no FIXED row for allow_auto_merge=false"
  [ "$(live me/solo '.live.allow_auto_merge')" = false ] && pass "allow_auto_merge reads back false" || bad "allow_auto_merge not false"
fi
_q=$(rows FIXED me/solo || :); grep -q $'\tallow_merge_commit=false' <<<"$_q" && pass "allow_merge_commit=false is FIXED" || bad "no FIXED row for allow_merge_commit=false"
_q=$(rows FIXED me/solo || :); grep -q 'actions_workflow.can_approve_pull_request_reviews=false' <<<"$_q" && pass "workflow false value is FIXED" || bad "no FIXED row for can_approve_pull_request_reviews=false"

echo "2,3,5,6. --apply"
: > "$STUB_LOG"; run --apply
[ "$rc" -eq 1 ] && pass "exit 1 (rejected, unread-back and governed repos)" || bad "exit $rc, expected 1"
ok=1
for q in ".live.allow_auto_merge|tostring==\"$canon_am\"" '.live.delete_branch_on_merge' \
         '.live.security_and_analysis.secret_scanning.status=="enabled"' \
         '.live.security_and_analysis.secret_scanning_push_protection.status=="enabled"' \
         '.va' '.asf' '.wf.default_workflow_permissions=="read"' '.wf.can_approve_pull_request_reviews==false'; do
  [ "$(live me/drifty "$q")" = true ] || { ok=0; bad "me/drifty not canon after apply: $q"; }
done
[ "$ok" -eq 1 ] && pass "drifted repo reads back as canon"
if [ "$canon_am" = false ]; then
  [ "$(live me/drifty '.prs[0].autoMergeRequest')" = null ] && pass "armed PR disarmed" || bad "PR #1 still armed"
  d=$(grep -n '^pr merge 1 -R me/drifty' "$STUB_LOG" | cut -d: -f1); p=$(grep -n '^api -X PATCH repos/me/drifty' "$STUB_LOG" | head -1 | cut -d: -f1)
  [ -n "$d" ] && [ -n "$p" ] && [ "$d" -lt "$p" ] && pass "PR disarmed before the setting changed" || bad "disarm not before PATCH (d=$d p=$p)"
  grep -q '^pr merge 2 ' "$STUB_LOG" && bad "an unarmed PR was touched" || pass "unarmed PR left alone"
fi
ss=$(awk '/^api -X PATCH repos\/me\/drifty/{n++} END{print n+0}' "$STUB_LOG")
[ "$ss" -ge 3 ] && pass "repo block and each security key patched separately ($ss PATCHes)" || bad "expected >=3 PATCHes on me/drifty, got $ss"
printf '%s\n' "$out" | awk -F'\t' '$1=="FIXED" && $2=="me/drifty"{print $3}' > "$tmp/fixed"
a=$(grep -n '^security_and_analysis.secret_scanning=' "$tmp/fixed" | cut -d: -f1); b=$(grep -n '^security_and_analysis.secret_scanning_push_protection=' "$tmp/fixed" | cut -d: -f1)
[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && pass "secret_scanning before push protection" || bad "security order wrong (a=$a b=$b)"
pats=$(live me/drifty '.sel.patterns_allowed')
jq -e 'index("local/only@*")' <<<"$pats" >/dev/null && pass "repo-only Actions pattern kept (never prune)" || bad "local pattern pruned"
jq -e --arg p "$first_pattern" 'index($p)' <<<"$pats" >/dev/null && pass "missing canon pattern added" || bad "canon pattern not added"
grep -qE '^api -X PATCH repos/me/priv --input' "$STUB_LOG" && pass "private repo flat block patched" || bad "private repo not patched"
[ "$(live me/priv '.live.security_and_analysis | has("secret_scanning")')" = false ] && pass "no secret-scanning write on the private repo" || bad "secret scanning written on private repo"
_q=$(rows N/A me/priv || :); grep -q 'secret_scanning' <<<"$_q" && pass "private repo reports N/A" || bad "no N/A row for private repo"
_q=$(rows FAIL org1/broken || :); grep -q 'rejected' <<<"$_q" && pass "rejected write is FAIL" || bad "rejected write not FAIL"
_q=$(rows FAIL org1/sticky || :); grep -q 'read back' <<<"$_q" && pass "write that does not read back is FAIL" || bad "sticky not FAIL"
_q=$(rows GOVERNED org1/gov || :); grep -q . <<<"$_q" && pass "org-governed Actions policy is GOVERNED" || bad "no GOVERNED row"
grep -q 'escalation attempted' "$tmp/err" && bad "escalated to the organisation" || pass "never escalated to the organisation"
grep -qE '^api -X (PATCH|PUT) repos/me/clean' "$STUB_LOG" && bad "compliant repo was written" || pass "compliant repo not written"

echo "10. Actions switched off"
_q=$(rows HOLD me/off || :); grep -q 'actions.enabled' <<<"$_q" && pass "disabled Actions reported as HOLD" || bad "no HOLD row for me/off"
grep -qE '^api -X PUT repos/me/off/actions' "$STUB_LOG" && bad "Actions policy written on a repo with Actions off" || pass "no Actions write on a repo with Actions off"
[ "$(live me/off '.perms.enabled')" = false ] && pass "Actions stay off" || bad "Actions were switched on"
[ "$(live me/off '.wf.default_workflow_permissions')" = write ] && pass "workflow permissions untouched while Actions are off" || bad "workflow permissions written while Actions are off"
# The helper on its own must not switch Actions on either: it once read a live
# `enabled: false` as true and sent enabled=true with the policy.
mk me/off2 '.perms.enabled = false | .perms.allowed_actions = "all"'
set +e
PATH="$tmp/bin:$PATH" ACTIONS_NO_ESCALATE=1 bash "$here/scripts/set-allowed-actions.sh" me/off2 "$allow" >/dev/null 2>&1
set -e
[ "$(live me/off2 '.perms.enabled')" = false ] && pass "set-allowed-actions.sh keeps Actions off" || bad "set-allowed-actions.sh switched Actions on"

echo "11. a failed disarm blocks the auto-merge switch"
if [ "$canon_am" = false ]; then
  _q=$(rows FAIL org1/stuck || :); grep -q 'pr#9' <<<"$_q" && pass "failed disarm is FAIL" || bad "no FAIL row for the disarm"
  _q=$(rows FAIL org1/stuck || :); grep -q $'\tallow_auto_merge\t' <<<"$_q" && pass "allow_auto_merge reported as not written" || bad "no FAIL row for allow_auto_merge"
  [ "$(live org1/stuck '.live.allow_auto_merge')" = true ] && pass "setting left on while a PR is still armed" || bad "setting switched off with a PR still armed"
  [ "$(live org1/stuck '.live.delete_branch_on_merge')" = true ] && pass "the repository's other settings still applied" || bad "other settings were not applied"
fi

echo "7. idempotent"
: > "$STUB_LOG"; run --apply --repo me/drifty --repo me/clean
[ "$rc" -eq 0 ] && [ "$(writes)" -eq 0 ] && pass "second apply writes nothing" || bad "second apply rc=$rc writes=$(writes)"

echo "8. fail closed"
mk me/late '.live.delete_branch_on_merge = false'
: > "$STUB_LOG"; run --apply --repo me/late --repo me/missing
[ "$rc" -eq 2 ] && [ "$(writes)" -eq 0 ] && pass "unreadable repo stops the run before any write" || bad "rc=$rc writes=$(writes)"
[ "$(live me/late '.live.delete_branch_on_merge')" = false ] && pass "the drifted repo read first was not written" || bad "me/late was written before all reads finished"
if [ "$canon_am" = false ]; then
  # A pull-request listing that fails after its first page: the partial output
  # must not be taken for a complete census.
  mk me/halfpulls '.live.allow_auto_merge = true | .pulls_fail = true
    | .prs = [{number: 3, autoMergeRequest: {mergeMethod: "SQUASH"}}]'
  : > "$STUB_LOG"; run --apply --repo me/late --repo me/halfpulls
  [ "$rc" -eq 2 ] && [ "$(writes)" -eq 0 ] && pass "a PR listing that fails partway stops the run before any write" || bad "rc=$rc writes=$(writes)"
  [ "$(live me/halfpulls '.live.allow_auto_merge')" = true ] && pass "auto-merge left on after a partial census" || bad "auto-merge switched off after a partial census"
fi

echo "12. a pattern added between planning and apply is kept"
mk me/racy '.sel.patterns_allowed = (.sel.patterns_allowed[1:]) | .late_pattern = "late/added@*"'
: > "$STUB_LOG"; run --apply --repo me/racy
[ "$rc" -eq 0 ] && pass "exit 0" || bad "exit $rc: $(rows FAIL me/racy | tr '\t' ' ')"
pats=$(live me/racy '.sel.patterns_allowed')
jq -e 'index("late/added@*")' <<<"$pats" >/dev/null && pass "the pattern added after the planning read survives the write" || bad "the late pattern was overwritten by a stale payload"
jq -e --arg p "$first_pattern" 'index($p)' <<<"$pats" >/dev/null && pass "the missing canon pattern was still added" || bad "canon pattern not added"

# ── Layered mode (--class-map): classes, overlays, deed exceptions ─────────
# 13. positive: a classified drifted repo is written and reads back;
# 14. negative: an UNCLASSIFIED repo and a class the schema lacks are HOLD,
#     with no write; a registry/property disagreement is HOLD;
# 15. a report-only class (shared-joshua) writes nothing;
# 16. a deed exception is honoured: EXEMPT, not written, armed PRs not disarmed,
#     while the repo's other drift is still written;
# 17. an exception expired within the grace is EXPIRED-HELD (still honoured);
#     beyond it, EXPIRED and the key is enforced;
# 18. a deed that fails deed_lint, or an exception without :reason, is HOLD for
#     the whole repo;
# 19. the kill switch (file or variable) stops every write, exit 0;
# 20. unmodelled keys are untouched, and an overlay naming one is refused;
# 21. a low or unreadable rate budget stops the writes;
# 22. third-party and out-of-scope classes are skipped.
lay="$tmp/layers"; mkdir -p "$lay/ov/class" "$lay/ov/area"
cp "$here/config/settings/overlays/class/shared-joshua.json" "$lay/ov/class/"
cp "$here/config/settings/overlays/area/merge-history.json" "$lay/ov/area/"
export OVERLAYS="$lay/ov" KILL_FILE="$lay/KILL" TODAY=2026-12-15 EXPIRY_GRACE_DAYS=1
deed() { # deed EXCEPTION-FORMS -> an AGENTIC.deed text
  printf ';; SPDX-License-Identifier: MPL-2.0\n(descriptile-deed\n  :schema-version "1.0.0"\n  :canonical-name "x"\n  :of-chora #uuid"00000000-0000-8000-8000-0000000000a1"\n  :affirmed "2026-12-01" :affirmed-by owner\n  (repo-settings %s))\n' "$1"
}
exc() { # exc SETTING EXPIRES [REASON]
  printf '(exception :setting "%s" :reason "%s" :affirmed "2026-12-01" :affirmed-by owner :expires "%s")' "$1" "${3:-a reason}" "$2"
}
cat > "$lay/map.json" <<'EOF'
{"version": 1, "repos": {
  "me/l-drift":   {"class": "sole-mpl", "areas": [], "ring": "canary"},
  "me/l-clean":   {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-joshua":  {"class": "shared-joshua", "areas": [], "ring": "all"},
  "me/l-odd":     {"class": "kinda", "areas": [], "ring": "all"},
  "me/l-fork3p":  {"class": "third-party", "areas": [], "ring": "all"},
  "me/l-clash":   {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-exc":     {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-grace":   {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-stale":   {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-badlint": {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-noreason":{"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-baddate": {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-extra":   {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-parent":  {"class": "sole-mpl", "areas": [], "ring": "all"},
  "me/l-posture": {"class": "palimpsest", "areas": [], "ring": "all"},
  "me/l-unset":   {"class": null, "areas": [], "ring": "all"},
  "me/l-lhr-t":   {"class": "sole-mpl", "areas": [], "ring": "all", "linear_history_ready": true},
  "me/l-lhr-f":   {"class": "sole-mpl", "areas": [], "ring": "all", "linear_history_ready": false},
  "me/l-lhr-u":   {"class": "sole-mpl", "areas": [], "ring": "all"}
}}
EOF
L=(--class-map "$lay/map.json")
drifted='.live.delete_branch_on_merge = false | .live.allow_auto_merge = true
  | .prs = [{number: 4, autoMergeRequest: {mergeMethod: "SQUASH"}}]'

echo "13. layered positive"
mk me/l-drift "$drifted"
: > "$STUB_LOG"; run --apply --repo me/l-drift "${L[@]}"
[ "$rc" -eq 0 ] && pass "exit 0" || bad "exit $rc: $(cat "$tmp/err") $(rows FAIL me/l-drift | tr '\t' ' ')"
[ "$(live me/l-drift '.live.delete_branch_on_merge')" = true ] && pass "classified drift written" || bad "classified drift not written"

echo "14. layered negative"
mk me/l-clean '.'; mk me/l-none "$drifted"; mk me/l-odd "$drifted"
mk me/l-clash "$drifted | .live.custom_properties = {estate_class: \"collaborative\"}"
: > "$STUB_LOG"; run --apply --repo me/l-clean --repo me/l-none --repo me/l-odd --repo me/l-clash "${L[@]}"
[ "$(writes)" -eq 0 ] && pass "no write for clean, unclassified, unknown-class or clashing repos" || bad "wrote: $(grep -E '^api -X|^pr merge' "$STUB_LOG")"
rows HOLD me/l-none | grep -q UNCLASSIFIED && pass "UNCLASSIFIED is HOLD" || bad "no UNCLASSIFIED HOLD"
[ -n "$(rows HOLD me/l-odd)" ] && pass "unknown class is HOLD" || bad "unknown class not held"
rows HOLD me/l-clash | grep -q disagree && pass "registry/property clash is HOLD" || bad "clash not held"
grep -q 'repos/me/l-none/contents' "$STUB_LOG" && bad "deed read for an unclassified repo" || pass "nothing further read once held"

echo "15. report-only class"
mk me/l-joshua "$drifted"
: > "$STUB_LOG"; run --apply --repo me/l-joshua "${L[@]}"
[ "$(writes)" -eq 0 ] && pass "shared-joshua: nothing written" || bad "shared-joshua written"
[ -n "$(rows DRIFT me/l-joshua)" ] && pass "its drift is still reported" || bad "its drift was not reported"

echo "16. exception honoured"
mk me/l-exc "$drifted"
jq --arg d "$(deed "$(exc allow_auto_merge 2027-06-01)")" '.deed = $d' "$state/me__l-exc.json" > "$state/x" && mv "$state/x" "$state/me__l-exc.json"
: > "$STUB_LOG"; run --apply --repo me/l-exc "${L[@]}"
[ -n "$(rows EXEMPT me/l-exc)" ] && pass "EXEMPT reported" || bad "no EXEMPT row: $out"
[ "$(live me/l-exc '.live.allow_auto_merge')" = true ] && pass "exempt key not written" || bad "exempt key written"
grep -q '^pr merge 4' "$STUB_LOG" && bad "armed PR disarmed despite the exception" || pass "armed PR left alone"
[ "$(live me/l-exc '.live.delete_branch_on_merge')" = true ] && pass "other drift still written" || bad "other drift not written"

echo "17. expiry"
mk me/l-grace "$drifted"; mk me/l-stale "$drifted"
jq --arg d "$(deed "$(exc allow_auto_merge 2026-12-14)")" '.deed = $d' "$state/me__l-grace.json" > "$state/x" && mv "$state/x" "$state/me__l-grace.json"
jq --arg d "$(deed "$(exc allow_auto_merge 2026-11-01)")" '.deed = $d' "$state/me__l-stale.json" > "$state/x" && mv "$state/x" "$state/me__l-stale.json"
: > "$STUB_LOG"; run --apply --repo me/l-grace --repo me/l-stale "${L[@]}"
[ -n "$(rows EXPIRED-HELD me/l-grace)" ] && [ "$(live me/l-grace '.live.allow_auto_merge')" = true ] \
  && pass "expired yesterday: EXPIRED-HELD, still honoured" || bad "grace not honoured"
[ -n "$(rows EXPIRED me/l-stale)" ] && [ "$(live me/l-stale '.live.allow_auto_merge')" = "$canon_am" ] \
  && pass "expired long ago: EXPIRED, key enforced" || bad "stale exception still honoured"

echo "18. invalid deed"
mk me/l-badlint "$drifted | .deed = \"(descriptile-deed :schema-version\""
mk me/l-noreason "$drifted"
jq --arg d "$(deed '(exception :setting "allow_auto_merge" :affirmed "2026-12-01" :affirmed-by owner :expires "2027-01-01")')" '.deed = $d' \
  "$state/me__l-noreason.json" > "$state/x" && mv "$state/x" "$state/me__l-noreason.json"
: > "$STUB_LOG"; run --apply --repo me/l-badlint --repo me/l-noreason "${L[@]}"
[ "$(writes)" -eq 0 ] && pass "no write to a repo with an invalid deed" || bad "wrote: $(grep -E '^api -X|^pr merge' "$STUB_LOG")"
[ -n "$(rows HOLD me/l-badlint)" ] && [ -n "$(rows HOLD me/l-noreason)" ] && pass "both HOLD" || bad "invalid deed not held"

echo "18b. an expiry that is not a calendar date holds the repository"
mk me/l-baddate "$drifted"
jq --arg d "$(deed "$(exc allow_auto_merge 2026-02-31)")" '.deed = $d' "$state/me__l-baddate.json" > "$state/x" && mv "$state/x" "$state/me__l-baddate.json"
: > "$STUB_LOG"; run --apply --repo me/l-baddate "${L[@]}"
[ "$(writes)" -eq 0 ] && pass "no write when an expiry is 2026-02-31" || bad "wrote despite a bad date: $(grep -E '^api -X|^pr merge' "$STUB_LOG")"
[ -n "$(rows HOLD me/l-baddate)" ] && pass "bad date: HOLD" || bad "bad date not held: $out"
[ -z "$(rows EXPIRED me/l-baddate)" ] && pass "bad date is never EXPIRED" || bad "bad date treated as EXPIRED"

echo "19. kill switch"
mk me/l-drift "$drifted"
touch "$lay/KILL"; : > "$STUB_LOG"; run --apply --repo me/l-drift "${L[@]}"; rm -f "$lay/KILL"
[ "$rc" -eq 0 ] && [ "$(writes)" -eq 0 ] && pass "file kill switch: exit 0, nothing written" || bad "rc=$rc writes=$(writes)"
printf '%s\n' "$out" | grep -q '^KILLED' && pass "KILLED reported" || bad "no KILLED row"
: > "$STUB_LOG"; SETTINGS_APPLY_KILL=1 run --apply --repo me/l-drift "${L[@]}"
[ "$(writes)" -eq 0 ] && pass "variable kill switch: nothing written" || bad "variable kill switch ignored"
: > "$STUB_LOG"; SETTINGS_APPLY_KILL=1 run --repo me/l-drift "${L[@]}"
[ -n "$(rows DRIFT me/l-drift)" ] && pass "report still runs under the kill switch" || bad "report suppressed"

echo "20. unmodelled keys"
mk me/l-extra "$drifted | .live.has_wiki = false | .live.mystery_setting = \"keep-me\" | .live.homepage = \"https://example.org\""
: > "$STUB_LOG"; run --apply --repo me/l-extra "${L[@]}"
[ "$(live me/l-extra '.live.has_wiki')" = false ] && [ "$(live me/l-extra '.live.mystery_setting')" = keep-me ] \
  && [ "$(live me/l-extra '.live.homepage')" = https://example.org ] && pass "unmodelled keys unchanged" || bad "an unmodelled key changed"
grep -E '^api -X PATCH repos/me/l-extra' "$STUB_LOG" >/dev/null && pass "a PATCH was sent (control)" || bad "no PATCH at all"
printf '{"repo": {"has_wiki": false}}\n' > "$lay/ov/class/sole-mpl.json"
: > "$STUB_LOG"; run --apply --repo me/l-drift "${L[@]}"; rm -f "$lay/ov/class/sole-mpl.json"
[ "$rc" -eq 2 ] && [ "$(writes)" -eq 0 ] && pass "overlay naming an unmodelled key refused before any write" || bad "rc=$rc writes=$(writes)"

echo "21. rate limit"
mk me/l-drift "$drifted"
: > "$STUB_LOG"; RATE_FLOOR=100 STUB_RATE=5 run --apply --repo me/l-drift "${L[@]}"
[ "$rc" -eq 1 ] && [ "$(writes)" -eq 0 ] && printf '%s\n' "$out" | grep -q '^RATE-LIMITED' && pass "low budget: RATE-LIMITED, nothing written" || bad "rc=$rc writes=$(writes)"
: > "$STUB_LOG"; RATE_FLOOR=100 STUB_RATE=fail run --apply --repo me/l-drift "${L[@]}"
[ "$rc" -eq 1 ] && [ "$(writes)" -eq 0 ] && printf '%s\n' "$out" | grep -q '^RATE-UNKNOWN' && pass "unreadable budget: RATE-UNKNOWN, nothing written" || bad "rc=$rc writes=$(writes)"
: > "$STUB_LOG"; RATE_FLOOR=100 STUB_RATE=5000 run --apply --repo me/l-drift "${L[@]}"
[ "$rc" -eq 0 ] && [ "$(live me/l-drift '.live.delete_branch_on_merge')" = true ] && pass "ample budget: written (control)" || bad "rc=$rc"

echo "22. third-party skipped"
mk me/l-fork3p "$drifted"
: > "$STUB_LOG"; run --apply --repo me/l-fork3p "${L[@]}"
[ "$(writes)" -eq 0 ] && pass "third-party class not written" || bad "third-party written"
grep -q 'repos/me/l-fork3p/' "$STUB_LOG" && bad "third-party read beyond the repo object" || pass "third-party not read further"

echo "23. a parent-key exception covers its children"
mk me/l-parent '.live.security_and_analysis.secret_scanning.status = "disabled"'
jq --arg d "$(deed "$(exc security_and_analysis 2027-06-01)")" '.deed = $d' "$state/me__l-parent.json" > "$state/x" && mv "$state/x" "$state/me__l-parent.json"
: > "$STUB_LOG"; run --apply --repo me/l-parent "${L[@]}"
[ "$(live me/l-parent '.live.security_and_analysis.secret_scanning.status')" = disabled ] \
  && pass "security_and_analysis exception holds secret_scanning" || bad "child key written despite a parent exception"
rows EXEMPT me/l-parent | grep -q 'security_and_analysis.secret_scanning' && pass "child reported EXEMPT" || bad "no EXEMPT row for the child"

echo "24. an overlay's Actions posture is what is written and read back"
printf '{"actions_permissions": {"allowed_actions": "all"}}\n' > "$lay/ov/class/palimpsest.json"
mk me/l-posture '.'
: > "$STUB_LOG"; run --apply --repo me/l-posture "${L[@]}"
[ "$rc" -eq 0 ] && [ "$(live me/l-posture '.perms.allowed_actions')" = all ] \
  && pass "allowed_actions=all written" || bad "rc=$rc posture=$(live me/l-posture '.perms.allowed_actions') $(rows FAIL me/l-posture | tr '\t' ' ')"
: > "$STUB_LOG"; run --apply --repo me/l-posture "${L[@]}"
[ "$(writes)" -eq 0 ] && pass "second apply writes nothing (no false FIXED loop)" || bad "second apply wrote: $(grep -E '^api -X' "$STUB_LOG")"
rm -f "$lay/ov/class/palimpsest.json"

echo "25. an overlay the apply path cannot write is refused"
printf '{"actions_permissions": {"sha_pinning_required": false}}\n' > "$lay/ov/class/palimpsest.json"
: > "$STUB_LOG"; run --apply --repo me/l-posture "${L[@]}"
[ "$rc" -eq 2 ] && [ "$(writes)" -eq 0 ] && grep -q "cannot write" "$tmp/err" \
  && pass "sha_pinning_required overlay refused before any write" || bad "rc=$rc writes=$(writes) $(cat "$tmp/err")"
rm -f "$lay/ov/class/palimpsest.json"

echo "26. an overlay may not switch security alerts off"
for k in vulnerability_alerts automated_security_fixes; do
  printf '{"%s": {"enabled": false}}\n' "$k" > "$lay/ov/class/palimpsest.json"
  : > "$STUB_LOG"; run --apply --repo me/l-posture "${L[@]}"
  [ "$rc" -eq 2 ] && [ "$(writes)" -eq 0 ] && grep -q "$k.enabled=false" "$tmp/err" \
    && pass "$k.enabled=false overlay refused" || bad "$k: rc=$rc writes=$(writes) $(cat "$tmp/err")"
done
rm -f "$lay/ov/class/palimpsest.json"

echo "27. unclassified in the registry beats a stale property"
mk me/l-unset "$drifted | .live.custom_properties = {estate_class: \"sole-mpl\"}"
: > "$STUB_LOG"; run --apply --repo me/l-unset "${L[@]}" --default-class sole-mpl
[ "$(writes)" -eq 0 ] && [ "$(live me/l-unset '.live.delete_branch_on_merge')" = false ] \
  && pass "nothing written" || bad "wrote: $(grep -E '^api -X|^pr merge' "$STUB_LOG")"
rows HOLD me/l-unset | grep -q 'stale property sole-mpl ignored' && pass "HOLD names the stale property" || bad "no HOLD row: $out"

echo "28-30. O8: linear_history_ready decides allow_merge_commit"
for s in t f u; do mk "me/l-lhr-$s" '.live.allow_merge_commit = (if "'$s'" == "t" then true else false end)'; done
: > "$STUB_LOG"; run --apply --repo me/l-lhr-t --repo me/l-lhr-f --repo me/l-lhr-u "${L[@]}"
[ "$(live me/l-lhr-t '.live.allow_merge_commit')" = false ] && pass "ready=true: merge commits switched off" || bad "ready=true left merge commits on"
[ "$(live me/l-lhr-f '.live.allow_merge_commit')" = true ] && pass "ready=false: merge commits kept on (D216)" || bad "ready=false: $(live me/l-lhr-f '.live.allow_merge_commit')"
mk me/l-lhr-u '.live.allow_merge_commit = true'
: > "$STUB_LOG"; run --apply --repo me/l-lhr-u "${L[@]}"
[ "$(live me/l-lhr-u '.live.allow_merge_commit')" = true ] && rows HOLD me/l-lhr-u | grep -q 'linear_history_ready unknown' \
  && pass "unknown: allow_merge_commit held, not written" || bad "unknown: $(live me/l-lhr-u '.live.allow_merge_commit') $out"
mk me/l-lhr-u '.live.allow_merge_commit = true | .live.custom_properties = {linear_history_ready: "true"}'
: > "$STUB_LOG"; run --apply --repo me/l-lhr-u "${L[@]}"
[ "$(live me/l-lhr-u '.live.allow_merge_commit')" = false ] && pass "the live property stands in when the map is silent" || bad "property ignored"

exit "$fail"
