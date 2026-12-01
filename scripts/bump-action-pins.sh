#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# bump-action-pins.sh — move third-party `uses: owner/repo@<sha> # vX.Y.Z` pins
# to the latest release, in ONE checkout, WITHOUT touching actions.lock.
#
# WHY THIS EXISTS (owner ruling "single writer")
# ----------------------------------------------
# Dependabot bumped `uses:` SHAs and nothing regenerated .github/workflows/
# actions.lock, so the two drifted (lock-sync red on standards main; affinescript
# CI dark from 11 Oct). The fix is one writer: the applier
# (scripts/regen-dependabot-locks.sh, BUMP_PINS=1) runs this script on a clone,
# commits the bump locally, regenerates the lock on top of it, and pushes the
# workflow edits and the lock in ONE commit. This script is the bump half only.
#
# WHAT IT BUMPS
# -------------
# Every `uses: owner/repo[/path]@<40-hex> # <tag>` in .github/workflows/*.y*ml
# and .github/actions/**/action.y*ml whose
#   * owner is not first-party (first-party actions are never moved; first-party
#     reusable workflows are, by the pass described below),
#   * repository matches no pattern in the holds file, and
#   * latest release (the releases/latest endpoint: no drafts, no pre-releases)
#     is a strictly newer version than the pin comment.
# The SHA is the commit the release tag points at (annotated tags are peeled).
# The pin comment is rewritten to the new tag and nothing else on the line moves.
# An unpinned ref, a local `./` ref, a `docker://` ref, a pin with no version
# comment, or a tag that is not a version is left alone and reported.
#
#
# FIRST-PARTY REUSABLE WORKFLOWS (owner ruling 2026-12-01)
# --------------------------------------------------------
# A job-level `uses: owner/repo/.github/workflows/NAME.yml@<40-hex>` whose owner
# is first-party and whose repository is not in REUSABLE_EXCLUDE (standards: its
# pins belong to apply-workflow-pins) had no writer once Dependabot stopped
# bumping github-actions. Such a pin is moved to the head of the callee's
# default branch when ALL of these hold, and is otherwise left alone and
# reported:
#   * the line carries no comment (a `# vX` or `# main` comment would become a
#     lie; it is reported first-party, as before);
#   * the repository matches no holds pattern;
#   * the default-branch head is a fast-forward of the pin (compare status
#     `ahead`): a pin on another branch, or ahead of the head, is `diverged`;
#   * the workflow file still exists at the head (`path-missing` otherwise).
# A repository that attests its reusable sources (gitbot-fleet's
# scripts/lib/pinned-reusable-sources.json) re-attests the move in its
# post-pin-bump hook; see 3-practice/ACTION-PINS-APPLIER.adoc.
# BUMP_FIRST_PARTY_REUSABLE=0 turns this pass off.
#
# Output (stdout): one TSV row per decision: file, action, old, new, verdict.
# Verdicts: bumped | current | held | first-party | no-release | unparsed |
# unresolved | diverged | path-missing. It exits 0 unless the arguments are
# wrong; the caller decides from `git status` whether anything changed.
#
# Usage: bump-action-pins.sh [DIR]            (default: the current directory)
# Env:   GH_BIN (default gh; GH_TOKEN must read public repositories),
#        BUMP_HOLDS (holds file; default config/settings/actions-bump-holds.txt
#        next to this script's repository root),
#        FIRST_PARTY_OWNERS (space list; default the three estate owners),
#        BUMP_FIRST_PARTY_REUSABLE (1 default, 0 off),
#        REUSABLE_EXCLUDE (space list of owner/repo never moved by this pass;
#        default metadatastician/standards hyperpolymath/standards).
set -uo pipefail

GH_BIN="${GH_BIN:-gh}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUMP_HOLDS="${BUMP_HOLDS:-$HERE/../config/settings/actions-bump-holds.txt}"
FIRST_PARTY_OWNERS="${FIRST_PARTY_OWNERS:-hyperpolymath metadatastician catachresis-colloquium}"
BUMP_FIRST_PARTY_REUSABLE="${BUMP_FIRST_PARTY_REUSABLE:-1}"
REUSABLE_EXCLUDE="${REUSABLE_EXCLUDE:-metadatastician/standards hyperpolymath/standards}"
dir="${1:-.}"
[ -d "$dir/.github" ] || { echo "bump-action-pins: no .github in $dir" >&2; exit 2; }

