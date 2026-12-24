#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Proves the DEDICATED_TESTS gate of scripts/run-shell-test-suite.sh fails
# closed (owner ruling 2026-12-01, standards#1726).
#
# A dedicated test needs a toolchain the self-test shards lack (the Agda
# trusted-base test needs Agda 2.6.4.3), so it runs only in the workflow its
# entry names. The gate must fail when the test file is gone, when that
# workflow no longer runs it, and when a test sits in a subdirectory of
# scripts/tests/ without an entry; `light` and `heavy` must leave dedicated
# tests out and `all` must run them.
#
# Each control runs a copy of the runner whose DEDICATED_TESTS block is
# replaced by a fixture list, in a scratch tree. The last control runs the
# real, unmodified runner against copies of the real workflows, so the
# shipped list is checked too.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/run-shell-test-suite.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
RUNNER="$WORK/runner.sh"

pass=0; fail=0
ok() { pass=$((pass+1)); echo "  ok    $1"; }
bad() { fail=$((fail+1)); echo "  FAIL  $1"; }

# make_runner <entry>...: the runner with DEDICATED_TESTS set to the entries.
make_runner() {
  local begin end
  begin=$(grep -c '^# BEGIN DEDICATED_TESTS$' "$SCRIPT" || true)
  end=$(grep -c '^# END DEDICATED_TESTS$' "$SCRIPT" || true)
  if [ "$begin" != 1 ] || [ "$end" != 1 ]; then
    echo "FATAL: the runner lacks exactly one BEGIN/END DEDICATED_TESTS marker pair" >&2
    exit 1
  fi
  {
    # One fixed heavy entry, whatever the shipped HEAVY_TESTS holds.
    awk '/^# BEGIN HEAVY_TESTS$/ { print "HEAVY_TESTS=(tests/test_apply_workflow_pins_remote.sh)"; skip = 1; next }
         /^# END HEAVY_TESTS$/ { skip = 0; next }
         !skip' "$SCRIPT" | sed -n '1,/^# BEGIN DEDICATED_TESTS$/p'
    echo "DEDICATED_TESTS=("
    local e
    for e in "$@"; do printf '  %s\n' "$e"; done
    echo ")"
    sed -n '/^# END DEDICATED_TESTS$/,$p' "$SCRIPT"
  } > "$RUNNER"
}

run() { # run <shard> <wanted-exit> <label> [runner]
  local got=0 runner="${4:-$RUNNER}"
  (cd "$WORK/t" && SHELL_TEST_SHARD="$1" bash "$runner") >"$WORK/out" 2>&1 || got=$?
  if [ "$got" = "$2" ]; then ok "$3"
  else bad "$3 (wanted exit $2, got $got)"; sed 's/^/        /' "$WORK/out"; fi
}
said() { if grep -qF -- "$2" "$WORK/out"; then ok "$1"; else bad "$1 (output lacks: $2)"; fi; }
unsaid() { if grep -qF -- "$2" "$WORK/out"; then bad "$1 (output has: $2)"; else ok "$1"; fi; }
every_shard() { # every_shard <wanted-exit> <label> <fixed-string>
  local s
  for s in light heavy all; do
    run "$s" "$1" "$2 ($s)"
    said "the $s failure says why" "$3"
  done
}

fresh() { rm -rf "$WORK/t"; mkdir -p "$WORK/t/tests" "$WORK/t/.github/workflows"; }
t_pass() { mkdir -p "$(dirname "$WORK/t/$1")"; printf '#!/usr/bin/env bash\necho RAN %s\nexit 0\n' "$1" > "$WORK/t/$1"; }
t_fail() { mkdir -p "$(dirname "$WORK/t/$1")"; printf '#!/usr/bin/env bash\necho RAN %s\nexit 3\n' "$1" > "$WORK/t/$1"; }
wf() { cat > "$WORK/t/.github/workflows/$1"; }

D=scripts/tests/agda/prover-test.sh
E="$D=.github/workflows/prover.yml"
base() { # a light test, a heavy test, the dedicated test and its workflow
  fresh
  t_pass tests/a.sh
  t_pass tests/test_apply_workflow_pins_remote.sh
  wf prover.yml <<YML
on:
  pull_request:
    paths:
      - '$D'
jobs:
  prover:
    runs-on: ubuntu-24.04
    steps:
      - name: The dedicated test
        run: bash $D
YML
}

make_runner "$E"

echo "== positive controls"
base; t_fail "$D"
run light 0 "light passes and leaves the dedicated test out (it would fail)"
unsaid "light never runs the dedicated test" "RAN $D"
said "light names the dedicated test and its workflow" "Dedicated, not in this shard: $D (run by .github/workflows/prover.yml)"
run heavy 0 "heavy leaves the dedicated test out"
unsaid "heavy never runs the dedicated test" "RAN $D"
run all 1 "all runs the dedicated test, so a missing prover fails loudly"
said "all names the failing dedicated test" "$D failed (exit 3)"

base; t_pass "$D"
run all 0 "all passes when the dedicated test passes"
said "all ran the dedicated test" "RAN $D"
said "all counts the dedicated test" "Discovered 3 test file(s)."

