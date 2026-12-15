#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# census-linear-history.sh -- read-only census of merge commits on each
# repository's default branch, for linear_history_ready (owner ruling O8,
# 2026-12-15; D216).
#
# WHAT IT MEASURES
#   For each repository: does the default branch's history contain a commit
#   with more than one parent? Every commit reachable from the default branch
#   counts, not only the first-parent line, because a merge brought in through
#   a side branch is still a merge commit in that history.
#     no merge commit      -> true   (linear history can be required from now on)
#     at least one         -> false  (merge commits stay on, D216)
#     history not readable -> null   (unknown; the applier holds allow_merge_commit)
#   The census never writes true for a history it could not read in full.
#
# HOW (cost and bound)
#   One treeless, bare, single-branch clone per repository:
#     git clone --bare --single-branch --filter=tree:0 URL
#   The default branch is the remote HEAD, so no API call is needed. Only commit
#   objects are fetched (no trees, no blobs): about 1.7 KB a commit; 1,778
#   commits of metadatastician/standards took ~1 s and 3.1 MB (2026-12-15).
#   Then `git rev-list --merges --count HEAD`, which reads commits only and so
#   never triggers a lazy fetch. Each clone is deleted before the next starts,
#   so disk use is bounded by the largest single history.
#   Bound: --timeout SECS per repository (default 300; on expiry the result is
#   null). --depth N fetches only the last N commits: a merge found there is
#   still false, but a truncated history with no merge is null, never true.
#
# INPUT (one of)
#   --class-map FILE   the map sync-class-properties.sh --emit-map writes; every
#                      key of .repos, except a class of out-of-scope
#   --list FILE        one owner/name per line; # comments and blank lines ignored
#
# OUTPUT
#   --out FILE   {"owner/name": true|false|null}, sorted by key. This is the
#                --linear-history input of scripts/sync-class-properties.sh.
#   stdout       TSV evidence, one row per repository:
#                  state <TAB> repo <TAB> merges <TAB> commits <TAB> detail
#                  LINEAR   no merge commit        (true)
#                  MERGES   merge commits found    (false; detail: latest merge)
#                  UNKNOWN  could not read in full (null; detail: why)
#                  SKIP     never read (007, out-of-scope)
#
# NEVER
#   reads 007 (any owner) or an out-of-scope repository; writes to GitHub, a
#   custom property or a setting. The census only reads.
#
# ENVIRONMENT
#   GIT_URL_BASE   clone base (default https://github.com); private repositories
#                  need git credentials for it (for example `gh auth setup-git`).
#   GIT            git binary (default git).
#
# USAGE
#   scripts/census-linear-history.sh --class-map MAP --out census.json
#   scripts/census-linear-history.sh --list repos.txt --out census.json [--depth N] [--timeout S]
#
# EXIT  0 census written (UNKNOWN rows included); 2 refused (bad input).
set -uo pipefail

GIT="${GIT:-git}"
GIT_URL_BASE="${GIT_URL_BASE:-https://github.com}"

die() { echo "census-linear-history: $*" >&2; exit 2; }

MAP="" LIST="" OUT="" DEPTH="" TIMEOUT=300
while [ $# -gt 0 ]; do
  case "$1" in
    --class-map) MAP="${2:-}"; shift 2 ;;
    --list) LIST="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --depth) DEPTH="${2:-}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '3,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
command -v jq >/dev/null || die "jq not found"
command -v "$GIT" >/dev/null || die "git not found"
command -v timeout >/dev/null || die "timeout not found"
[ -n "$OUT" ] || die "--out FILE is required"
{ [ -n "$MAP" ] && [ -z "$LIST" ]; } || { [ -z "$MAP" ] && [ -n "$LIST" ]; } \
  || die "give exactly one of --class-map FILE or --list FILE"
[ -z "$DEPTH" ] || [[ "$DEPTH" =~ ^[1-9][0-9]*$ ]] || die "--depth needs a positive integer"
[[ "$TIMEOUT" =~ ^[1-9][0-9]*$ ]] || die "--timeout needs a positive integer (seconds)"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

