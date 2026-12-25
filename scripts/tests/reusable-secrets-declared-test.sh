#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# reusable-secrets-declared-test.sh: every secret that a reusable workflow reads is
# declared under `on.workflow_call.secrets` (#1141).
#
# GitHub lets a called workflow read an undeclared secret only when the caller
# passes everything with `secrets: inherit`. A caller that names just the secrets
# it wants to pass, which is what we ask for, cannot name an undeclared one.
#
# Run: bash scripts/tests/reusable-secrets-declared-test.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows"

# Print "file: SECRET" for each secret read but not declared, in the files given.
undeclared() {
  local file read declared
  for file in "$@"; do
    read="$(sed 's/^[[:space:]]*#.*//; s/[[:space:]]#.*//' "$file" | grep -oE 'secrets\.[A-Za-z_][A-Za-z0-9_]*' | sed 's/^secrets\.//' | grep -vix 'github_token' | sort -u || true)"
    declared="$(awk '
      /^  workflow_call:/ { call = 1; next }
      call && /^( ?|  )[^ #]/ { call = 0 }
      call && /^    secrets:/ { on = 1; next }
      on && /^ {0,4}[^ #]/ { on = 0 }
      on && /^      [A-Za-z_]/ { sub(/:.*/, ""); gsub(/ /, ""); print }' "$file" | sort -u)"
    comm -23 <(printf '%s\n' "$read" | sed '/^$/d') <(printf '%s\n' "$declared" | sed '/^$/d') | sed "s|^|$(basename "$file"): |"
  done
}

mapfile -t files < <(grep -lE '^  workflow_call:' "$DIR"/*.yml)
[ "${#files[@]}" -gt 0 ] || { echo "FAIL: no reusable workflow found under $DIR"; exit 1; }
found="$(undeclared "${files[@]}")"
if [ -n "$found" ]; then
  echo "FAIL: read but not declared under on.workflow_call.secrets:"; printf '%s\n' "$found" | sed 's/^/  /'
  exit 1
fi
echo "PASS: ${#files[@]} reusable workflows declare every secret they read"

# The check can fail: take one declaration away and expect it to be named.
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
sed '0,/^      TS_OAUTH_SECRET:/{/^      TS_OAUTH_SECRET:/d}' "$DIR/tailscale-connect-reusable.yml" > "$work/one.yml"
if [ "$(undeclared "$work/one.yml")" = "one.yml: TS_OAUTH_SECRET" ]; then
  echo "PASS: a missing declaration is named"
else
  echo "FAIL: a missing declaration is not named"; exit 1
fi
