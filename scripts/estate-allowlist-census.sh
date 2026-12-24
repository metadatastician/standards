#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# estate-allowlist-census.sh — judge every estate repository's workflow `uses:`
# refs against ONE allowlist, in standards, where the allowlist changes.
#
# WHY THIS EXISTS
# ---------------
# The per-repository Allowlist Preflight runs check-allowed-actions.sh against
# the allowed-actions.json of the standards commit the caller PINS. The pinned
# copy can only fall behind the estate's list: every pattern added later (a new
# reusable, an owner move) turns every caller on an older pin red, although
# nothing in the caller changed and GitHub would admit the run.
#
# Measured 2026-11-30 over the 188 readable governance callers:
#   59 red against their pinned allowlist, 0 red against standards main.
#   Gaps: slsa generator (43 repos), clusterfuzzlite (15),
#   metadatastician/standards reusables (6, the owner move: the pinned policy
#   refused the very workflow that loaded it).
#
# A fix inside the reusable cannot reach a caller until the caller re-pins, so
# the verdict moves to the source instead. This census:
#
#   * on a standards PR that changes the allowlist, compares the PR's list with
#     the base list over the whole estate and FAILS if any repository gains a
#     gap. Shrinking the list is the only way to break a caller, and this is
#     the one place it can be caught before it lands;
#   * on a schedule, publishes every repository's gaps against the current list.
#
# Coverage: public, non-archived repositories of each --owner. Private ones are
# out of reach of an unauthenticated clone and are listed as such, never
# counted as clean. A repository that cannot be fetched is UNREADABLE; any
# UNREADABLE row makes the run INCOMPLETE (exit 2), so a network failure can
# never pass for a clean bill of health.
#
# Nothing here writes to GitHub: one listing GET per page and shallow sparse
# clones of .github/workflows only.
#
# USAGE
#   bash scripts/estate-allowlist-census.sh [options]
#
#   --candidate <json>   allowlist under test (default: the canonical list in
#                        this tree)
#   --baseline <json>    allowlist to compare against. With it, exit 1 means
#                        "the candidate adds a gap somewhere"; without it the
#                        run only reports (exit 0) unless --strict.
#   --strict             without --baseline: exit 1 on any gap
#   --owner <login>      owner to census (repeatable). Default: hyperpolymath
#   --repos-file <file>  census exactly these owner/repo lines (skips listing)
#   --from-dir <dir>     offline: read <dir>/<owner>/<repo>/.github/workflows
#                        instead of cloning (tests, local reruns)
#   --out <dir>          output directory (default: out/allowlist-census)
#   --jobs <n>           parallel clones (default: 8)
#
# ENVIRONMENT
#   GH_TOKEN             optional; raises the listing rate limit
#   CENSUS_GIT_BASE      clone base URL (default: https://github.com; tests
#                        point it at local repositories)
#
# OUTPUT (under --out, newline-delimited and diffable)
#   repos.tsv     repo<TAB>fetched|empty|unreadable|private
#   census.tsv    repo<TAB>caller|other<TAB>gaps<TAB>new-gaps
#   gaps.tsv      repo<TAB>uses-ref<TAB>new|existing
#   REPORT.md     the publishable summary
#
# EXIT
#   0  complete; no new gap (or, without --baseline, report only)
#   1  a gap the run was asked to fail on
#   2  environment error or INCOMPLETE census
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-allowed-actions.sh"
CANDIDATE="$HERE/../rhodium-standard-repositories/actions-allowlist/allowed-actions.json"
BASELINE=""
STRICT=0
OWNERS=()
REPOS_FILE=""
FROM_DIR=""
OUT="out/allowlist-census"
JOBS=8

die() { echo "estate-allowlist-census: $*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --candidate)  CANDIDATE="${2:?}"; shift 2 ;;
    --baseline)   BASELINE="${2:?}"; shift 2 ;;
    --strict)     STRICT=1; shift ;;
    --owner)      OWNERS+=("${2:?}"); shift 2 ;;
    --repos-file) REPOS_FILE="${2:?}"; shift 2 ;;
    --from-dir)   FROM_DIR="${2:?}"; shift 2 ;;
    --out)        OUT="${2:?}"; shift 2 ;;
    --jobs)       JOBS="${2:?}"; shift 2 ;;
    -h|--help)    sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *)            die "unknown argument: $1" ;;
  esac