# held <owner/repo>: true when a holds pattern (shell glob) matches. Blank lines
# and `#` comments are ignored.
held() {
  local pat
  [ -f "$BUMP_HOLDS" ] || return 1
  while IFS= read -r pat; do
    pat="${pat%%#*}"; pat="${pat//[[:space:]]/}"
    [ -n "$pat" ] || continue
    # shellcheck disable=SC2254
    case "$1" in $pat) return 0 ;; esac
  done < "$BUMP_HOLDS"
  return 1
}

valid_action_ref() {
  # owner/repo with optional /subpath segments, safe charset only
  [[ "$1" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]]
}

valid_pin_comment() {
  # version-like token used in pin comments (no spaces), safe charset only
  [[ "$1" =~ ^[vV]?[0-9]+([.][0-9]+){0,3}([._-][A-Za-z0-9]+)*$ ]]
}

# first_party <owner>: true for an estate owner.
first_party() {
  local o
  for o in $FIRST_PARTY_OWNERS; do [ "$o" = "$1" ] && return 0; done
  return 1
}

# version_of <tag>: print the dotted numeric part of a tag (v1.2.3 -> 1.2.3),
# or fail when the tag does not start with one. A `-rc1` style suffix is a
# pre-release and fails too: only plain releases are compared.
version_of() {
  local t="${1#v}"
  [[ "$t" =~ ^[0-9]+(\.[0-9]+)*$ ]] || return 1
  printf '%s' "$t"
}

# newer <new> <old>: true when version $1 is strictly greater than $2 (padded
# to the same length so 2 equals 2.0.0).
newer() {
  local a b hi
  a="$1"; b="$2"
  [ "$a" = "$b" ] && return 1
  hi="$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -n 1)"
  [ "$hi" = "$a" ]
}

declare -A LATEST_TAG LATEST_SHA
# latest_tag <owner/repo>: set LATEST_TAG to the latest release tag, "-" when
# the repository has no readable release, or "?" for a tag that is not plain.
latest_tag() {
  local repo="$1" tag
  [ -n "${LATEST_TAG[$repo]:-}" ] && return 0
  if ! tag="$("$GH_BIN" api "repos/$repo/releases/latest" --jq .tag_name 2>/dev/null)" || [ -z "$tag" ]; then
    LATEST_TAG[$repo]="-"; return 0
  fi
  if [[ "$tag" =~ ^[A-Za-z0-9._+-]+$ ]]; then LATEST_TAG[$repo]="$tag"; else LATEST_TAG[$repo]="?"; fi
}

