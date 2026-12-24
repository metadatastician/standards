#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# shellcheck disable=SC2015
#
# verify-pin-diff.sh — is BASE..HEAD nothing but an honest third-party pin bump?
#
# For central verification of applier pull requests, so no CI has to run in the
# target repository (metadatastician-governance#91). It reads git objects only
# and never checks out or runs anything from HEAD. It is written independently
# of bump-action-pins.sh on purpose: the writer must not be its own judge.
#
# PASS (exit 0) only when ALL hold:
#   1. every change is a modification, mode unchanged, of a workflow, a local
#      action, or .github/workflows/actions.lock;
#   2. in YAML, the only differences are `uses:` values: same action, same line,
#      new 40-hex SHA, checked both as text and as parsed YAML;
#   3. the action is third-party and not held; the version comment is a tag, not
#      older than before, and that tag resolves upstream to the new SHA;
#   4. each added or changed lock record names a tag that resolves upstream to
#      its commit, for a repository already locked in BASE, with the same
#      owner_id and repo_id;
#   5. every action the new release calls is listed by its lock record or,
#      with no lock, is from a repository the old release already called;
#      third-party reusable workflows, local calls inside a release and
#      changed nested subpath calls always need a human;
#   6. HEAD's lock agrees with HEAD's workflows (check-lock-sync.sh).
# Anything else is FAIL (exit 1) and needs a human, including a legitimate
# first-party reusable-pin move or a release that adds a new dependency.
# Exit 2: the check itself could not run. Never read that as a pass.
#
# It does NOT show that the new release is safe to run.
#
# Usage: verify-pin-diff.sh REPO_DIR BASE HEAD
# Env:   BUMP_HOLDS, FIRST_PARTY_OWNERS (as bump-action-pins.sh);
#        VERIFY_UPSTREAM_BASE (default https://github.com; tests use a local dir)
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUMP_HOLDS="${BUMP_HOLDS:-$HERE/../config/settings/actions-bump-holds.txt}"
FIRST_PARTY_OWNERS="${FIRST_PARTY_OWNERS:-hyperpolymath metadatastician catachresis-colloquium}"
UPSTREAM="${VERIFY_UPSTREAM_BASE:-https://github.com}"
LOCK=.github/workflows/actions.lock

# A && B || die is meant: either failing must stop.
die() { echo "ERROR: $*" >&2; exit 2; }
fail() { echo "FAIL: $*"; exit 1; }

[ $# -eq 3 ] || die "usage: verify-pin-diff.sh REPO_DIR BASE HEAD"
command -v yq >/dev/null && command -v jq >/dev/null || die "needs yq (mikefarah v4) and jq"
g() { git -C "$REPO" "$@"; }
REPO="$1"
base="$(g rev-parse --verify -q "$2^{commit}")" || die "no such commit: $2"
head="$(g rev-parse --verify -q "$3^{commit}")" || die "no such commit: $3"
tmp="$(mktemp -d)" || die mktemp
trap 'rm -rf -- "${tmp:?}"' EXIT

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

# tag_commit owner/repo tag -> the commit the tag names (annotated tags peeled).
tag_commit() {
  local out sha
  out="$(git ls-remote "$UPSTREAM/$1" "refs/tags/$2" "refs/tags/$2^{}" 2>/dev/null)" || return 2
  sha="$(awk '$2 ~ /\^\{\}$/ {print $1}' <<<"$out")"
  [ -n "$sha" ] || sha="$(awk '{print $1; exit}' <<<"$out")"
  [ -n "$sha" ] || return 1
  printf '%s' "$sha"
}

# fetch_tag owner/repo tag -> sets REL to a bare repo holding that tag's commit.
fetch_tag() {
  REL="$tmp/rel/$1/$2"
  [ -d "$REL" ] && return 0
  git init -q --bare "$REL" && git -C "$REL" fetch -q --depth 1 "$UPSTREAM/$1" "refs/tags/$2" 2>/dev/null \
    || { rm -rf -- "${REL:?}"; return 1; }
}

check_tag() { # owner/repo tag expected-sha context
  local got
  got="$(tag_commit "$1" "$2")"
  case $? in
    0) ;;
    1) fail "$4: tag $2 does not exist in $1" ;;
    *) die "$4: cannot read tags of $1" ;;
  esac
  [ "$got" = "$3" ] || fail "$4: $1 tag $2 is $got, not $3"
  fetch_tag "$1" "$2" || die "$4: cannot fetch $1 $2"
  [ "$(git -C "$REL" cat-file -t "$got" 2>/dev/null)" = commit ] || fail "$4: $1 tag $2 is not a commit"
}

