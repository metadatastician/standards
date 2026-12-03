#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -uo pipefail
#
# Wave-8 "tighten the gates" regression test.
#
# Every promoted gate must demonstrably BLOCK on bad input and PASS on good:
#   * apply-baseline.sh blocking mode: unbaselined high/critical finding fails;
#     baselined finding passes; EXPIRED baseline entry no longer suppresses.
#   * Mustfile PR gate: the exact commands k9-contractile.yml runs succeed on
#     this repo, and a broken Mustfile fails them (via the wave-1 runner).

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AB="$ROOT/scripts/apply-baseline.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
ok()  { echo "  ✅ $1"; pass=$((pass + 1)); }
bad() { echo "  ❌ $1"; fail=$((fail + 1)); }
expect() { if [ "$2" -eq "$1" ]; then ok "$3 (exit $2)"; else bad "$3 (wanted $1, got $2)"; fi; }

echo "== apply-baseline.sh blocking gate =="
cat > "$TMP/findings.json" <<'EOF'
[{"severity":"high","rule_module":"cicd_rules","type":"test_finding","file":"a/b.sh"}]
EOF

# (1) unbaselined high finding in blocking mode -> exit 1
printf '[]' > "$TMP/empty-baseline.json"
bash "$AB" "$TMP/findings.json" "$TMP/empty-baseline.json" blocking >/dev/null 2>&1
expect 1 $? "unbaselined high finding BLOCKS"

# (2) same finding, advisory mode -> exit 0 (reported, not gating)
bash "$AB" "$TMP/findings.json" "$TMP/empty-baseline.json" advisory >/dev/null 2>&1
expect 0 $? "advisory mode does not gate"

# (3) baselined finding (unexpired) -> suppressed, blocking passes
cat > "$TMP/baseline.json" <<'EOF'
[{"severity":"high","rule_module":"cicd_rules","type":"test_finding","file":"a/b.sh","expires_at":"9999-12-31","note":"acknowledged for test"}]
EOF
bash "$AB" "$TMP/findings.json" "$TMP/baseline.json" blocking >/dev/null 2>&1
expect 0 $? "baselined finding passes blocking gate"

# (4) EXPIRED baseline entry no longer suppresses -> blocks again
cat > "$TMP/expired.json" <<'EOF'
[{"severity":"high","rule_module":"cicd_rules","type":"test_finding","file":"a/b.sh","expires_at":"2000-01-01","note":"expired"}]
EOF
bash "$AB" "$TMP/findings.json" "$TMP/expired.json" blocking >/dev/null 2>&1
expect 1 $? "expired baseline entry stops suppressing (blocks)"

# (5) low-severity unbaselined finding stays below the blocking threshold
cat > "$TMP/low.json" <<'EOF'
[{"severity":"low","rule_module":"cicd_rules","type":"test_finding","file":"a/b.sh"}]
EOF
bash "$AB" "$TMP/low.json" "$TMP/empty-baseline.json" blocking >/dev/null 2>&1
expect 0 $? "low-severity finding stays below blocking threshold"

echo "== Mustfile PR gate (exact k9-contractile.yml commands) =="
( cd "$ROOT" && bash scripts/check-mustfile-structure.sh >/dev/null 2>&1 )
expect 0 $? "structural check passes on this repo"
( cd "$ROOT" && bash scripts/run-mustfile.sh >/dev/null 2>&1 )
expect 0 $? "invariant execution passes on this repo"
# and it CAN fail: a Mustfile with a failing critical invariant blocks
printf '### x\n- run: test -f /nonexistent-wave8\n- severity: critical\n' > "$TMP/bad-must.a2ml"
( cd "$ROOT" && bash scripts/run-mustfile.sh "$TMP/bad-must.a2ml" >/dev/null 2>&1 )
expect 1 $? "failing critical invariant blocks"

echo "== affinescript-verify workflow shape =="
WF="$ROOT/.github/workflows/affinescript-verify.yml"
# no step may be advisory: a compiler that cannot build must fail the job
if grep -q 'continue-on-error: true' "$WF"; then
  bad "continue-on-error present: a toolchain failure could pass silently"
else
  ok "no continue-on-error anywhere in the workflow"
fi
# one compiler pin, and the old second pin is gone
[ "$(grep -c '^  [A-Z_]*COMPILER_REF:' "$WF")" -eq 1 ] && grep -q '^  TOOL_LANE_COMPILER_REF:' "$WF" \
  && ok "single compiler pin (TOOL_LANE_COMPILER_REF)" || bad "expected exactly one compiler pin, TOOL_LANE_COMPILER_REF"
# the gating logic lives in the script: added files block, legacy are advisory
LANE="$ROOT/scripts/affinescript-tool-lane.sh"
grep -q 'ADDED file — blocking' "$LANE" && ok "added-file blocking branch present" || bad "added-file blocking branch missing"
grep -q 'cannot run (--version failed)' "$LANE" && ok "unrunnable compiler fails, not skips" || bad "unrunnable compiler is not a failure"
# the only skip is explicit and says it is not a pass
grep -q 'This is a skip, not a pass' "$WF" && ok "the one skip is explicit" || bad "skip is not explicit"
echo
echo "Wave-8 gates regression: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
