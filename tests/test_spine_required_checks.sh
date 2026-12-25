#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# test_spine_required_checks.sh -- the required-checks census behind ESTATE-BOARD.
#   A. classify-required-checks.jq: planted fixture cases, every class, including
#      403 / ERR / missing status which MUST give UNKNOWN (fail closed).
#   B. census-required-checks.sh against a fixture `gh` shim: canonical identity
#      (renamed repo), archived exclusion, 403 -> UNKNOWN, resume from cache,
#      rate-limit guard, read-only (only GET-shaped `gh api` calls, never a write).
#   C. board.sh end to end on a tiny fixture estate (RC_MODE=collect through the shim):
#      the new columns, headline counts with their denominator, and a bare UNKNOWN
#      never appearing as a cell.
# No network, no credentials. Fails closed: a missing tool is a failure, not a skip.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPINE="$ROOT/scripts/spine"
FIX="$ROOT/tests/fixtures/required-checks"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { printf '  PASS %s\n' "$*"; PASS=$((PASS+1)); }
bad() { printf '  FAIL %s\n' "$*"; FAIL=$((FAIL+1)); }
for tool in jq awk bash; do command -v "$tool" >/dev/null || { echo "FAIL: $tool not installed"; exit 1; }; done

echo "== A. classifier, planted cases"
n=0
while IFS= read -r line; do
  n=$((n+1))
  name=$(jq -r .name <<<"$line")
  got=$(jq -c .input <<<"$line" | jq -c -f "$SPINE/classify-required-checks.jq")
  if [ -z "$got" ]; then bad "$name -- classifier produced no output"; continue; fi
  # every key in "expect" must equal the produced key; error_contains is a substring test
  res=$(jq -n --argjson g "$got" --argjson e "$(jq -c .expect <<<"$line")" '
        [ $e | to_entries[] | select(.key!="error_contains")
              | select(($g[.key]) != .value) | "\(.key): want \(.value|tojson) got \($g[.key]|tojson)" ]
        + (if $e.error_contains then (if (($g.error//"")|contains($e.error_contains)) then [] else ["error: want substring \($e.error_contains) got \($g.error|tojson)"] end) else [] end)
        | join("; ")')
  res=${res#\"}; res=${res%\"}
  if [ -z "$res" ]; then ok "$name"; else bad "$name -- $res"; fi
done < "$FIX/classifier-cases.jsonl"
[ "$n" -ge 20 ] && ok "ran $n classifier cases" || bad "only $n classifier cases"
# every class is exercised by the planted set
for c in REQUIRED NONE-ENFORCED DISABLED-ONLY QUEUE-ON UNKNOWN; do
  jq -c .input "$FIX/classifier-cases.jsonl" | jq -c -f "$SPINE/classify-required-checks.jq" | jq -e --arg c "$c" 'select(.class==$c)' >/dev/null \
    && ok "class $c is exercised" || bad "class $c is never produced by the planted cases"
done

echo "== B. collector against a fixture gh"
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'SHIM'
#!/usr/bin/env bash
# fixture gh: GET-only; logs each path; answers from a tiny fake estate.
[ "$1" = api ] || { echo "shim: not an api call" >&2; exit 9; }
shift; inc=0; jqf=""; path=""
while [ $# -gt 0 ]; do case "$1" in -i) inc=1;; --jq) jqf="$2"; shift;; -X|--method|-f|-F|--field|--raw-field|--input) echo "WRITE-SHAPED: $*" >> "$SHIM_LOG"; exit 8;; *) path="$1";; esac; shift; done
echo "$path" >> "$SHIM_LOG"
if [ -n "${SHIM_FAIL:-}" ] && [ "$path" != rate_limit ]; then printf 'HTTP/2.0 %s X\r\n\r\n{"message":"no"}' "$SHIM_FAIL"; exit 1; fi
if [ -n "${SHIM_BODY:-}" ]; then case "$path" in repos/*/rules/*|repos/*/rulesets*) b="[{\"ty"; [ "$SHIM_BODY" = empty ] && b=""; printf 'HTTP/2.0 200 X\r\n\r\n%s' "$b"; exit 0;; esac; fi
resp() { printf 'HTTP/2.0 %s X\r\nContent-Type: application/json\r\n\r\n%s' "$1" "$2"; }
case "$path" in repos/t/ok/rulesets/1) if [ -n "${SHIM_DETAIL_FAIL:-}" ]; then resp "$SHIM_DETAIL_FAIL" "{}"; exit 1; fi;; esac
full="$path"; page=1; case "$full" in *"&page="*|*"?page="*) page=${full##*page=};; esac; path="${path%%\?*}"
if [ -n "${SHIM_PAGED:-}" ] && [ "$path" = repos/t/ok/rules/branches/main ]; then
  if [ "$page" = 1 ]; then printf 'HTTP/2.0 200 X\r\n\r\n%s' "$(jq -nc '[range(100)|{type:"deletion",ruleset_id:9}]')"; exit 0; fi
  if [ "$page" != 2 ]; then printf 'HTTP/2.0 200 X\r\n\r\n[]'; exit 0; fi
fi
if [ "$page" != 1 ] && [ "$page" != 2 ]; then printf 'HTTP/2.0 200 X\r\n\r\n[]'; exit 0; fi
case "$path" in
  rate_limit) printf '{"resources":{"core":{"remaining":%s}}}' "${SHIM_REMAINING:-5000}" | jq "${jqf:-.}"; exit 0;;
  orgs/t/rulesets) resp 403 '{"message":"not available"}'; exit 1;;
  repos/t/ok) resp 200 '{"full_name":"t/ok","default_branch":"main","archived":false}';;
  repos/t/ok/rules/branches/main) resp 200 '[{"type":"required_status_checks","ruleset_id":1,"parameters":{"required_status_checks":[{"context":"CI / gate"}]}}]';;
  repos/t/ok/rulesets/1) resp 200 '{"id":1,"name":"main","enforcement":"active","target":"branch","bypass_actors":[],"rules":[{"type":"required_status_checks"}]}';;
  repos/t/ok/rulesets*) resp 200 '[{"id":1,"name":"main","enforcement":"active","target":"branch","source_type":"Repository"}]';;
  repos/t/new) resp 200 '{"full_name":"t/new","default_branch":"trunk","archived":false}';;
  repos/t/old) resp 200 '{"full_name":"t/new","default_branch":"trunk","archived":false}';;
  repos/t/new/rules/branches/trunk) resp 200 '[]';;
  repos/t/new/rulesets*) resp 200 '[]';;
  repos/t/denied) resp 403 '{"message":"GitHub access to this repository is not enabled"}'; exit 1;;
  repos/t/blind) resp 200 '{"full_name":"t/blind","default_branch":"main","archived":false}';;
  repos/t/blind/rules/branches/main) resp 403 '{"message":"forbidden"}'; exit 1;;
  repos/t/blind/rulesets*) resp 200 '[]';;
  repos/t/arch) resp 200 '{"full_name":"t/arch","default_branch":"main","archived":true}';;
  repos/t/dormant) resp 200 '{"full_name":"t/dormant","default_branch":"main","archived":false}';;
  repos/t/dormant/rules/branches/main) resp 200 '[]';;
  repos/t/dormant/rulesets/7) resp 200 '{"id":7,"name":"Secret-Scan-Floor","enforcement":"disabled","target":"branch","bypass_actors":[],"rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"scan"}]}}]}';;
  repos/t/dormant/rulesets*) resp 200 '[{"id":7,"name":"Secret-Scan-Floor","enforcement":"disabled","target":"branch","source_type":"Repository"}]';;
  repos/*/branches/*/protection) resp 404 '{"message":"Branch not protected"}'; exit 1;;
  *) resp 404 '{"message":"shim: no such path"}'; exit 1;;
