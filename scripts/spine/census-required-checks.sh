#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# spine/census-required-checks.sh -- live, READ-ONLY census of which repositories
# have REQUIRED CHECKS in force on their default branch. A merge queue only waits
# for required checks, so a repo with none is not gated whatever else it has.
#
# Only HTTP GETs through `gh api`. It never writes to any repository.
# Usage: census-required-checks.sh REPO_LIST OUT_JSONL OUT_TSV
#   REPO_LIST  one owner/repo per line (first tab-separated field; '#' lines ignored)
# Env:
#   GH_BIN            gh binary (default gh; tests substitute a fixture shim)
#   RC_CACHE          cache dir (default ${TMPDIR:-/tmp}/spine-required-checks). Raw GET
#                     captures are cached, so a killed run RESUMES and a rerun repeats
#                     no request it already holds. Only 200 and 404 are cached; a 403
#                     or a transport error is retried next run.
#   RC_REFRESH=1      ignore the cache
#   RC_PACE           seconds between GETs (default 0.4)
#   RC_MIN_REMAINING  stop and mark the rest UNKNOWN below this many core requests
#                     left (default 300)
# FAIL CLOSED: anything unreadable is class UNKNOWN with its status codes. Never a
# guessed class. Identity is CANONICAL: GET repos/{old} answers 200 with the NEW
# full_name, so rows are keyed on the full_name the API returns.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH="${GH_BIN:-gh}"
CACHE="${RC_CACHE:-${TMPDIR:-/tmp}/spine-required-checks}"
PACE="${RC_PACE:-0.4}"
MINREM="${RC_MIN_REMAINING:-300}"
LIST="${1:?repo list}"; OUTJ="${2:?out jsonl}"; OUTT="${3:?out tsv}"
command -v jq >/dev/null || { echo "census-required-checks: jq is required" >&2; exit 2; }
mkdir -p "$CACHE" || exit 2

# fetch PATH CACHEFILE : leaves {"status":<n|"ERR">,"body":<json|null>} in CACHEFILE
fetch() {
  local path="$1" out="$2" raw st body
  if [ -s "$out" ] && [ -z "${RC_REFRESH:-}" ]; then return 0; fi
  rm -f "$out" "$out.last"    # about to re-read: an older capture must never answer for this run
  raw=$("$GH" api -i "$path" 2>/dev/null) || true
  st=$(printf '%s' "$raw" | head -n1 | awk '{print $2}')
  [[ "$st" =~ ^[0-9]{3}$ ]] || st=ERR
  body=$(printf '%s' "$raw" | tr -d '\r' | awk 'f{print} /^$/{f=1}')
  if [ -z "$body" ] || ! printf '%s' "$body" | jq -e . >/dev/null 2>&1; then
    body=null
    if [ "$st" = 200 ]; then st=BADBODY; fi    # a 200 we cannot parse is unreadable, not "no rules"
  fi
  mkdir -p "$(dirname "$out")"
  jq -nc --arg st "$st" --argjson b "$body" '{status:$st,body:$b}' > "$out.tmp" || return 1
  if [ "$st" = 200 ] || [ "$st" = 404 ]; then mv "$out.tmp" "$out"; else cp "$out.tmp" "$out.last"; rm -f "$out.tmp"; fi
  sleep "$PACE"
}
# fetch_all PATH CACHEFILE : a list endpoint, every page (GitHub's default page is 30). Any page
# that is not a readable 200 list makes the whole read that page's status, and nothing is cached.
fetch_all() {
  local path="$1" out="$2" sep page=1 all='[]' one st len
  if [ -s "$out" ] && [ -z "${RC_REFRESH:-}" ]; then return 0; fi
  rm -f "$out" "$out.last"
  case "$path" in *\?*) sep='&';; *) sep='?';; esac
  while :; do
    fetch "$path${sep}per_page=100&page=$page" "$out.page"
    one=$(cap "$out.page"); rm -f "$out.page" "$out.page.last"
    st=$(jq -r .status <<<"$one")
    len=$(jq 'if (.body|type)=="array" then (.body|length) else -1 end' <<<"$one")
    if [ "$st" = 200 ] && [ "$len" -lt 0 ]; then st=BADBODY; fi
    if [ "$st" != 200 ]; then
      mkdir -p "$(dirname "$out")"; jq -nc --arg st "$st" '{status:$st,body:null}' > "$out.last"; return 0
    fi
    all=$(jq -c --argjson p "$(jq -c .body <<<"$one")" '. + $p' <<<"$all")
    [ "$len" -lt 100 ] && break
    page=$((page+1))
    if [ "$page" -gt 50 ]; then jq -nc '{status:"TOOMANY",body:null}' > "$out.last"; return 0; fi
  done
  mkdir -p "$(dirname "$out")"; jq -nc --argjson b "$all" '{status:"200",body:$b}' > "$out"
}
# got FILE : print the capture (a missing file means this run's fetch was not cached)
cap() { if [ -s "$1" ]; then cat "$1"; elif [ -s "$1.last" ]; then cat "$1.last"; else echo '{"status":"ERR","body":null}'; fi; }

