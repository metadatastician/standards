#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Differential property test for the merge-queue `if:` classifier in
# scripts/check-required-contexts.sh (mg_if_classify, the SAFE grammar of
# docs/MERGE-QUEUE-IF-GRAMMAR.adoc): the real function is run over seeded random
# SAFE expressions and near misses and compared with an independent reference.
#
# Why this exists: nine review rounds on standards#1833 each found a case the
# previous fix missed. The grammar is now closed, so the test can be exact: inside
# SAFE the classifier must agree with the reference on every expression, and every
# near miss must come out UNSAFE (the guard's MQ-UNVERIFIED), never RUN or SKIP.
# Writing it already found one real bug (`!a == b` read as `!(a == b)`).
#
# Pieces (plain awk and bash, no other runtime):
#   mg-if-eval-gen.awk    seeded generator: SAFE expressions, near misses, repairs
#   mg-if-eval-ref.awk    the independent reference (text rewriting, not a parser);
#                         also prints shrink candidates
#   mg-if-eval-check.awk  the properties P1..P4 (read its header)
#
#   1. The real function must satisfy every property under each awk flavour that is
#      installed (gawk, mawk), at a fixed seed.
#   2. Each mutant must be CAUGHT, so the properties are shown able to fail: the
#      historical evaluators in fixtures/mg-if-eval-mutants (Codex rounds on #1833)
#      and mutations of the live classifier made on the fly (each checked to differ).
#   3. A violation is shrunk greedily to a minimal expression before it is printed.
#
# Usage: mg-if-eval-property-test.sh                      the full test (what CI runs)
#        mg-if-eval-property-test.sh --script FILE [--awk gawk|mawk] [--count N] [--seed N]
#                                                         one run, exit 1 on a violation
# Tunables: MG_PROPERTY_COUNT (default 3000), MG_PROPERTY_SEED (default 20261216).
# Exit: 0 all hold and every mutant is caught; 1 a property fails or a mutant
# survives; 2 cannot run (no awk).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$ROOT/scripts/tests"
SCRIPT="$ROOT/scripts/check-required-contexts.sh"
MUTANTS="$T/fixtures/mg-if-eval-mutants"
COUNT="${MG_PROPERTY_COUNT:-3000}"
SEED="${MG_PROPERTY_SEED:-20261216}"
DEPTH=4
ONE_SCRIPT=""; ONE_AWK=""

while [ $# -gt 0 ]; do
  case "$1" in
    --script) ONE_SCRIPT="$2"; shift 2 ;;
    --awk)    ONE_AWK="$2"; shift 2 ;;
    --count)  COUNT="$2"; shift 2 ;;
    --seed)   SEED="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

flavours=()
if [ -n "$ONE_AWK" ]; then flavours=("$ONE_AWK")
else
  for a in gawk mawk; do command -v "$a" >/dev/null 2>&1 && flavours+=("$a"); done
  [ "${#flavours[@]}" -gt 0 ] || { command -v awk >/dev/null 2>&1 && flavours=(awk); }
fi
[ "${#flavours[@]}" -gt 0 ] || { echo "no awk installed (exit 2)"; exit 2; }
for a in "${flavours[@]}"; do command -v "$a" >/dev/null 2>&1 || { echo "awk flavour not installed: $a"; exit 2; }; done
TOOL="${flavours[0]}"   # generator, reference and checker run here; the guard runs under each flavour

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

# extract_fn FILE OUT: the classifier (MG_IF_VERDICT=, MG_CLASS_AWK=, mg_if_classify)
# from the script, or the single function of a legacy mutant fixture.
extract_fn() {
  awk '
    { line[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (line[i] == "mg_if_classify() {") { fn = i; kind = "new"; break }
        if (line[i] == "if_expr_skips_merge_group() {") { fn = i; kind = "legacy"; break }
      }
      if (!fn) exit 1
      for (i = fn + 1; i <= NR; i++) if (line[i] == "}") { end = i; break }
      first = fn
      if (kind == "new") for (i = 1; i < fn; i++) if (line[i] == "MG_IF_VERDICT=\"\"") { first = i; break }
      for (i = first; i <= end; i++) print line[i]
    }' "$1" >"$2"
}