# tag_sha <owner/repo> <tag>: print the 40-hex commit the tag points at, peeling
# annotated tags (bounded); fail when it does not resolve to a commit. Only
# called once a bump is certain, so a pin that is current costs one API call.
tag_sha() {
  local repo="$1" tag="$2" ref type sha n
  ref="$("$GH_BIN" api "repos/$repo/git/ref/tags/$tag" --jq '.object.type + " " + .object.sha' 2>/dev/null)" || return 1
  type="${ref%% *}"; sha="${ref#* }"
  for n in 1 2 3; do
    [ "$type" = tag ] || break
    ref="$("$GH_BIN" api "repos/$repo/git/tags/$sha" --jq '.object.type + " " + .object.sha' 2>/dev/null)" || return 1
    type="${ref%% *}"; sha="${ref#* }"
  done
  [ "$type" = commit ] && [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || return 1
  printf '%s' "$sha"
}

# One pass per file. A bump is applied to the lines that carry exactly the old
# 40-hex SHA for exactly that action, so two actions that share a SHA never
# trade pins.
while IFS= read -r -d '' file; do
  rel="${file#"$dir"/}"
  while IFS= read -r line; do
    # shellcheck disable=SC2001
    spec="$(sed -E 's/^.*uses:[[:space:]]*["'"'"']?([^[:space:]"'"'"'@]+)@([0-9a-f]{40})["'"'"']?[[:space:]]*#[[:space:]]*([^[:space:]]+).*$/\1 \2 \3/' <<< "$line")"
    read -r action old comment <<< "$spec"
    repo="$(cut -d/ -f1,2 <<< "$action")"
    owner="${repo%%/*}"
    if ! valid_action_ref "$action" || ! valid_pin_comment "$comment"; then
      printf '%s\t%s\t%s\t-\tunparsed\n' "$rel" "$action" "${old:0:12}"
      continue
    fi
    if first_party "$owner"; then printf '%s\t%s\t%s\t-\tfirst-party\n' "$rel" "$action" "${old:0:12}"; continue; fi
    if held "$repo" || held "$action"; then printf '%s\t%s\t%s\t-\theld\n' "$rel" "$action" "${old:0:12}"; continue; fi
    # Untrusted repo text reaches a sed expression below: accept only the strict
    # action grammar (owner/repo[/path]) and a plain version token. Anything else
    # is reported as unparsed and never interpolated.
    if ! [[ "$action" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(/[A-Za-z0-9_./-]+)?$ && "$old" =~ ^[0-9a-f]{40}$ && "$comment" =~ ^[A-Za-z0-9._+-]+$ ]]; then
      printf '%s\t%s\t%s\t-\tunparsed\n' "$rel" "${action:0:80}" "${old:0:12}"; continue
    fi
    cur="$(version_of "$comment")" || { printf '%s\t%s\t%s\t-\tunparsed\n' "$rel" "$action" "${old:0:12}"; continue; }
    latest_tag "$repo"
    tag="${LATEST_TAG[$repo]}"
    case "$tag" in
      -) printf '%s\t%s\t%s\t-\tno-release\n' "$rel" "$action" "${old:0:12}"; continue ;;
      '?') printf '%s\t%s\t%s\t-\tunparsed\n' "$rel" "$action" "${old:0:12}"; continue ;;
    esac
    latest="$(version_of "$tag")" || { printf '%s\t%s\t%s\t-\tunparsed\n' "$rel" "$action" "${old:0:12}"; continue; }
    if ! newer "$latest" "$cur"; then printf '%s\t%s\t%s\t-\tcurrent\n' "$rel" "$action" "${old:0:12}"; continue; fi
    if [ -z "${LATEST_SHA[$repo]:-}" ]; then
      LATEST_SHA[$repo]="$(tag_sha "$repo" "$tag")" || LATEST_SHA[$repo]="?"
    fi
    new="${LATEST_SHA[$repo]}"
    if [ "$new" = "?" ]; then printf '%s\t%s\t%s\t-\tunresolved\n' "$rel" "$action" "${old:0:12}"; continue; fi
    # Rewrite SHA and the first token of the pin comment on this action's lines.
    # The comment must be matched as a WHOLE token (whitespace or end of line
    # after it, kept in the replacement): `v2` must never rewrite the prefix of a
    # `v2.0.0` line that shares the action and SHA, which would become `v2.1.0.0.0`.
    esc_action="$(sed 's/[.[\*^$/]/\\&/g' <<< "$action")"
    esc_comment="$(sed 's/[.[\*^$/]/\\&/g' <<< "$comment")"
    sed -E -i "s|(uses:[[:space:]]*[\"']?${esc_action})@${old}([\"']?[[:space:]]*#[[:space:]]*)${esc_comment}([[:space:]]\|\$)|\1@${new}\2${tag}\3|" "$file"
    printf '%s\t%s\t%s\t%s\tbumped\n' "$rel" "$action" "${old:0:12}" "${new:0:12}"
  done < <(grep -E 'uses:[[:space:]]*["'"'"']?[^[:space:]"'"'"'@]+@[0-9a-f]{40}["'"'"']?[[:space:]]*#' "$file" | sort -u)
done < <(find "$dir/.github/workflows" "$dir/.github/actions" -type f \( -name '*.yml' -o -name '*.yaml' \) -print0 2>/dev/null | sort -z)

# --- first-party reusable workflows (see the header) --------------------------
[ "$BUMP_FIRST_PARTY_REUSABLE" = 1 ] || exit 0

# reusable_excluded <owner/repo>: true for a repository this pass never moves.
# Slugs compare case-insensitively.
reusable_excluded() {
  local r lc="${1,,}"
  for r in $REUSABLE_EXCLUDE; do [ "${r,,}" = "$lc" ] && return 0; done
  return 1
}

# The one ancestry assertion every pin bumper calls (owner ruling D5c, D19a).
# shellcheck source-path=SCRIPTDIR source=lib/pin-ancestry.sh
. "$HERE/lib/pin-ancestry.sh"

