#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Differential property test for the merge-queue `if:` evaluator in
# scripts/check-required-contexts.sh (if_expr_skips_merge_group): the real function
# is run over seeded random expressions and compared with an independent reference.
#
# Why this exists: three review rounds on standards#1833 each found a case the
# previous fix missed (an exclusion read as an alternative, an alternative read as
# an exclusion, an unknown negated to a definite skip). Example fixtures cannot end
# that pattern; a generator compared with an oracle can.
#
# Pieces (plain awk and bash, no other runtime):
#   mg-if-eval-gen.awk    seeded generator (same expressions under every awk)
#   mg-if-eval-ref.awk    the independent reference, from GitHub's grammar and
#                         Kleene's three-valued tables; also prints sub-terms to shrink
#   mg-if-eval-check.awk  the properties P1..P4 (read its header)
#
#   1. The real function must satisfy every property under each awk flavour that is
#      installed (gawk, mawk), at a fixed seed.
#   2. Each historical mutant in fixtures/mg-if-eval-mutants must be CAUGHT, so the
#      property is shown to be able to fail.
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

# extract_fn FILE OUT: the evaluator and its function, from the first of
# MG_EVAL_VERDICT= / MG_EVAL_AWK= / the function line, to the function's closing brace.
extract_fn() {
  awk '
    { line[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) if (line[i] == "if_expr_skips_merge_group() {") { fn = i; break }
      if (!fn) exit 1
      for (i = fn + 1; i <= NR; i++) if (line[i] == "}") { end = i; break }
      first = fn
      for (i = 1; i < fn; i++) if (line[i] == "MG_EVAL_VERDICT=\"\"" || index(line[i], "MG_EVAL_AWK=") == 1) { first = i; break }
      for (i = first; i <= end; i++) print line[i]
    }' "$1" >"$2"
}

# guard_batch FN_FILE FLAVOUR IN OUT: one "rc<TAB>verdict" per input line, from the
# real function run under the chosen awk flavour.
guard_batch() {
  mkdir -p "$tmp/shim-$2"; ln -sf "$(command -v "$2")" "$tmp/shim-$2/awk"
  PATH="$tmp/shim-$2:$PATH" bash -c '
    source "$1"
    while IFS= read -r l; do
      if_expr_skips_merge_group "$l"
      printf "%s\t%s\n" "$?" "${MG_EVAL_VERDICT:-NA}"
    done <"$2"' _ "$1" "$3" >"$4"
}

# analyze FN FLAVOUR TAGGED OUT: TAG X C RC VERDICT EXPRESSION for each TAG<TAB>EXPRESSION line.
analyze() {
  cut -f2- "$3" >"$tmp/exprs.txt"
  "$TOOL" -v MODE=eval -f "$T/mg-if-eval-ref.awk" "$tmp/exprs.txt" >"$tmp/ref.txt"
  guard_batch "$1" "$2" "$tmp/exprs.txt" "$tmp/guard.txt"
  paste "$tmp/ref.txt" "$tmp/guard.txt" >"$tmp/rg.txt"
  cut -f1 "$3" | paste - "$tmp/rg.txt" "$tmp/exprs.txt" >"$4"
}

# shrink FN FLAVOUR TAG EXPRESSION: greedy minimisation over sub-terms.
shrink() {
  local fn="$1" fl="$2" tag="$3" cur="$4" i cand first
  [ "$tag" = J ] && { printf '... && %s' "${cur##* && }"; return; }
  for i in $(seq 1 40); do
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
  extract_fn "$script" "$tmp/fn.sh" || { echo "no if_expr_skips_merge_group in $script"; return 1; }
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
        mn="$(shrink "$tmp/fn.sh" "$fl" "$tag" "$e")"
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
for m in "$MUTANTS"/*.fixture; do
  [ -f "$m" ] || continue
  total=$((total + 1)); name="$(basename "$m" .fixture)"
  if run_property "$m" "${flavours[0]}" 1500 "$SEED" "q"; then
    echo "FAIL mutant SURVIVED the property: $name"; fail=$((fail + 1))
  else
    caught=$((caught + 1)); echo "  caught  $name: $VIOLATIONS of 1500 expressions violate a property"
  fi
done
echo "mutants caught: $caught of $total"
[ "$total" -ge 3 ] || { echo "FAIL fewer than 3 mutant fixtures ($total)"; fail=$((fail + 1)); }

if [ "$fail" -eq 0 ]; then echo "mg-if-eval-property-test: ok"; exit 0; fi
echo "mg-if-eval-property-test: $fail failure(s)"; exit 1
