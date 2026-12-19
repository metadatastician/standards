#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Structural GitHub issue-form check: YAML parsing is not schema validation.
# Catches the 19/12/2026 canonical bug: `validations` nested inside
# `attributes` (6-space indent) instead of sibling of it (4-space indent),
# which GitHub rejects, breaking the form. Also checks required top-level
# keys and allowed body item types. Full JSON-Schema validation in CI is
# proposed in the accompanying PR; workflow files cannot be written by the
# Muse GitHub App (no Workflows permission), so wiring is an owner step.
set -eu
fail=0
for f in "$@"; do
  for key in name description body; do
    grep -q "^$key:" "$f" || { echo "$f: missing top-level $key"; fail=1; }
  done
  # validations must be at exactly 4 spaces (sibling of attributes/id/type)
  if grep -nE '^ {6,}validations:' "$f" >/dev/null; then
    echo "$f: validations nested inside attributes (must be 4-space sibling):"
    grep -nE '^ {6,}validations:' "$f"
    fail=1
  fi
  # allowed body types only
  bad=$(grep -E '^  - type:' "$f" | grep -vE 'type: (markdown|input|textarea|dropdown|checkboxes|upload)[[:space:]]*$' || true)
  if [ -n "$bad" ]; then echo "$f: disallowed body type: $bad"; fail=1; fi
  # attributes/validations/id only at 4 spaces under a body item
  if grep -nE '^ {6,}(attributes|id):' "$f" >/dev/null; then
    echo "$f: attributes/id over-indented:"; grep -nE '^ {6,}(attributes|id):' "$f"; fail=1
  fi
done
[ "$fail" -eq 0 ] && echo "issue-form structure OK: $*"
exit "$fail"