# calls commit subpath -> the external actions that release itself calls.
calls() {
  local meta="" f
  for f in action.yml action.yaml; do
    meta="$(git -C "$REL" show "$1:${2:+$2/}$f" 2>/dev/null)" && break
  done
  [ -n "$meta" ] || return 0   # a Docker-only action calls nothing
  printf '%s\n' "$meta" | yq -o=json -I=0 '.' | jq -r '.runs.steps[]?.uses // empty | select(startswith("docker://") | not)'
}

# closure owner/repo tag subpath context old-sha new-sha: the new release may not bring
# in an action nobody has accepted. With a lock, its record must list every
# call. Without one, it may call only repositories the old release called.
closure() {
  local n repo
  fetch_tag "$1" "$2" || die "$4: cannot fetch $1 $2"
  calls "$6" "$3" > "$tmp/calls" || die "$4: cannot read the metadata of $1 $2"
  [ -s "$tmp/calls" ] || return 0
  ! grep -q '^\./' "$tmp/calls" || fail "$4: $1 $2 calls a local action, which needs a human"
  # A nested subpath action is not followed. It passes only when the old release
  # called exactly the same reference.
  : > "$tmp/oldcalls"
  if [ -n "$5" ]; then
    git -C "$REL" fetch -q --depth 1 "$UPSTREAM/$1" "$5" 2>/dev/null || die "$4: cannot fetch the old release of $1"
    calls "$5" "$3" > "$tmp/oldcalls" || die "$4: cannot read the old release of $1"
  fi
  while IFS= read -r n; do
    [[ "${n%@*}" != */*/* ]] || grep -qxF -- "$n" "$tmp/oldcalls" \
      || fail "$4: $1 $2 changes a nested subpath call ($n), which needs a human"
  done < "$tmp/calls"
  if [ "$has_lock" = 1 ]; then
    while IFS= read -r n; do
      # Lock coordinates drop the action's subpath and ignore the case of
      # owner/repo, as check-lock-sync.sh's norm does.
      jq -e --arg slug "$1" --arg commit "sha1-$6" --arg n "$n" \
        'def norm: split("@") as $p | ($p[0]|split("/")[0:2]|join("/")|ascii_downcase) + "@" + ($p[1:]|join("@"));
         [.dependencies // {} | to_entries[] | select((.key|split("@")[0]|ascii_downcase) == ($slug|ascii_downcase) and .value.commit == $commit) | .value.uses // [] | .[] | norm] | index([$n|norm]) != null' \
        "$tmp/head.lock" >/dev/null || fail "$4: $1 $2 calls $n, which is not covered by the lock"
    done < "$tmp/calls"
    return 0
  fi
  [ -n "$5" ] || die "$4: no old release to compare $1 with"
  awk -F'[@/]' '{print tolower($1 "/" $2)}' "$tmp/oldcalls" > "$tmp/old"
  while IFS= read -r n; do
    repo="$(awk -F'[@/]' '{print tolower($1 "/" $2)}' <<<"$n")"
    grep -qxF -- "$repo" "$tmp/old" || fail "$4: $1 $2 calls $n, which the old release did not call"
    # an unchanged reference (actions/* often call each other by tag) is as before
    grep -qxF -- "$n" "$tmp/oldcalls" && continue
    [[ "${n##*@}" =~ ^[0-9a-f]{40}$ ]] || fail "$4: $1 $2 calls $n, which is not pinned to a commit"
    policy "$repo" "$4: nested"
  done < "$tmp/calls"
}

# Releases only, as bump-action-pins.sh's version_of: a pre-release has no
# honest place in `sort -V` order.
version='[vV]?[0-9]+(\.[0-9]+){0,3}'
# The spellings bump-action-pins.sh writes: optional quotes, words after the tag.
uses_re="^([[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+)([\"']?)([A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+)@([0-9a-f]{40})([\"']?)(([[:space:]]+#[[:space:]]*)($version)([[:space:]].*)?)?[[:space:]]*$"

# policy owner/repo context: what may not be moved without a human.
policy() {
  local o owner="${1%%/*}"
  for o in $FIRST_PARTY_OWNERS; do [ "${owner,,}" != "${o,,}" ] || fail "$2: first-party $1 needs a human"; done
  ! held "$1" || fail "$2: $1 is held"
}

# ── 1. paths and modes ───────────────────────────────────────────────────────
g diff --raw --no-renames -z "$base" "$head" > "$tmp/raw" || die "git diff failed"
[ -s "$tmp/raw" ] || fail "no change at all"
yamls=() lock_changed=0 bumped=()
while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
  read -r m1 m2 _ _ status <<<"${meta#:}"
  [ "$status" = M ] && [ "$m1" = "$m2" ] && { [ "$m1" = 100644 ] || [ "$m1" = 100755 ]; } \
    || fail "$path: only in-place edits of regular files are allowed (status $status, mode $m1 -> $m2)"
  case "$path" in
    "$LOCK") lock_changed=1 ;;
    .github/workflows/*.yml|.github/workflows/*.yaml) [[ "${path#.github/workflows/}" != */* ]] || fail "$path: nested path"; yamls+=("$path") ;;
    .github/actions/*/action.yml|.github/actions/*/action.yaml) yamls+=("$path") ;;
    *) fail "$path: not a workflow, local action or lock file" ;;
  esac
