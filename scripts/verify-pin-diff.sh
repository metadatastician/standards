#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# verify-pin-diff.sh — is BASE..HEAD exactly a move to approved action releases?
#
# For central verification of pin pull requests, so that no CI has to run in the
# target repository (metadatastician-governance#91). It does not look for bad
# changes. It REBUILDS what HEAD must be from BASE plus releases the owner has
# approved, and requires HEAD to equal it. It uses no network and runs nothing
# from HEAD; it reads git objects only.
#
# The approved list (config/settings/approved-releases.yml) is a `dependencies:`
# map of actions.lock records, copied verbatim from a lock someone has checked.
# Approving a release is where the judgement happens: what the action does, and
# what it calls in turn. This script judges neither.
#
# PASS (exit 0) only when ALL hold:
#   1. every change is an in-place edit of a workflow, a local action or
#      .github/workflows/actions.lock;
#   2. each workflow and action file equals BASE byte for byte, except real
#      `uses:` lines moved to an approved release of the same action, version
#      not lower, not held: hash style `name@<sha> # vX` or tag style `name@vX`;
#   3. a moved tag is recorded in HEAD's lock at the approved commit and listed
#      under the workflow that uses it (under some workflow, for a local action),
#      because only the lock makes a tag immutable;
#   4. every lock record in HEAD is BASE's record or the approved record; HEAD
#      holds exactly the records reachable from its workflows (plus any BASE
#      already left unreachable); and no workflow list gains anything but a
#      release moved to in 2; no record of a held action is added or changed;
#   5. HEAD's lock agrees with HEAD's workflows (check-lock-sync.sh).
# Anything else is FAIL (exit 1) and needs a human. Exit 2: the check could not
# run. Never read that as a pass.
#
# The accept rule is specified in Idris2 (3-practice/pin-verify/proofs/) and this
# script is held to its case table by scripts/tests/verify-pin-diff-test.sh.
#
# Usage: verify-pin-diff.sh REPO_DIR BASE HEAD
# Env:   APPROVED_RELEASES, BUMP_HOLDS (default: config/settings/ beside this)
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPROVED="${APPROVED_RELEASES:-$HERE/../config/settings/approved-releases.yml}"
BUMP_HOLDS="${BUMP_HOLDS:-$HERE/../config/settings/actions-bump-holds.txt}"
LOCK=.github/workflows/actions.lock

die() { echo "ERROR: $*" >&2; exit 2; }
fail() { echo "FAIL: $*"; exit 1; }

[ $# -eq 3 ] || die "usage: verify-pin-diff.sh REPO_DIR BASE HEAD"
command -v yq >/dev/null || die "needs yq (mikefarah v4)"
command -v jq >/dev/null || die "needs jq"
REPO="$1"
g() { git -C "$REPO" "$@"; }
base="$(g rev-parse --verify -q "$2^{commit}")" || die "no such commit: $2"
head="$(g rev-parse --verify -q "$3^{commit}")" || die "no such commit: $3"
tmp="$(mktemp -d)" || die mktemp
trap 'rm -rf -- "${tmp:?}"' EXIT

[ -f "$APPROVED" ] || die "no approved list at $APPROVED"
yq -o=json -I=0 '.dependencies // {}' "$APPROVED" > "$tmp/approved" || die "approved list does not parse"

held() {
  local pat
  [ -f "$BUMP_HOLDS" ] || return 1
  while IFS= read -r pat || [ -n "$pat" ]; do
    pat="${pat%%#*}"; pat="${pat//[[:space:]]/}"
    [ -n "$pat" ] || continue
    # shellcheck disable=SC2254
    case "${1,,}" in ${pat,,}) return 0 ;; esac
  done < "$BUMP_HOLDS"
  return 1
}