esac
SHIM
chmod +x "$T/bin/gh"
printf 'owner/repo\nt/ok\nt/old\nt/denied\nt/blind\nt/arch\nt/dormant\n' > "$T/list"
export GH_BIN="$T/bin/gh" SHIM_LOG="$T/calls.log" RC_PACE=0 RC_CACHE="$T/cache"
: > "$SHIM_LOG"
"$SPINE/census-required-checks.sh" "$T/list" "$T/o.jsonl" "$T/o.tsv" 2>/dev/null
cls() { jq -r --arg r "$1" 'select(.repo==$r)|.class' "$T/o.jsonl"; }
[ "$(cls t/ok)" = REQUIRED ] && ok "t/ok REQUIRED" || bad "t/ok = $(cls t/ok)"
[ "$(jq -r 'select(.repo=="t/ok")|.ci_gate' "$T/o.jsonl")" = true ] && ok "t/ok requires CI / gate" || bad "t/ok ci_gate"
[ "$(cls t/new)" = NONE-ENFORCED ] && ok "renamed t/old keyed as canonical t/new, NONE-ENFORCED" || bad "t/new = $(cls t/new)"
[ -z "$(cls t/old)" ] && ok "no phantom row under the stale slug t/old" || bad "phantom row t/old"
[ "$(cls t/denied)" = UNKNOWN ] && ok "t/denied (403) UNKNOWN" || bad "t/denied = $(cls t/denied)"
[ "$(jq -r 'select(.repo=="t/denied")|.error' "$T/o.jsonl")" = repo=403 ] && ok "t/denied carries repo=403" || bad "t/denied error"
[ "$(cls t/blind)" = UNKNOWN ] && ok "t/blind (rules 403) UNKNOWN, not guessed from empty rulesets" || bad "t/blind = $(cls t/blind)"
[ "$(cls t/dormant)" = DISABLED-ONLY ] && ok "t/dormant DISABLED-ONLY" || bad "t/dormant = $(cls t/dormant)"
[ -z "$(cls t/arch)" ] && ok "archived t/arch excluded" || bad "archived repo was classified"
[ "$(wc -l < "$T/o.jsonl")" -eq 5 ] && ok "5 rows for 6 inputs (1 archived excluded)" || bad "row count $(wc -l < "$T/o.jsonl")"
! grep -q WRITE-SHAPED "$SHIM_LOG" && ok "read-only: no write-shaped gh call" || bad "a write-shaped gh call was made"
awk -F'\t' 'NR>1 && NF!=8{bad=1} END{exit bad}' "$T/o.tsv" && ok "TSV has 8 tab columns on every row" || bad "TSV column count"
# canonical JSON: sorted keys, no whitespace (jq -cS), one record per line
jq -cS . "$T/o.jsonl" | cmp -s - "$T/o.jsonl" && ok "JSONL is canonical (sorted keys, compact)" || bad "JSONL not canonical"