done < "$tmp/raw"

# ── 2 and 3. YAML ────────────────────────────────────────────────────────────
for path in "${yamls[@]+"${yamls[@]}"}"; do
  g show "$base:$path" > "$tmp/a" && g show "$head:$path" > "$tmp/b" || die "cannot read $path"
  mapfile -t a < "$tmp/a"; mapfile -t b < "$tmp/b"
  [ "${#a[@]}" -eq "${#b[@]}" ] || fail "$path: lines added or removed"
  # Parsed view: with every `uses` value blanked, the documents must be equal.
  for f in a b; do
    yq -o=json -I=0 '.' "$tmp/$f" 2>/dev/null \
      | jq -S 'def pin: if type == "object" and (.uses|type) == "string" then .uses |= sub("@[0-9a-f]{40}$"; "@SHA") else . end;
               def steps: if type == "array" then map(pin) else . end;
               if (.jobs|type) == "object" then .jobs |= map_values(pin | if type == "object" and has("steps") then .steps |= steps else . end) else . end
               | if (.runs|type) == "object" and (.runs|has("steps")) then .runs.steps |= steps else . end' \
      > "$tmp/$f.json" || fail "$path: does not parse as YAML"
  done
  cmp -s "$tmp/a.json" "$tmp/b.json" || fail "$path: something other than a pinned SHA changed in the parsed YAML"
  for i in "${!a[@]}"; do
    [ "${a[i]}" = "${b[i]}" ] && continue
    at="$path:$((i + 1))"
    [[ "${a[i]}" =~ $uses_re ]] || fail "$at: old line is not a SHA-pinned uses:"
    p1="${BASH_REMATCH[1]}" q1="${BASH_REMATCH[3]}" name1="${BASH_REMATCH[4]}" q1e="${BASH_REMATCH[6]}"
    osha="${BASH_REMATCH[5]}" s1="${BASH_REMATCH[8]}" v1="${BASH_REMATCH[9]}" t1="${BASH_REMATCH[11]}"
    [[ "${b[i]}" =~ $uses_re ]] || fail "$at: new line is not a SHA-pinned uses:"
    p2="${BASH_REMATCH[1]}" q2="${BASH_REMATCH[3]}" name="${BASH_REMATCH[4]}" sha="${BASH_REMATCH[5]}" q2e="${BASH_REMATCH[6]}"
    s2="${BASH_REMATCH[8]}" v2="${BASH_REMATCH[9]}" t2="${BASH_REMATCH[11]}"
    [ "$q1" = "$q1e" ] && [ "$q2" = "$q2e" ] && [ "$q1" = "$q2" ] || fail "$at: quoting changed"
    [ "$s1" = "$s2" ] && [ "$t1" = "$t2" ] || fail "$at: trailing text changed"
    [ "$p1" = "$p2" ] && [ "$name1" = "$name" ] || fail "$at: indentation or action changed ($name1 -> $name)"
    [[ "$name" != *..* ]] || fail "$at: unsafe action name"
    owner="${name%%/*}"; rest="${name#*/}"; slug="$owner/${rest%%/*}"
    policy "$slug" "$at"
    [ -n "$v1" ] && [ -n "$v2" ] || fail "$at: missing version comment"
    [ "$(printf '%s\n%s\n' "${v1#[vV]}" "${v2#[vV]}" | sort -V | head -n1)" = "${v1#[vV]}" ] \
      || fail "$at: version goes backwards ($v1 -> $v2)"
    check_tag "$slug" "$v2" "$sha" "$at"
    [[ "$name" != */.github/workflows/* ]] || fail "$at: third-party reusable workflow needs a human"
    sub=""; [ "$rest" = "${rest#*/}" ] || sub="${rest#*/}"
    bumped+=("$slug|$v2|$sub|$at|$osha|$sha")
  done
done

# ── 4 to 6. lock ─────────────────────────────────────────────────────────────
has_lock=0
if g cat-file -e "$head:$LOCK" 2>/dev/null; then
  has_lock=1
  g show "$head:$LOCK" | yq -o=json -I=0 '.' > "$tmp/head.lock" || fail "head lock does not parse"
  if [ "$lock_changed" = 1 ]; then
    for f in base head; do
      g show "${!f}:$LOCK" | yq -o=json -I=0 '.' > "$tmp/$f.lock" || fail "$f lock does not parse"
    done
    jq -e -n --slurpfile a "$tmp/base.lock" --slurpfile b "$tmp/head.lock" \
      '($a[0]|del(.workflows,.dependencies)) == ($b[0]|del(.workflows,.dependencies))
       and (($a[0].workflows|keys) == ($b[0].workflows|keys))' >/dev/null \
      || fail "lock: version or set of workflows changed"
    jq -r -n --slurpfile a "$tmp/base.lock" --slurpfile b "$tmp/head.lock" '
      ($a[0].dependencies // {}) as $old
      | ($old | to_entries | map({k: (.key|split("@")[0]|split("/")[0:2]|join("/")), o: .value.owner_id, r: .value.repo_id})) as $ids
      | ($b[0].dependencies // {}) | to_entries[] | select($old[.key] != .value)
      | .key as $key | ($key|split("@")[0]|split("/")[0:2]|join("/")) as $slug
      | [$key, $slug, (.value.ref // "-"), (.value.commit // "-"),
         (if any($ids[]; .k == $slug) then
            (if any($ids[]; .k == $slug and .o == $b[0].dependencies[$key].owner_id and .r == $b[0].dependencies[$key].repo_id)
             then "same" else "moved" end) else "new" end)] | @tsv' > "$tmp/deps" || die "jq failed on lock"
    while IFS=$'\t' read -r key slug ref commit ident; do
      case "$ident" in
        same) ;;
        new) fail "lock: $key is a new dependency" ;;
        *) fail "lock: $key has a different owner_id or repo_id" ;;
      esac
      [[ "$commit" =~ ^sha1-[0-9a-f]{40}$ ]] || fail "lock: $key has a malformed commit"
      [[ "$ref" =~ ^$version$ ]] || fail "lock: $key ref '$ref' is not a version tag"
      at="${key#*@}"
      [ "$at" = "$ref" ] || [ "$at" = "${commit#sha1-}" ] || fail "lock: $key disagrees with its own record"
      check_tag "$slug" "$ref" "${commit#sha1-}" "lock $key"
      # Which paths a record is used through is only known for pins a workflow
      # edit moved. Transitive and lock-only changes are not guessed at.
      printf '%s\n' "${bumped[@]+"${bumped[@]}"}" | awk -F'|' -v s="${slug,,}" -v n="${commit#sha1-}" 'tolower($1) == s && $6 == n {f=1} END {exit !f}' \
        || fail "lock $key changed with no workflow pin moving to it, which needs a human"
    done < "$tmp/deps"
    # Coverage: HEAD's lock must be BASE's with versions substituted, nothing
    # dropped, added or rewired. Each replaced record maps to the one record of
    # the same name; a version never goes backwards.
    jq -r -n --slurpfile a "$tmp/base.lock" --slurpfile b "$tmp/head.lock" '
      def name: split("@")[0];
      ($a[0].dependencies // {}) as $old | ($b[0].dependencies // {}) as $new
      | (($new|keys) - ($old|keys)) as $added
      | (reduce (($old|keys) - ($new|keys))[] as $r ({};
          ($r|name) as $n | ([$added[] | select(name == $n)]) as $c
          | (if ($c|length) == 0 then [$new|keys[] | select(name == $n)] else $c end) as $c
          | if ($c|length) == 1 then .[$r] = $c[0] else .[$r] = null end)) as $m
      | def to: . as $k | if $m|has($k) then $m[$k] else $k end;
        def ren: map(to) | unique;
        ((if any($m[]; . == null) then "ambiguous or removed record"
         elif ($a[0].workflows | map_values(ren)) != ($b[0].workflows | map_values(unique)) then "a workflow lost, gained or swapped an entry"
         elif ([$old|keys[]] | ren) != ($new|keys) then "records were added or removed"
         elif any($new|keys[]; . as $k
                | ([$old|to_entries[] | select((.key|to) == $k) | (.value.uses // [])[]] | ren) != (($new[$k].uses // []) | unique))
           then "a dependency edge changed"
         else empty end) | "BAD\t\(.)"),
        # every repository whose locked version moves, direct or transitive
        ((($old|keys) - ($new|keys)) + $added
          + [$new|to_entries[] | select($old[.key] != null and ($old[.key].ref != .value.ref or $old[.key].commit != .value.commit)) | .key]
          | map(name|split("/")[0:2]|join("/")) | unique[] | "POL\t\(.)"),
        ($old|to_entries[] | (.key|to) as $k | select($k != null and $new[$k] != null and $new[$k].ref != .value.ref)
          | "VER\t\(.value.ref)\t\($new[$k].ref)")' > "$tmp/cover" || die "jq failed on lock coverage"
    while IFS=$'\t' read -r kind x y; do
      case "$kind" in
        POL) policy "$x" "lock"; continue ;;
        VER) ;;
        *) fail "lock: dependency coverage changed: $x" ;;
      esac
      [ "$(printf '%s\n%s\n' "${x#[vV]}" "${y#[vV]}" | sort -V | head -n1)" = "${x#[vV]}" ] \
        || fail "lock: version goes backwards ($x -> $y)"
    done < "$tmp/cover"
  fi
  # .github plus local action metadata anywhere (`uses: ./`), regular files
  # only, so no symlink from the head tree is followed. Blobs are read directly:
  # `git archive` would obey the repository's export-ignore attributes.
  g ls-tree -r -z "$head" > "$tmp/ls" || die "cannot list HEAD"
  while IFS=$'\t' read -r -d '' meta path; do
    [[ "$meta" =~ ^100(644|755)\  ]] || continue
    [[ "$path" == .github/* || "$path" =~ (^|/)action\.ya?ml$ ]] || continue
    mkdir -p "$tmp/tree/$(dirname -- "$path")" && g cat-file blob "$head:$path" > "$tmp/tree/$path" || die "cannot export $path"
  done < "$tmp/ls"
  (cd "$tmp/tree" && bash "$HERE/check-lock-sync.sh" .github/workflows) > "$tmp/sync" 2>&1 \
    || { tail -n 15 "$tmp/sync"; fail "lock does not agree with the workflows"; }
fi
for b in "${bumped[@]+"${bumped[@]}"}"; do
  IFS='|' read -r slug ref sub at osha nsha <<<"$b"
  closure "$slug" "$ref" "$sub" "$at" "$osha" "$nsha"
done
echo "PASS: $base..$head is a pin-only change"
