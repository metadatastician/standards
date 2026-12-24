#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Proves run-shell-test-suite.sh CAN FAIL, and fails for the right reasons.
#
# This runner is the gate that makes every other test count. If it passed on
# zero discovered tests, or swallowed a failing test, every suite behind it
# would be green by construction. Each fixture tree below is built in a scratch
# directory, so this test never re-enters the real suite.
set -euo pipefail
REAL="$(cd "$(dirname "$0")/.." && pwd)/run-shell-test-suite.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
# The fixture trees below hold no dedicated test, and one heavy test of their own,
# so run a copy of the runner with those two lists replaced. The shipped HEAVY
# list is checked at the end of this file; the dedicated one is proved by
# run-shell-test-suite-dedicated-test.sh.
SCRIPT="$WORK/runner.sh"
awk '/^# BEGIN DEDICATED_TESTS$/ { print "DEDICATED_TESTS=()"; skip = 1; next }
     /^# BEGIN HEAVY_TESTS$/ { print "HEAVY_TESTS=(tests/test_apply_workflow_pins_remote.sh)"; skip = 1; next }
     /^# END (DEDICATED|HEAVY)_TESTS$/ { skip = 0; next }
     !skip' "$REAL" > "$SCRIPT"
grep -qx 'DEDICATED_TESTS=()' "$SCRIPT" || { echo "FATAL: could not empty DEDICATED_TESTS in the runner copy" >&2; exit 1; }
grep -qx 'HEAVY_TESTS=(tests/test_apply_workflow_pins_remote.sh)' "$SCRIPT" || { echo "FATAL: could not pin HEAVY_TESTS in the runner copy" >&2; exit 1; }