base; t_pass "$D"
wf prover.yml <<YML
jobs:
  prover:
    steps:
      - name: Block scalar
        run: |
          set -euo pipefail
          cargo test --offline
          bash $D
YML
run light 0 "a run: | block that invokes the test counts"

base; t_pass "$D"
wf prover.yml <<YML
jobs:
  prover:
    steps:
      - run: ./$D --verbose
YML
run light 0 "a - run: ./<path> step counts"

base; t_pass "$D"; t_pass scripts/tests/fixtures/sample/nested-test.sh
run light 0 "a *-test.sh under scripts/tests/fixtures/ is not a test"

base; t_pass "$D"; t_pass scripts/tests/agda/helper.sh
run light 0 "a non-*-test.sh helper in a subdirectory is not a test"

echo "== negative controls: the test file is gone"
base
every_shard 1 "a missing dedicated test file fails" "DEDICATED_TESTS names $D, which does not exist"

echo "== negative controls: the workflow no longer runs it"
base; t_pass "$D"; rm "$WORK/t/.github/workflows/prover.yml"
every_shard 1 "a missing workflow fails" "but .github/workflows/prover.yml does not exist"

base; t_pass "$D"
wf prover.yml <<YML
on:
  pull_request:
    paths:
      - '$D'
jobs:
  prover:
    steps:
      # run: bash $D
      - name: The test was dropped; $D is only named
        run: echo skipped
YML
every_shard 1 "a workflow that only names the path (paths:, comment, name:) fails" "no run: in .github/workflows/prover.yml invokes it"

base; t_pass "$D"
wf prover.yml <<YML
jobs:
  prover:
    steps:
      - run: |
          # bash $D
          echo skipped
YML
run light 1 "a commented-out line inside a run: block does not count"

base; t_pass "$D"
wf prover.yml <<YML
jobs:
  prover:
    steps:
      - run: bash $D.bak
      - run: bash x$D
      - run: echo "$D"x
YML
run light 1 "a longer path that merely contains the test path does not count"

base; t_pass "$D"
wf prover.yml <<YML
jobs:
  prover:
    steps:
      - run: |
          echo start
      - name: after the block
        env:
          NOTE: bash $D
YML
run light 1 "text after a run: block ends does not count"

echo "== negative controls: an unlisted subdirectory test"
make_runner
base; t_pass "$D"
every_shard 1 "an unlisted *-test.sh in a subdirectory fails" "$D is in a subdirectory of scripts/tests/"

make_runner "$E"
base; t_pass "$D"; t_pass scripts/tests/rust/other-test.sh
run light 1 "a second, unlisted subdirectory test fails beside a listed one"
said "the unlisted test is named" "scripts/tests/rust/other-test.sh is in a subdirectory"

echo "== negative controls: malformed lists"
make_runner "$D"
base; t_pass "$D"
run light 1 "an entry without a workflow fails"
said "the malformed entry is named" "is not <test path>=<workflow file>"

make_runner "$E" "$E"
base; t_pass "$D"
run light 1 "a duplicate entry fails"

make_runner "$E" "tests/test_apply_workflow_pins_remote.sh=.github/workflows/prover.yml"
base; t_pass "$D"
run light 1 "an entry in both HEAVY_TESTS and DEDICATED_TESTS fails"

echo "== the shipped list against the real workflows"
fresh; t_pass tests/a.sh; t_pass tests/test_apply_workflow_pins_remote.sh
cp "$ROOT"/.github/workflows/*.yml "$WORK/t/.github/workflows/"
mapfile -t shipped < <(sed -n '/^# BEGIN DEDICATED_TESTS$/,/^# END DEDICATED_TESTS$/p' "$SCRIPT" | sed -n 's/^  \([^ ]*=[^ ]*\)$/\1/p')
shipped_text=$(printf '%s\n' "${shipped[@]}")
if grep -qxF 'scripts/tests/agda/agda-trusted-base-test.sh=.github/workflows/proof-receipt-tools.yml' <<<"$shipped_text"; then
  ok "the shipped list keeps the Agda trusted-base test with proof-receipt-tools.yml"
else
  bad "the shipped list lost the Agda trusted-base test"
fi
for e in "${shipped[@]}"; do t_pass "${e%%=*}"; done
# The shipped runner also needs its own heavy entries to exist in the fixture.
while read -r h; do t_pass "$h"; done < <(sed -n '/^# BEGIN HEAVY_TESTS$/,/^# END HEAVY_TESTS$/p' "$SCRIPT" | sed -n 's/^  \([^ ]*\.sh\)$/\1/p')
run light 0 "every shipped entry is run by the real workflow it names" "$SCRIPT"
if grep -qE '^[[:space:]]+paths:' "$ROOT/.github/workflows/proof-receipt-tools.yml"; then
  bad "proof-receipt-tools.yml has a paths: filter again, so the Agda test can be skipped"
else
  ok "proof-receipt-tools.yml has no paths: filter"
fi

echo "PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
