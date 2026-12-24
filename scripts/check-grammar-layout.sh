#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# check-grammar-layout.sh: every canonical ABNF grammar keeps the deed layout.
#
#   bash scripts/check-grammar-layout.sh [ROOT]
#
# Owner ruling 2026-12-24 ("the deed thing" for every grammar): deed.abnf's
# layout (standards#837) is the rule for every canonical grammar, so it is
# checked rather than kept by habit. In ROOT (default: the repository this
# script is in), over the files git tracks:
#
#   L1  A live grammar (an *.abnf file outside 9-archive/ and outside an
#       archive/ directory) has a name with no version in it: no "_v1.2".
#   L2  A live grammar states its version on its title line (", vX.Y.Z"), and
#       when it carries a CHANGELOG, the newest entry (the first one) ends at
#       that version.
#   L3  An archived grammar is <dir>/archive/<name>.abnf_vX.Y.Z[-tag], beside
#       a live <dir>/<name>.abnf, and its title line names the version its
#       file name says.
#   L4  No live file refers to a grammar by a versioned *.abnf name. A pinned
#       URL (/blob/<40-hex commit>/) is exempt: it names a fixed revision and
#       still resolves. So are dated records (EXEMPT_PREFIXES below).
#
# Exit 0 conforming, 1 a rule fails, 2 usage error.
set -uo pipefail

ROOT="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"
[ -d "$ROOT" ] || { echo "check-grammar-layout: no such directory: $ROOT" >&2; exit 2; }
cd "$ROOT" || exit 2
git rev-parse --git-dir >/dev/null 2>&1 || { echo "check-grammar-layout: $ROOT is not a git work tree" >&2; exit 2; }

# Dated records quote the names that were current when they were written.
EXEMPT_PREFIXES=(9-archive/ docs/reorg/ docs/audits/ docs/estate-reconciliation/ docs/RECONCILIATION-)

FAILS=0
fail() { echo "FAIL $1: $2"; FAILS=$((FAILS + 1)); }
exempt() {
  local p
  for p in "${EXEMPT_PREFIXES[@]}"; do [[ "$1" == "$p"* ]] && return 0; done
  return 1
}

SEMVER='[0-9]+\.[0-9]+\.[0-9]+'
title_version() { grep -m1 -oE "^; .*, v$SEMVER" "$1" | grep -oE "$SEMVER\$"; }
newest_change() { grep -m1 -oE "CHANGELOG \(v${SEMVER}[^)]*(->|→) ?v$SEMVER" "$1" | grep -oE "$SEMVER\$"; }

mapfile -d '' TRACKED < <(git ls-files -z --cached --others --exclude-standard)
LIVE=() ARCHIVED=()
for f in ${TRACKED+"${TRACKED[@]}"}; do
  [[ "$f" == 9-archive/* ]] && continue
  [ -f "$f" ] || continue
  if [[ "$f" == */archive/*.abnf_v* ]]; then ARCHIVED+=("$f")
  elif [[ "$f" == *.abnf ]]; then LIVE+=("$f"); fi
done

for f in ${LIVE+"${LIVE[@]}"}; do
  [[ "$f" == */archive/* ]] && { fail L3 "$f: an archived grammar must be named <name>.abnf_vX.Y.Z"; continue; }
  [[ "$(basename "$f")" =~ _v[0-9] ]] && fail L1 "$f: a live grammar's name carries a version; move it to the deed layout"
  v="$(title_version "$f")"
  if [ -z "$v" ]; then
    fail L2 "$f: no ', vX.Y.Z' on a title comment line"
  else
    c="$(newest_change "$f")"
    [ -n "$c" ] && [ "$c" != "$v" ] && fail L2 "$f: title says v$v but the newest CHANGELOG entry ends at v$c"
  fi
done

for f in ${ARCHIVED+"${ARCHIVED[@]}"}; do
  base="$(basename "$f")"
  name="${base%%.abnf_v*}.abnf"
  want="$(grep -oE "^$SEMVER" <<< "${base##*.abnf_v}")"
  live="$(dirname "$(dirname "$f")")/$name"
  [ -f "$live" ] || fail L3 "$f: no live grammar $live beside its archive"
  # The title line, which may carry a tag after the version ("v0.1.0 DRAFT").
  got="$(grep -m1 -oE "^; [^,]*, v$SEMVER" "$f" | grep -oE "$SEMVER\$")"
  [ "$got" = "$want" ] || fail L3 "$f: its name says v$want but its title says v${got:-<none>}"
done

# L4: a versioned grammar name in a live file.
while IFS= read -r hit; do
  file="${hit%%:*}"
  exempt "$file" && continue
  [[ "$file" == */archive/* ]] && continue
  line="${hit#*:}"; line="${line#*:}"
  rest="$(sed -E 's#/blob/[0-9a-f]{40}/[^ )>`"]*##g' <<< "$line")"
  grep -qE '[A-Za-z0-9_-]+_v[0-9]+(\.[0-9]+)*\.abnf' <<< "$rest" || continue
  fail L4 "${hit%%:*}:$(cut -d: -f2 <<< "$hit"): names a versioned grammar file: $(grep -oE '[A-Za-z0-9_-]+_v[0-9]+(\.[0-9]+)*\.abnf' <<< "$rest" | head -n1)"
done < <(git grep -nIE '[A-Za-z0-9_-]+_v[0-9]+(\.[0-9]+)*\.abnf' -- . 2>/dev/null)

echo "check-grammar-layout: ${#LIVE[@]} live grammars, ${#ARCHIVED[@]} archived, $FAILS failure(s)"
[ "$FAILS" -eq 0 ]