declare -A HEAD_SHA HEAD_BRANCH PATH_AT
# head_sha <owner/repo>: set HEAD_SHA to the default-branch head, or "?".
head_sha() {
  local repo="$1" branch sha
  [ -n "${HEAD_SHA[$repo]:-}" ] && return 0
  HEAD_SHA[$repo]="?"
  branch="$("$GH_BIN" api "repos/$repo" --jq .default_branch 2>/dev/null)" || return 0
  [[ "$branch" =~ ^[A-Za-z0-9._/-]+$ ]] || return 0
  sha="$("$GH_BIN" api "repos/$repo/commits/$branch" --jq .sha 2>/dev/null)" || return 0
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] && { HEAD_SHA[$repo]="$sha"; HEAD_BRANCH[$repo]="$branch"; }
  return 0
}

# A reusable call is one line: `uses:` (optionally after `- `), the ref, optional
# quotes, and NOTHING after it. Anything else on the line is not moved here.
RE_REUSABLE='^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*["'"'"']?[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/\.github/workflows/[A-Za-z0-9_.-]+\.ya?ml@[0-9a-f]{40}["'"'"']?[[:space:]]*$'
while IFS= read -r -d '' file; do
  rel="${file#"$dir"/}"
  while IFS= read -r line; do
    # shellcheck disable=SC2001
    spec="$(sed -E 's/^.*uses:[[:space:]]*["'"'"']?([^[:space:]"'"'"'@]+)@([0-9a-f]{40}).*$/\1 \2/' <<< "$line")"
    read -r action old <<< "$spec"
    repo="$(cut -d/ -f1,2 <<< "$action")"
    owner="${repo%%/*}"
    wpath="${action#"$repo"/}"
    first_party "$owner" || continue          # third-party: the release pass above owns it
    reusable_excluded "$repo" && continue     # standards: apply-workflow-pins owns it
    if held "$repo" || held "$action"; then printf '%s\t%s\t%s\t-\theld\n' "$rel" "$action" "${old:0:12}"; continue; fi
    head_sha "$repo"
    new="${HEAD_SHA[$repo]}"
    if [ "$new" = "?" ]; then printf '%s\t%s\t%s\t-\tunresolved\n' "$rel" "$action" "${old:0:12}"; continue; fi
    if [ "$new" = "$old" ]; then printf '%s\t%s\t%s\t-\tcurrent\n' "$rel" "$action" "${old:0:12}"; continue; fi
    # Only forward along the default branch: never onto another line of history.
    status="$("$GH_BIN" api "repos/$repo/compare/$old...$new" --jq .status 2>/dev/null)" || status=""
    case "$status" in
      ahead) ;;
      identical) printf '%s\t%s\t%s\t-\tcurrent\n' "$rel" "$action" "${old:0:12}"; continue ;;
      *) printf '%s\t%s\t%s\t%s\tdiverged\n' "$rel" "$action" "${old:0:12}" "${new:0:12}"; continue ;;
    esac
    # D5c: the commit written must be proven an ancestor of the branch, server-side.
    if ! assert_pin_ancestry "$repo" "$new" "${HEAD_BRANCH[$repo]}" 2>/dev/null; then
      printf "%s\t%s\t%s\t%s\tunresolved\n" "$rel" "$action" "${old:0:12}" "${new:0:12}"; continue
    fi
    # The called file must still be there, or the caller would fail at plan time.
    if [ -z "${PATH_AT[$repo/$wpath@$new]:-}" ]; then
      PATH_AT[$repo/$wpath@$new]="$("$GH_BIN" api "repos/$repo/contents/$wpath?ref=$new" --jq .type 2>/dev/null || echo none)"
    fi
    if [ "${PATH_AT[$repo/$wpath@$new]}" != file ]; then
      printf '%s\t%s\t%s\t%s\tpath-missing\n' "$rel" "$action" "${old:0:12}" "${new:0:12}"; continue
    fi
    # Rewrite exactly `action@old` at the end of a bare reusable line. $action
    # matched the strict grammar above; dots are escaped for sed.
    esc_action="$(sed 's/[.[\*^$/]/\\&/g' <<< "$action")"
    sed -E -i "s|^([[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[\"']?${esc_action})@${old}([\"']?[[:space:]]*)\$|\1@${new}\3|" "$file"
    printf '%s\t%s\t%s\t%s\tbumped\n' "$rel" "$action" "${old:0:12}" "${new:0:12}"
  done < <(grep -E "$RE_REUSABLE" "$file" | sort -u)
done < <(find "$dir/.github/workflows" -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) -print0 2>/dev/null | sort -z)
exit 0