# guard_batch FN_FILE FLAVOUR IN OUT: one verdict (RUN | SKIP | UNSAFE) per input line,
# from the real function under the chosen awk. A legacy fixture answers by return code
# (0 = skip, 1 = runs) and never says UNSAFE.
guard_batch() {
  mkdir -p "$tmp/shim-$2"; ln -sf "$(command -v "$2")" "$tmp/shim-$2/awk"
  PATH="$tmp/shim-$2:$PATH" bash -c '
    source "$1"
    if declare -F mg_if_classify >/dev/null; then
      while IFS= read -r l; do mg_if_classify "$l"; printf "%s\n" "$MG_IF_VERDICT"; done <"$2"
    else
      while IFS= read -r l; do
        if if_expr_skips_merge_group "$l"; then echo SKIP; else echo RUN; fi
      done <"$2"
    fi' _ "$1" "$3" >"$4"
}

# analyze FN FLAVOUR TAGGED OUT: TAG X C RC VERDICT EXPRESSION for each TAG<TAB>EXPRESSION line.
analyze() {
  cut -f2- "$3" >"$tmp/exprs.txt"
  "$TOOL" -v MODE=eval -f "$T/mg-if-eval-ref.awk" "$tmp/exprs.txt" >"$tmp/ref.txt"
  guard_batch "$1" "$2" "$tmp/exprs.txt" "$tmp/guard.txt"
  cut -f1 "$3" | paste - "$tmp/ref.txt" "$tmp/guard.txt" "$tmp/exprs.txt" >"$4"
}

# shrink FN FLAVOUR TAG EXPRESSION: greedy minimisation over sub-terms.
shrink() {
  local fn="$1" fl="$2" tag="$3" cur="$4" cand first
  [ "$5" = P1 ] || { printf '%s' "$cur"; return; }   # only a disagreement shrinks to something meaningful
  for _ in $(seq 1 40); do
    printf '%s\n' "$cur" | "$TOOL" -v MODE=subs -f "$T/mg-if-eval-ref.awk" | sort -u |
      awk -v n="${#cur}" 'length($0) < n { print length($0) "\t" $0 }' | sort -n | cut -f2- >"$tmp/cands.txt"
    [ -s "$tmp/cands.txt" ] || break
    awk -v t="$tag" '{ print t "\t" $0 }' "$tmp/cands.txt" >"$tmp/cands-tagged.txt"
    analyze "$fn" "$fl" "$tmp/cands-tagged.txt" "$tmp/cands-rows.txt"
    first="$("$TOOL" -v REPORT=violations -f "$T/mg-if-eval-check.awk" "$tmp/cands-rows.txt" | head -1 | cut -f1)"
    [ -n "$first" ] || break
    cand="$(sed -n "${first}p" "$tmp/cands.txt")"
    cur="$cand"
  done
  printf '%s' "$cur"
}

# run_property SCRIPT FLAVOUR COUNT SEED QUIET: prints the counts; returns 0 when every
# property holds, 1 otherwise. VIOLATIONS is left set to the number of violating rows.
VIOLATIONS=0
run_property() {
  local script="$1" fl="$2" count="$3" seed="$4" quiet="$5" t0="$SECONDS" stats cls shown line c msg e tag mn
  extract_fn "$script" "$tmp/fn.sh" || { echo "no classifier in $script"; return 1; }
  "$TOOL" -v SEED="$seed" -v COUNT="$count" -v DEPTH="$DEPTH" -f "$T/mg-if-eval-gen.awk" >"$tmp/tagged.txt"
  analyze "$tmp/fn.sh" "$fl" "$tmp/tagged.txt" "$tmp/rows.txt"
  stats="$("$TOOL" -v REPORT=stats -f "$T/mg-if-eval-check.awk" "$tmp/rows.txt")"
  VIOLATIONS="$(sed -n 's/^violations=\([0-9]*\).*/\1/p' <<<"$stats")"
  if [ -z "$quiet" ]; then
    echo "  [$fl] seed=$seed depth=$DEPTH runtime=$((SECONDS - t0))s"
    sed 's/^/  /' <<<"$stats"
  fi
  if [ "${VIOLATIONS:-1}" -eq 0 ]; then
    if grep -q '^VACUOUS' <<<"$stats"; then echo "  VACUOUS: not every truth value was exercised"; return 1; fi
    return 0
  fi
  if [ -z "$quiet" ]; then
    echo "  first shrunk counterexamples per property (seed $seed):"
    "$TOOL" -v REPORT=violations -f "$T/mg-if-eval-check.awk" "$tmp/rows.txt" >"$tmp/viol.txt"
    for cls in P1 P2 P3 P4; do
      shown=0
      while IFS=$'\t' read -r line c msg e; do
        [ "$c" = "$cls" ] || continue
        [ "$shown" -lt 2 ] || break
        tag="$(sed -n "${line}p" "$tmp/tagged.txt" | cut -f1)"
        mn="$(shrink "$tmp/fn.sh" "$fl" "$tag" "$e" "$cls")"
        printf '    %s %s\n      minimal:  %s\n      original: %s\n' "$cls" "$msg" "$mn" "$e"
        shown=$((shown + 1))
      done <"$tmp/viol.txt"
    done
  fi
  return 1
}

