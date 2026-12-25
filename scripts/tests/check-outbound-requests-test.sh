#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# scripts/check-outbound-requests.sh (#1089): this repository passes, and one
# mutant per rule proves the probe can fail. Also checks that the two "OWASP"
# lines that have no such probe say so.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROBE="$ROOT/scripts/check-outbound-requests.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PASS=0 FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "not ok - $1"; }

# expect NAME WANT_RC WANT_TEXT CODE: CODE is the only file in a fresh tree.
expect() {
  local name=$1 want=$2 text=$3 rc=0 out d
  d="$(mktemp -d "$WORK/XXXXXX")"
  printf '%s\n' "$4" > "$d/a.sh"
  out="$(bash "$PROBE" "$d" 2>&1)" || rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$text" <<< "$out"; then ok "$name"
  else bad "$name (rc=$rc, want $want): $out"; fi
}

rc=0; out="$(bash "$PROBE" "$ROOT" 2>&1)" || rc=$?
if [ "$rc" -eq 0 ]; then ok 'this repository passes'; else bad "this repository: $out"; fi

# Mutants: each must fail, for its own rule.
expect 'HM-4 override header'      1 'HM-4' 'curl -H "X-HTTP-Method-Override: DELETE" https://api.example.com/x'
expect 'HM-3 -X POST with -L'      1 'HM-3' 'curl -L -X POST https://api.example.com/x'
expect 'HM-3 clustered -sSLXPUT'   1 'HM-3' 'curl -sSLXPUT https://api.example.com/x'
expect 'HM-3 body with --location' 1 'HM-3' 'curl --location --data @b.json https://api.example.com/x'
expect 'HM-3 across a line break'  1 'a.sh:1: HM-3' 'curl -fsSL \
  --request DELETE https://api.example.com/x'
expect 'HM-3 second in a list'     1 'HM-3' 'true && curl -L -d a=b https://api.example.com/x'
expect 'HM-7 token in the query'   1 'HM-7' 'curl "https://api.example.com/x?a=1&access_token=$T"'
expect 'HM-8 -k'                   1 'HM-8' 'curl -sk https://api.example.com/x'
expect 'HM-8 --insecure'           1 'HM-8' 'curl --insecure https://api.example.com/x'

# Controls: allowed shapes stay allowed.
expect 'read that follows redirects'  0 'OK' 'curl -fsSL https://example.com/f -o f'
expect 'write that does not follow'   0 'OK' 'curl -X POST -d @b https://api.example.com/x'
expect 'GET with -G and -d follows'   0 'OK' 'curl -L -G -d q=1 https://api.example.com/x'
expect 'pipe to a different command'  0 'OK' 'curl -fsSL https://example.com/f | gh api -X POST repos/o/r/x --input -'
expect 'option value naming -L'       0 'OK' 'curl -o -L -X POST https://api.example.com/x'
expect 'credential in the user part warns' 0 'warning: HM-7' 'git clone "https://x:$T@github.com/o/r.git"'

rc=0; mkdir "$WORK/empty"; bash "$PROBE" "$WORK/empty" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then ok 'nothing to scan is an error'; else bad "empty tree gave rc=$rc"; fi

# A declared OWASP setting must not read as a gate.
TD="$ROOT/3-practice/TRUST-DEFAULTS-POLICY.adoc"
for key in host.owasp.asvs_level web.headers.profile; do
  row="$(grep -F "| \`$key\`" "$TD")" || row=''
  if grep -q 'declared' <<< "$row"; then ok "$key is marked declared"
  else bad "$key has no probe and is not marked declared"; fi
done
must="$(grep -A4 'no introduction of OWASP top 10' "$ROOT/.machine_readable/MUST.contractile")" || must=''
if grep -q 'check-outbound-requests.sh' <<< "$must"; then ok 'the OWASP MUST line names its probe'; else bad 'the OWASP MUST line names no probe'; fi

echo "check-outbound-requests-test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
