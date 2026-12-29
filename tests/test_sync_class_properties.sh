#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# test_sync_class_properties.sh -- scripts/sync-class-properties.sh copies the
# settings class from the registry seed and decides nothing itself. Cases:
#
#   1. the class map carries class, areas (proof from clade-12 fv), chora id and
#      ring for every owner, and never lists 007;
#   2. the report: DRIFT for a wrong or unset property, UNCLASSIFIED for a repo
#      with no settings-class placement, SKIP for 007 (never read), nothing for
#      a repo already in sync, and no write without --apply;
#   3. --apply writes, reads back FIXED; a second run plans nothing;
#   4. the kill switch stops every write;
#   5. an owner whose live type disagrees with owners.json stops the run (exit 2)
#      before any write;
#   6. a settings-class scheme that is not strict, a repo with two placements, a
#      category not in the schema, and a seed failing deed_lint are refused (2).
#   6e. an entry with :status gone is not mapped, reported or read.
#
# No network: `gh` is a stateful stub on PATH.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="$here/scripts/sync-class-properties.sh"
seed="$here/tests/fixtures/settings/registry_praxis.deed"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

mkdir -p "$tmp/bin" "$tmp/state"
export STUB_STATE="$tmp/state" STUB_LOG="$tmp/gh.log" WRITE_PAUSE=0

cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Minimal stateful gh: repos/O/R, repos/O/R/properties/values, PATCH orgs/O/properties/values.
echo "$*" >> "$STUB_LOG"
method=GET; jqf=""; args=()
while [ $# -gt 0 ]; do
  case "$1" in
    api) shift ;;
    -X) method="$2"; shift 2 ;;
    --input) shift 2 ;;
    --jq) jqf="$2"; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
ep="${args[0]}"
out() { if [ -n "$jqf" ]; then jq -r "$jqf"; else cat; fi; }
case "$method $ep" in
  "GET repos/"*/properties/values)
    r="${ep#repos/}"; r="${r%/properties/values}"; f="$STUB_STATE/${r/\//__}.json"
    [ -f "$f" ] || exit 1
    jq '.props' "$f" | out ;;
  "GET repos/"*)
    r="${ep#repos/}"; f="$STUB_STATE/${r/\//__}.json"
    [ -f "$f" ] || exit 1
    jq '{full_name: .name, owner: {type: .type}}' "$f" | out ;;
  "PATCH orgs/"*/properties/values)
    o="${ep#orgs/}"; o="${o%/properties/values}"; body="$(cat)"
    for name in $(jq -r '.repository_names[]' <<<"$body"); do
      f="$STUB_STATE/${o}__${name}.json"
      jq --argjson b "$body" '.props = ([.props[] | select(.property_name as $p | ($b.properties | map(.property_name) | index($p)) | not)] + $b.properties)' "$f" > "$f.n" && mv "$f.n" "$f"
    done ;;
  *) echo "stub: unhandled $method $ep" >&2; exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