# approved KEY TAG [SHA]: is there an approved record under KEY for TAG (and SHA)?
approved() {
  jq -e --arg k "$1" --arg t "$2" --arg s "${3:-}" \
    '.[$k] as $r | $r != null and $r.ref == $t and ($r.commit|test("^sha1-[0-9a-f]{40}$")) and ($s == "" or $r.commit == "sha1-" + $s)' \
    "$tmp/approved" >/dev/null
}

has_lock=0
g cat-file -e "$base:$LOCK" 2>/dev/null && has_lock=1

# ── 1. what changed ──────────────────────────────────────────────────────────
g diff --raw --no-renames -z "$base" "$head" > "$tmp/raw" || die "git diff failed"
[ -s "$tmp/raw" ] || fail "no change at all"
yamls=()
while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
  read -r m1 m2 _ _ status <<<"${meta#:}"
  [ "$status" = M ] && [ "$m1" = "$m2" ] && { [ "$m1" = 100644 ] || [ "$m1" = 100755 ]; } \
    || fail "$path: only in-place edits of regular files are allowed (status $status, mode $m1 -> $m2)"
  case "$path" in
    "$LOCK") ;;
    .github/workflows/*.yml|.github/workflows/*.yaml) [[ "${path#.github/workflows/}" != */* ]] || fail "$path: nested path"; yamls+=("$path") ;;
    .github/actions/*/action.yml|.github/actions/*/action.yaml) yamls+=("$path") ;;
    *) fail "$path: not a workflow, local action or lock file" ;;
  esac
done < "$tmp/raw"

# ── 2 and 3. rebuild each YAML file from BASE ────────────────────────────────
uses_nodes='[(.jobs // {})[] | .uses, (.jobs // {})[] | .steps[] | .uses, (.runs.steps // [])[] | .uses] | .[] | select(. != null)'
ver='[vV]?[0-9]+(\.[0-9]+){0,3}'
q="[\"']?"
hash_re="^([[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+$q)([A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+)@([0-9a-f]{40})(${q}[[:space:]]+#[[:space:]]*)($ver)([[:space:]].*)?$"
tag_re="^([[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+$q)([A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+)@($ver)($q([[:space:]].*)?)$"
: > "$tmp/moves" # old-lock-key <TAB> new-lock-key

