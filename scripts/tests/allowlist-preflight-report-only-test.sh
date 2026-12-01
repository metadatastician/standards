#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# allowlist-preflight-report-only-test.sh — the per-repository tree allowlist
# check is report-only in callers (its pinned allowlist can only lag the
# estate's; the verdict lives in .github/workflows/estate-allowlist-census.yml),
# but it stays red in standards itself and whenever the checker is broken.
#
# Executes the real `run:` blocks of both reusables against a checker stub in
# each outcome. No yq needed: the block is cut out by step name.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

# run_block <workflow> <step name> -> the step's `run: |` body, de-indented
run_block() {
  awk -v name="$2" '
    $0 ~ "^ +- name: " name "$" { inside = 1; next }
    inside && /^ +- name: / { exit }
    inside && /^  [a-zA-Z_][a-zA-Z0-9_-]*:$/ { exit }
    inside && /^ +run: \|$/ { body = 1; match($0, /^ +/); ind = RLENGTH + 2; next }
    body { if ($0 ~ /^ *$/) { print ""; next }
           match($0, /^ +/); if (RLENGTH < ind) exit; print substr($0, ind + 1) }
  ' "$1"
}

# stub <mode>: a check-allowed-actions.sh standing in for each outcome
stub() {
  local s="$T/runner/check-allowed-actions.sh"
  case "$1" in
    clean) printf '#!/usr/bin/env bash\necho "checked 3 \\`uses:\\` refs across x — 0 not covered by the allowlist"\nexit 0\n' > "$s" ;;
    gaps)  printf '#!/usr/bin/env bash\necho "GAP  a/b@v1   (review)"\necho "checked 3 \\`uses:\\` refs across x — 1 not covered by the allowlist"\nexit 1\n' > "$s" ;;
    crash) printf '#!/usr/bin/env bash\necho "Traceback (most recent call last):" >&2\nexit 1\n' > "$s" ;;
    noallow) printf '#!/usr/bin/env bash\necho "!! no allowlist"\nexit 2\n' > "$s" ;;
  esac
}

# exercise <workflow> <step> <mode> <repo-id> <expected rc> <label>
exercise() {
  local body="$T/body.sh" rc
  rm -rf "$T/runner" "$T/work"; mkdir -p "$T/runner" "$T/work/.github/workflows" \
    "$T/work/.standards-checkout/scripts" \
    "$T/work/.standards-checkout/rhodium-standard-repositories/actions-allowlist" \
    "$T/work/scripts" "$T/work/rhodium-standard-repositories/actions-allowlist"
  # Staging copies (if any) take the stub from these locations.
  stub "$3"
  for d in "$T/work/.standards-checkout" "$T/work"; do
    cp "$T/runner/check-allowed-actions.sh" "$d/scripts/check-allowed-actions.sh"
    : > "$d/scripts/check-actions-policy.sh"
    echo '{}' > "$d/rhodium-standard-repositories/actions-allowlist/allowed-actions.json"
  done
  run_block "$1" "$2" > "$body"
  [ -s "$body" ] || { bad "$6: could not extract the run block"; return; }
  ( cd "$T/work" && RUNNER_TEMP="$T/runner" GITHUB_REPOSITORY_ID="$4" \
      GITHUB_STEP_SUMMARY="$T/summary" SELF_WORKFLOW_SHA=0123456789abcdef0123456789abcdef01234567 \
      bash -e "$body" ) > "$T/out" 2>&1
  rc=$?
  if [ "$rc" -eq "$5" ]; then ok "$6 (exit $rc)"; else bad "$6: expected exit $5, got $rc"; sed 's/^/    /' "$T/out"; fi
}

GOV="$ROOT/.github/workflows/governance-reusable.yml"
FOC="$ROOT/.github/workflows/allowlist-preflight-reusable.yml"
CALLER=4242
STANDARDS=1116521501

for wf in "$GOV:Run tree allowlist preflight check" "$FOC:Check workflow references against canonical allowlist"; do
  f="${wf%%:*}"; step="${wf#*:}"; tag="$(basename "$f" .yml)"
  exercise "$f" "$step" clean   "$CALLER"    0 "$tag: clean caller passes"
  : > "$T/summary"
  exercise "$f" "$step" gaps    "$CALLER"    0 "$tag: gaps in a caller are report-only"
  grep -q '::warning title=Allowlist gaps (report-only)' "$T/out" && ok "$tag: gaps raise a warning" || bad "$tag: no warning annotation"
  grep -q 'GAP  a/b@v1' "$T/out" && ok "$tag: gap lines still printed" || bad "$tag: gap lines swallowed"
  grep -q 'Estate Allowlist Census' "$T/summary" && ok "$tag: summary points to the census" || bad "$tag: summary missing"
  exercise "$f" "$step" gaps    "$STANDARDS" 1 "$tag: gaps in standards itself stay red"
  exercise "$f" "$step" crash   "$CALLER"    2 "$tag: checker crash (exit 1, no summary) stays red"
  exercise "$f" "$step" noallow "$CALLER"    2 "$tag: missing allowlist stays red"
done

echo "allowlist-preflight-report-only: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
