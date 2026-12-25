#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# reusable-caller-example-permissions-test.sh: every caller example in a reusable
# workflow's header grants each permission that the reusable asks for (#896).
#
# GitHub refuses a call whose job grants less than any called job requests: the
# run ends in startup_failure with no jobs and no log. A caller that copies a
# short example gets a workflow that never starts and never says why.
#
# What a calling job grants: its own `permissions:` block, which replaces the
# workflow-level one; else the workflow-level one; else the repository default,
# taken here as GitHub's restricted default (contents and packages: read). A key
# left out of a block is `none`.
#
# Run: bash scripts/tests/reusable-caller-example-permissions-test.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows"
command -v yq >/dev/null 2>&1 || { echo "FAIL: yq (mikefarah v4) is required"; exit 1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

# Write each example in the header of $1 to $2.<n>: a run of `#   ` lines.
examples() {
  awk -v out="$2" '
    !/^#/ && NF { exit }
    /^#   / { if (!on) { n++; on = 1 } print substr($0, 5) > (out "." n); next }
    { on = 0 }' "$1"
}

# Print "JOB KEY need=X grant=Y" for each permission that a job of example $1
# grants short of what the reusable $2 requests.
shortfall() {
  local job grant key need have
  while IFS=$'\t' read -r job grant; do
    # A called job without its own block asks for the called workflow's block.
    while read -r key need; do
      have="$(KEY="$key" yq -r -p=json '.[strenv(KEY)] // "none"' <<<"$grant")"
      case "$need:$have" in
        none:* | read:read | *:write) ;;
        *) echo "$job $key need=$need grant=$have" ;;
      esac
    done < <(yq -r '.permissions as $top | .jobs[] | (.permissions // $top) | to_entries | .[] | .key + " " + .value' "$2" | sort -u)
  done < <(NAME="/$(basename "$2")@" yq -r '
    (.permissions // {"contents": "read", "packages": "read"}) as $top | .jobs | to_entries | .[]
    | select((.value.uses // "") | contains(strenv(NAME)))
    | .key + "\t" + ((.value.permissions // $top) | to_json(0))' "$1")
}

fail=0 checked=0
for file in "$DIR"/*.yml; do
  yq -e '.on | has("workflow_call")' "$file" >/dev/null 2>&1 || continue
  name="$(basename "$file")"
  rm -f "$work"/ex.*
  examples "$file" "$work/ex"
  for ex in "$work"/ex.*; do
    [ -f "$ex" ] || continue
    # Only a run of comment lines that calls this very reusable is an example.
    grep -E "^ *uses: .*/$name@" "$ex" >/dev/null || continue
    if ! yq -e '.jobs | tag == "!!map"' "$ex" >/dev/null 2>&1; then
      echo "FAIL: $name: a caller example is not valid YAML"; fail=1; continue
    fi
    checked=$((checked + 1))
    short="$(shortfall "$ex" "$file")"
    [ -z "$short" ] || { fail=1; printf '%s\n' "$short" | sed "s|^|FAIL: $name: caller example is short: |"; }
  done
done
[ "$checked" -gt 0 ] || { echo "FAIL: no caller example was found"; fail=1; }

# The check can fail: take one grant away and expect exactly that to be named.
f="$DIR/changelog-reusable.yml"
rm -f "$work"/ex.*
examples "$f" "$work/ex"
ex="$(grep -lE '^ *uses: .*/changelog-reusable\.yml@' "$work"/ex.*)"
sed -i '/contents: write/d' "$ex"
if shortfall "$ex" "$f" | grep -Fx 'changelog contents need=write grant=none' >/dev/null; then
  echo "PASS: a missing grant is named"
else
  echo "FAIL: a missing grant is not named"; fail=1
fi

[ "$fail" -eq 0 ] || exit 1
echo "PASS: $checked caller examples grant what their reusable asks for"
