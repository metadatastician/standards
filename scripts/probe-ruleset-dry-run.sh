#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# probe-ruleset-dry-run.sh -- measure whether the REPOSITORY ruleset endpoints honour
# `?dry-run=true`, using one inert ruleset that is created and deleted by this script.
#
# WHY
#   config/rulesets/README.adoc records that `PUT /orgs/ORG/rulesets/ID?dry-run=true`
#   validates and writes nothing. GitHub's published REST description declares no
#   dry-run parameter on any ruleset endpoint, org or repo, so the repository
#   endpoints are unmeasured. scripts/apply-base-ruleset.sh dry-runs before every write
#   and guards against an ignored flag; this probe says which case holds.
#
# THE PROBE RULESET IS INERT
#   name "Probe-DryRun", enforcement "disabled", bypass_actors [], one `deletion` rule,
#   targeting only refs/heads/probe-dryrun-nonexistent (checked absent first). Even if
#   every call wrote, nothing would be enforced on any real branch.
#
# STEPS (with --run)
#   1. POST ?dry-run=true, then re-list:         created -> POST dry-run IGNORED
#   2. real POST if step 1 created nothing; read its history count
#   3. PUT ?dry-run=true adding non_fast_forward: rules changed or a new history
#      version -> PUT dry-run IGNORED
#   4. PUT ?dry-run=true with an invalid rule type: 4xx -> dry-run VALIDATES
#   5. DELETE the probe ruleset (only after re-checking it is the inert probe), re-list
#   An EXIT trap deletes the probe if a step fails part-way.
#
# NEVER
#   writes, reads into a body or deletes any ruleset other than the one it created;
#   runs against 007; runs when a ruleset named Probe-DryRun already exists (delete it by
#   hand after checking it, or pass --cleanup, which deletes it only if it is inert-shaped).
#
# USAGE
#   scripts/probe-ruleset-dry-run.sh --repo OWNER/NAME           # plan only, no writes
#   scripts/probe-ruleset-dry-run.sh --repo OWNER/NAME --run     # run the probe
#   scripts/probe-ruleset-dry-run.sh --repo OWNER/NAME --cleanup # remove a leftover probe
#   Needs a token that can write repository rulesets (repo admin). A refusal at step 1
#   (403/404) is reported as BLOCKED: it measures the token or a proxy, not dry-run.
#
# OUTPUT  TSV: step <TAB> result <TAB> detail, then one VERDICT row per question.
# EXIT    0 probe done and cleaned up (or plan printed); 1 a step failed or the probe
#         could not be removed; 2 refused.
set -uo pipefail

GH="${GH:-gh}"
NAME="Probe-DryRun"
REF="refs/heads/probe-dryrun-nonexistent"
REPO=""; RUN=0; CLEANUP=0

die() { printf 'FATAL: %s\n' "$*" >&2; exit 2; }
row() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --repo)    REPO="${2:-}"; shift ;;
    --run)     RUN=1 ;;
    --cleanup) CLEANUP=1 ;;
    -h|--help) sed -n '2,40p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)         die "unknown argument: $1" ;;
  esac
  shift
done
case "$REPO" in */*) ;; *) die "--repo OWNER/NAME is required" ;; esac
[ "${REPO#*/}" != 007 ] || die "007 is never touched"
command -v jq >/dev/null || die "jq is required"

WORK="$(mktemp -d -t probe-dryrun.XXXXXX)"
R="repos/$REPO"
PROBE_ID=""