# ---- one run, for working on the evaluator ----------------------------------
if [ -n "$ONE_SCRIPT" ]; then
  run_property "$ONE_SCRIPT" "${flavours[0]}" "$COUNT" "$SEED" "" && { echo "PROPERTIES HOLD"; exit 0; }
  exit 1
fi

# ---- the full test ------------------------------------------------------------
fail=0
echo "== the real function, N=$COUNT, awk flavours: ${flavours[*]}"
for a in "${flavours[@]}"; do
  if run_property "$SCRIPT" "$a" "$COUNT" "$SEED" ""; then echo "  [$a] PROPERTIES HOLD"
  else echo "FAIL [$a] a property does not hold"; fail=$((fail + 1)); fi
done

echo "== mutants: each must be caught"
caught=0; total=0
try_mutant() { # NAME FILE
  total=$((total + 1))
  if run_property "$2" "${flavours[0]}" 800 "$SEED" "q"; then
    echo "FAIL mutant SURVIVED the property: $1"; fail=$((fail + 1))
  else
    caught=$((caught + 1)); echo "  caught  $1: $VIOLATIONS of 800 expressions violate a property"
  fi
}
for m in "$MUTANTS"/*.fixture; do
  [ -f "$m" ] || continue
  try_mutant "$(basename "$m" .fixture)" "$m"
done
# Mutations of the live classifier. Each sed must change the file, or the mutant would
# be the original and "survive" for the wrong reason.
extract_fn "$SCRIPT" "$tmp/live.sh" || { echo "FAIL no classifier in $SCRIPT"; exit 1; }
mutate() { # NAME SED-EXPRESSION
  sed -e "$2" "$tmp/live.sh" >"$tmp/mut-$1.sh"
  if cmp -s "$tmp/live.sh" "$tmp/mut-$1.sh"; then echo "FAIL mutation $1 changed nothing (its pattern no longer matches the classifier)"; fail=$((fail + 1)); total=$((total + 1)); return; fi
  try_mutant "live-$1" "$tmp/mut-$1.sh"
}
mutate always-false       's/return (w == "W:always") ? 1 : 0/return (w == "W:always") ? 0 : 1/'
mutate not-no-negation    's/v = p_fac(); return v ? 0 : 1/v = p_fac(); return v/'
mutate neq-as-eq          's/return (op == "==") ? v : (v ? 0 : 1)/return v/'
mutate any-literal-true   's/(substr(tk\[pos + 2\], 3) == "merge_group") ? 1 : 0/1/'
mutate false-alt-rescues  's/if (strict(P\[k\]) \&\& RES)/if (strict(P[k]))/'
mutate quote-blind-split  "s/if (c == \"'\") { q = 1; piece = piece c; continue }//"
mutate not-binds-compare  's/if (tk\[pos\] == "W:github.event_name") { bad = 1; return 0 } //'
mutate cancelled-true     's/return (w == "W:always") ? 1 : 0/return 1/'
mutate unknown-is-run     's/^  print "UNSAFE"$/  print "RUN"/'
echo "mutants caught: $caught of $total"
[ "$total" -ge 12 ] || { echo "FAIL fewer than 12 mutants ($total)"; fail=$((fail + 1)); }

if [ "$fail" -eq 0 ]; then echo "mg-if-eval-property-test: ok"; exit 0; fi
echo "mg-if-eval-property-test: $fail failure(s)"; exit 1
