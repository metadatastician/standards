#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Canonical fail-closed shell test discovery used by CI and `just test`.
#
# SHELL_TEST_SHARD splits the suite across CI jobs without losing a test:
#   all    (default) every test, DEDICATED_TESTS included; what `just test`
#          runs.
#   heavy  only the files in HEAVY_TESTS below.
#   light  every discovered test except HEAVY_TESTS and DEDICATED_TESTS.
# `light` and `heavy` together are exactly the discovered tests outside
# DEDICATED_TESTS; each DEDICATED_TESTS entry runs in the workflow it names.
# A HEAVY_TESTS entry that no longer exists fails the run, so a rename cannot
# silently drop a test out of both shards.
#
# HEAVY_TESTS holds the tests that dominate the wall time, to keep both shards
# clear of their 20-minute limit. Add a file here only with a measured reason;
# the slowest tests of every run are printed at the end. Measured 2026-12-24 on
# main (run of 833d6e2, seconds): proof-receipt 96, check-rsr-profile 70,
# post-pin-bump-hook 64, issue-evidence 58, a2ml-retire-check 54; the light shard
# then took 14 to 20.5 minutes and the heavy shard 5.5 to 9.
#
# DEDICATED_TESTS holds the tests that need a toolchain the self-test shards do
# not install (owner ruling 2026-12-01, standards#1726), each as
#   <test path>=<workflow file that runs it>
# Discovery reads only tests/*.sh and scripts/tests/*.sh (maxdepth 1), so a
# test in a subdirectory of scripts/tests/ counts only through this list. In
# every shard the run fails closed when:
#   * an entry's test file does not exist;
#   * the workflow it names does not exist, or no longer has a `run:` that
#     invokes the test path;
#   * a *-test.sh in a subdirectory of scripts/tests/ (fixtures/ aside) is
#     neither discovered nor listed here.
# Shard `all` runs these tests too, so a missing prover fails loudly there
# instead of being skipped.
set -uo pipefail

# BEGIN HEAVY_TESTS
HEAVY_TESTS=(
  tests/test_apply_workflow_pins_remote.sh
  scripts/tests/a2ml-retire-check-test.sh
  scripts/tests/check-rsr-profile-test.sh
  scripts/tests/issue-evidence-test.sh
  scripts/tests/post-pin-bump-hook-test.sh
  scripts/tests/proof-receipt-test.sh
)
# END HEAVY_TESTS

# BEGIN DEDICATED_TESTS
DEDICATED_TESTS=(
  scripts/tests/agda/agda-trusted-base-test.sh=.github/workflows/proof-receipt-tools.yml
  scripts/tests/idris2/idris2-proof-gate-test.sh=.github/workflows/echidna-verify.yml
  scripts/tests/bun/uuid-v8-gen-test.sh=.github/workflows/deed-conformance.yml
  scripts/tests/nickel/archived-palimpsest-config-test.sh=.github/workflows/k9-contractile.yml
  scripts/tests/nickel/ci-pipeline-nickel-step-test.sh=.github/workflows/k9-contractile.yml
  scripts/tests/nickel/contractile-run-defaults-test.sh=.github/workflows/k9-contractile.yml
  scripts/tests/rust/uuid-v8-rs-test.sh=.github/workflows/deed-conformance.yml
)
# END DEDICATED_TESTS

shard="${SHELL_TEST_SHARD:-all}"
case "$shard" in
  all | heavy | light) ;;
  *)
    echo "ERROR: SHELL_TEST_SHARD must be all, heavy or light (got '$shard')." >&2
    exit 2
    ;;
esac

is_heavy() {
  local h
  for h in "${HEAVY_TESTS[@]}"; do
    [ "$h" = "$1" ] && return 0
  done
  return 1
}

DEDICATED_PATHS=()
is_dedicated() {
  local d
  for d in "${DEDICATED_PATHS[@]}"; do
    [ "$d" = "$1" ] && return 0
  done
  return 1
}

