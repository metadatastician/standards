#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Fixture-only tests (stub gh; no network) for live-allowlist-census.sh and
# classify-allowlist-census.sh.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
canon="$root/config/settings/actions-allowlist.json"
fail() { echo "FAIL: $*" >&2; exit 1; }

# Stub gh: serves $FIX/<path with / -> __>.json; a file <name>.err makes that
# GET fail with "gh: ... (HTTP <code>)". Logs every call; any write-shaped
# argument aborts the test.
cat > "$tmp/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
for a in "$@"; do case "$a" in -X|--method|-f|-F|--input|--field|--raw-field) echo "WRITE ATTEMPT: $*" >> "$CALLS.bad"; exit 99 ;; esac; done
[ "$1" = api ] || exit 98
p="${2%%\?*}"; f="$FIX/${p//\//__}"
if [ -f "$f.err" ]; then echo "gh: $(cat "$f.err") (HTTP $(cat "$f.err" | grep -Eo '[0-9]{3}$'))" >&2; exit 1; fi
[ -f "$f.json" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
cat "$f.json"
GH
chmod +x "$tmp/gh"
export GH_BIN="$tmp/gh" CALLS="$tmp/calls" FIX="$tmp/fix"
mkdir -p "$FIX"; : > "$CALLS"

put() { cat > "$FIX/$1.json"; }
perm()  { jq -n --arg a "$2" '{enabled:true, allowed_actions:$a, sha_pinning_required:true}' | put "repos__${1/\//__}__actions__permissions"; }
sel()   { put "repos__${1/\//__}__actions__permissions__selected-actions"; }
full()  { jq '{github_owned_allowed, verified_allowed, patterns_allowed}' "$canon"; }
# canon minus the given entries, plus extras
mod() { jq -c --argjson drop "$1" --argjson add "$2" \
  '{github_owned_allowed, verified_allowed, patterns_allowed: ((.patterns_allowed - $drop) + $add)}' "$canon"; }

put "users__owner1" <<<'{"type":"User","login":"owner1"}'
put "user" <<<'{"login":"owner1"}'
cat <<'L' | put "user__repos"
[{"full_name":"owner1/full","private":false,"fork":false,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/plasma","private":true,"fork":false,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/broad","private":false,"fork":false,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/allpos","private":false,"fork":false,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/denied","private":false,"fork":false,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/badshape","private":false,"fork":false,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/weird","private":false,"fork":false,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/selfail","private":false,"fork":true,"archived":false,"owner":{"login":"owner1"}},
 {"full_name":"owner1/old","private":false,"fork":false,"archived":true,"owner":{"login":"owner1"}},
 {"full_name":"other/foreign","private":false,"fork":false,"archived":false,"owner":{"login":"other"}}]
L
perm owner1/full selected;  full | sel owner1/full
perm owner1/plasma selected # plasma: no rust-cache, no standards pattern
mod '["Swatinem/rust-cache@*","swatinem/rust-cache@*","metadatastician/standards/.github/workflows/*@*"]' '[]' | sel owner1/plasma
perm owner1/broad selected  # metadatastician/* but no rust-cache
mod '["Swatinem/rust-cache@*","swatinem/rust-cache@*","metadatastician/standards/.github/workflows/*@*"]' '["metadatastician/*"]' | sel owner1/broad
perm owner1/allpos all
echo 'gh: Forbidden (HTTP 403)' > "$FIX/repos__owner1__denied__actions__permissions.err"
echo '{"enabled":true,"allowed_actions":"selected"}' | put repos__owner1__badshape__actions__permissions
echo '{"github_owned_allowed":true}' | put repos__owner1__badshape__actions__permissions__selected-actions
echo '{"enabled":true,"allowed_actions":"unexpected"}' | put repos__owner1__weird__actions__permissions
perm owner1/selfail selected
echo 'gh: Forbidden (HTTP 403)' > "$FIX/repos__owner1__selfail__actions__permissions__selected-actions.err"

out="$tmp/out"
rc=0; bash "$root/scripts/live-allowlist-census.sh" --owner owner1 --delay 0 --out "$out" >"$tmp/stdout" 2>"$tmp/stderr" || rc=$?
[ "$rc" -eq 2 ] || fail "unknown repos must make the run INCOMPLETE (exit 2), got $rc: $(cat "$tmp/stderr")"
[ ! -e "$CALLS.bad" ] || fail "write attempt: $(cat "$CALLS.bad")"
grep -Eq ' (-X|--method|--input)' "$CALLS" && fail "non-GET call recorded"

row() { jq -c --arg r "$1" 'select(.repo==$r)' "$out/census.jsonl"; }
n=$(grep -c . "$out/census.jsonl"); [ "$n" -eq 8 ] || fail "expected 8 rows (archived and foreign repos excluded), got $n"
grep -q 'owner1/old\|other/foreign' "$out/census.jsonl" && fail "archived/foreign repo listed"

row owner1/full | jq -e '.status=="covered" and .missing_canon==[] and .posture=="selected" and .sha_pinning_required==true' >/dev/null || fail "full not covered"
# 403 must be UNKNOWN, never covered
row owner1/denied | jq -e '.status=="unknown" and .http_status=="403" and .failed_stage=="permissions" and (has("missing_canon")|not)' >/dev/null || fail "403 not UNKNOWN"
row owner1/selfail | jq -e '.status=="unknown" and .http_status=="403" and .failed_stage=="selected_actions" and .fork==true' >/dev/null || fail "selected-actions 403 not UNKNOWN"
row owner1/badshape | jq -e '.status=="unknown" and .failed_stage=="selected_actions_shape"' >/dev/null || fail "malformed reply not UNKNOWN"
row owner1/allpos | jq -e '.status=="not_selected" and .posture=="all" and .missing_canon==[]' >/dev/null || fail "all posture"
# plasma: all three missing
row owner1/plasma | jq -e '.status=="drift" and (.missing_canon|sort)==(["Swatinem/rust-cache@*","metadatastician/standards/.github/workflows/*@*","swatinem/rust-cache@*"]|sort)' >/dev/null || fail "plasma missing set"
# broad: metadatastician/* covers the standards reusable -> ONLY rust-cache missing
row owner1/broad | jq -e '.status=="drift" and (.missing_canon|sort)==["Swatinem/rust-cache@*","swatinem/rust-cache@*"]' >/dev/null || fail "broad repo must be missing rust-cache only"
# unsupported posture value: UNKNOWN with the raw value, never not_selected
row owner1/weird | jq -e '.status=="unknown" and .failed_stage=="permissions_shape" and .raw_value=="unexpected"' >/dev/null || fail "unsupported posture must be UNKNOWN with raw value"
# JCS-style: compact, sorted keys, ordered by repo
jq -c -S . "$out/census.jsonl" | diff -q - "$out/census.jsonl" >/dev/null || fail "census.jsonl not canonical (sorted compact)"
sort -c "$out/census.jsonl" || fail "census.jsonl not ordered"
jq -e '.verdict=="INCOMPLETE" and .repos_total==8 and .covered==1 and .drift==2 and .not_selected==1 and .unknown==4 and (.unknown_repos|length==4)' "$out/summary.json" >/dev/null || fail "summary counts: $(cat "$out/summary.json")"

# ---- classifier ----
cl="$tmp/classified.md"
bash "$root/scripts/classify-allowlist-census.sh" "$out/census.jsonl" > "$cl" || fail "classifier failed"
grep -q -- '--apply' "$cl" && fail "classifier emitted --apply"
grep -q '^scripts/widen-actions-allowlist.sh owner1/plasma$' "$cl" || fail "no widen command for plasma"
grep -q '^scripts/widen-actions-allowlist.sh owner1/broad$' "$cl" || fail "no widen command for broad"
grep -c '^scripts/widen-actions-allowlist.sh ' "$cl" | grep -qx 2 || fail "widen commands must be exactly the drifted repos"
grep -q '^scripts/widen-actions-allowlist.sh owner1/denied' "$cl" && fail "command offered for UNKNOWN repo"
grep -q '2 of 2 drifted repos' "$cl" || fail "rust-cache denominator"
grep -q '1 of 2 drifted repos' "$cl" || fail "standards denominator"
awk '/^## Missing the standards/{f=1} /^## Other/{f=0} f' "$cl" | grep -q 'owner1/broad' && fail "broad repo wrongly listed as missing standards pattern"
awk '/^## Missing the standards/{f=1} /^## Other/{f=0} f' "$cl" | grep -q 'owner1/plasma' || fail "plasma missing from standards list"
grep -q 'owner1/denied — stage permissions, HTTP 403' "$cl" || fail "UNKNOWN not listed"
grep -q '%' "$cl" && fail "percentage in output"

# custom canon is forwarded, quoted, into each widen command
bash "$root/scripts/classify-allowlist-census.sh" "$out/census.jsonl" --canon "$tmp/my canon.json" > "$tmp/c2.md"
grep -Fxq "scripts/widen-actions-allowlist.sh owner1/plasma '$tmp/my canon.json'" "$tmp/c2.md" || fail "canon not forwarded (quoted)"
grep -q -- '--apply' "$tmp/c2.md" && fail "--apply with canon"

# a lone unsupported posture alone must still exit 2 (INCOMPLETE)
printf 'owner1/weird\n' > "$tmp/rw.txt"; rc=0
bash "$root/scripts/live-allowlist-census.sh" --repos-file "$tmp/rw.txt" --delay 0 --out "$tmp/out3" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "unsupported posture alone must exit 2, got $rc"

# --repos-file: private/fork are unknown (null), never false
printf 'owner1/full\n' > "$tmp/rf.txt"
bash "$root/scripts/live-allowlist-census.sh" --repos-file "$tmp/rf.txt" --delay 0 --out "$tmp/out2" >/dev/null 2>&1 || fail "repos-file run"
jq -e '.private==null and .fork==null and .status=="covered"' "$tmp/out2/census.jsonl" >/dev/null || fail "repos-file private/fork must be null"

# empty/garbage input must not classify
: > "$tmp/empty"; if bash "$root/scripts/classify-allowlist-census.sh" "$tmp/empty" >/dev/null 2>&1; then fail "empty input accepted"; fi
echo "live-allowlist-census tests passed"
