#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Proves the shared Agda trusted-base scan of PROOF-POLICY §8.4
# (tools/agda-postulates, scripts/check-agda-trusted-base.sh) finds
# every postulate Agda declares, gives each its BUILTIN binding, and refuses
# what it must refuse.  Needs the pinned prover (Agda 2.6.4.3), and either
# AGDA_POSTULATES naming a built reader or cargo to build tools/agda-postulates.
#
# Reader (fixtures/agda-trusted-base/Fixture, one .expected per module):
#   Semicolon  two or more postulates on one line, split by explicit
#              semicolons: the bypass of a lexical scanner that stops at the
#              first colon (metadatastician/lintel#31 review)
#   Where      a where block and a nested module
#   Mutual     mutual, private and instance blocks
#   Decoys     "postulate" in line, block and nested comments, a pragma and a
#              string literal: none is a postulate
#   Builtins   BUILTIN-bound postulates, an unbound one, and a primitive,
#              which is not a postulate
#   Operators  names that HTML escapes
# and refusals (exit 3): two postulates with one name in a module, a page
# missing from the cone or outside it, an anchor it cannot read, an unknown
# entity.
# Gate (fixtures/agda-trusted-base/Dev): passes on the declared list, and
# fails on a missing, extra, rebound or malformed line, on a postulate in a
# development module, and on a prover whose Agda.Primitive hides an unlisted
# postulate behind a semicolon.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
GATE="$ROOT/scripts/check-agda-trusted-base.sh"
FIX="$ROOT/scripts/tests/fixtures/agda-trusted-base"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
export LC_ALL=C.UTF-8
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "  ok    $1"; }
bad() { fail=$((fail+1)); echo "  FAIL  $1"; }
AGDA="${AGDA:-agda}"
if [[ -n "${AGDA_POSTULATES:-}" ]]; then READER="$AGDA_POSTULATES"
else
  cargo build --quiet --release --locked --offline --manifest-path "$ROOT/tools/agda-postulates/Cargo.toml" \
    || { echo 'FAIL: could not build tools/agda-postulates' >&2; exit 1; }
  READER="$ROOT/tools/agda-postulates/target/release/agda-postulates"
fi
[[ -x "$READER" ]] || { echo "FAIL: no reader at $READER" >&2; exit 1; }
command -v "$AGDA" >/dev/null || { echo "FAIL: $AGDA is not installed: this test does not skip" >&2; exit 1; }
want_version='Agda version 2.6.4.3'
[[ "$("$AGDA" --version)" == "$want_version" ]] || { echo "FAIL: needs $want_version, found $("$AGDA" --version)" >&2; exit 1; }
echo "agda-trusted-base: $("$AGDA" --version), reader $READER"

cp -r "$FIX" "$WORK/fix"
# html DIR MODULE-FILE: Agda's pages and cone for one module of the fixtures.
html() {
  rm -rf "${WORK:?}/${1:?}"
  ( cd "$WORK/fix" && "$AGDA" --no-libraries --ignore-interfaces --html --html-dir="$WORK/$1" \
      --dependency-graph="$WORK/$1.dot" "$2" ) > "$WORK/$1.log" 2>&1
}
reader_rc() { local rc=0; "$READER" "$@" > "$WORK/out" 2> "$WORK/err" || rc=$?; echo "$rc"; }

