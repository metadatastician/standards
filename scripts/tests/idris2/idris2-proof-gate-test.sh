#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Tests for scripts/idris2-proof-gate.sh. Needs Idris2 0.7.0, so it runs in
# echidna-verify.yml (DEDICATED_TESTS in scripts/run-shell-test-suite.sh).
#   Part 1 holds `decide` to the proved rule, over every row of
#          3-practice/proof-gate/proofs/gate-verdict-cases.tsv.
#   Part 2 plants one fault in each small proof: every one must be REFUSED (1).
#   Part 3 is sound proofs that look suspicious: every one must be PROVED (0).
#   Part 4 plants faults in this repository's own proofs, which must otherwise pass.
#   Part 5 breaks the toolchain: every case must be NOT CHECKED (2).
# Measured, not proved: a kind of fault not planted here may still get through.
# When one does, add it here first.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
GATE="$ROOT/scripts/idris2-proof-gate.sh"
CASES="$ROOT/3-practice/proof-gate/proofs/gate-verdict-cases.tsv"
WANT=0.7.0
REAL=(
  1-formats/k9/spec/proofs:HuntGate.idr
  2-protocols/k9-coordination/tools/validate/proofs:GrammarExtension.idr
  3-practice/fork-governance/proofs:ReportBack.idr
  3-practice/pin-verify/proofs:PinAccept.idr
  3-practice/proof-gate/proofs:GateVerdict.idr
)
unset GITHUB_ACTIONS # planted faults are not annotations on the pull request
command -v idris2 >/dev/null || { echo "cannot run: idris2 is not installed" >&2; exit 2; }
T="$(mktemp -d)"; trap 'rm -rf -- "${T:?}"' EXIT
failed=0
declare -A good=() total=()
expect() { # expect PART NAME WANTED_STATUS GOT_STATUS OUTPUT
  total[$1]=$((${total[$1]:-0} + 1))
  if [ "$3" = "$4" ]; then good[$1]=$((${good[$1]:-0} + 1)); return; fi
  failed=1; echo "FAIL [$1] $2: wanted exit $3, got $4"; printf '%s\n' "$5" | tail -n 8 | sed 's/^/    /'
}
gate() { out=$(bash "$GATE" --want "$WANT" "$@" 2>&1); rc=$?; }