# resume: a second run repeats no request the cache already holds (200/404 cached; 403 retried)
: > "$SHIM_LOG"
"$SPINE/census-required-checks.sh" "$T/list" "$T/o2.jsonl" "$T/o2.tsv" 2>/dev/null
cmp -s "$T/o.jsonl" "$T/o2.jsonl" && ok "resume: second run gives identical records" || bad "resume: records differ"
refetched=$(grep -c -E '^repos/t/(ok|new|dormant)' "$SHIM_LOG"); refetched=${refetched:-0}
[ "$refetched" -eq 0 ] && ok "resume: no cached 200/404 request repeated" || bad "resume: $refetched cached requests repeated"
grep -q '^repos/t/denied$' "$SHIM_LOG" && ok "resume: a 403 is retried, never cached as an answer" || bad "resume: 403 not retried"

# rate-limit guard: below the floor, the rest is UNKNOWN[rate-limit-guard], never classified
RC_CACHE="$T/cache2" SHIM_REMAINING=5 "$SPINE/census-required-checks.sh" "$T/list" "$T/o3.jsonl" "$T/o3.tsv" 2>/dev/null
[ "$(jq -r .class "$T/o3.jsonl" | sort -u)" = UNKNOWN ] && [ "$(jq -r .error "$T/o3.jsonl" | sort -u)" = rate-limit-guard ] \
  && ok "rate-limit guard: every row UNKNOWN rate-limit-guard" || bad "rate-limit guard did not fail closed"

