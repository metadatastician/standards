#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# test_settings_stage_select.sh -- scripts/settings-stage-select.sh walks only
# repositories in the registry class map, at every stage. Cases:
#
#   1. canary selects roster entries of the owner that the map holds;
#   2. a roster entry the map lacks is NOT selected, and is reported
#      NOT-IN-REGISTRY on stderr (Codex #1824: an org repo left in canary.txt
#      after leaving the registry kept a live estate_class and was written);
#   3. another owner's roster entries, comments and blank lines are ignored;
#      an owner name is matched literally (a dot is not a wildcard);
#   4. class:<c> selects only that class; dry-run and all select every map
#      repository of the owner;
#   5. an unknown stage, a missing map and a map without .repos exit 2.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
sel="$here/scripts/settings-stage-select.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else bad "$1 (expected [$3], got [$2])"; fi; }

cat > "$tmp/map.json" <<'J'
{"repos": {
  "org/in-canary":   {"class": "sole-mpl"},
  "org/other":       {"class": "palimpsest"},
  "org/plain":       {"class": "sole-mpl"},
  "orgx/in-canary":  {"class": "sole-mpl"},
  "user/canary-one": {"class": "sole-mpl"}
}}
J
cat > "$tmp/canary.txt" <<'C'
# a comment
org/in-canary
org/left-registry   

orgx/in-canary
user/canary-one
C

echo "1-3. canary"
out="$("$sel" canary org "$tmp/map.json" "$tmp/canary.txt" 2>"$tmp/err")"
check "canary selects only mapped roster repos of the owner" "$out" "org/in-canary"
check "a roster repo outside the registry is reported" "$(cat "$tmp/err")" "$(printf 'NOT-IN-REGISTRY\torg/left-registry')"
out="$("$sel" canary user "$tmp/map.json" "$tmp/canary.txt" 2>/dev/null)"
check "the user-account roster entry is selected" "$out" "user/canary-one"
out="$("$sel" canary o.g "$tmp/map.json" "$tmp/canary.txt" 2>&1)"
check "an owner name is literal, not a pattern" "$out" ""

echo "4. class, dry-run, all"
check "class:sole-mpl" "$("$sel" class:sole-mpl org "$tmp/map.json")" "$(printf 'org/in-canary\norg/plain')"
check "class:palimpsest" "$("$sel" class:palimpsest org "$tmp/map.json")" "org/other"
check "dry-run walks the owner's map repos" "$("$sel" dry-run org "$tmp/map.json")" "$(printf 'org/in-canary\norg/other\norg/plain')"
check "all walks the owner's map repos" "$("$sel" all org "$tmp/map.json")" "$(printf 'org/in-canary\norg/other\norg/plain')"

echo "5. refusals"
for args in "bogus org $tmp/map.json" "canary org $tmp/missing.json" "class: org $tmp/map.json"; do
  # shellcheck disable=SC2086
  if "$sel" $args >/dev/null 2>&1; then bad "refuses: $args"; else rc=$?; check "refuses: $args" "$rc" 2; fi
done
echo '{"x":1}' > "$tmp/bad.json"
if "$sel" all org "$tmp/bad.json" >/dev/null 2>&1; then bad "refuses a map without .repos"; else check "refuses a map without .repos" "$?" 2; fi

[ "$fail" -eq 0 ] && echo "test_settings_stage_select: all passed" || { echo "test_settings_stage_select: FAILED"; exit 1; }
