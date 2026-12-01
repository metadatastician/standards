#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# check-agda-trusted-base.sh: the shared gate of an Agda development's
# trusted base (PROOF-POLICY §8.4).  Home repositories pin it, with
# scripts/agda-postulates.js beside it, at one standards commit by sha256,
# like the other shared proof tools.
#
#   bash check-agda-trusted-base.sh --root FILE.agda --expect FILE|- \
#        [--include DIR]... [--cone-out FILE] -- AGDA-FLAG...
#
#   --root      the graded root module
#   --include   a source directory, passed to agda as -i (repeatable); the
#               development's modules are the cone modules found under these
#   --expect    the declared trusted base, one "module|name|BUILTIN THING" a
#               line: what the receipt writes as (trusted-base ...).  Read it
#               from the generator (`grade-receipt.sh --trusted-base`, the
#               receipt_trusted_base hook), so the gate checks the very list
#               the receipt records.  "-" reads standard input
#   --cone-out  also write the cone, one module a line, for a home check of
#               the receipt's input set
#   AGDA-FLAG   the gate's own flags (e.g. proof_flags), so the cone is the one
#               the proof gate checks
#   AGDA        the prover (default: agda); JS_RUNTIME the JavaScript runtime
#               for agda-postulates.js (default: bun, else node)
#
# What it checks, in order; any failure exits 1:
#   1. a live control on THIS prover: a module with two postulates on one
#      line, separated by a semicolon, must give both, so a reader that has
#      stopped finding postulates fails here first;
#   2. Agda type-checks the root under the given flags, writes the cone
#      (--dependency-graph) and its HTML pages (--html), and
#      agda-postulates.js lists every postulate Agda reports in the cone,
#      with its BUILTIN binding.  A page missing for a cone module is refused;
#   3. every module of the cone is the development's (under an --include) or
#      the prover's (under `agda --print-agda-dir`/lib/prim); any other fails;
#   4. no postulate is in a development module;
#   5. the prover's postulates are exactly --expect: the names and their
#      bindings, not the files they sit in.  An unbound one never matches.
# A prover pin bump that changes the list fails at 5 until the declared list
# is updated and the receipt is earned again (§8.4).
#
# The scan does not lex Agda.  Agda's own parser, scope checker and type
# checker decide what is declared, and its HTML backend reports each
# name's kind and definition site.  Layout, semicolons, comments, pragmas,
# literals and whitespace are therefore read exactly as the prover reads
# them.  Positive and negative controls: scripts/tests/agda-trusted-base-test.sh.
set -euo pipefail

die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
usage() { printf 'usage: %s --root FILE.agda --expect FILE|- [--include DIR]... [--cone-out FILE] -- AGDA-FLAG...\n' "${0##*/}" >&2; exit 2; }

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
reader="$here/agda-postulates.js"
[[ -f "$reader" ]] || die "agda-postulates.js is not beside this script ($reader): pin both"
root='' expect='' cone_out=''
includes=()
while (( $# )); do
  case "$1" in
    --root) root="${2:-}"; shift 2 ;;
    --include) includes+=("${2:-}"); shift 2 ;;
    --expect) expect="${2:-}"; shift 2 ;;
    --cone-out) cone_out="${2:-}"; shift 2 ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
flags=("$@")
[[ -n "$root" && -n "$expect" ]] || usage
[[ -f "$root" ]] || die "no root module $root"
for d in "${includes[@]}"; do [[ -d "$d" ]] || die "no include directory $d"; done
prover="${AGDA:-agda}"
command -v "$prover" >/dev/null || die "the prover ($prover) is not installed"
if [[ -n "${JS_RUNTIME:-}" ]]; then js="$JS_RUNTIME"
elif command -v bun >/dev/null; then js=bun
elif command -v node >/dev/null; then js=node
else die 'neither bun nor node is installed (set JS_RUNTIME)'; fi
# Agda prints Unicode names; the scan compares bytes.
export LC_ALL=C.UTF-8

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
if [[ "$expect" == - ]]; then cat > "$work/expect"; else
  [[ -f "$expect" ]] || die "no declared trusted base $expect"; cp -- "$expect" "$work/expect"; fi