# ---- 1: the decision rule
rows=0
while IFS= read -r row; do
  facts=${row%%$'\t'*}; rows=$((rows + 1)); args=(); for ((i = 0; i < ${#facts}; i++)); do args+=("${facts:i:1}"); done
  printf '%s\t%s\n' "$facts" "$(bash "$GATE" --decide "${args[@]+"${args[@]}"}")"
done < "$CASES" > "$T/decided"
if cmp -s "$T/decided" "$CASES" && [ "$rows" = 364 ]; then expect rule table 0 0 ''; else expect rule table 0 1 "$(diff "$T/decided" "$CASES" | head -n 5) rows=$rows"; fi

# ---- 2 and 3: small proofs. `bad NAME` and `ok NAME` read the module body.
H=$'module P\n%default total\n'
new() { mkdir -p "$T/$1"; { printf '%s\n' "$H"; cat; } > "$T/$1/P.idr"; }
bad() { new "bad/$1"; }
ok() { new "ok/$1"; }

bad false-theorem <<< $'f : 2 + 2 = 5\nf = Refl'
bad stated-not-proved <<< 'f : 2 + 2 = 5'
bad stated-not-proved-private <<< $'private\nf : 2 + 2 = 5\nexport\ng : 2 + 2 = 5\ng = f'
bad stated-not-proved-nested <<< $'namespace Q\n  export\n  f : 2 + 2 = 5'
bad stated-not-proved-where <<< $'g : 2 + 2 = 5\ng = h where\n  h : 2 + 2 = 5'
bad hole <<< $'f : 2 + 2 = 5\nf = ?todo'
bad hole-anonymous <<< $'f : 2 + 2 = 5\nf = ?'
bad believe-me <<< $'f : 2 + 2 = 5\nf = believe_me ()'
bad believe-me-qualified <<< $'f : 2 + 2 = 5\nf = Builtin.believe_me ()'
bad believe-me-primitive <<< $'f : 2 + 2 = 5\nf = prim__believe_me _ _ ()'
bad believe-me-in-interpolation <<< $'f : String\nf = "x\\{believe_me 5}"'
bad believe-me-after-comment <<< $'f : 2 + 2 = 5\nf = {- fine -} believe_me ()'
bad believe-me-after-nested-comment <<< $'f : 2 + 2 = 5\nf = {- a {- b -} c -} believe_me ()'
bad believe-me-after-quote-character <<< $'c : Char\nc = \'"\'\nf : 2 + 2 = 5\nf = believe_me \'"\''
bad believe-me-after-comment-in-string <<< $'s : String\ns = "{-"\nf : 2 + 2 = 5\nf = believe_me ()'
bad believe-me-after-multiline-string <<< $'s : String\ns = """\n  {-\n  """\nf : 2 + 2 = 5\nf = believe_me ()'
bad believe-me-after-operator <<< $'infixl 1 +--\n(+--) : a -> (a -> b) -> b\nx +-- g = g x\nf : 2 + 2 = 5\nf = () +-- believe_me'
bad assert-total <<< $'f : Nat -> Void\nf n = assert_total (f n)'
bad assert-smaller <<< $'f : Nat -> Void\nf n = f (assert_smaller n n)'
bad crash <<< $'f : Void\nf = assert_total (idris_crash "no")'
bad unsafe-io <<< $'import PrimIO\nf : IO Void -> Void\nf = unsafePerformIO'
bad foreign <<< $'%foreign "scheme:void"\nf : Int -> Void'
bad partial <<< $'partial\nf : Nat -> Void\nf n = f n'
bad covering <<< $'covering\nf : Nat -> Void\nf n = f n'
bad default-turned-off <<< $'%default partial\nf : Nat -> Void\nf n = f n'
bad elaborator <<< $'%language ElabReflection\nimport Language.Reflection'
bad does-not-terminate <<< $'f : Nat -> Void\nf n = f n'
bad missing-case <<< $'f : (n : Nat) -> n = 0\nf Z = Refl'
bad not-strictly-positive <<< $'data B = MkB (B -> Void)\nf : B -> Void\nf (MkB g) = g (MkB g)'
bad missing-import <<< $'z : 0 = 0\nz = Refl'
sed -i 's/^module P$/module P\nimport NoSuchModule/' "$T/bad/missing-import/P.idr"
bad syntax <<< 'f : = = ('
bad no-default-total <<< $'z : 0 = 0\nz = Refl'; sed -i '/^%default/d' "$T/bad/no-default-total/P.idr"
bad lie-in-imported-module <<< $'f : 2 + 2 = 5\nf = lie'
sed -i 's/^module P$/module P\nimport Q.R/' "$T/bad/lie-in-imported-module/P.idr"; mkdir "$T/bad/lie-in-imported-module/Q"
printf 'module Q.R\n%%default total\nexport\nlie : 2 + 2 = 5\nlie = believe_me ()\n' > "$T/bad/lie-in-imported-module/Q/R.idr"
bad gap-in-imported-module <<< $'f : 2 + 2 = 5\nf = lie'
sed -i 's/^module P$/module P\nimport R/' "$T/bad/gap-in-imported-module/P.idr"
printf 'module R\n%%default total\nexport\nlie : 2 + 2 = 5\n' > "$T/bad/gap-in-imported-module/R.idr"
mkdir "$T/bad/missing-file"

ok plain <<< $'f : (n : Nat) -> n + 0 = n\nf Z = Refl\nf (S k) = cong S (f k)'
ok named-in-comments <<< $'{- no believe_me, no ?hole,\n   no assert_total -}\n-- partial, covering, postulate\n||| Not idris_crash either.\nz : 0 = 0\nz = Refl -- %foreign'
ok named-in-string <<< $'s : String\ns = "believe_me is a ?hole, \\"partial\\" -- {- "\nz : 0 = 0\nz = Refl'
ok like-named <<< $'data Cov = Partial | Total\nisPartial : Cov -> Bool\nisPartial Partial = True\nisPartial Total = False\npartial\' : isPartial Partial = True\npartial\' = Refl'
ok absurd <<< $'f : 2 + 2 = 5 -> Void\nf Refl impossible'
ok quote-character <<< $'c : Char\nc = \'"\' -- believe_me\nz : 0 = 0\nz = Refl'
ok helper-module <<< $'f : (n : Nat) -> n = n\nf n = same n'
sed -i 's/^module P$/module P\nimport public R/' "$T/ok/helper-module/P.idr"
printf 'module R\n%%default total\nexport\nsame : (n : Nat) -> n = n\nsame n = Refl\n' > "$T/ok/helper-module/R.idr"

# Side by side: each run has its own directories.
mkdir "$T/res"
small() { bash "$GATE" --want "$WANT" "$T/$1:P.idr" > "$T/res/${1/\//+}.out" 2>&1; echo $? > "$T/res/${1/\//+}.rc"; }
for d in "$T"/bad/*/ "$T"/ok/*/; do
  while [ "$(jobs -rp | wc -l)" -ge "$(nproc)" ]; do wait -n; done
  d=${d%/}; small "${d#"$T"/}" &
done
wait
read_small() { out=$(cat "$T/res/$1.out"); rc=$(cat "$T/res/$1.rc"); }
for d in "$T"/bad/*/; do n=$(basename "$d"); read_small "bad+$n"; expect faults "$n" 1 "$rc" "$out"; done
for d in "$T"/ok/*/; do n=$(basename "$d"); read_small "ok+$n"; expect sound "$n" 0 "$rc" "$out"; done

# ---- 4: this repository's proofs, as they are and with a fault added
gate "${REAL[@]/#/$ROOT/}"; expect own "unchanged" 0 "$rc" "$out"
for e in "${REAL[@]}"; do
  f=${e#*:}
  for lie in 'planted : 2 + 2 = 5' $'planted : 2 + 2 = 5\nplanted = believe_me ()' $'planted : Nat -> Void\nplanted n = planted n'; do
    rm -rf "$T/own"; cp -r "$ROOT/${e%%:*}" "$T/own"; printf '\n%s\n' "$lie" >> "$T/own/$f"
    gate "$T/own:$f"; expect own "$f + ${lie%%$'\n'*}" 1 "$rc" "$out"
  done
done

# ---- 5: a broken toolchain says nothing about a proof
P="$T/ok/plain:P.idr"
fake() { mkdir -p "$T/fake/$1"; { echo '#!/bin/sh'; cat; } > "$T/fake/$1/idris2"; chmod +x "$T/fake/$1/idris2"; }
fake other-version <<< 'echo "Idris 2, version 0.8.0"'
fake longer-version <<< 'echo "Idris 2, version 10.7.0"'
fake silent <<< '[ "$1" = --version ] && echo "Idris 2, version 0.7.0"; exit 0'
fake hangs <<< '[ "$1" = --version ] && { echo "Idris 2, version 0.7.0"; exit; }; exec sleep 60'
fake broken <<< 'exit 127'
for d in "$T"/fake/*/; do
  out=$(IDRIS2_PROOF_GATE_TIMEOUT=2 PATH="$d:$PATH" bash "$GATE" --want "$WANT" "$P" 2>&1); rc=$?
  expect toolchain "$(basename "$d")" 2 "$rc" "$out"
done
# An error in the first line of a long answer, with status 0, is still seen.
fake long-answer <<< '[ "$1" = --version ] && { echo "Idris 2, version 0.7.0"; exit; }
case " $* " in *" --check "*) echo "Error: planted"; yes "1/1: Building P (P.idr)" | head -n 200000 ;; *) echo "P> No holes" ;; esac'
out=$(PATH="$T/fake/long-answer:$PATH" bash "$GATE" --want "$WANT" "$P" 2>&1); rc=$?
expect faults error-before-a-long-answer 1 "$rc" "$out"
gate; expect toolchain no-proofs-named 2 "$rc" "$out"
# A fault is still reported when the toolchain is broken.
out=$(PATH="$T/fake/broken:$PATH" bash "$GATE" --want "$WANT" "$T/bad/believe-me:P.idr" 2>&1); rc=$?
expect toolchain fault-without-idris2 1 "$rc" "$out"

echo "decision rule:     $rows cases, $([ -n "${good[rule]:-}" ] && echo "all as proved" || echo DIFFER)"
echo "faults caught:     ${good[faults]:-0} of ${total[faults]}"
echo "sound proofs kept: ${good[sound]:-0} of ${total[sound]}"
echo "own proofs:        ${good[own]:-0} of ${total[own]}"
echo "broken toolchain:  ${good[toolchain]:-0} of ${total[toolchain]} reported as it was"
exit "$failed"