echo '-- reader'
for src in "$FIX"/Fixture/*.agda; do
  m="$(basename "$src" .agda)"; [[ "$m" == Duplicate ]] && continue
  if ! html "$m" "Fixture/$m.agda"; then bad "$m: agda refused the fixture"; cat "$WORK/$m.log"; continue; fi
  rc="$(reader_rc --html-dir "$WORK/$m" --cone "$WORK/$m.dot")"
  if [[ "$rc" == 0 ]] && diff -u "$FIX/Fixture/$m.expected" "$WORK/out"; then ok "$m: every postulate, with its binding"
  else bad "$m (exit $rc)"; cat "$WORK/err"; fi
done
grep -q '^Fixture.Semicolon|Hidden|-$' "$FIX/Fixture/Semicolon.expected" \
  && ok 'Semicolon: the bypass case is in the expected list' || bad 'Semicolon: Hidden missing from Semicolon.expected'
grep -q 'primStringEquality' "$FIX/Fixture/Builtins.expected" \
  && bad 'Builtins: a primitive is listed as a postulate' || ok 'Builtins: a primitive is not a postulate'

if html Duplicate Fixture/Duplicate.agda; then
  rc="$(reader_rc --html-dir "$WORK/Duplicate")"
  [[ "$rc" == 3 ]] && grep -q 'two postulates named X' "$WORK/err" && ok 'refuses two postulates with one name' || bad "duplicate name (exit $rc)"
else bad 'Duplicate: agda refused the fixture'; fi

# Pages against the cone, and pages it cannot read.  Built from Semicolon.
cp -r "$WORK/Semicolon" "$WORK/missing"; rm "$WORK/missing/Agda.Primitive.html"
rc="$(reader_rc --html-dir "$WORK/missing" --cone "$WORK/Semicolon.dot")"
[[ "$rc" == 3 ]] && grep -q 'with no page: Agda.Primitive' "$WORK/err" && ok 'refuses a cone module with no page' || bad "missing page (exit $rc)"
cp -r "$WORK/Semicolon" "$WORK/extra"; cp "$WORK/extra/Fixture.Semicolon.html" "$WORK/extra/Fixture.Other.html"
rc="$(reader_rc --html-dir "$WORK/extra" --cone "$WORK/Semicolon.dot")"
[[ "$rc" == 3 ]] && grep -q 'outside the cone: Fixture.Other' "$WORK/err" && ok 'refuses a page outside the cone' || bad "extra page (exit $rc)"
cp -r "$WORK/Semicolon" "$WORK/attr"; sed -i '0,/class="Postulate"/s//class="Postulate" data-x="1"/' "$WORK/attr/Fixture.Semicolon.html"
rc="$(reader_rc --html-dir "$WORK/attr")"
[[ "$rc" == 3 ]] && ok 'refuses an anchor attribute it does not know' || bad "unknown attribute (exit $rc)"
cp -r "$WORK/Semicolon" "$WORK/ent"; sed -i '0,/>Hidden</s//>Hid\&bogus;den</' "$WORK/ent/Fixture.Semicolon.html"
rc="$(reader_rc --html-dir "$WORK/ent")"
[[ "$rc" == 3 ]] && grep -q 'unknown HTML entity' "$WORK/err" && ok 'refuses an unknown HTML entity' || bad "unknown entity (exit $rc)"
cp -r "$WORK/Semicolon" "$WORK/torn"; sed -i '0,/<\/a>/s///' "$WORK/torn/Fixture.Semicolon.html"
rc="$(reader_rc --html-dir "$WORK/torn")"
[[ "$rc" == 3 ]] && ok 'refuses an anchor it cannot read' || bad "torn anchor (exit $rc)"
rc="$(reader_rc --bogus)"; [[ "$rc" == 2 ]] && ok 'usage error is exit 2' || bad "usage (exit $rc)"

echo '-- gate'
declared="$WORK/declared"
printf '%s\n' 'Agda.Primitive|Level|BUILTIN LEVEL' 'Agda.Primitive|lzero|BUILTIN LEVELZERO' \
  'Agda.Primitive|lsuc|BUILTIN LEVELSUC' 'Agda.Primitive|_⊔_|BUILTIN LEVELMAX' > "$declared"
safe=(--safe --without-K --cubical-compatible --no-libraries --ignore-interfaces -W error)
gate() { # gate LABEL WANT-RC GREP ROOT EXPECT [FLAG...]
  local label=$1 want=$2 pat=$3 root=$4 expect=$5 rc=0; shift 5
  ( cd "$WORK/fix" && AGDA="$AGDA" AGDA_POSTULATES="$READER" bash "$GATE" --root "$root" --include . \
      --expect "$expect" --cone-out "$WORK/cone" -- "$@" ) > "$WORK/gate.out" 2>&1 || rc=$?
  if [[ "$rc" == "$want" ]] && grep -q -- "$pat" "$WORK/gate.out"; then ok "$label"
  else bad "$label (exit $rc, want $want)"; cat "$WORK/gate.out"; fi
}
gate 'passes on the declared list' 0 'PASS: trusted base: 4 prover postulates' Dev/Root.agda "$declared" "${safe[@]}"
grep -qx 'Dev.Lemma' "$WORK/cone" && grep -qx 'Agda.Builtin.Nat' "$WORK/cone" \
  && ok '--cone-out writes the cone' || bad '--cone-out'
grep -v lsuc "$declared" > "$WORK/short"
gate 'fails on an undeclared prover postulate' 1 '+Agda.Primitive|lsuc|BUILTIN LEVELSUC' Dev/Root.agda "$WORK/short" "${safe[@]}"
{ cat "$declared"; echo 'Agda.Primitive|Ghost|BUILTIN LEVEL'; } > "$WORK/long"
gate 'fails on a declared postulate the cone lacks' 1 '-Agda.Primitive|Ghost' Dev/Root.agda "$WORK/long" "${safe[@]}"
sed 's/BUILTIN LEVELSUC/BUILTIN LEVELMAX/' "$declared" > "$WORK/rebound"
gate 'fails on a changed binding' 1 'differ from the declared' Dev/Root.agda "$WORK/rebound" "${safe[@]}"
{ cat "$declared"; echo 'Agda.Primitive|Hidden|-'; } > "$WORK/unbound"
gate 'refuses to declare an unbound postulate' 1 'not module|name|BUILTIN' Dev/Root.agda "$WORK/unbound" "${safe[@]}"
gate 'fails on a postulate in a development module' 1 'Dev.Postulating|Sneaky|-' Dev/Postulating.agda "$declared" \
  --without-K --cubical-compatible --no-libraries --ignore-interfaces
gate 'reads the declared list from standard input' 0 'PASS: trusted base' Dev/Root.agda - "${safe[@]}" < "$declared"

# A prover whose Agda.Primitive hides an unlisted postulate on the line of a
# listed one.  Agda accepts it, and a --safe development can then use it.
tampered="$WORK/prover"
cp -r "$("$AGDA" --print-agda-dir)" "$tampered"; chmod -R u+w "$tampered"
find "$tampered" -name '*.agdai' -delete
sed -i 's/^  Level : LevelUniv$/  Level : LevelUniv; Hidden : Level/' "$tampered/lib/prim/Agda/Primitive.agda"
if ! grep -q 'Level : LevelUniv; Hidden : Level' "$tampered/lib/prim/Agda/Primitive.agda"; then
  bad 'could not build the tampered prover'
elif [[ "$(Agda_datadir="$tampered" "$AGDA" --print-agda-dir)" != "$tampered" ]]; then
  bad 'the prover does not honour Agda_datadir, so the tampered-prover control cannot run'
else
  Agda_datadir="$tampered" gate 'fails on a prover with a hidden postulate (semicolon)' 1 '+Agda.Primitive|Hidden|-' \
    Dev/Root.agda "$declared" "${safe[@]}"
fi

echo "agda-trusted-base: $pass passed, $fail failed"
(( fail == 0 ))