: > "$OUTJ"; : > "$OUTT"
printf 'repo\tclass\trequired_contexts\tci_gate\tmerge_queue\tadmin_bypass\tdetail\trequested\n' > "$OUTT"
emit() { # RECORD_JSON REQUESTED_SLUG
  printf '%s\n' "$1" | jq -cS . >> "$OUTJ"
  local row
  row=$(printf '%s\n' "$1" | jq -r --arg req "$2" '[ .repo, (if .class=="UNKNOWN" then "UNKNOWN["+.error+"]" else .class end),
      (if (.required_contexts|length)>0 then (.required_contexts|join(",")) else "-" end),
      (if .ci_gate==null then "-" elif .ci_gate then "Y" else "N" end),
      (if .merge_queue==null then "-" elif .merge_queue then "Y" else "N" end),
      (if .admin_bypass==null then "-" elif .admin_bypass=="unknown" then "?" elif .admin_bypass then "Y" else "N" end),
      ( if .class=="UNKNOWN" then "unreadable" else
        ((((.required_checks_rulesets//[])|map("rs"+(.id|tostring))) + ((.dormant_rulesets//[])|map("dormant-rs"+((.id|tostring)+"/"+.enforcement))) + (if .classic_protection then ["classic"] else [] end))|if length>0 then join(",") else "-" end) end), $req ] | @tsv') || { echo "census-required-checks: row render failed for $(jq -r .repo <<<"$1")" >&2; exit 3; }
  printf '%s\n' "$row" >> "$OUTT"
}
unknown() { # REPO REASON  (a row for a repo we could not or did not read)
  emit "$(jq -nc --arg r "$1" --arg e "$2" '{repo:$r,default_branch:null,class:"UNKNOWN",required_contexts:[],ci_gate:null,merge_queue:null,admin_bypass:null,error:$e}')" "$1"
}

# Org rulesets, once per owner (read-only; a 403 is recorded, not worked around).
ORGS=$(grep -v '^#' "$LIST" | cut -f1 | awk -F/ 'NF==2{print $1}' | sort -u)
ORGOUT="${OUTJ%.jsonl}.org-rulesets.json"
{ for o in $ORGS; do
    fetch_all "orgs/$o/rulesets" "$CACHE/_org/$o.list.json"
    jq -c --arg o "$o" '{org:$o,status:.status,rulesets:((.body//[])|if type=="array" then map({id,name,enforcement,target}) else [] end)}' <<<"$(cap "$CACHE/_org/$o.list.json")"
  done; } | jq -cS . > "$ORGOUT"

n=0; stop=""
while IFS= read -r line; do
  slug="${line%%$'\t'*}"; case "$slug" in ''|'#'*|owner/repo|repo) continue;; esac
  if [ -n "$stop" ]; then unknown "$slug" "rate-limit-guard"; continue; fi
  n=$((n+1))
  if [ $((n % 25)) -eq 1 ]; then
    rem=$("$GH" api rate_limit --jq .resources.core.remaining 2>/dev/null || true)
    if [[ "$rem" =~ ^[0-9]+$ ]] && [ "$rem" -lt "$MINREM" ]; then stop=1; unknown "$slug" "rate-limit-guard"; continue; fi
  fi
  d="$CACHE/$slug"
  fetch "repos/$slug" "$d/repo.json"
  R=$(cap "$d/repo.json")
  rst=$(jq -r .status <<<"$R")
  if [ "$rst" != 200 ]; then unknown "$slug" "repo=$rst"; continue; fi
  canon=$(jq -r .body.full_name <<<"$R"); br=$(jq -r .body.default_branch <<<"$R")
  [ "$(jq -r .body.archived <<<"$R")" = true ] && continue    # live non-archived population only
  d="$CACHE/$canon"
  if [ "$canon" != "$slug" ]; then mkdir -p "$d"; cp "$CACHE/$slug/repo.json" "$d/repo.json" 2>/dev/null || true; fi
  bq=$(jq -rn --arg b "$br" '$b|@uri')
  fetch_all "repos/$canon/rules/branches/$bq" "$d/rules.json"
  fetch_all "repos/$canon/rulesets?includes_parents=true" "$d/rulesets.json"
  fetch "repos/$canon/branches/$bq/protection" "$d/protection.json"
  RU=$(cap "$d/rules.json"); RS=$(cap "$d/rulesets.json"); PR=$(cap "$d/protection.json")
  # Ruleset DETAIL (bypass actors, rules) only for the rulesets that matter: the source
  # of an in-force required_status_checks/merge_queue rule, and every non-active branch ruleset.
  details='[]'
  if [ "$(jq -r .status <<<"$RS")" = 200 ] && [ "$(jq -r .status <<<"$RU")" = 200 ]; then
    ids=$( jq -rn --argjson ru "$RU" --argjson rs "$RS" '
        ([ $ru.body[]? | select(.type=="required_status_checks" or .type=="merge_queue") | .ruleset_id ]
         + [ $rs.body[]? | select(.target=="branch" and .enforcement!="active") | .id ]) | unique | .[]' )
    for id in $ids; do
      fetch "repos/$canon/rulesets/$id" "$d/ruleset-$id.json"
      one=$(cap "$d/ruleset-$id.json")
      if [ "$(jq -r .status <<<"$one")" = 200 ]; then details=$(jq -c --argjson o "$(jq .body <<<"$one")" '. + [$o]' <<<"$details")
      else RS=$(jq -c --arg st "$(jq -r .status <<<"$one")" '.status="detail="+$st' <<<"$RS"); fi
    done
  fi
  in=$(jq -nc --arg repo "$canon" --arg br "$br" --argjson ru "$RU" --argjson rs "$RS" --argjson pr "$PR" --argjson det "$details" \
        '{repo:$repo,default_branch:$br,
          status:{repo:"200",rules:$ru.status,rulesets:$rs.status,protection:$pr.status},
          rules:($ru.body//[]), rulesets:$det,
          protection:(if $pr.status=="200" then $pr.body else null end)}')
  emit "$(jq -c -f "$HERE/classify-required-checks.jq" <<<"$in")" "$slug"
done < "$LIST"
echo "census-required-checks: $(($(wc -l < "$OUTJ"))) rows -> $OUTJ" >&2