pass=0; fail=0
expect() { # expect <wanted-exit> <label>   (runs the suite with cwd = $WORK/t)
  local want="$1" label="$2" got=0
  (cd "$WORK/t" && SHELL_TEST_SHARD=all bash "$SCRIPT") >"$WORK/out" 2>&1 || got=$?
  if [ "$got" = "$want" ]; then pass=$((pass+1)); echo "  ok    $label"
  else fail=$((fail+1)); echo "  FAIL  $label (wanted exit $want, got $got)"; sed 's/^/        /' "$WORK/out"; fi
}
said() { # said <label> <fixed-string>   (asserts on the last run's output)
  if grep -qF -- "$2" "$WORK/out"; then pass=$((pass+1)); echo "  ok    $1"
  else fail=$((fail+1)); echo "  FAIL  $1 (output lacks: $2)"; fi
}
fresh() { rm -rf "$WORK/t"; mkdir -p "$WORK/t"; }
t_pass() { mkdir -p "$(dirname "$WORK/t/$1")"; printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/t/$1"; }
t_fail() { mkdir -p "$(dirname "$WORK/t/$1")"; printf '#!/usr/bin/env bash\nexit 3\n' > "$WORK/t/$1"; }

fresh
expect 1 "no test directories at all fails closed"
said "the zero-discovery failure says discovery is broken" "discovery is broken"

fresh; mkdir -p "$WORK/t/tests" "$WORK/t/scripts/tests"
expect 1 "empty test directories fail closed"

fresh; t_pass tests/a.sh
expect 0 "one passing test under tests/ passes"

fresh; t_pass scripts/tests/a.sh
expect 0 "one passing test under scripts/tests/ passes"

fresh; t_pass tests/a.sh; t_pass scripts/tests/b.sh
expect 0 "passing tests in both directories pass"
said "both directories are discovered" "Discovered 2 test file(s)."

fresh; t_pass tests/a.sh; t_fail scripts/tests/b.sh; t_pass scripts/tests/c.sh
expect 1 "one failing test among passing ones fails the run"
said "the failing test is named with its exit status" "scripts/tests/b.sh failed (exit 3)"
said "the failure count is reported" "1 of 3 test file(s) failed."

fresh; t_fail tests/a.sh; t_fail scripts/tests/b.sh
expect 1 "every test failing fails the run"
said "both failures are counted" "2 of 2 test file(s) failed."

fresh; t_pass tests/a.sh; printf 'exit 0\n' > "$WORK/t/tests/notes.txt"
expect 0 "non-.sh files are not run as tests"
said "only the .sh file is discovered" "Discovered 1 test file(s)."

# Sharding: light + heavy must equal all, and a stale heavy entry must fail.
shard_expect() { # shard_expect <shard> <wanted-exit> <label>
  local got=0
  (cd "$WORK/t" && SHELL_TEST_SHARD="$1" bash "$SCRIPT") >"$WORK/out" 2>&1 || got=$?
  if [ "$got" = "$2" ]; then pass=$((pass+1)); echo "  ok    $3"
  else fail=$((fail+1)); echo "  FAIL  $3 (wanted exit $2, got $got)"; sed 's/^/        /' "$WORK/out"; fi
}

fresh; t_pass tests/a.sh; t_pass tests/test_apply_workflow_pins_remote.sh
shard_expect light 0 "light shard runs the tests outside HEAVY_TESTS"
said "light shard leaves the heavy test out" "Shard 'light': 1 of 2"
if grep -qF "test_apply_workflow_pins_remote" "$WORK/out"; then fail=$((fail+1)); echo "  FAIL  light shard ran a heavy test"; else pass=$((pass+1)); echo "  ok    light shard ran no heavy test"; fi
shard_expect heavy 0 "heavy shard runs the heavy test"
said "heavy shard selects only the heavy test" "Shard 'heavy': 1 of 2"

fresh; t_pass tests/a.sh
shard_expect heavy 1 "a heavy entry that does not exist fails closed"
said "the stale entry is named" "does not exist"

fresh; t_pass tests/a.sh
shard_expect bogus 2 "an unknown shard is refused"

fresh; t_fail tests/test_apply_workflow_pins_remote.sh; t_pass tests/a.sh
shard_expect light 0 "a failing heavy test does not fail the light shard"
shard_expect heavy 1 "a failing heavy test fails the heavy shard"

# The shipped HEAVY_TESTS: every entry exists in this repository, none twice, and
# the shipped runner puts exactly those in heavy and none of them in light.
ROOT="$(cd "$(dirname "$REAL")/.." && pwd)"
mapfile -t heavy < <(sed -n '/^# BEGIN HEAVY_TESTS$/,/^# END HEAVY_TESTS$/p' "$REAL" | sed -n 's/^  \([^ ]*\.sh\)$/\1/p')
fresh; t_pass tests/a.sh
missing=0; for h in "${heavy[@]}"; do [ -f "$ROOT/$h" ] || missing=$((missing+1)); t_pass "$h"; done
check() { local label="$1"; shift; if "$@"; then pass=$((pass+1)); echo "  ok    $label"; else fail=$((fail+1)); echo "  FAIL  $label"; fi; }
check "the shipped heavy list is not empty" test "${#heavy[@]}" -gt 0
check "every shipped heavy entry exists" test "$missing" = 0
repeated="$(printf '%s\n' "${heavy[@]}" | sort | uniq -d)"
check "no shipped heavy entry is listed twice" test -z "$repeated"
awk '/^# BEGIN DEDICATED_TESTS$/ { print "DEDICATED_TESTS=()"; skip = 1; next }
     /^# END DEDICATED_TESTS$/ { skip = 0; next }
     !skip' "$REAL" > "$WORK/shipped-runner.sh"
SCRIPT="$WORK/shipped-runner.sh"
shard_expect heavy 0 "the shipped heavy shard runs"
said "heavy runs exactly the shipped entries" "Shard 'heavy': ${#heavy[@]} of $((${#heavy[@]} + 1))"
shard_expect light 0 "the shipped light shard runs"
said "light runs only what is not listed" "Shard 'light': 1 of $((${#heavy[@]} + 1))"

echo "PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