done
[ ${#OWNERS[@]} -gt 0 ] || OWNERS=(hyperpolymath)
[ -f "$CHECK" ] || die "missing $CHECK"
[ -f "$CANDIDATE" ] || die "candidate allowlist not found: $CANDIDATE"
[ -z "$BASELINE" ] || [ -f "$BASELINE" ] || die "baseline allowlist not found: $BASELINE"
case "$JOBS" in ''|*[!0-9]*) die "--jobs must be a positive integer" ;; esac
command -v jq >/dev/null || die "jq is required"

# The checker exits 1 both for "gaps found" and when its interpreter crashes on
# a malformed list, so refuse a malformed list here, before it can read as a
# clean census.
valid_allowlist() {
  jq -e '(.patterns_allowed // []) as $p
         | ($p | type == "array") and ($p | all(type == "string"))' "$1" >/dev/null 2>&1
}
valid_allowlist "$CANDIDATE" || die "candidate is not a valid allowed-actions.json: $CANDIDATE"
[ -z "$BASELINE" ] || valid_allowlist "$BASELINE" || die "baseline is not a valid allowed-actions.json: $BASELINE"

mkdir -p "$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
: > "$OUT/repos.tsv"

# ---- 1. census: which repositories? -----------------------------------------
list_owner() {
  local owner="$1" page=1 body n
  local auth=()
  [ -z "${GH_TOKEN:-}" ] || auth=(-H "Authorization: Bearer $GH_TOKEN")
  while :; do
    body="$(curl -fsSL "${auth[@]}" -H 'Accept: application/vnd.github+json' \
      "https://api.github.com/users/$owner/repos?type=owner&per_page=100&page=$page")" ||
      die "listing $owner page $page failed"
    n="$(jq 'length' <<< "$body")"
    [ "$n" -gt 0 ] || break
    jq -r '.[] | select(.archived | not)
           | [.full_name, (if .private then "private" else "public" end)] | @tsv' <<< "$body"
    [ "$n" -eq 100 ] || break
    page=$((page + 1))
  done
}

if [ -n "$FROM_DIR" ]; then
  [ -d "$FROM_DIR" ] || die "--from-dir not a directory: $FROM_DIR"
  ( cd "$FROM_DIR" && find . -mindepth 2 -maxdepth 2 -type d | sed 's|^\./||' | sort ) |
    awk '{print $0 "\tpublic"}' > "$WORK/list.tsv"
elif [ -n "$REPOS_FILE" ]; then
  [ -f "$REPOS_FILE" ] || die "--repos-file not found: $REPOS_FILE"
  { grep -Ev '^\s*(#|$)' "$REPOS_FILE" || true; } | awk '{print $1 "\tpublic"}' > "$WORK/list.tsv"
else
  for o in "${OWNERS[@]}"; do list_owner "$o"; done | sort -u > "$WORK/list.tsv"
fi
[ -s "$WORK/list.tsv" ] || die "census found no repositories (owners: ${OWNERS[*]})"

# ---- 2. fetch each repository's workflows ----------------------------------
# shellcheck disable=SC2317  # invoked through xargs via export -f
fetch_one() {
  local repo="$1" dest="$2/${1//\//__}" try
  for try in 1 2; do
    rm -rf "$dest"
    if git clone --quiet --depth 1 --filter=blob:none --no-checkout \
         "${CENSUS_GIT_BASE:-https://github.com}/$repo" "$dest" 2>/dev/null; then
      if git -C "$dest" sparse-checkout set --no-cone '.github/workflows/' 2>/dev/null &&
         git -C "$dest" checkout --quiet 2>/dev/null; then
        printf '%s\tfetched\n' "$repo"; return 0
      fi
      # An empty remote has no tree to check out. A successful connection
      # with no advertised refs returns 2; a broken HEAD or transport error
      # must still be retried and reported as unreadable.
      local ref_status=0
      git -C "$dest" ls-remote --exit-code origin >/dev/null 2>&1 || ref_status=$?
      if [ "$ref_status" -eq 2 ]; then
        printf '%s\tempty\n' "$repo"; return 0
      fi
    fi
    [ "$try" -eq 2 ] || sleep 3
  done
  printf '%s\tunreadable\n' "$repo"
}
export -f fetch_one
export CENSUS_GIT_BASE

mkdir -p "$WORK/repos"
awk -F'\t' '$2=="private"' "$WORK/list.tsv" | cut -f1 | awk '{print $0 "\tprivate"}' >> "$OUT/repos.tsv"
if [ -n "$FROM_DIR" ]; then
  while IFS=$'\t' read -r repo _; do
    ln -s "$(cd "$FROM_DIR/$repo" && pwd)" "$WORK/repos/${repo//\//__}"
    printf '%s\tfetched\n' "$repo" >> "$OUT/repos.tsv"
  done < "$WORK/list.tsv"
else
  # shellcheck disable=SC2016  # $1/$2 are expanded by the child bash
  awk -F'\t' '$2=="public"' "$WORK/list.tsv" | cut -f1 |
    xargs -r -P "$JOBS" -I{} bash -c 'fetch_one "$1" "$2"' _ {} "$WORK/repos" >> "$OUT/repos.tsv"
fi
sort -o "$OUT/repos.tsv" "$OUT/repos.tsv"

# ---- 3. difference: gaps per repository, candidate vs baseline -------------
gaps_of() { # allowlist workflows-dir -> sorted gap refs on stdout
  local rc=0 out
  [ -d "$2" ] || return 0
  out="$(bash "$CHECK" "$1" "$2" 2>&1)" || rc=$?
  # A verdict carries the checker's summary line. Without it (or with rc > 1)
  # the checker crashed, and a crash must never read as "no gaps".
  if [ "$rc" -gt 1 ] || ! grep -Eq '^checked [0-9]+ .* not covered by the allowlist$' <<< "$out"; then
    echo "$out" >&2; die "checker failed (rc=$rc) on $2"
  fi
  grep '^GAP' <<< "$out" | awk '{print $2}' | sort -u || true
}

: > "$OUT/census.tsv"; : > "$OUT/gaps.tsv"
while IFS=$'\t' read -r repo status; do
  [ "$status" = fetched ] || continue
  wf="$WORK/repos/${repo//\//__}/.github/workflows"
  role=other
  if [ -d "$wf" ] && grep -Eqs '^\s*(-\s*)?uses:\s*[^#]*/standards/\.github/workflows/' "$wf"/*.y*ml; then
    role=caller
  fi
  gaps_of "$CANDIDATE" "$wf" > "$WORK/cand"
  if [ -n "$BASELINE" ]; then gaps_of "$BASELINE" "$wf" > "$WORK/base"; else : > "$WORK/base"; fi
  comm -23 "$WORK/cand" "$WORK/base" > "$WORK/new"
  [ -n "$BASELINE" ] || : > "$WORK/new"
  printf '%s\t%s\t%s\t%s\n' "$repo" "$role" "$(grep -c . "$WORK/cand" || true)" "$(grep -c . "$WORK/new" || true)" >> "$OUT/census.tsv"
  while read -r ref; do
    [ -n "$ref" ] || continue
    if grep -Fxq -- "$ref" "$WORK/new"; then t=new; else t=existing; fi
    printf '%s\t%s\t%s\n' "$repo" "$ref" "$t" >> "$OUT/gaps.tsv"
  done < "$WORK/cand"
done < "$OUT/repos.tsv"

# ---- 4. publish ------------------------------------------------------------
total="$(grep -c . "$OUT/repos.tsv" || true)"
fetched="$(grep -c $'\tfetched$' "$OUT/repos.tsv" || true)"
empty="$(grep -c $'\tempty$' "$OUT/repos.tsv" || true)"
unreadable="$(grep -c $'\tunreadable$' "$OUT/repos.tsv" || true)"
private="$(grep -c $'\tprivate$' "$OUT/repos.tsv" || true)"
callers="$(awk -F'\t' '$2=="caller"' "$OUT/census.tsv" | grep -c . || true)"
red="$(awk -F'\t' '$3>0' "$OUT/census.tsv" | grep -c . || true)"
newred="$(awk -F'\t' '$4>0' "$OUT/census.tsv" | grep -c . || true)"

verdict=COMPLETE; rc=0
if [ "$unreadable" -gt 0 ]; then
  verdict=INCOMPLETE; rc=2
elif [ -n "$BASELINE" ] && [ "$newred" -gt 0 ]; then
  rc=1
elif [ -z "$BASELINE" ] && [ "$STRICT" -eq 1 ] && [ "$red" -gt 0 ]; then
  rc=1
fi

{
  echo "## Estate allowlist census — $verdict"
  echo
  echo "| repositories | fetched | empty | governance callers | unreadable | private (not covered) | with gaps | with NEW gaps |"
  echo "|---|---|---|---|---|---|---|---|"
  echo "| $total | $fetched | $empty | $callers | $unreadable | $private | $red | $([ -n "$BASELINE" ] && echo "$newred" || echo "n/a (no baseline)") |"
  echo
  if [ -n "$BASELINE" ]; then
    if [ "$newred" -gt 0 ]; then
      echo "**This allowlist change would refuse refs that the current list admits:**"
      echo
      awk -F'\t' '$3=="new" {printf "- `%s` in %s\n", $2, $1}' "$OUT/gaps.tsv"
    else
      echo "No repository gains a gap from this allowlist change."
    fi
    echo
  fi
  if [ "$red" -gt 0 ]; then
    echo "<details><summary>All gaps against the candidate allowlist ($red repositories)</summary>"
    echo
    awk -F'\t' '{printf "- `%s` in %s (%s)\n", $2, $1, $3}' "$OUT/gaps.tsv"
    echo
    echo "</details>"
    echo
  fi
  if [ "$unreadable" -gt 0 ]; then
    echo "**INCOMPLETE:** these repositories could not be fetched, so they are not judged:"
    echo
    awk -F'\t' '$2=="unreadable" {printf "- %s\n", $1}' "$OUT/repos.tsv"
    echo
  fi
  echo "A gap means the ref is not covered by \`allowed-actions.json\`. It matters"
  echo "to a repository under the \`selected\` Actions posture, where GitHub would"
  echo "refuse the run at startup. See"
  echo "\`rhodium-standard-repositories/actions-allowlist/README.adoc\`."
} > "$OUT/REPORT.md"

cat "$OUT/REPORT.md"
exit "$rc"