body() { # rules-json
  jq -nc --arg n "$NAME" --arg ref "$REF" --argjson rules "$1" \
    '{name: $n, target: "branch", enforcement: "disabled",
      conditions: {ref_name: {include: [$ref], exclude: []}}, bypass_actors: [], rules: $rules}'
}
# HTTP status of a call: gh api -i prints the status line first.
call() { # method path body-file -> $WORK/out, prints status
  local m=$1 p=$2 b=${3:-}
  if [ -n "$b" ]; then "$GH" api -X "$m" "$p" --input "$b" -i > "$WORK/out" 2>&1
  else "$GH" api -X "$m" "$p" -i > "$WORK/out" 2>&1; fi
  awk 'NR==1 {print $2; exit}' "$WORK/out"
}
probe_ids() {
  "$GH" api "$R/rulesets?includes_parents=false&per_page=100" \
    | jq -r --arg n "$NAME" '.[] | select(.name == $n) | .id'
}
# Inert-shaped: the exact name, disabled, the nonexistent ref only, no bypass.
is_inert() { # id
  "$GH" api "$R/rulesets/$1" 2>/dev/null | jq -e --arg n "$NAME" --arg ref "$REF" '
    .name == $n and .enforcement == "disabled" and .source_type == "Repository"
    and .conditions.ref_name.include == [$ref] and (.bypass_actors | length) == 0' >/dev/null
}
# The id in the body of the last response (gh -i: headers, a blank line, then the body).
resp_id() { awk 'body {print} /^\r?$/ {body=1}' "$WORK/out" | jq -r '.id // empty' 2>/dev/null | head -1; }
# Version count of a ruleset, or nothing (exit 1) when the history cannot be read.
history_n() { local o; o="$("$GH" api "$R/rulesets/$1/history" 2>/dev/null)" || return 1; jq -er 'length' <<<"$o" 2>/dev/null; }
remove() { # id -> 0 removed
  is_inert "$1" || { row delete REFUSED "ruleset $1 is not the inert probe shape; not deleting"; return 1; }
  [ "$(call DELETE "$R/rulesets/$1")" = 204 ] || { row delete FAIL "DELETE $1: $(tail -1 "$WORK/out")"; return 1; }
  local ids
  ids="$(probe_ids)" || { row delete FAIL "re-list after DELETE failed"; return 1; }
  if grep -qx "$1" <<<"$ids"; then row delete FAIL "ruleset $1 still listed"; return 1; fi
  row delete OK "ruleset $1 removed"
}
# shellcheck disable=SC2317  # invoked by the EXIT trap
on_exit() {
  local rc=$?
  if [ -n "$PROBE_ID" ]; then remove "$PROBE_ID" || rc=1; fi
  rm -rf "$WORK"; exit "$rc"
}
trap on_exit EXIT

existing="$(probe_ids)" || die "cannot list rulesets of $REPO"
if [ "$CLEANUP" -eq 1 ]; then
  [ -n "$existing" ] || { row cleanup OK "no $NAME ruleset"; exit 0; }
  rc=0; for id in $existing; do remove "$id" || rc=1; done; exit "$rc"
fi
[ -z "$existing" ] || die "a $NAME ruleset already exists ($(tr '\n' ' ' <<<"$existing")); check it, then --cleanup"
"$GH" api "$R/git/matching-refs/heads/probe-dryrun-nonexistent" | jq -e 'length == 0' >/dev/null \
  || die "$REF exists or cannot be checked; the probe must target a branch that does not exist"

B1="$WORK/b1.json"; B2="$WORK/b2.json"; B3="$WORK/b3.json"
body '[{"type":"deletion"}]' > "$B1"
body '[{"type":"deletion"},{"type":"non_fast_forward"}]' > "$B2"
body '[{"type":"deletion"},{"type":"probe_invalid_rule_type"}]' > "$B3"

if [ "$RUN" -eq 0 ]; then
  row plan - "would probe $REPO with $(jq -c . "$B1")"
  row plan - "steps: dry-run POST, POST, dry-run PUT, invalid dry-run PUT, DELETE; pass --run"
  exit 0
fi

# 1. dry-run POST
s=$(call POST "$R/rulesets?dry-run=true" "$B1")
case "$s" in
  2??) ;;
  401|403|404) row 1-post-dry-run BLOCKED "HTTP $s: $(tail -1 "$WORK/out" | head -c 200)"
               row VERDICT post-dry-run "UNMEASURED: the write was refused before GitHub evaluated dry-run"; exit 1 ;;
  *) row 1-post-dry-run "HTTP-$s" "$(tail -1 "$WORK/out" | head -c 200)" ;;
esac
rid="$(resp_id)"
if ! after="$(probe_ids)"; then
  PROBE_ID="$rid"   # if the flag was ignored this is the created ruleset: let the EXIT trap remove it
  row 1-post-dry-run FAIL "re-list after the dry-run POST failed; no verdict. Check for a $NAME ruleset, then --cleanup"; exit 1