# ── The repositories: "repo<TAB>skip-reason" (empty reason = read it) ─────
if [ -n "$MAP" ]; then
  [ -f "$MAP" ] || die "class map not found: $MAP"
  jq -e '.repos | type == "object"' "$MAP" >/dev/null 2>&1 || die "class map has no .repos object: $MAP"
  jq -r '.repos | to_entries[]
         | [.key, (if .value.class == "out-of-scope" then "out-of-scope" else "" end)] | @tsv' \
    "$MAP" > "$WORK/repos.tsv" || die "could not read $MAP"
else
  [ -f "$LIST" ] || die "list not found: $LIST"
  grep -v '^[[:space:]]*\(#\|$\)' "$LIST" | sed 's/[[:space:]]*$//; s/$/\t/' > "$WORK/repos.tsv" || true
fi
bad="$(cut -f1 "$WORK/repos.tsv" | grep -Ev '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || true)"
[ -z "$bad" ] || die "not an owner/name: $(tr '\n' ' ' <<<"$bad")"
dup="$(cut -f1 "$WORK/repos.tsv" | sort | uniq -d)"
[ -z "$dup" ] || die "repository listed more than once: $(tr '\n' ' ' <<<"$dup")"

row() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "${3:-}" "${4:-}" "${5:-}"; }
printf 'state\trepo\tmerges\tcommits\tdetail\n'
: > "$WORK/results.jsonl"
result() { jq -nc --arg r "$1" --argjson v "$2" '{($r): $v}' >> "$WORK/results.jsonl"; }

# Never prompt for credentials: an unreadable repository fails, and is UNKNOWN.
export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false

while IFS=$'\t' read -r r why; do
  [ -n "$r" ] || continue
  if [ "${r#*/}" = 007 ]; then row SKIP "$r" "" "" "never read (007)"; continue; fi
  if [ -n "$why" ]; then row SKIP "$r" "" "" "never read ($why)"; continue; fi
  dest="$WORK/clone.git"; rm -rf "$dest"
  depth_args=(); [ -z "$DEPTH" ] || depth_args=(--depth "$DEPTH")
  if ! timeout "$TIMEOUT" "$GIT" clone -q --bare --single-branch --filter=tree:0 \
         "${depth_args[@]}" "$GIT_URL_BASE/$r" "$dest" 2>"$WORK/err"; then
    row UNKNOWN "$r" "" "" "clone failed or timed out: $(head -1 "$WORK/err" | tr '\t' ' ')"
    result "$r" null; continue
  fi
  if ! "$GIT" -C "$dest" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1; then
    row UNKNOWN "$r" "" "" "default branch has no commit (empty repository)"
    result "$r" null; rm -rf "$dest"; continue
  fi
  merges="$("$GIT" -C "$dest" rev-list --merges --count HEAD 2>/dev/null)" || merges=""
  commits="$("$GIT" -C "$dest" rev-list --count HEAD 2>/dev/null)" || commits=""
  shallow="$("$GIT" -C "$dest" rev-parse --is-shallow-repository 2>/dev/null)" || shallow=""
  if ! [[ "$merges" =~ ^[0-9]+$ && "$commits" =~ ^[0-9]+$ ]] || [ -z "$shallow" ]; then
    row UNKNOWN "$r" "" "" "could not walk the history"
    result "$r" null
  elif [ "$merges" -gt 0 ]; then
    latest="$("$GIT" -C "$dest" log --merges -1 --format='%h %cs' HEAD 2>/dev/null)" || latest=""
    row MERGES "$r" "$merges" "$commits" "latest merge ${latest:-?}"
    result "$r" false
  elif [ "$shallow" = true ]; then
    row UNKNOWN "$r" 0 "$commits" "no merge in the last $commits commits, but the history is truncated (--depth)"
    result "$r" null
  else
    row LINEAR "$r" 0 "$commits" ""
    result "$r" true
  fi
  rm -rf "$dest"
done < "$WORK/repos.tsv"

jq -s -S 'add // {}' "$WORK/results.jsonl" > "$WORK/out.json" || die "could not assemble the census"
mv "$WORK/out.json" "$OUT" || die "could not write $OUT"
echo "Census: $(jq '[.[] | select(. == true)] | length' "$OUT") linear, $(jq '[.[] | select(. == false)] | length' "$OUT") with merges, $(jq '[.[] | select(. == null)] | length' "$OUT") unknown" >&2
exit 0
