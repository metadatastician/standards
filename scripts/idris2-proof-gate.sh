#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# idris2-proof-gate.sh: check Idris2 proofs, with three answers instead of two.
#
#   exit 0  PROVED       every observation was made, and every one holds
#   exit 1  REFUSED      a fault was found in a proof
#   exit 2  NOT CHECKED  no fault was found, but something could not be checked
#                        (no Idris2, the wrong version, a timeout, no proofs)
#
# Exit 2 is not a pass and not a verdict on the proofs: look at the toolchain.
#
# Usage: idris2-proof-gate.sh --want VERSION DIR:FILE.idr...
#        idris2-proof-gate.sh --decide y|n|u...   (the decision rule alone)
#
# The rule that turns observations into an answer is proved in
# 3-practice/proof-gate/proofs/GateVerdict.idr, and `decide` below is held to it by
# scripts/tests/idris2/idris2-proof-gate-test.sh. The observations are tested there
# with planted faults. For each file, and each module beside it that it imports:
#
#   tool     Idris2 runs and is the wanted version
#   present  the file is there
#   source   it says `%default total`, and names nothing that lets a false
#            statement through (see BANNED)
#   check    `idris2 --check --total` accepts it. The exit status is not enough:
#            0.7.0 exits 0 on a missing import and on a missing file
#   holes    asked with `:m`, Idris2 answers that the module has no holes. This
#            catches a theorem that is stated and never proved, which --check
#            --total accepts
#
# Trusted, not checked: Idris2 itself and the prelude and base packages it ships.
# No other package is loaded. Idris2 0.7.0 accepts Type : Type, so it is not a
# consistent logic in principle: PROVED means "accepted by Idris2 with no way round
# it found", not "true beyond doubt".
set -uo pipefail

# believe_me also covers prim__believe_me. A pragma that runs elaborator scripts
# can build a banned name out of strings, so it is refused as well.
BANNED='believe_me|assert_[A-Za-z]|idris_crash|unsafe[A-Z]|(^|[^A-Za-z0-9_])(postulate|partial|covering)([^A-Za-z0-9_'"'"']|$)|%(foreign|extern|transform|unsafe|cg|runElab)|ElabReflection|\?[A-Za-z_]'
LIMIT=${IDRIS2_PROOF_GATE_TIMEOUT:-300}

usage() { sed -n '3,15s/^# \{0,1\}//p' "$0" >&2; exit 2; }

# decide y|n|u...: the rule of GateVerdict.idr. A fault outranks a gap, a gap
# outranks what holds, and no observation at all is not a pass.
decide() {
  local f v=proved
  [ $# -gt 0 ] || { echo not-checked; return; }
  for f in "$@"; do
    case $f in
      y) ;;
      n) v=refused ;;
      *) [ "$v" = refused ] || v=not-checked ;;
    esac
  done
  echo "$v"
}

# visible FILE: the source without the comments and strings that are safe to
# ignore. It only ever leaves out too little: a block comment ends at the first
# `-}`, a file with a multi-line or raw string keeps everything, and a string
# holding `\{` is kept, because that is code. So a banned name in code is never
# hidden; at worst one in an odd comment is reported.
visible() {
  if grep -qE '"""|#"' "$1"; then cat "$1"; return; fi
  awk '
    { s = $0; out = ""
      while (1) {
        if (inblock) {
          i = index(s, "-}"); if (!i) break
          s = substr(s, i + 2); inblock = 0; out = out " "; continue
        }
        if (s == "") break
        c = substr(s, 1, 1); prev = out == "" ? " " : substr(out, length(out), 1)
        if (match(s, /^\047(\\.[^\047]*|[^\\\047])\047/) && prev !~ /[A-Za-z0-9_\047]/) { out = out "C"; s = substr(s, RLENGTH + 1); continue }
        if (match(s, /^"([^"\\]|\\.)*"/)) {
          t = substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1)
          out = out (index(t, "\\{") ? t : "S"); continue
        }
        if (substr(s, 1, 2) == "{-") { inblock = 1; s = substr(s, 3); continue }
        if ((substr(s, 1, 2) == "--" || substr(s, 1, 3) == "|||") && prev !~ /[-:!#$%&*+.\/<=>?@\\^|~]/) break
        out = out c; s = substr(s, 2)
      }
      print out }' "$1"
}

