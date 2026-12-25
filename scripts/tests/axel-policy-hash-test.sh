#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# AXEL policy hash (#1759): the published example carries a SHA3-512 hash that
# matches its own content, the schema accepts the new and the deprecated field,
# and nothing in the specification still asks a publisher for SHA-256.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
AXEL="$ROOT/2-protocols/axel"
EXAMPLE="$AXEL/public/.well-known/axel-policy.example-adult.json"
SCHEMA="$AXEL/schemas/axel-policy.schema.json"
PASS=0 FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "ok - $1"; else FAIL=$((FAIL + 1)); echo "not ok - $1: got '$2', want '$3'"; fi; }

# jq -cS equals JCS for this document: ASCII keys and strings, small integers.
digest() { jq -jcS 'del(.auditing.policy_hash_sha3_512, .auditing.policy_hash_sha256)' "$1" | openssl dgst -sha3-512 -r | cut -d' ' -f1; }

want="$(digest "$EXAMPLE")"
check 'the digest is 128 hex digits' "${#want}" 128
check 'the example hash matches its content' "$(jq -r '.auditing.policy_hash_sha3_512' "$EXAMPLE")" "$want"
check 'the example writes no SHA-256 hash' "$(jq '.auditing | has("policy_hash_sha256")' "$EXAMPLE")" false

tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
jq '.content.min_age = 3' "$EXAMPLE" > "$tmp"
check 'a changed policy no longer matches' "$([ "$(digest "$tmp")" = "$want" ] && echo same || echo different)" different

field() { jq -r --arg f "$1" --arg v "$2" '.properties.auditing.properties[$f].pattern as $p | if $p == null then "no field" else ($v | test($p) | tostring) end' "$SCHEMA"; }
check 'the schema accepts the example hash' "$(field policy_hash_sha3_512 "$want")" true
check 'the schema refuses a short SHA3-512 hash' "$(field policy_hash_sha3_512 "${want:0:64}")" false
check 'the schema still reads a SHA-256 hash' "$(field policy_hash_sha256 "${want:0:64}")" true
check 'the schema marks SHA-256 deprecated' "$(jq -r '.properties.auditing.properties.policy_hash_sha256.description | startswith("Deprecated")' "$SCHEMA")" true

rc=0; grep -q 'MUST NOT write `+auditing.policy_hash_sha256+`' "$AXEL/spec/policy.adoc" || rc=$?
check 'the specification forbids writing the SHA-256 hash' "$rc" 0

echo "axel-policy-hash-test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