fi
PROBE_ID="$(head -1 <<<"$after")"   # the verdict rests on the list, not on the response body
if [ -n "$PROBE_ID" ]; then
  row 1-post-dry-run CREATED "HTTP $s; ruleset $PROBE_ID now exists"
  v_post="IGNORED: POST ?dry-run=true created ruleset $PROBE_ID"
elif [ "${s:0:1}" != 2 ]; then
  row 1-post-dry-run NOT-CREATED "HTTP $s; nothing listed"
  v_post="UNMEASURED: POST ?dry-run=true failed with HTTP $s, so creating nothing is no evidence"
else
  row 1-post-dry-run NOT-CREATED "HTTP $s; nothing listed"
  v_post="HONOURED: POST ?dry-run=true returned $s and created nothing"
fi

# 2. real POST
if [ -z "$PROBE_ID" ]; then
  s=$(call POST "$R/rulesets" "$B1")
  [ "${s:0:1}" = 2 ] || { row 2-post FAIL "HTTP $s: $(tail -1 "$WORK/out" | head -c 200)"; exit 1; }
  PROBE_ID="$(resp_id)"   # from the response, before any request that can fail
  if [ -z "$PROBE_ID" ]; then
    ids="$(probe_ids)" || { row 2-post FAIL "HTTP $s, no id in the response and the re-list failed; check for a $NAME ruleset, then --cleanup"; exit 1; }
    PROBE_ID="$(head -1 <<<"$ids")"
  fi
  [ -n "$PROBE_ID" ] || { row 2-post FAIL "HTTP $s but no $NAME listed"; exit 1; }
  row 2-post CREATED "ruleset $PROBE_ID"
fi
is_inert "$PROBE_ID" || { row 2-post FAIL "ruleset $PROBE_ID does not read back inert"; exit 1; }
h0=$(history_n "$PROBE_ID") || h0=""

# 3. dry-run PUT with a change
s=$(call PUT "$R/rulesets/$PROBE_ID?dry-run=true" "$B2")
if ! types="$("$GH" api "$R/rulesets/$PROBE_ID" 2>/dev/null | jq -ce '[.rules[].type] | sort')"; then
  row 3-put-dry-run FAIL "ruleset $PROBE_ID unreadable after the dry-run PUT (HTTP $s); no verdict"; exit 1
fi
h1=$(history_n "$PROBE_ID") || h1=""
if [ "$types" != '["deletion"]' ]; then
  v_put="IGNORED: PUT ?dry-run=true (HTTP $s) changed the rules to $types (history $h0 -> $h1)"
elif [ "${s:0:1}" != 2 ]; then
  v_put="UNMEASURED: PUT ?dry-run=true failed with HTTP $s, so unchanged rules are no evidence"
elif [ -z "$h0" ] || [ -z "$h1" ]; then
  v_put="HONOURED-RULES-ONLY: PUT ?dry-run=true returned $s and the rules are unchanged, but the history could not be read, so a version bump is not ruled out"
elif [ "$h0" != "$h1" ]; then
  v_put="IGNORED?: rules unchanged but history went $h0 -> $h1 after PUT ?dry-run=true (HTTP $s)"
else
  v_put="HONOURED: PUT ?dry-run=true returned $s; rules and history ($h0) unchanged"
fi
row 3-put-dry-run "HTTP-$s" "rules now $types; history ${h0:-unreadable} -> ${h1:-unreadable}"

# 4. invalid body, dry-run
s=$(call PUT "$R/rulesets/$PROBE_ID?dry-run=true" "$B3")
case "$s" in
  400|422) v_val="VALIDATES: an invalid body under ?dry-run=true was rejected with HTTP $s" ;;
  2??) v_val="NO-VALIDATION: an invalid body under ?dry-run=true returned HTTP $s" ;;
  *)   v_val="UNMEASURED: an invalid body under ?dry-run=true returned HTTP $s, which is not a validation answer" ;;
esac
row 4-invalid-dry-run "HTTP-$s" "$(tail -1 "$WORK/out" | head -c 160)"

# 5. delete (the trap would too; done here so the verdict follows the cleanup)
id=$PROBE_ID
if remove "$id"; then PROBE_ID=""; else exit 1; fi

row VERDICT post-dry-run "$v_post"
row VERDICT put-dry-run "$v_put"
row VERDICT validation "$v_val"
exit 0
