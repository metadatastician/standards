#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# lock-policy-doc-test.sh — docs/ACTIONS-LOCK-CLOSURE-POLICY.adoc and the
# checkers give one rule. (standards#993)
#
# Two rules about actions.lock were in circulation at once: "every uses: must be
# locked" and "job-level refs are reported, never required". The policy states
# the second, and which finding categories are advisory. This reads both out of
# the document and runs the shipping code against them, so neither can change
# alone.
#
# Run: bash scripts/tests/lock-policy-doc-test.sh     (needs yq v4, jq, awk)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DOC="$ROOT/docs/ACTIONS-LOCK-CLOSURE-POLICY.adoc"
UPDATE="$ROOT/scripts/update-actions-lock.sh"
SYNC="$ROOT/scripts/check-lock-sync.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }

# Prints "<category> <verdict>" for each row of the advisory-findings table.
documented() {
  sed -n '/^\[#advisory-findings\]$/,/^== /p' "$1" |
    sed -nE 's/^\|`([a-z-]+)` \|(advisory|blocking) \|.*/\1 \2/p'
}

echo "=== advisory categories: document against is_advisory_category ==="
eval "$(sed -n '/^is_advisory_category() {$/,/^}$/p' "$UPDATE")"
if ! declare -F is_advisory_category >/dev/null; then
  echo "FAIL: is_advisory_category not found in $UPDATE"; exit 1
fi
rows="$(documented "$DOC")"
if [ "$(grep -c ' advisory$' <<<"$rows")" -ge 1 ] && [ "$(grep -c ' blocking$' <<<"$rows")" -ge 1 ]; then
  ok "the table names $(grep -c . <<<"$rows") categories, both verdicts among them"
else
  bad "no advisory-findings table with both verdicts in $DOC"
fi
while read -r category verdict; do
  [ -n "$category" ] || continue
  got=blocking; is_advisory_category "$category" && got=advisory
  if [ "$got" = "$verdict" ]; then ok "$category is $verdict in both"
  else bad "$category: the document says $verdict, the code says $got"; fi
done <<<"$rows"
# The other direction: every label the code calls advisory is in the table.
while read -r label; do
  if grep -qx "$label advisory" <<<"$rows"; then ok "$label, advisory in the code, is documented"
  else bad "$label is advisory in the code and not in the document"; fi
done < <(declare -f is_advisory_category | sed -nE '/^ *\*\)/d; s/^ *([a-z| -]+)\)$/\1/p' | tr '|' '\n' | tr -d ' ')
if is_advisory_category some-new-category; then bad "an unknown category is advisory"
else ok "a category nobody named is blocking"; fi

echo "=== step-level required, job-level reported: document against check-lock-sync ==="
rule="$(sed -n '/^\[#step-and-job-refs\]$/,/^\[#advisory-findings\]$/p' "$DOC")"
if grep -qF 'A **step-level** `uses:` **must**' <<<"$rule" &&
   grep -qF 'A **job-level** reusable-workflow `uses:` **may**' <<<"$rule"; then
  ok "the document states both halves of the rule"
else
  bad "the document does not state the step-level / job-level rule"
fi
A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mkdir -p "$WORK/wf"
printf "version: 'v0.0.3'\nworkflows:\n    '.github/workflows/w.yml': []\ndependencies: {}\n" > "$WORK/wf/actions.lock"
printf 'jobs:\n  call:\n    uses: o/r/.github/workflows/x.yml@%s\n' "$A" > "$WORK/wf/w.yml"
out="$(bash "$SYNC" "$WORK/wf" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q "$A" <<<"$out"; then ok "an unlocked job-level ref is named and passes"
else bad "an unlocked job-level ref: exit $rc: $out"; fi
if grep -q 'every uses: is locked' <<<"$out"; then
  bad "check-lock-sync claims every uses: is locked beside a job-level ref it has just reported as not locked"
else
  ok "the passing message does not claim every uses: is locked"
fi
printf 'jobs:\n  a:\n    steps:\n      - uses: o/r@%s\n' "$A" > "$WORK/wf/w.yml"
out="$(bash "$SYNC" "$WORK/wf" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ]; then ok "an unlocked step-level ref fails"
else bad "an unlocked step-level ref: exit $rc: $out"; fi

echo; echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
