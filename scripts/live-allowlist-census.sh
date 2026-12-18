#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# live-allowlist-census.sh — READ-ONLY census of every repository's LIVE
# Actions settings against the canonical allowlist
# (config/settings/actions-allowlist.json).
#
# Unlike estate-allowlist-census.sh (which judges workflow `uses:` refs against
# the canon), this reads each repo's actual settings, which only an
# authenticated repo admin can do (a sandboxed agent session gets a 403).
#
# Per repo it records: posture (allowed_actions), sha_pinning_required,
# github_owned_allowed, verified_allowed, and which canon entries the live
# patterns_allowed list does not cover.
#
# READ-ONLY: only `gh api <path>` GETs are issued; no -X, -f, -F or --input.
# FAIL CLOSED: a repo that cannot be read (or whose reply is malformed) is
# status=unknown with the failing stage and HTTP code, never "covered".
#
# Coverage: a canon entry is covered when some live pattern, read as a glob
# in which `*` matches any run of characters (GitHub's own wildcard) and
# everything else is literal and case-sensitive, matches it. So a live
# `metadatastician/*` covers `metadatastician/standards/.github/workflows/*@*`.
# Case is deliberately strict: canon lists both `Swatinem/` and `swatinem/`
# spellings, and over-reporting only leads to a harmless union-widen.
#
# USAGE
#   bash scripts/live-allowlist-census.sh [options]
#   --owner <login>      owner to census (repeatable; default hyperpolymath)
#   --repos-file <file>  census exactly these owner/repo lines (skips listing)
#   --canon <json>       canon (default config/settings/actions-allowlist.json)
#   --out <dir>          output dir (default out/live-allowlist-census)
#   --delay <seconds>    pause between API calls (default 0.3; the /actions/*
#                        endpoints have a hidden quota, so do not set to 0)
#
# ENVIRONMENT
#   GH_BIN   gh executable (default gh); the caller's own `gh auth login`
#            must be a repo admin. Tests point this at a stub.
#
# OUTPUT (under --out)
#   census.jsonl   one I-JSON/JCS-style object per repo (sorted keys, no
#                  insignificant whitespace), ordered by repo
#   summary.json   counts with denominators, canon sha256, UNKNOWN list
#   Then run scripts/classify-allowlist-census.sh on census.jsonl.
#
# EXIT  0 every repo read   1 usage/env error   2 INCOMPLETE (any unknown)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CANON="$HERE/../config/settings/actions-allowlist.json"
OUT="out/live-allowlist-census"
DELAY=0.3
OWNERS=()
REPOS_FILE=""
GH="${GH_BIN:-gh}"

die() { echo "live-allowlist-census: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --owner)      OWNERS+=("${2:?}"); shift 2 ;;
    --repos-file) REPOS_FILE="${2:?}"; shift 2 ;;
    --canon)      CANON="${2:?}"; shift 2 ;;
    --out)        OUT="${2:?}"; shift 2 ;;
    --delay)      DELAY="${2:?}"; shift 2 ;;
    -h|--help)    sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *)            die "unknown argument: $1" ;;
  esac
