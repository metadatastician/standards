#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Report JSON and JSON Lines files that are not I-JSON (RFC 7493) + JCS
# (RFC 8785) canonical, per 3-practice/JSON-POLICY.adoc (owner ruling D306).
#
# Usage: check-ijson-jcs.sh [--enforce] [PATH...]
#
# Default is REPORT-ONLY: it lists every non-canonical or invalid file and a
# summary, then exits 0. --enforce exits 1 when any file is non-canonical or
# invalid; it exists for repositories that have finished converting, and for
# this script's own test. Exit 2 always means the check could not run (missing
# tool, a tool too old to have `gate`, missing path, unlistable directory, a
# crash): a gate that cannot look must not report a pass.
#
# The gate itself is `ijson-jcs gate` (hyperpolymath/ijson-jcs#81), one process
# for the whole scan. This script keeps the interface callers and documents
# name, and holds the exit codes to 0, 1 and 2 whatever the binary does.
set -euo pipefail

IJSON_JCS="${IJSON_JCS:-ijson-jcs}"
if ! command -v "$IJSON_JCS" >/dev/null 2>&1; then
  printf '%s: not found; install hyperpolymath/ijson-jcs or set IJSON_JCS\n' "$IJSON_JCS" >&2
  exit 2
fi

rc=0
"$IJSON_JCS" gate "$@" || rc=$?
case "$rc" in
  0 | 1) exit "$rc" ;;
  *)
    # An ijson-jcs without `gate` exits 2 with "unknown command"; a signal
    # exits 128+N. Neither may read as a pass, or as a finding.
    printf 'check-ijson-jcs: ijson-jcs gate exited %s; the scan did not complete\n' "$rc" >&2
    exit 2
    ;;
esac
