#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# launcher-currency-step-test.sh: the "Check launcher-standard currency" step
# of .github/workflows/governance-reusable.yml, run as GitHub runs it
# (standards#991, acceptance criteria 1 to 3).
#
# check-launcher-standard-currency-test.sh covers the gate. This covers the
# WRAPPER, which decides what blocks: `::warning::` cannot fail a job, so a
# comment saying "BLOCKS" proves nothing. The step body is extracted with yq,
# never copied, and run against the real gate over seeded trees.
#
# Proves: a retired file name fails the step; a version older than the oldest
# supported one fails it; a supported version that is not current warns and
# passes; a broken gate run (exit 2) fails; an unclassified failure fails; the
# canonical/expected header is printed on every run, a clean one included.
# Three mutants of the step (each blocking tier made a warning, the exit-2
# branch removed) must be caught, or the cases above prove nothing.
#
# The tiers are the owner's ruling of 2026-12-30 (standards#991).
# Run: bash scripts/tests/launcher-currency-step-test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WF="${WF:-$ROOT/.github/workflows/governance-reusable.yml}"
GATE="$ROOT/scripts/check-launcher-standard-currency.sh"
command -v yq >/dev/null || { echo "FAIL: yq (mikefarah v4) is required" >&2; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0 fail=0

STEP="$WORK/step.sh"
yq -e '.jobs[].steps[] | select(.name == "Check launcher-standard currency") | .run' "$WF" > "$STEP" \
  || { echo "FAIL: could not extract the step body from $WF" >&2; exit 1; }

# The retired name and the old version are assembled, never written as a claim:
# the gate scans this file too.
RETIRED="launcher-standard.a2""ml"
OLD="0.0.1"   # older than any minimum the standard can declare
CURRENT="$(sed -n 's/^CURRENT_VERSION="\(.*\)"$/\1/p' "$GATE")"
# The oldest supported version, unless the minimum has caught up with the
# current one; then any other version that is not older will do.
STALE="$(sed -n 's/^MINIMUM_VERSION="\(.*\)"$/\1/p' "$GATE")"
[ "$STALE" != "$CURRENT" ] || STALE="9999.0.0"
mkdir -p "$WORK/clean" "$WORK/retired" "$WORK/stale" "$WORK/unsupported"
echo "Compliant with launcher-standard_praxis.deed v$CURRENT" > "$WORK/clean/app.launcher"
echo "Compliant with $RETIRED v$CURRENT" > "$WORK/retired/app.launcher"
echo "Compliant with launcher-standard_praxis.deed v$STALE" > "$WORK/stale/app.launcher"
echo "Compliant with launcher-standard_praxis.deed v$OLD" > "$WORK/unsupported/app.launcher"
printf '#!/usr/bin/env bash\nexec bash "%s" "$@" --no-such-flag\n' "$GATE" > "$WORK/usage-gate.sh"
printf '#!/usr/bin/env bash\necho "Segmentation fault"; exit 139\n' > "$WORK/crash-gate.sh"

# run_step <tree> [gate] [step]: sets RC and OUT.
run_step() {
  local tmp; tmp="$(mktemp -d -p "$WORK")"
  cp "${2:-$GATE}" "$tmp/check-launcher-standard-currency.sh"
  RC=0
  OUT="$(cd "$WORK/$1" && RUNNER_TEMP="$tmp" bash -e "${3:-$STEP}" 2>&1)" || RC=$?
}
check() { # label zero|nonzero needle
  local got=zero; [ "$RC" -eq 0 ] || got=nonzero
  if [ "$got" = "$2" ] && grep -qF -- "$3" <<< "$OUT"; then echo "PASS: $1"; pass=$((pass + 1))
  else echo "FAIL: $1 (rc=$RC, want $2 and: $3)"; printf '%s\n' "$OUT" | sed 's/^/      | /'; fail=$((fail + 1)); fi
}
HEADER="expected=v$CURRENT"

run_step retired
check "AC1: a retired file name fails the step" nonzero "::error::This repository names the retired"
check "AC3: …with the header printed" nonzero "$HEADER"
run_step unsupported
check "a version older than the oldest supported one fails the step" nonzero "::error::This repository cites a launcher-standard version older"
check "AC3: …with the header printed" nonzero "$HEADER"
run_step stale
check "AC1: a supported version that is not current warns and passes" zero "::warning::This repository cites a launcher-standard version"
check "AC3: …with the header printed" zero "$HEADER"
run_step clean "$WORK/usage-gate.sh"
check "AC2: a bogus flag fails the step over a clean tree" nonzero "exited 2"
run_step clean "$WORK/crash-gate.sh"
check "an unclassified gate failure fails closed" nonzero "Failing closed"
run_step clean
check "AC3: a clean run passes and still says what it compared" zero "$HEADER"

# mutant <label> <sed program> <tree> <gate>: the changed step must pass where
# the real one fails, so the case above is what catches the change.
mutant() {
  local m="$WORK/mutant.sh"
  sed "$2" "$STEP" > "$m"
  if cmp -s "$STEP" "$m"; then echo "FAIL: mutant not applied: $1"; fail=$((fail + 1)); return; fi
  run_step "$3" "$4" "$m"
  if [ "$RC" -eq 0 ]; then echo "PASS: mutant would be caught: $1"; pass=$((pass + 1))
  else echo "FAIL: mutant still fails the step, so the case does not isolate it: $1 (rc=$RC)"; fail=$((fail + 1)); fi
}
# shellcheck disable=SC2016  # sed programs, matched against the step text
mutant "the retired tier only warns" '/"\$retired" -eq 1/,/^fi$/{s/::error::/::warning::/;s/exit 1/:/;}' retired "$GATE"
# shellcheck disable=SC2016
mutant "the unsupported tier only warns" '/"\$unsupported" -eq 1/,/^fi$/{s/::error::/::warning::/;s/exit 1/:/;}' unsupported "$GATE"
# shellcheck disable=SC2016
mutant "exit 2 is read as a clean pass" '/"\$rc" -eq 2/,/^fi$/{s/exit 1/exit 0/;}' clean "$WORK/usage-gate.sh"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