newer_or_same() { [ "$(printf '%s\n%s\n' "${1#[vV]}" "${2#[vV]}" | sort -V | head -n1)" = "${1#[vV]}" ]; }

for path in "${yamls[@]+"${yamls[@]}"}"; do
  g cat-file blob "$base:$path" > "$tmp/a" && g cat-file blob "$head:$path" > "$tmp/b" || die "cannot read $path"
  # The only lines that may move: real job, step and composite `uses` values.
  # yq's line numbers leave out the leading comment block, so count it and drop it.
  skip="$(awk '!/^[[:space:]]*(#|$)/ && !/^---[[:space:]]*$/ {print NR - 1; exit}' "$tmp/a")"
  tail -n +"$(( ${skip:-0} + 1 ))" "$tmp/a" | yq "$uses_nodes | line" 2>/dev/null \
    | awk -v s="${skip:-0}" '{print $1 + s}' > "$tmp/uses" || fail "$path: does not parse as YAML"
  # the parsed values, to check the line arithmetic independently below
  yq "$uses_nodes" "$tmp/a" > "$tmp/va" 2>/dev/null && yq "$uses_nodes" "$tmp/b" > "$tmp/vb" 2>/dev/null \
    || fail "$path: does not parse as YAML"
  moved=0
  mapfile -t a < "$tmp/a"; mapfile -t b < "$tmp/b"
  [ "${#a[@]}" -eq "${#b[@]}" ] || fail "$path: differs from BASE: lines added or removed"
  want=("${a[@]}")
  while read -r n; do
    i=$((n - 1)); at="$path:$n"
    [ "${a[i]-}" != "${b[i]-}" ] || continue
    if [[ "${a[i]}" =~ $hash_re ]]; then
      pre="${BASH_REMATCH[1]}" name="${BASH_REMATCH[3]}" old="${BASH_REMATCH[4]}" mid="${BASH_REMATCH[5]}" oldv="${BASH_REMATCH[6]}" post="${BASH_REMATCH[8]}"
      [[ "${b[i]-}" =~ $hash_re ]] || fail "$at: not replaced by a hash pin with a version"
      new="${BASH_REMATCH[4]}" newv="${BASH_REMATCH[6]}"
      want[i]="$pre$name@$new$mid$newv$post"
    elif [[ "${a[i]}" =~ $tag_re ]]; then
      pre="${BASH_REMATCH[1]}" name="${BASH_REMATCH[3]}" old="${BASH_REMATCH[4]}" oldv="${BASH_REMATCH[4]}" post="${BASH_REMATCH[6]}"
      [[ "${b[i]-}" =~ $tag_re ]] || fail "$at: not replaced by a tag reference"
      new="${BASH_REMATCH[4]}" newv="${BASH_REMATCH[4]}"
      [ "$has_lock" = 1 ] || fail "$at: a tag reference without a lock is not immutable"
      want[i]="$pre$name@$new$post"
    else
      fail "$at: not a reference this checker can move"
    fi
    style='hash'; [ "$new" != "$newv" ] || style='tag'
    [[ "$name" != *..* ]] || fail "$at: unsafe action name"
    owner="${name%%/*}"; rest="${name#*/}"; slug="$owner/${rest%%/*}"
    ! held "$slug" || fail "$at: $slug is held"
    newer_or_same "$oldv" "$newv" || fail "$at: version goes backwards ($oldv -> $newv)"
    if [ "$new" = "$newv" ]; then approved "$slug@$new" "$newv" || fail "$at: $slug $newv is not an approved release"
    else approved "$slug@$new" "$newv" "$new" || fail "$at: $slug $newv at $new is not an approved release"; fi
    printf '%s\t%s\t%s\t%s\n' "$slug@$old" "$slug@$new" "$path" "$style" >> "$tmp/moves"
    [ "$old" = "$new" ] || moved=$((moved + 1))
  done < "$tmp/uses"
  changed="$(paste -d '\n' "$tmp/va" "$tmp/vb" | awk 'NR % 2 {x = $0; next} x != $0 {n++} END {print n + 0}')"
  [ "$(wc -l < "$tmp/va")" = "$(wc -l < "$tmp/vb")" ] && [ "$changed" = "$moved" ] \
    || fail "$path: differs from BASE: moved lines do not match the parsed uses values"
  # byte comparison, so nothing else in the file may differ
  { printf '%s\n' "${want[@]}"; } > "$tmp/want"
  [ -z "$(tail -c1 "$tmp/a")" ] || { head -c -1 "$tmp/want" > "$tmp/want.n" && mv "$tmp/want.n" "$tmp/want"; }
  cmp -s "$tmp/want" "$tmp/b" || fail "$path: differs from BASE by more than approved uses: moves"
done

# ── 4 and 5. the lock ────────────────────────────────────────────────────────
if [ "$has_lock" = 0 ]; then
  ! g cat-file -e "$head:$LOCK" 2>/dev/null || fail "a lock appeared"
else
  for f in base head; do
    g cat-file blob "${!f}:$LOCK" > "$tmp/$f.yml" || fail "the lock is gone"
    yq -o=json -I=0 '.' "$tmp/$f.yml" > "$tmp/$f.json" || fail "$f lock does not parse"
  done
  # duplicate record keys would let two readers see two different records
  [ -z "$(grep -E "^    ['\"]?[^ ].*:[[:space:]]*(\[\])?$" "$tmp/head.yml" | sort | uniq -d)" ] || fail "lock: duplicate keys"
  problem="$(jq -r -n --slurpfile a "$tmp/base.json" --slurpfile b "$tmp/head.json" \
      --slurpfile ok "$tmp/approved" --rawfile moves "$tmp/moves" '
    $a[0] as $a | $b[0] as $b | $ok[0] as $ok
    | ($moves | split("\n") | map(select(length > 0) | split("\t"))) as $m
    | ($a.dependencies // {}) as $old | ($b.dependencies // {}) as $new
    | def reach($deps): . as $roots | { seen: {}, todo: $roots }
        | until(.todo == []; .todo[0] as $k | .todo |= .[1:]
            | if .seen[$k] then . else .seen[$k] = true | .todo += ($deps[$k].uses // []) end)
        | .seen | keys;
      ([($b.workflows // {})[][]] | reach($new)) as $live
    | (($old|keys) - ([($a.workflows // {})[][]] | reach($old))) as $stray
    | if ($a|del(.workflows,.dependencies)) != ($b|del(.workflows,.dependencies)) then "version or other top-level field changed"
      elif (($a.workflows|keys) != ($b.workflows|keys)) then "set of workflows changed"
      elif ([ $b.workflows | to_entries[] | .key as $w | (.value - $a.workflows[$w])[] ] - [ $m[][1] ]) != [] then "a workflow gained an entry no approved move explains"
      elif any($b.workflows | to_entries[]; .key as $w | (($a.workflows[$w] - .value) - [ $m[][0] ]) != []) then "a workflow lost an entry no approved move explains"
      elif ($new|keys) != (($live + $stray) | unique) then "records are not exactly those the workflows reach"
      elif ([ $new | to_entries[] | select(.value != $old[.key] and .value != $ok[.key]) | .key ]) != [] then
        "record neither unchanged nor approved: " + ([ $new | to_entries[] | select(.value != $old[.key] and .value != $ok[.key]) | .key ] | join(", "))
      elif any($live[]; $new[.] == null) then "a referenced record is missing"
      else empty end')" || die "jq failed on the lock"
  [ -z "$problem" ] || fail "lock: $problem"
  # a held action's record must not change, even when no YAML line does
  jq -r --slurpfile a "$tmp/base.json" \
    '($a[0].dependencies // {}) as $old | (.dependencies // {}) | to_entries[] | select(.value != $old[.key]) | .key' \
    "$tmp/head.json" > "$tmp/changed" || die "jq failed on the lock"
  while IFS= read -r k; do
    ! held "${k%@*}" || fail "lock: ${k%@*} is held"
  done < "$tmp/changed"
  # A moved tag must itself be locked. check-lock-sync lets a job-level call go
  # unrecorded, so agreement with the workflows does not show this.
  while IFS=$'\t' read -r _ k path style; do
    [ "$style" = tag ] || continue
    jq -e --arg k "$k" --arg p "$path" --slurpfile ok "$tmp/approved" '
      .dependencies[$k] == $ok[0][$k]
      and (if ($p | startswith(".github/workflows/")) then (.workflows[$p] // [] | index($k)) != null
           else any(.workflows[]; index($k) != null) end)' "$tmp/head.json" >/dev/null \
      || fail "lock: $path: $k is not locked at the approved commit"
  done < "$tmp/moves"
  # .github plus local action metadata anywhere (`uses: ./`), regular files only
  g ls-tree -r -z "$head" > "$tmp/ls" || die "cannot list HEAD"
  while IFS=$'\t' read -r -d '' meta path; do
    [[ "$meta" =~ ^100(644|755)\  ]] || continue
    [[ "$path" == .github/* || "$path" =~ (^|/)action\.ya?ml$ ]] || continue
    mkdir -p "$tmp/tree/$(dirname -- "$path")" && g cat-file blob "$head:$path" > "$tmp/tree/$path" || die "cannot export $path"
  done < "$tmp/ls"
  (cd "$tmp/tree" && bash "$HERE/check-lock-sync.sh" .github/workflows) > "$tmp/sync" 2>&1 \
    || { tail -n 15 "$tmp/sync"; fail "lock does not agree with the workflows"; }
fi
echo "PASS: $base..$head is a move to approved releases only"