echo "== C. board.sh end to end on a fixture estate"
R="$T/reports"; mkdir -p "$R"
pad="# fixture padding so the board.sh input gate (wc -c > 100) passes ----------------------------------------"
printf '%s\ncheckout_path\tremote\tcanonical\tstatus\n./t/ok\tt/ok\tt/ok\tOK\n./t/new\tt/old\tt/new\tRENAMED\n' "$pad" > "$R/2026-09-15-canonical-repo-join-key.tsv"
printf '%s\nowner/repo\tenabled\tallowed\tsha\tverified\tpatterns\nt/ok\ttrue\tselected\ttrue\ttrue\t92\nt/new\ttrue\tselected\ttrue\ttrue\t92\nt/denied\ttrue\tselected\ttrue\ttrue\t92\nt/dormant\ttrue\tselected\ttrue\ttrue\t92\n' "$pad" > "$R/2026-09-15-actions-posture-live.tsv"
printf '%s\nowner/repo\tenabled\tallowed\tsha\tverified\tpatterns\n' "$pad" > "$R/2026-09-15-actions-posture-supplement.tsv"
printf '%s\nrepo\tpath\tstatus\n./t/ok\tw.yml\tOK\n./t/new\tw.yml\tOK\n' "$pad" > "$R/2026-09-15-origin-head-workflow-soundness.tsv"
printf '%s\ncheckout_path\tpinned\tunpinned\n./t/ok\t1\t0\n./t/new\t1\t0\n' "$pad" > "$R/2026-09-15-origin-head-reusable-pin-state.tsv"
printf '%s\nremote_url\tfile\tref\n' "$pad" > "$R/2026-09-15-origin-head-unpinned-all-uses.tsv"
printf '%s\nclass\trepo\tpath\n' "$pad" > "$R/2026-09-15-no-sound-head-worktree-is-only-sound-copy.tsv"
printf '%s\nsignature\trepo\tpath\n' "$pad" > "$R/2026-09-15-origin-head-unsound-by-signature.tsv"
OUT="$T/out"; mkdir -p "$OUT"
REPORTS="$R" OUTDIR="$OUT" GEN_UTC=2026-12-24T00:00:00Z RC_CACHE="$T/cache3" "$SPINE/board.sh" >"$T/board.log" 2>&1 \
  && ok "board.sh ran" || { bad "board.sh failed: $(tail -3 "$T/board.log")"; }
if [ -e "$OUT/.machine_readable/estate-board.json" ]; then
  jq -e . "$OUT/.machine_readable/estate-board.json" >/dev/null && ok "board JSON parses" || bad "board JSON invalid"
  tot() { jq -r ".totals.$1" "$OUT/.machine_readable/estate-board.json"; }
  [ "$(tot required_checks_denominator)" = 4 ] && ok "denominator 4 (the board population)" || bad "denominator $(tot required_checks_denominator)"
  [ "$(tot required_checks_REQUIRED)" = 1 ] && ok "REQUIRED 1 (t/ok)" || bad "REQUIRED $(tot required_checks_REQUIRED)"
  [ "$(tot required_checks_NONE_ENFORCED)" = 1 ] && ok "NONE-ENFORCED 1 (t/new)" || bad "NONE-ENFORCED $(tot required_checks_NONE_ENFORCED)"
  [ "$(tot required_checks_DISABLED_ONLY)" = 1 ] && ok "DISABLED-ONLY 1 (t/dormant)" || bad "DISABLED-ONLY $(tot required_checks_DISABLED_ONLY)"
  [ "$(tot required_checks_UNKNOWN)" = 1 ] && ok "UNKNOWN 1 (t/denied)" || bad "UNKNOWN $(tot required_checks_UNKNOWN)"
  s=$(( $(tot required_checks_REQUIRED) + $(tot required_checks_NONE_ENFORCED) + $(tot required_checks_DISABLED_ONLY) + $(tot required_checks_QUEUE_ON) + $(tot required_checks_UNKNOWN) ))
  [ "$s" = 4 ] && ok "class counts sum to the denominator (4)" || bad "class counts sum to $s, not 4"