# workflow_runs <workflow> <path>: true when a `run:` of the workflow invokes
# <path> as a command: `bash <path>`, `sh <path>`, `./<path>` or `<path>`, at
# the start of the run value or after ; & | ( or whitespace, and not on a
# comment line. Both `run: <command>` and the lines of a `run: |` / `run: >`
# block count; a `paths:` filter entry or a comment does not.
workflow_runs() {
  awk -v want="$2" '
    function invokes(cmd,   i, n, rest, before, after) {
      sub(/^[ \t]+/, "", cmd)
      if (cmd ~ /^#/) return 0
      n = length(want)
      rest = cmd
      while ((i = index(rest, want)) > 0) {
        before = substr(rest, 1, i - 1)
        after = substr(rest, i + n, 1)
        sub(/\.\/$/, "", before)
        if ((before == "" || before ~ /[ \t;&|(]$/) && (after == "" || after ~ /[ \t;&|)]/)) return 1
        rest = substr(rest, i + n)
      }
      return 0
    }
    function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
    {
      line = $0
      if (inblock) {
        if (line ~ /^[ \t]*$/) next
        if (indent(line) > blockindent) { if (invokes(line)) found = 1; next }
        inblock = 0
      }
      if (line ~ /^[ \t]*(- )?run:/) {
        value = line
        sub(/^[ \t]*(- )?run:[ \t]*/, "", value)
        if (value ~ /^[|>][-+0-9]*[ \t]*(#.*)?$/) {
          inblock = 1
          blockindent = indent(line)
          if (line ~ /^[ \t]*- /) blockindent += 2
        } else {
          gsub(/^["\047]|["\047][ \t]*$/, "", value)
          if (invokes(value)) found = 1
        }
      }
    }
    END { exit found ? 0 : 1 }
  ' "$1"
}

dedicated_errors=0
dedicated_error() {
  echo "ERROR: $1" >&2
  dedicated_errors=$((dedicated_errors + 1))
}

for entry in "${DEDICATED_TESTS[@]}"; do
  case "$entry" in
    ?*=?*) ;;
    *)
      dedicated_error "DEDICATED_TESTS entry '$entry' is not <test path>=<workflow file>."
      continue
      ;;
  esac
  path="${entry%%=*}"
  workflow="${entry#*=}"
  if is_dedicated "$path"; then
    dedicated_error "DEDICATED_TESTS lists $path twice."
    continue
  fi
  DEDICATED_PATHS+=("$path")
  if is_heavy "$path"; then
    dedicated_error "$path is in both HEAVY_TESTS and DEDICATED_TESTS; it belongs in one."
  fi
  if [ ! -f "$path" ]; then
    dedicated_error "DEDICATED_TESTS names $path, which does not exist: fix the list."
  fi
  if [ ! -f "$workflow" ]; then
    dedicated_error "DEDICATED_TESTS says $workflow runs $path, but $workflow does not exist."
  elif ! workflow_runs "$workflow" "$path"; then
    dedicated_error "DEDICATED_TESTS says $workflow runs $path, but no run: in $workflow invokes it."
  fi
done

mapfile -t ALL_TESTS < <(
  {
    find tests -maxdepth 1 -name '*.sh' -type f
    find scripts/tests -maxdepth 1 -name '*.sh' -type f
  } | sort
)

# A test moved into a subdirectory leaves discovery; it must be listed.
if [ -d scripts/tests ]; then
  while IFS= read -r nested; do
    is_dedicated "$nested" && continue
    dedicated_error "$nested is in a subdirectory of scripts/tests/, so discovery does not find it, and DEDICATED_TESTS does not list it: move it up or list it with the workflow that runs it."
  done < <(find scripts/tests -mindepth 2 -name '*-test.sh' -type f -not -path 'scripts/tests/fixtures/*' | sort)
fi

if [ "$dedicated_errors" -gt 0 ]; then
  echo "ERROR: $dedicated_errors DEDICATED_TESTS problem(s); a dedicated test could be dropped without any run failing." >&2
  exit 1
fi

if [ "${#ALL_TESTS[@]}" -eq 0 ]; then
  echo "ERROR: no tests found under tests/ or scripts/tests/ — discovery is broken." >&2
  exit 1
fi

if [ "$shard" != all ]; then
  for h in "${HEAVY_TESTS[@]}"; do
    found=0
    for t in "${ALL_TESTS[@]}"; do
      [ "$t" = "$h" ] && found=1
    done
    if [ "$found" -eq 0 ]; then
      echo "ERROR: HEAVY_TESTS names $h, which does not exist — fix the list." >&2
      exit 1
    fi
  done
fi

TESTS=()
for t in "${ALL_TESTS[@]}"; do
  case "$shard" in
    all) is_dedicated "$t" || TESTS+=("$t") ;;
    heavy) is_heavy "$t" && TESTS+=("$t") ;;
    light) is_heavy "$t" || is_dedicated "$t" || TESTS+=("$t") ;;
  esac
done
if [ "$shard" = all ]; then
  TESTS+=("${DEDICATED_PATHS[@]}")
fi

if [ "${#TESTS[@]}" -eq 0 ]; then
  echo "ERROR: shard '$shard' selected no tests — discovery is broken." >&2
  exit 1
fi

echo "Discovered ${#TESTS[@]} test file(s)."
[ "$shard" = all ] || echo "Shard '$shard': ${#TESTS[@]} of ${#ALL_TESTS[@]} discovered."
if [ "$shard" != all ]; then
  for entry in "${DEDICATED_TESTS[@]}"; do
    echo "Dedicated, not in this shard: ${entry%%=*} (run by ${entry#*=})"
  done
fi
failed=0
timings=()

for test_file in "${TESTS[@]}"; do
  echo "::group::$test_file"
  started=$SECONDS

  if bash "$test_file"; then
    echo "PASS $test_file"
  else
    status=$?
    echo "::error file=$test_file::$test_file failed (exit $status)"
    failed=$((failed + 1))
  fi

  timings+=("$((SECONDS - started)) $test_file")
  echo "::endgroup::"
done

echo
echo "Slowest test files (seconds):"
printf '%s\n' "${timings[@]}" | sort -rn | head -5

echo
if [ "$failed" -gt 0 ]; then
  echo "ERROR: $failed of ${#TESTS[@]} test file(s) failed." >&2
  exit 1
fi

echo "All ${#TESTS[@]} test file(s) passed."
