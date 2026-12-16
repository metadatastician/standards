#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Differential property test for the merge-queue `if:` evaluator in
# scripts/check-required-contexts.sh (if_expr_skips_merge_group), run against an
# independent reference (mg-if-eval-reference.mjs) over seeded random expressions.
#
# Why this exists: three review rounds on standards#1833 each found a case the
# previous fix missed (an exclusion read as an alternative, an alternative read
# as an exclusion, an unknown negated to a definite skip). Example fixtures
# cannot end that pattern; a generator compared with an oracle can.
#
#   1. The real function must satisfy every property under each awk flavour that
#      is installed (gawk, mawk), at a fixed seed.
#   2. Each historical mutant in fixtures/mg-if-eval-mutants must be CAUGHT, so
#      the property is shown to be able to fail.
#
# Counts and runtime are printed. Tunables: MG_PROPERTY_COUNT (default 3000),
# MG_PROPERTY_SEED (default 20261216).
# Exit: 0 all hold and every mutant is caught; 1 a property fails or a mutant
# survives; 2 cannot run (no bun, or no awk).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROP="$ROOT/scripts/tests/mg-if-eval-property.mjs"
SCRIPT="$ROOT/scripts/check-required-contexts.sh"
MUTANTS="$ROOT/scripts/tests/fixtures/mg-if-eval-mutants"
COUNT="${MG_PROPERTY_COUNT:-3000}"
SEED="${MG_PROPERTY_SEED:-20261216}"

command -v bun >/dev/null 2>&1 || { echo "bun is required (exit 2)"; exit 2; }

flavours=()
for a in gawk mawk; do command -v "$a" >/dev/null 2>&1 && flavours+=("$a"); done
[ "${#flavours[@]}" -gt 0 ] || { command -v awk >/dev/null 2>&1 && flavours=(awk); }
[ "${#flavours[@]}" -gt 0 ] || { echo "no awk installed (exit 2)"; exit 2; }

fail=0
echo "== the real function, N=$COUNT seed=$SEED, awk flavours: ${flavours[*]}"
for a in "${flavours[@]}"; do
  out="$(bun "$PROP" --script "$SCRIPT" --awk "$a" --seed "$SEED" --count "$COUNT" 2>&1)"; rc=$?
  echo "$out" | grep -E '^(N=|exact reference|guard stricter|PROPERTIES|VACUOUS)' | sed "s/^/  [$a] /"
  if [ "$rc" -ne 0 ]; then
    echo "FAIL [$a] a property does not hold:"; echo "$out" | sed 's/^/    /'; fail=$((fail+1))
  fi
done

echo "== mutants: each must be caught"
caught=0
for m in "$MUTANTS"/*.fixture; do
  name="$(basename "$m" .fixture)"
  out="$(bun "$PROP" --script "$m" --awk "${flavours[0]}" --seed "$SEED" --count 1500 --expect-fail 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ]; then
    caught=$((caught+1))
    echo "  caught  $name: $(echo "$out" | grep -E '^violations by property')"
  else
    echo "FAIL  mutant SURVIVED the property: $name"; echo "$out" | sed 's/^/    /'; fail=$((fail+1))
  fi
done
total="$(find "$MUTANTS" -name '*.fixture' | wc -l | tr -d ' ')"
[ "$total" -ge 3 ] || { echo "FAIL fewer than 3 mutant fixtures ($total)"; fail=$((fail+1)); }
echo "mutants caught: $caught of $total"

if [ "$fail" -eq 0 ]; then echo "mg-if-eval-property-test: ok"; exit 0; fi
echo "mg-if-eval-property-test: $fail failure(s)"; exit 1