fi
TSVB="$OUT/.machine_readable/estate-board.tsv"
awk -F'\t' '$1~/^#/{next} NF!=20{bad=1} END{exit bad}' "$TSVB" && ok "board TSV has 20 columns on every row" || bad "board TSV column count"
awk -F'\t' '$1~/^#/||$1=="repo"{next} {for(i=1;i<=NF;i++) if($i=="UNKNOWN"){b=1}} END{exit b}' "$TSVB" && ok "no bare UNKNOWN cell on the board" || bad "bare UNKNOWN cell on the board"
grep -q 'UNKNOWN\[repo=403\]' "$TSVB" && ok "t/denied cell reads UNKNOWN[repo=403]" || bad "UNKNOWN reason missing"
grep -q '^== Required checks and the merge guard' "$OUT/docs/ESTATE-BOARD.adoc" && ok "ADOC has the required-checks section" || bad "ADOC section missing"
grep -q 'UNKNOWN 1\.' "$OUT/docs/ESTATE-BOARD.adoc" && ok "ADOC states counts with the denominator" || bad "ADOC counts line missing"


echo "== D. regressions (review findings on #1880)"
# stale cache must not outlive a failed refresh
printf 't/ok\n' > "$T/one"
RC_CACHE="$T/cache4" "$SPINE/census-required-checks.sh" "$T/one" "$T/r1.jsonl" "$T/r1.tsv" 2>/dev/null
RC_CACHE="$T/cache4" RC_REFRESH=1 SHIM_FAIL=403 "$SPINE/census-required-checks.sh" "$T/one" "$T/r2.jsonl" "$T/r2.tsv" 2>/dev/null
[ "$(jq -r .class "$T/r2.jsonl")" = UNKNOWN ] && ok "failed RC_REFRESH gives UNKNOWN, not the stale capture" || bad "stale capture reused: $(jq -r .class "$T/r2.jsonl")"
# a 200 whose body is truncated or empty is unreadable, and is not cached
for mode in truncated empty; do
  RC_CACHE="$T/cache5-$mode" SHIM_BODY=$mode "$SPINE/census-required-checks.sh" "$T/one" "$T/r3.jsonl" "$T/r3.tsv" 2>/dev/null
  [ "$(jq -r .class "$T/r3.jsonl")" = UNKNOWN ] && ok "200 with $mode policy body gives UNKNOWN" || bad "200 $mode body classed $(jq -r .class "$T/r3.jsonl")"
  RC_CACHE="$T/cache5-$mode" "$SPINE/census-required-checks.sh" "$T/one" "$T/r4.jsonl" "$T/r4.tsv" 2>/dev/null
  [ "$(jq -r .class "$T/r4.jsonl")" = REQUIRED ] && ok "the $mode response was not cached" || bad "$mode response was cached: $(jq -r .class "$T/r4.jsonl")"
done
# a repo renamed AFTER the posture census keeps its measurement on the board
sed 's#^t/new\t#t/old\t#' "$R/2026-09-15-actions-posture-live.tsv" > "$T/p.tsv" && cp "$T/p.tsv" "$R/2026-09-15-actions-posture-live.tsv"
OUT2="$T/out2"; mkdir -p "$OUT2"
REPORTS="$R" OUTDIR="$OUT2" RC_CACHE="$T/cache6" "$SPINE/board.sh" >/dev/null 2>&1
oldcell=$(awk -F'\t' '$1=="t/old"{print $16}' "$OUT2/.machine_readable/estate-board.tsv")
[ "$oldcell" = NONE-ENFORCED ] \
  && ok "renamed t/old keeps its measured class on the board" || bad "renamed repo lost: $oldcell"
RC_CACHE="$T/cache7" SHIM_PAGED=1 "$SPINE/census-required-checks.sh" "$T/one" "$T/r5.jsonl" "$T/r5.tsv" 2>/dev/null
[ "$(jq -r .class "$T/r5.jsonl")" = REQUIRED ] && ok "a required-checks rule on page 2 is found" || bad "page 2 ignored: $(jq -r .class "$T/r5.jsonl")"
# a refused ruleset detail reports the detail's status, not the list's
RC_CACHE="$T/cache8" SHIM_DETAIL_FAIL=403 "$SPINE/census-required-checks.sh" "$T/one" "$T/r6.jsonl" "$T/r6.tsv" 2>/dev/null
derr=$(jq -r .error "$T/r6.jsonl")
[ "$derr" = "rulesets=detail=403" ] && ok "a refused ruleset detail carries its own status" || bad "detail error reads $derr"
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