mk() { jq -n --arg n "$1" --arg t "${3:-Organization}" --argjson p "$2" '{name: $n, type: $t, props: $p}' > "$tmp/state/${1/\//__}.json"; }
reset() {
  rm -f "$tmp/state"/*.json "$tmp/gh.log"; : > "$tmp/gh.log"
  mk orgx/proofy '[{"property_name":"estate_class","value":"shared-joshua"}]'
  mk orgx/game '[]'
  mk orgx/loose '[]'
  mk orgx/007 '[]'
  mk orgx/done '[{"property_name":"estate_class","value":"sole-mpl"},{"property_name":"settings_ring","value":"all"},{"property_name":"chora_id","value":"00000000-0000-8000-8000-000000000005"}]'
}
cat > "$tmp/owners.json" <<'EOF'
{"owners": {"orgx": {"type": "Organization", "arm": "native"}, "me": {"type": "User", "arm": "per-repo"}}}
EOF
printf '%s\n' "# canary" "orgx/proofy" > "$tmp/canary.txt"
: > "$tmp/gcrypt.txt"
echo '{"repos": {}}' > "$tmp/lhr-none.json"
export LHR_CFG="$tmp/lhr-none.json"
export OWNERS_CFG="$tmp/owners.json" CANARY="$tmp/canary.txt" GCRYPT="$tmp/gcrypt.txt" KILL_FILE="$tmp/KILL"

run() { set +e; bash "$script" --seed "${SEED:-$seed}" "$@" > "$tmp/out" 2> "$tmp/err"; rc=$?; set -e; }

echo "1. class map"
reset; run --emit-map "$tmp/map.json"
[ "$rc" -eq 0 ] && pass "exit 0" || { bad "exit $rc: $(cat "$tmp/err")"; }
[ "$(jq -r '.repos["orgx/proofy"] | [.class, (.areas|join(",")), .ring] | join("|")' "$tmp/map.json")" = "sole-mpl|proof|canary" ] \
  && pass "proofy: class, proof area, canary ring" || bad "proofy map row wrong: $(jq -c '.repos["orgx/proofy"]' "$tmp/map.json")"
[ "$(jq -r '.repos["orgx/loose"].class' "$tmp/map.json")" = null ] && pass "unclassified stays null (no default)" || bad "loose got a class"
[ "$(jq -r '.repos | has("orgx/007")' "$tmp/map.json")" = false ] && pass "007 not in the map" || bad "007 in the map"
[ "$(jq -r '.repos["me/userrepo"].class' "$tmp/map.json")" = sole-mpl ] && pass "user-account repo in the map" || bad "user repo missing"

echo "2. report"
grep -q $'^DRIFT\torgx/proofy\testate_class\tsole-mpl\tshared-joshua' "$tmp/out" && pass "wrong class is DRIFT" || bad "no DRIFT for proofy"
grep -q $'^DRIFT\torgx/game\testate_class\tshared-joshua\tUNSET' "$tmp/out" && pass "unset class is DRIFT" || bad "no DRIFT for game"
grep -q $'^UNCLASSIFIED\torgx/loose' "$tmp/out" && pass "UNCLASSIFIED reported" || bad "no UNCLASSIFIED row"
grep -q $'^SKIP\torgx/007' "$tmp/out" && pass "007 SKIP" || bad "no SKIP for 007"
grep -q 'repos/orgx/007' "$tmp/gh.log" && bad "007 was read" || pass "007 never read"
grep -q $'\torgx/done\t' "$tmp/out" && bad "in-sync repo reported" || pass "in-sync repo silent"
grep -q PATCH "$tmp/gh.log" && bad "report wrote" || pass "report wrote nothing"
grep -q 'me/userrepo' "$tmp/gh.log" && bad "user-account repo read for properties" || pass "user arm not read for properties"

echo "3. apply, then idempotent"
reset; run --apply
[ "$rc" -eq 0 ] && pass "apply exit 0" || bad "apply exit $rc: $(cat "$tmp/err") $(grep FAIL "$tmp/out")"
grep -q $'^FIXED\torgx/proofy\testate_class\tsole-mpl' "$tmp/out" && pass "proofy FIXED" || bad "proofy not FIXED"
grep -q $'^FIXED\torgx/proofy\testate_area\tproof' "$tmp/out" && pass "proof area written" || bad "proof area not written"
grep -q 'orgs/orgx/properties/values' "$tmp/gh.log" && pass "org endpoint used" || bad "org endpoint not used"
: > "$tmp/gh.log"; run --apply
grep -q PATCH "$tmp/gh.log" && bad "second run wrote" || pass "second run writes nothing"

echo "4. kill switch"
reset; touch "$tmp/KILL"; run --apply; rm -f "$tmp/KILL"
grep -q PATCH "$tmp/gh.log" && bad "wrote under kill switch" || pass "no write under kill switch"
grep -q '^KILLED' "$tmp/out" && pass "KILLED reported" || bad "no KILLED row"
reset; SETTINGS_APPLY_KILL=1 run --apply
grep -q PATCH "$tmp/gh.log" && bad "wrote under SETTINGS_APPLY_KILL" || pass "variable kill switch honoured"

echo "5. owner type mismatch"
reset; mk orgx/proofy '[]' User; run --apply
[ "$rc" -eq 2 ] && pass "exit 2" || bad "exit $rc"
grep -q PATCH "$tmp/gh.log" && bad "wrote despite mismatch" || pass "no write"

echo "6. refusals"
sed 's/:id settings-class :kind strict/:id settings-class :kind judgement/' "$seed" > "$tmp/a_praxis.deed"
SEED="$tmp/a_praxis.deed" run; [ "$rc" -eq 2 ] && grep -q "must be :kind strict" "$tmp/err" && pass "non-strict scheme refused" || bad "non-strict accepted ($rc)"
sed 's/(placement :scheme settings-class :category shared-joshua :primary #t))/(placement :scheme settings-class :category shared-joshua :primary #t) (placement :scheme settings-class :category sole-mpl :primary #f))/' "$seed" > "$tmp/b_praxis.deed"
SEED="$tmp/b_praxis.deed" run; [ "$rc" -eq 2 ] && grep -q "more than one settings-class placement" "$tmp/err" && pass "two placements refused" || bad "two placements accepted ($rc)"
sed 's/(category :id out-of-scope :name "Out of scope")/(category :id out-of-scope :name "Out of scope") (category :id kinda :name "Kinda")/' "$seed" > "$tmp/c_praxis.deed"
SEED="$tmp/c_praxis.deed" run; [ "$rc" -eq 2 ] && grep -q "not an allowed estate_class value: kinda" "$tmp/err" && pass "unknown category refused" || bad "unknown category accepted ($rc)"
printf '(praxis-deed :schema-version "1.0.0"\n' > "$tmp/d_praxis.deed"
SEED="$tmp/d_praxis.deed" run; [ "$rc" -eq 2 ] && grep -q "fails deed_lint" "$tmp/err" && pass "seed failing lint refused" || bad "bad seed accepted ($rc)"
sed 's/(placement :scheme settings-class :category shared-joshua :primary #t))/(placement :scheme settings-class :category palimpsest :primary #t))/' "$seed" > "$tmp/e_praxis.deed"
SEED="$tmp/e_praxis.deed" run; [ "$rc" -eq 2 ] && grep -q "category the scheme does not declare" "$tmp/err" && pass "placement in an undeclared category refused" || bad "undeclared placement: rc=$rc $(cat "$tmp/err")"

echo "6b. an out-of-scope org repo is surfaced, never written"
sed 's/:description "unclassified"/:description "unclassified"\n        (placement :scheme settings-class :category out-of-scope :primary #t)/' "$seed" > "$tmp/f_praxis.deed"
reset; SEED="$tmp/f_praxis.deed" run --apply
grep -q $'^PROPERTY-NEEDED\torgx/loose\testate_class\tout-of-scope' "$tmp/out" && pass "PROPERTY-NEEDED reported" || bad "no PROPERTY-NEEDED row: $(cat "$tmp/out" "$tmp/err")"
grep -q 'orgx/loose' "$tmp/gh.log" && bad "out-of-scope repo read or written" || pass "out-of-scope repo not read or written"

echo "6c. areas sourced elsewhere are kept"
reset
mk orgx/proofy '[{"property_name":"estate_class","value":"sole-mpl"},{"property_name":"estate_area","value":["product"]}]'
run --apply
[ "$(jq -c '.props[] | select(.property_name=="estate_area") | .value | sort' "$tmp/state/orgx__proofy.json")" = '["product","proof"]' ] \
  && pass "product kept, proof added" || bad "areas now $(jq -c '.props' "$tmp/state/orgx__proofy.json")"
: > "$tmp/gh.log"; run --apply
grep -q 'PATCH' "$tmp/gh.log" && bad "second run rewrote areas" || pass "[product, proof] is in sync: no write"

echo "6d. a repository recorded twice is refused"
sed 's/(repo :name "game" :owner "orgx"/(repo :name "proofy" :owner "orgx"/' "$seed" > "$tmp/g_praxis.deed"
reset; SEED="$tmp/g_praxis.deed" run --emit-map "$tmp/gmap.json" --map-only
[ "$rc" -eq 2 ] && grep -q "recorded more than once" "$tmp/err" && [ ! -e "$tmp/gmap.json" ] \
  && pass "duplicate refused before any map is written" || bad "duplicate accepted: rc=$rc $(cat "$tmp/err")"

echo "6e. an entry with :status gone is left out of the map and the report"
sed 's/(repo :name "loose" :owner "orgx"/(repo :name "loose" :owner "orgx" :status gone/' "$seed" > "$tmp/h_praxis.deed"
grep -q ':status gone' "$tmp/h_praxis.deed" || bad "fixture edit for 6e did not apply"
reset; SEED="$tmp/h_praxis.deed" run --emit-map "$tmp/hmap.json"
[ "$rc" -eq 0 ] && jq -e '.repos | has("orgx/loose") | not' "$tmp/hmap.json" >/dev/null && jq -e '.repos | has("orgx/game")' "$tmp/hmap.json" >/dev/null \
  && ! grep -q 'orgx/loose' "$tmp/out" && ! grep -q 'orgx/loose' "$tmp/gh.log" \
  && grep -q 'skipped, :status gone in the registry: orgx/loose' "$tmp/err" \
  && pass "gone entry not mapped, reported or read; stderr names it" || bad "gone entry handled wrongly: rc=$rc $(cat "$tmp/err")"

echo "7. map only"
reset; run --emit-map "$tmp/map.json"; reset
run --emit-map "$tmp/map2.json" --map-only
[ "$rc" -eq 0 ] && [ ! -s "$tmp/gh.log" ] && cmp -s "$tmp/map.json" "$tmp/map2.json" \
  && pass "--map-only: same map, no GitHub call" || bad "--map-only rc=$rc calls=$(wc -l < "$tmp/gh.log")"
run --map-only --apply; [ "$rc" -eq 2 ] && pass "--map-only with --apply refused" || bad "--map-only --apply accepted ($rc)"

echo "8. linear_history_ready (O8): ruled repos only, both arms"
cat > "$tmp/lhr.json" <<'J'
{"repos": {"orgx/game": {"value": false, "ruling": "test: merge commits stay"},
           "me/userrepo": {"value": true, "ruling": "test: squash-only from now on"}}}
J
reset; LHR_CFG="$tmp/lhr.json" run --emit-map "$tmp/lmap.json"
[ "$rc" -eq 0 ] && pass "exit 0 with rulings" || bad "exit $rc: $(cat "$tmp/err")"
[ "$(jq -c '[.repos["me/userrepo"].linear_history_ready, .repos["orgx/game"].linear_history_ready, (.repos["orgx/proofy"] | has("linear_history_ready"))]' "$tmp/lmap.json")" = '[true,false,false]' ] \
  && pass "map carries ruled values (user arm too); unruled repos have none" || bad "map lhr wrong: $(jq -c '.repos | map_values(.linear_history_ready)' "$tmp/lmap.json")"
grep -q $'^DRIFT\torgx/game\tlinear_history_ready\tfalse\tUNSET' "$tmp/out" && pass "org property DRIFT for a ruled repo" || bad "no lhr DRIFT for game"
grep -q $'\torgx/proofy\tlinear_history_ready' "$tmp/out" && bad "unruled repo got an lhr row" || pass "unruled repo left as is"
reset; LHR_CFG="$tmp/lhr.json" run --apply
[ "$(jq -r '.props[] | select(.property_name=="linear_history_ready") | .value' "$tmp/state/orgx__game.json")" = false ] \
  && pass "apply writes the ruled value" || bad "lhr not written: $(jq -c .props "$tmp/state/orgx__game.json")"
: > "$tmp/gh.log"; LHR_CFG="$tmp/lhr.json" run --apply
grep -q PATCH "$tmp/gh.log" && bad "second run rewrote lhr" || pass "lhr idempotent"
for bodyname in 'nonbool|{"repos": {"orgx/game": {"value": "yes", "ruling": "x"}}}' \
                'noruling|{"repos": {"orgx/game": {"value": true}}}' \
                'unknown|{"repos": {"orgx/nowhere": {"value": true, "ruling": "x"}}}'; do
  n="${bodyname%%|*}"; printf '%s\n' "${bodyname#*|}" > "$tmp/lhr-$n.json"
  reset; rm -f "$tmp/lmap-$n.json"; LHR_CFG="$tmp/lhr-$n.json" run --emit-map "$tmp/lmap-$n.json" --map-only
  [ "$rc" -eq 2 ] && [ ! -e "$tmp/lmap-$n.json" ] && pass "lhr $n refused before any map" || bad "lhr $n accepted: rc=$rc"
done

[ "$fail" -eq 0 ] && echo "ALL PASS" || { echo "FAILURES"; exit 1; }