# modules DIR FILE: the file and every module beside it that it imports.
modules() {
  local dir=$1 queue=("$2") seen=' ' f m p
  while [ ${#queue[@]} -gt 0 ]; do
    f=${queue[0]}; queue=("${queue[@]:1}")
    case $seen in *" $f "*) continue ;; esac
    seen+="$f "; printf '%s\n' "$f"
    [ -f "$dir/$f" ] || continue
    while read -r m; do
      p="${m//.//}.idr"; [ -f "$dir/$p" ] && queue+=("$p")
    done < <(sed -nE 's/^[[:space:]]*import[[:space:]]+(public[[:space:]]+)?([A-Za-z0-9_.'"'"']+).*$/\2/p' "$dir/$f")
  done
}

note() { printf '  %-8s %s\n' "$1" "$2"; }
fault() { note "$1" "FAULT: $2"; [ "${GITHUB_ACTIONS:-}" = true ] && echo "::error file=$where::proof refused: $2"; }
gap() { note "$1" "NOT CHECKED: $2"; [ "${GITHUB_ACTIONS:-}" = true ] && echo "::error::not a proof failure, the check could not run: $2"; }

if [ "${1:-}" = --decide ]; then shift; decide "$@"; exit 0; fi
if [ "${1:-}" != --want ] || [ $# -lt 2 ]; then usage; fi
want=$2; shift 2
where='' facts=()

got=$(timeout 30 idris2 --version 2>&1); rc=$?
tool=u
if [ $rc -eq 0 ] && [[ " $got" =~ [^0-9.]"$want"([^0-9.]|$) ]]; then tool=y; fi
echo "toolchain: ${got:-no answer from idris2}"
if [ $tool = y ]; then
  exe=$(readlink -f "$(command -v idris2)"); echo "sha256: $(sha256sum "$exe" | cut -d' ' -f1)  $exe"
else
  gap tool "wanted Idris2 $want"
fi
[ $# -gt 0 ] || gap proofs "no proof was named"
[ $# -eq 0 ] || facts+=("$tool")

work=$(mktemp -d) || { gap work "no temporary directory"; exit 2; }
trap 'rm -rf -- "${work:?}"' EXIT
n=0
for entry in "$@"; do
  dir=${entry%%:*}; top=${entry#*:}
  while read -r file; do
    where="$dir/$file"; n=$((n + 1)); echo "$where"
    if [ ! -f "$where" ]; then fault present "the file is missing"; facts+=(n); continue; fi
    facts+=(y)

    bad=''
    grep -q '^%default total[[:space:]]*$' "$where" || bad="no '%default total'"
    if hits=$(visible "$where" | grep -nE "$BANNED"); then bad="${bad:+$bad; }$(printf '%s' "$hits" | head -n 3 | tr '\n' ' ')"; fi
    if [ -n "$bad" ]; then fault source "$bad"; facts+=(n); else note source ok; facts+=(y); fi

    if [ $tool != y ]; then facts+=(u u); continue; fi
    out=$(cd "$dir" && timeout "$LIMIT" idris2 --no-color --build-dir "$work/$n" --check --total "$file" 2>&1 </dev/null); rc=$?
    if [ $rc -ge 124 ]; then
      gap check "idris2 was stopped (status $rc, limit ${LIMIT}s)"; facts+=(u u); continue
    fi
    if [ $rc -ne 0 ] || printf '%s\n' "$out" | grep -qiE '^([a-z]+ )?error'; then
      printf '%s\n' "$out" | head -n 20 | sed 's/^/    | /'; fault check "idris2 --check --total refused it"; facts+=(n)
      continue # what a module that did not load says about its holes means nothing
    fi
    note check ok; facts+=(y)

    module=$(sed -nE 's/^module[[:space:]]+([A-Za-z0-9_.]+).*$/\1/p' "$where" | head -n 1)
    ans=$(cd "$dir" && printf ':m\n' | timeout "$LIMIT" idris2 --no-color --no-banner --build-dir "$work/$n" "$file" 2>&1)
    if [ -n "$module" ] && grep -qxF "$module> No holes" <<<"$ans"; then
      note holes none; facts+=(y)
    elif grep -qE '[0-9]+ holes?:' <<<"$ans"; then
      fault holes "stated but not proved: $(sed -nE 's/^.*[0-9]+ holes?: *//p' <<<"$ans" | head -n 1)"; facts+=(n)
    else
      gap holes "Idris2 did not answer :m for ${module:-a file with no module line}"; facts+=(u)
    fi
  done < <(modules "$dir" "$top")
done

v=$(decide "${facts[@]+"${facts[@]}"}")
case $v in
  proved) echo "PROVED: $n module(s)"; exit 0 ;;
  refused) echo "REFUSED: a fault was found (above)"; exit 1 ;;
  *) echo "NOT CHECKED: this is not a pass, and not a fault in a proof"; exit 2 ;;
esac
