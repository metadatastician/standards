#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Every contractile's `run` field must EVALUATE, not merely typecheck
# (standards#999, ruling D169). `&` is symmetric in Nickel, so a verb can
# override a value from _base.ncl only when that value is marked `| default`.
# Without it adjust, dust and intend typechecked but could not be exported.
#
# Needs nickel, and fails without it. k9-contractile.yml installs the pinned
# binary and runs this file (DEDICATED_TESTS in scripts/run-shell-test-suite.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
command -v nickel >/dev/null || { echo "FAIL: nickel is not installed; nothing was checked" >&2; exit 1; }
fail=0
expect() {
  local f="$ROOT/.machine_readable/contractiles/$1/$1.ncl" got
  got="$(nickel export --field run.on_any_fail "$f" 2>&1)"
  if [ "$got" = "\"$2\"" ] && nickel export --field run "$f" >/dev/null 2>&1; then echo "PASS: $1 -> $2"
  else echo "FAIL: $1: wanted \"$2\", got: $(head -1 <<< "$got")"; fail=1; fi
}
expect must exit-nonzero
expect trust exit-nonzero
expect bust exit-nonzero
expect adjust continue-with-warnings
expect dust continue-with-warnings
expect intend continue
exit "$fail"