done
[ ${#OWNERS[@]} -gt 0 ] || OWNERS=(hyperpolymath)
command -v jq >/dev/null || die "jq is required"
command -v "$GH" >/dev/null || die "gh not found: $GH"
[ -f "$CANON" ] || die "canon not found: $CANON"
jq -e '(.patterns_allowed | type == "array" and length > 0 and all(type == "string" and length > 0))' \
  "$CANON" >/dev/null 2>&1 || die "canon is not a valid allowlist: $CANON"

mkdir -p "$OUT"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
CANON_ENTRIES="$(jq -c '.patterns_allowed | unique' "$CANON")"
CANON_SHA="$(jq -cS '{github_owned_allowed, verified_allowed, patterns_allowed}' "$CANON" | sha256sum | cut -d' ' -f1)"

pause() { [ "$DELAY" = 0 ] || sleep "$DELAY"; }

# GET helper: body to stdout on success; on failure returns 1 and leaves the HTTP
# code (000 if none parsed) in $WORK/code (a file: callers run it in a subshell).
code() { cat "$WORK/code" 2>/dev/null || echo 000; }
get() {
  local err rc=0 body c
  err="$WORK/err"
  body="$("$GH" api "$1" 2>"$err")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    c="$(grep -Eo "HTTP [0-9]{3}" "$err" | head -1 | cut -d" " -f2 || true)"
    printf "%s" "${c:-000}" > "$WORK/code"
    return 1
  fi
  printf '%s' "$body"
}

# ---- 1. which repositories (live, non-archived, canonical full_name) --------
list_pages() { # endpoint-with-query -> repo lines on stdout; dies on failure
  local ep="$1" page=1 body n
  while :; do
    body="$(get "$ep&per_page=100&page=$page")" || die "listing $ep page $page failed (HTTP $(code)); census not started"
    jq -e 'type == "array"' <<<"$body" >/dev/null 2>&1 || die "listing $ep page $page: not an array"
    n="$(jq 'length' <<<"$body")"
    jq -r '.[] | select((.archived // false) | not) | select((.disabled // false) | not)
           | [.full_name, (.private // false), (.fork // false), .owner.login] | @tsv' <<<"$body"
    [ "$n" -eq 100 ] || break
    page=$((page + 1)); pause
  done
}

: > "$WORK/list.tsv"
if [ -n "$REPOS_FILE" ]; then
  [ -f "$REPOS_FILE" ] || die "--repos-file not found: $REPOS_FILE"
  { grep -Ev '^\s*(#|$)' "$REPOS_FILE" || true; } | awk '{print $1 "\tnull\tnull\t"}' >> "$WORK/list.tsv"
else
  me=""
  me_body="$(get user 2>/dev/null)" && me="$(jq -r '.login // ""' <<<"$me_body")" || true
  for o in "${OWNERS[@]}"; do
    info="$(get "users/$o")" || die "cannot look up owner $o (HTTP $(code))"
    typ="$(jq -r '.type // ""' <<<"$info")"
    if [ "$typ" = Organization ]; then
      list_pages "orgs/$o/repos?type=all"
    elif [ "${me,,}" = "${o,,}" ]; then
      list_pages "user/repos?affiliation=owner&visibility=all" | awk -F'\t' -v o="${o,,}" 'tolower($4)==o'
    else
      echo "live-allowlist-census: NOTE $o is not the authenticated user: only public repos are listed" >&2
      list_pages "users/$o/repos?type=owner"
    fi >> "$WORK/list.tsv"
  done
fi
sort -t$'\t' -k1,1f -u "$WORK/list.tsv" -o "$WORK/list.tsv"
[ -s "$WORK/list.tsv" ] || die "no repositories found"

# ---- 2. per-repo live read --------------------------------------------------
row_unknown() { # repo fork private stage code [raw-value]
  jq -cnS --arg r "$1" --argjson f "$2" --argjson p "$3" --arg s "$4" --arg c "$5" --arg raw "${6:-}" \
    '{repo:$r, fork:$f, private:$p, status:"unknown", failed_stage:$s, http_status:$c}
     + (if $raw == "" then {} else {raw_value:$raw} end)'
}

: > "$OUT/census.jsonl.tmp"
while IFS=$'\t' read -r repo priv fork _; do
  [ -n "$repo" ] || continue
  pause
  if ! perm="$(get "repos/$repo/actions/permissions")"; then
    row_unknown "$repo" "$fork" "$priv" permissions "$(code)" >> "$OUT/census.jsonl.tmp"; continue
  fi
  # Only the documented postures are accepted; anything else is UNKNOWN with the raw value.
  if ! jq -e 'type=="object" and ((.enabled|type)=="boolean" or .enabled==null) and (.enabled==false or (.allowed_actions|IN("all","local_only","selected")))' <<<"$perm" >/dev/null 2>&1; then
    raw="$(jq -rc '(.allowed_actions // .) | tostring | .[0:200]' <<<"$perm" 2>/dev/null || echo unparseable)"
    row_unknown "$repo" "$fork" "$priv" permissions_shape 200 "${raw:-empty}" >> "$OUT/census.jsonl.tmp"; continue
  fi
  posture="$(jq -r 'if .enabled == false then "disabled" else .allowed_actions end' <<<"$perm")"
  sha="$(jq -c 'if (.sha_pinning_required|type)=="boolean" then .sha_pinning_required else null end' <<<"$perm")"
  if [ "$posture" != selected ]; then
    jq -cnS --arg r "$repo" --argjson f "$fork" --argjson p "$priv" --arg po "$posture" --argjson sha "$sha" \
      '{repo:$r, fork:$f, private:$p, status:"not_selected", posture:$po, sha_pinning_required:$sha,
        github_owned_allowed:null, verified_allowed:null, patterns_count:null, missing_canon:[]}' \
      >> "$OUT/census.jsonl.tmp"
    continue
  fi
  pause
  if ! sel="$(get "repos/$repo/actions/permissions/selected-actions")"; then
    row_unknown "$repo" "$fork" "$priv" selected_actions "$(code)" >> "$OUT/census.jsonl.tmp"; continue
  fi
  if ! jq -e 'type=="object" and (.github_owned_allowed|type)=="boolean" and (.verified_allowed|type)=="boolean"
              and (.patterns_allowed|type)=="array" and (.patterns_allowed|all(type=="string"))' <<<"$sel" >/dev/null 2>&1; then
    row_unknown "$repo" "$fork" "$priv" selected_actions_shape 200 >> "$OUT/census.jsonl.tmp"; continue
  fi
  jq -cS --arg r "$repo" --argjson f "$fork" --argjson p "$priv" --argjson sha "$sha" --argjson canon "$CANON_ENTRIES" '
    def rx: "^" + (split("*") | map(gsub("(?<c>[^A-Za-z0-9_@/-])"; "\\\(.c)")) | join(".*")) + "$";
    . as $s
    | ($s.patterns_allowed | map(rx)) as $res
    | [ $canon[] | select(. as $c | ($res | any(. as $re | $c | test($re))) | not) ] as $missing
    | {repo:$r, fork:$f, private:$p, status:(if ($missing|length)>0 then "drift" else "covered" end),
       posture:"selected", sha_pinning_required:$sha,
       github_owned_allowed:$s.github_owned_allowed, verified_allowed:$s.verified_allowed,
       patterns_count:($s.patterns_allowed|length), missing_canon:$missing}' <<<"$sel" >> "$OUT/census.jsonl.tmp"
done < "$WORK/list.tsv"

sort "$OUT/census.jsonl.tmp" > "$OUT/census.jsonl"; rm -f "$OUT/census.jsonl.tmp"

# ---- 3. summary (counts with denominator, never percentages) ----------------
jq -cS -s --arg sha "$CANON_SHA" --argjson n "$(jq 'length' <<<"$CANON_ENTRIES")" '
  def c(f): map(select(f)) | length;
  { schema: "live-allowlist-census/1", canon_sha256: $sha, canon_entries: $n, repos_total: length,
    covered: c(.status=="covered"), drift: c(.status=="drift"),
    not_selected: c(.status=="not_selected"), unknown: c(.status=="unknown"),
    unknown_repos: [ .[] | select(.status=="unknown") | {repo, failed_stage, http_status} ],
    verdict: (if c(.status=="unknown") > 0 then "INCOMPLETE" else "COMPLETE" end) }' \
  "$OUT/census.jsonl" > "$OUT/summary.json"

jq -r '"live allowlist census \(.verdict): \(.repos_total) repos; covered \(.covered), drift \(.drift), not_selected \(.not_selected), unknown \(.unknown)"' "$OUT/summary.json"
echo "wrote $OUT/census.jsonl and $OUT/summary.json; next: bash scripts/classify-allowlist-census.sh $OUT/census.jsonl"
[ "$(jq -r '.unknown' "$OUT/summary.json")" -eq 0 ] || exit 2
