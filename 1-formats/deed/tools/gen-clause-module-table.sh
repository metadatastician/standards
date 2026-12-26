#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Regenerate the clause module table of spec/DEED-GRAMMAR-SPEC.adoc from the
# headers of spec/abnf/clauses/*.abnf.
#
# Generated: the rows present, their order, "Module and version", a DRAFT
# status, and the module count. Kept from the existing table: "Receipt", "What
# checks it", and a status other than DRAFT (PROPOSED, RATIFIED), which no
# header states. A module with no row gets one marked TODO, which --check
# refuses until someone writes it.
#
# Usage: gen-clause-module-table.sh [--check] [DEED_DIR]
set -euo pipefail

check=0
if [ "${1:-}" = "--check" ]; then check=1; shift; fi
root=${1:-$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)}
spec="$root/spec/DEED-GRAMMAR-SPEC.adoc"
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT

# One line per module: name, version, DRAFT or "-".
for f in "$root"/spec/abnf/clauses/*.abnf; do
  title=$(sed -n '4,7p' "$f" | tr '\n' ' ')
  [[ $title =~ ,\ v([0-9]+\.[0-9]+\.[0-9]+)(.*) ]] || { echo "gen-clause-module-table: no version in the header of $f" >&2; exit 1; }
  version=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]}
  rest=${rest%%; Prose*}; rest=${rest%%; Where*}
  mark=-; [[ $rest == *DRAFT* ]] && mark=DRAFT
  printf '%s %s %s\n' "${f##*/}" "$version" "$mark"
done | LC_ALL=C sort > "$tmp/modules"

LC_ALL=C awk -v modules="$tmp/modules" '
  function flush(   name) {
    if (row == "") return
    name = row; sub(/^\| `/, "", name); sub(/`.*/, "", name)
    n = split(row, part, "\n")
    status[name] = part[2]; sub(/^\| /, "", status[name])
    tail = ""
    for (i = 3; i <= n; i++) tail = tail part[i] "\n"
    kept[name] = tail
    row = ""
  }
  function emit(   line, m, s) {
    while ((getline line < modules) > 0) {
      split(line, m, " ")
      if (m[3] == "DRAFT") s = "DRAFT"
      else if (status[m[1]] != "" && status[m[1]] != "DRAFT") s = status[m[1]]
      else s = "PROPOSED"
      printf "\n| `%s` %s\n| %s\n", m[1], m[2], s
      printf "%s", (m[1] in kept) ? kept[m[1]] : "| TODO\n| TODO\n"
    }
    print "|==="
  }
  BEGIN { while ((getline line < modules) > 0) count++; close(modules) }
  /^\[\[clause-modules\]\]$/ { section = 1 }
  section && /^`abnf\/clauses\/` holds [0-9]+ modules\./ { sub(/holds [0-9]+ modules/, "holds " count " modules") }
  table == 0 && section && /^\|===$/ { table = 1; print; next }
  table == 1 {                       # the column headings and the blank after
    print
    if ($0 == "") table = 2
    else next
    next
  }
  table == 2 {
    if ($0 == "|===") { flush(); table = 3; section = 0; emit_after = 1; emit(); next }
    if ($0 == "") { flush(); next }
    row = (row == "") ? $0 : row "\n" $0
    next
  }
  { print }
' "$spec" > "$tmp/new"

# The heading line is followed by one blank; emit() adds the blank before each row.
awk 'prev == "| Module and version | Status | Receipt | What checks it" && $0 == "" { getline nxt; if (nxt == "") { print; prev = nxt; next } print ""; print nxt; prev = nxt; next } { print; prev = $0 }' "$tmp/new" > "$tmp/out"

if [ "$check" = 1 ]; then
  diff -u "$spec" "$tmp/out" || { echo "gen-clause-module-table: the table is stale; run $0" >&2; exit 1; }
  section=$(sed -n '/^\[\[clause-modules\]\]/,/^== [^C]/p' "$spec")
  if grep -qx '| TODO' <<<"$section"; then
    echo "gen-clause-module-table: fill in the TODO cells of the clause module table" >&2; exit 1
  fi
else
  cp "$tmp/out" "$spec"
fi