grep -v -E '^[^|]+\|[^|]+\|BUILTIN [^|]+$' "$work/expect" > "$work/bad" || true
[[ -s "$work/bad" ]] && { cat "$work/bad" >&2; die 'a declared trusted-base line is not module|name|BUILTIN THING'; }

# 1. Live control.  Without --safe (a development may not postulate), with
# nothing but the prover's own modules.
mkdir -p "$work/control/Control"
printf '%s\n' 'module Control.Semicolon where' '' 'postulate A : Set; Hidden : Set' \
  > "$work/control/Control/Semicolon.agda"
( cd "$work/control" && "$prover" --no-libraries --html --html-dir=html Control/Semicolon.agda ) \
  > "$work/control.log" 2>&1 || { cat "$work/control.log" >&2; die 'the live control did not type-check'; }
"$js" "$reader" --html-dir "$work/control/html" | grep '^Control\.' > "$work/control.out" || true
printf '%s\n' 'Control.Semicolon|A|-' 'Control.Semicolon|Hidden|-' > "$work/control.want"
diff -u "$work/control.want" "$work/control.out" >&2 || die 'live control: the reader did not find both semicolon-separated postulates'
echo 'PASS: live control (two postulates on one line, both found)'

# 2. The cone and Agda's own report of it.
inc=(); for d in "${includes[@]}"; do inc+=(-i "$d"); done
"$prover" "${flags[@]}" "${inc[@]}" --dependency-graph="$work/cone.dot" \
  --html --html-dir="$work/html" "$root" > "$work/agda.log" 2>&1 \
  || { cat "$work/agda.log" >&2; die "agda refused $root under the gate's flags"; }
"$js" "$reader" --html-dir "$work/html" --cone "$work/cone.dot" > "$work/found" \
  || die 'agda-postulates.js refused the cone'
sed -n 's/.*label="\([^"]*\)".*/\1/p' "$work/cone.dot" | LC_ALL=C sort -u > "$work/cone"
[[ -s "$work/cone" ]] || die 'empty dependency graph'
[[ -n "$cone_out" ]] && cp -- "$work/cone" "$cone_out"

# 3. Who supplies each module.
prim="$("$prover" --print-agda-dir)/lib/prim"
: > "$work/dev"; : > "$work/supplied"
while IFS= read -r m; do
  rel="${m//.//}.agda"; where=''
  for d in "${includes[@]}"; do [[ -f "$d/$rel" ]] && { where=dev; break; }; done
  if [[ -z "$where" && -f "$prim/$rel" ]]; then where=supplied; fi
  [[ -n "$where" ]] || die "module $m of the cone is under no --include and not in $prim"
  printf '%s\n' "$m" >> "$work/$where"
done < "$work/cone"

# 4. No postulate in a development module.
awk -F'|' 'NR==FNR { dev[$0]=1; next } ($1 in dev)' "$work/dev" "$work/found" > "$work/dev-postulates"
if [[ -s "$work/dev-postulates" ]]; then
  cat "$work/dev-postulates" >&2; die 'a development module of the cone declares a postulate'
fi

# 5. The prover's postulates are exactly the declared list.
awk -F'|' 'NR==FNR { s[$0]=1; next } ($1 in s)' "$work/supplied" "$work/found" | LC_ALL=C sort > "$work/found-supplied"
LC_ALL=C sort "$work/expect" > "$work/expect.sorted"
if ! diff -u "$work/expect.sorted" "$work/found-supplied" >&2; then
  die 'the prover postulates of the cone differ from the declared trusted base (a "-" binding is a postulate no BUILTIN binds)'
fi
printf 'PASS: trusted base: %s prover postulates in %s prover-supplied modules, each BUILTIN-bound and declared; %s development modules, no postulate\n' \
  "$(wc -l < "$work/found-supplied" | tr -d ' ')" "$(wc -l < "$work/supplied" | tr -d ' ')" "$(wc -l < "$work/dev" | tr -d ' ')"
