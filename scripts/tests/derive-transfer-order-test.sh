#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# covers: derive-transfer-order.sh
# Fixtures for the D97 transfer-order derivation: a small fake estate with
# known edges, lineage, an alias, an archived repo, a repo with no clone, and a
# cycle. Each check has a positive case (the edge or row must appear) and a
# negative control (the near miss must not).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TOOL="$SCRIPT_DIR/../derive-transfer-order.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS=0
FAIL=0

check() { # name, expected, actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

mkrepo() { # dir
    mkdir -p "$ESTATE/$1/.github/workflows"
}
uses() { # dir, line (written verbatim into one workflow file)
    printf '%s\n' "$2" >> "$ESTATE/$1/.github/workflows/ci.yml"
}
files() { # dir, prefix, count : count files "prefix<i>" with fixed content
    local i
    for i in $(seq 1 "$3"); do printf 'content %s %s\n' "$2" "$i" > "$ESTATE/$1/$2$i.txt"; done
}
row() { awk -F'\t' -v r="$2" '$2 == r' "$1"; }

ESTATE="$WORK/estate"
mkdir -p "$ESTATE"

cat > "$WORK/catalog.toml" <<'TOML'
[meta]
generated = "test"

[repos.a]
owner = "hyperpolymath"
tier = "B"
visibility_target = "public"
[repos.b]
owner = "hyperpolymath"
tier = "B"
visibility_target = "public"
[repos.c]
owner = "hyperpolymath"
tier = "A"
visibility_target = "public"
[repos.arch]
owner = "hyperpolymath"
tier = "E"
visibility_target = "archive"
[repos."hyperpolymath/q"]
owner = "hyperpolymath"
tier = "C"
visibility_target = "private"
[repos.other]
owner = "metadatastician"
tier = "C"
visibility_target = "public"
[repos.gone]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
[repos.newname]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
[repos.rsr-template-repo]
owner = "hyperpolymath"
tier = "A"
visibility_target = "public"
[repos.child]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
[repos.loner]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
[repos.iseriser]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
[repos.isechild]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
[repos.isenot]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
TOML

for r in a b c arch q other oldname rsr-template-repo child loner iseriser isechild isenot; do mkrepo "$r"; done

# Edges. a -> b, a -> c(no: only b), b -> c, a -> newname via its OLD name.
uses a '      - uses: hyperpolymath/b/.github/workflows/x.yml@abc'
uses a '      - uses: hyperpolymath/oldname@v1'
uses a '      - uses: actions/checkout@v4'                              # external: ignored
uses a '      - uses: metadatastician/standards/.github/workflows/s.yml@abc' # already in org: ignored
uses a '      - uses: hyperpolymath/arch@v1'                            # archived callee: not a candidate
uses a '      # uses: hyperpolymath/c@v1'                               # commented: not an edge
uses b '      - uses: Hyperpolymath/c@v2'                               # owner case-insensitive
uses q '      - uses: hyperpolymath/q@v1'                               # self: ignored

# Lineage. Template has 10 files; child keeps 4 (40% >= 30%), loner keeps 2 (20%).
files rsr-template-repo t 10
for i in 1 2 3 4; do cp "$ESTATE/rsr-template-repo/t$i.txt" "$ESTATE/child/"; done
files child own 6
for i in 1 2; do cp "$ESTATE/rsr-template-repo/t$i.txt" "$ESTATE/loner/"; done
files loner own 8
# iseriser has 8 files; isechild has 6 files, 4 identical (67% of its own >= 50%);
# isenot has 4 files, 1 identical (25%).
files iseriser s 8
for i in 1 2 3 4; do cp "$ESTATE/iseriser/s$i.txt" "$ESTATE/isechild/"; done
files isechild x 2
cp "$ESTATE/iseriser/s1.txt" "$ESTATE/isenot/"
files isenot y 3

# newname's clone is kept under an old directory name; "oldname" has no entry
# of its own in the catalog.

OUT="$WORK/out.tsv"
"$TOOL" --catalog "$WORK/catalog.toml" --estate "$ESTATE" --alias oldname=newname --out "$OUT" 2> "$WORK/err.txt"
check "exit status" 0 "$?"

# Levels: a, child, isechild, loner, isenot, q, newname-leaf rows.
check "a is a leaf"            "0" "$(row "$OUT" a | cut -f1)"
check "a depends on b+newname" "b;newname" "$(row "$OUT" "a" | cut -f3)"
check "b is level 1"           "1" "$(row "$OUT" b | cut -f1)"
check "b depends on c"         "c" "$(row "$OUT" b | cut -f3)"
check "c is level 2"           "2" "$(row "$OUT" c | cut -f1)"
check "c has one dependent"    "1" "$(row "$OUT" c | cut -f4)"
check "commented uses is no edge (a has no c)" "b;newname" "$(row "$OUT" a | cut -f3)"
check "self call is no edge"   "0" "$(row "$OUT" q | cut -f1)"
check "archived repo has no row" "" "$(row "$OUT" arch)"
check "other owner has no row"   "" "$(row "$OUT" other)"
check "quoted owner/name key is read" "private" "$(row "$OUT" q | cut -f7)"

# Alias: the clone dir is oldname, the catalog name is newname.
check "alias row name"         "newname (was oldname)" "$(row "$OUT" "newname (was oldname)" | cut -f2)"

# Lineage.
check "child derives from rsr-template-repo" "rsr-template-repo" "$(row "$OUT" child | cut -f5)"
check "child depends on the template"        "rsr-template-repo" "$(row "$OUT" child | cut -f3)"
check "template is level 1 (child depends on it)" "1" "$(row "$OUT" rsr-template-repo | cut -f1)"
check "loner at 20% has no lineage"          "" "$(row "$OUT" loner | cut -f5)"
check "isechild derives from iseriser"       "iseriser" "$(row "$OUT" isechild | cut -f5)"
check "isenot at 25% has no lineage"         "" "$(row "$OUT" isenot | cut -f5)"
check "iseriser is level 1"                  "1" "$(row "$OUT" iseriser | cut -f1)"

# A candidate with no clone is listed, not measured.
check "gone has no clone"      "-" "$(row "$OUT" gone | cut -f1)"
check "gone note"              "no clone under --estate" "$(row "$OUT" gone | cut -f7)"

# Header.
check "header" $'level\trepo\tdepends_on\tdependents\tlineage_parent\ttier\tvisibility_target' "$(head -1 "$OUT")"

# Negative control: a cycle must stop the run with exit 2.
mkrepo x; mkrepo y
cat >> "$WORK/catalog.toml" <<'TOML'
[repos.x]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
[repos.y]
owner = "hyperpolymath"
tier = "C"
visibility_target = "public"
TOML
uses x '      - uses: hyperpolymath/y@v1'
uses y '      - uses: hyperpolymath/x@v1'
"$TOOL" --catalog "$WORK/catalog.toml" --estate "$ESTATE" --alias oldname=newname --out "$WORK/cycle.tsv" 2> "$WORK/cycle-err.txt"
check "cycle exits 2" 2 "$?"

# Usage errors exit 1.
"$TOOL" --estate "$ESTATE" --out "$WORK/none.tsv" 2> /dev/null
check "missing --catalog exits 1" 1 "$?"

echo "derive-transfer-order-test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
