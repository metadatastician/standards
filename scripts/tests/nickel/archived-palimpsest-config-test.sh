#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The two archived palimpsest-license config.ncl files must EXPORT, not merely
# typecheck (standards#999, ruling D169; repaired in the archive by owner
# decision, 2026-12-29). The Nickel job skips 9-archive/, so this is their only
# check.
#
# Proves, for each file: `nickel export` exits 0; each environment is the base
# configuration with exactly its own overrides applied; and a file that imports
# it still sees the schemas and helpers that the export leaves out.
#
# Needs nickel and jq, and fails without them. k9-contractile.yml runs it
# (DEDICATED_TESTS in scripts/run-shell-test-suite.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
DIR="${ARCHIVED_DIR:-$ROOT/9-archive/rhodium-standard-repositories/satellites/palimpsest-license}"
for t in nickel jq; do
  command -v "$t" >/dev/null || { echo "FAIL: $t is required; nothing was checked" >&2; exit 1; }
done
fail=0
check() { # label command...
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS: $label"; else echo "FAIL: $label"; fail=1; fi
}
# json <label> <document> <jq filter>: the filter must yield true.
json() { check "$1" jq -e "$3" <<< "$2"; }

for f in config.ncl config/config.ncl; do
  if ! out="$(nickel export "$DIR/$f" 2>&1)"; then
    echo "FAIL: $f: nickel export: $(grep -m1 '^error' <<< "$out")"; fail=1; continue
  fi
  echo "PASS: $f: nickel export exits 0"
  json "$f: development overrides only the registry URL" "$out" \
    '.environments.development == (.config | .consent_registry.url = "http://localhost:8080")'
  json "$f: production and ci restate base values, so they equal the base" "$out" \
    '.environments.production == .config and .environments.ci == .config'
  json "$f: the base keeps its own URL" "$out" \
    '.config.consent_registry.url == "https://consent.palimpsestlicense.org"'
  json "$f: schemas and helpers are left out of the export" "$out" \
    '(has("schemas") or has("helpers")) | not'
  lit="$(jq -rn --arg p "$DIR/$f" '$p | tojson | gsub("%"; "\\%")')"
  seen="$(nickel export <<< "let c = import $lit in { ok = c.helpers.validate_work c.example.work, checked = (c.example.work.consent | c.schemas.ConsentType).research }" 2>&1)"
  json "$f: an importer can still use them" "$seen" '.ok and .checked == "permitted"'
done
exit "$fail"
