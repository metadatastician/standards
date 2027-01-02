#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# derive-transfer-order.sh — regenerate the D97 transfer-order table
# (docs/audits/2026-12-15-transfer-order-d97.tsv, standards#1234 item A4) from
# a directory of shallow clones. It reads; it changes nothing under --estate.
#
# Method (the same as docs/audits/2026-12-15-transfer-order-d97.adoc):
#   candidates  catalog rows with owner = "hyperpolymath" and a
#               visibility_target other than "archive";
#   hard edges  `uses: OWNER/REPO...` lines in *.yml / *.yaml files under any
#               .github/ directory of a clone, owners hyperpolymath and
#               metadatastician, kept when the callee is a candidate;
#   lineage     repo R derives from template T when
#                 T = rsr-template-repo: at least 30% of T's files appear in R
#                     byte-identical at the same path, or
#                 T = iseriser: at least 50% of R's files appear in T the same
#                     way (the first rule wins; ties go to rsr-template-repo);
#   levels      level 0 = candidates nothing else depends on; remove them and
#               repeat. A cycle stops the run (exit 2).
#
# Usage:
#   scripts/derive-transfer-order.sh --catalog FILE --estate DIR --out FILE
#       [--alias DIRNAME=CATALOGNAME]...   a clone directory kept under an
#                                          old name, e.g. gv-clade-index=chora-registry
#       [--work DIR]                       keep per-repo hash lists here
#
# A candidate with no clone under --estate gets level "-" and is not measured.
# Files whose names hold a backslash or a newline are skipped (sha1sum
# escapes them). SHA-1 here only compares file bytes for equality; it is not
# a security use.
#
# Exit: 0 table written, 1 bad usage or input, 2 dependency cycle.

set -euo pipefail
export LC_ALL=C

RSR_TEMPLATE="rsr-template-repo"
ISERISER="iseriser"
RSR_COVERAGE_PERCENT=30   # share of the template's files found in the repo
ISER_SHARE_PERCENT=50     # share of the repo's own files found in the template
MAX_FILE_BYTES=300000

CATALOG="" ESTATE="" OUT="" WORK=""
declare -A ALIAS=()                       # clone dir name -> catalog name
# Renames that workflows still use: callee name seen -> catalog name.
declare -A CALLEE_RENAME=([panic-attacker]="panic-attack")
# Callees already outside the candidate set by design (the repo moved to the
# org): references to them are not edges between candidates.
SKIP_CALLEES=" standards "

die() { echo "derive-transfer-order: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --catalog) CATALOG="${2:-}"; shift 2 ;;
        --estate)  ESTATE="${2:-}"; shift 2 ;;
        --out)     OUT="${2:-}"; shift 2 ;;
        --work)    WORK="${2:-}"; shift 2 ;;
        --alias)
            case "${2:-}" in
                *=*) ALIAS["${2%%=*}"]="${2#*=}" ;;
                *) die "--alias wants DIRNAME=CATALOGNAME" ;;
            esac
            shift 2 ;;
        -h|--help) sed -n '2,36p' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done
[ -f "$CATALOG" ] || die "--catalog FILE is required and must exist"
[ -d "$ESTATE" ] || die "--estate DIR is required and must exist"
[ -n "$OUT" ] || die "--out FILE is required"

if [ -z "$WORK" ]; then
    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT
else
    mkdir -p "$WORK"
fi
mkdir -p "$WORK/h"

# 1. Candidates: name <TAB> tier <TAB> visibility_target, from the catalog.
# Keys are "name" or "owner/name"; only the part after the last slash is the
# name. The catalog is TOML with one [repos.KEY] table per repo; KEY is bare
# (name) or quoted ("owner/name").
awk '
    function flush() {
        if (key != "" && owner == "hyperpolymath" && vis != "archive") {
            n = key; sub(/^.*\//, "", n); print n "\t" tier "\t" vis
        }
    }
    /^\[repos\./ {
        flush(); key = $0; sub(/^\[repos\./, "", key); sub(/\][[:space:]]*$/, "", key)
        gsub(/"/, "", key)   # keys are bare (name) or quoted ("owner/name")
        owner = ""; vis = ""; tier = ""; next
    }
    /^\[/ { flush(); key = ""; next }
    key != "" && /^owner[[:space:]]*=/ { v = $0; sub(/^[^"]*"/, "", v); sub(/".*$/, "", v); owner = v }
    key != "" && /^visibility_target[[:space:]]*=/ { v = $0; sub(/^[^"]*"/, "", v); sub(/".*$/, "", v); vis = v }
    key != "" && /^tier[[:space:]]*=/ { v = $0; sub(/^[^"]*"/, "", v); sub(/".*$/, "", v); tier = v }
    END { flush() }
' "$CATALOG" | sort -u > "$WORK/candidates.tsv"
[ -s "$WORK/candidates.tsv" ] || die "no candidates found in $CATALOG"

# 2. Which candidates have a clone. Dir name = catalog name unless aliased.
declare -A DIR_OF=()      # catalog name -> clone dir
declare -A NAME_OF_DIR=() # clone dir -> catalog name
for dir in "${!ALIAS[@]}"; do NAME_OF_DIR["$dir"]="${ALIAS[$dir]}"; done
: > "$WORK/present.txt"
: > "$WORK/missing.txt"
while IFS=$'\t' read -r name _tier _vis; do
    dir="$name"
    for d in "${!ALIAS[@]}"; do
        [ "${ALIAS[$d]}" = "$name" ] && [ -d "$ESTATE/$d" ] && dir="$d"
    done
    if [ -d "$ESTATE/$dir" ]; then
        DIR_OF["$name"]="$dir"
        NAME_OF_DIR["$dir"]="$name"
        echo "$name" >> "$WORK/present.txt"
    else
        echo "$name" >> "$WORK/missing.txt"
    fi
done < "$WORK/candidates.tsv"
sort -o "$WORK/present.txt" "$WORK/present.txt"
sort -o "$WORK/missing.txt" "$WORK/missing.txt"

# 3. Hard edges: caller <SPACE> callee, one per pair.
: > "$WORK/hard.txt"
while IFS= read -r name; do
    dir="${DIR_OF[$name]}"
    find "$ESTATE/$dir" \( -name .git -o -name node_modules \) -prune -o \
        -type f \( -name '*.yml' -o -name '*.yaml' \) -path '*/.github/*' -print0 |
        xargs -0 -r grep -hiEo '^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' |
        sed -E 's/^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*//' |
        awk -F/ 'tolower($1) == "hyperpolymath" || tolower($1) == "metadatastician" { print $2 }' |
        sort -u |
        while IFS= read -r callee; do
            [ -n "${CALLEE_RENAME[$callee]:-}" ] && callee="${CALLEE_RENAME[$callee]}"
            [ -n "${NAME_OF_DIR[$callee]:-}" ] && callee="${NAME_OF_DIR[$callee]}"
            case "$SKIP_CALLEES" in *" $(printf '%s' "$callee" | tr 'A-Z' 'a-z') "*) continue ;; esac
            [ "$callee" = "$name" ] && continue
            echo "$name $callee"
        done >> "$WORK/hard.txt" || true
done < "$WORK/present.txt"
# Keep only edges whose callee is a present candidate.
sort -u "$WORK/hard.txt" | awk 'NR == FNR { ok[$1] = 1; next } ok[$2]' "$WORK/present.txt" - > "$WORK/hard.sorted"
mv "$WORK/hard.sorted" "$WORK/hard.txt"

# 4. Per-repo file lists: "path<TAB>sha1", sorted, for the lineage test.
while IFS= read -r name; do
    dir="${DIR_OF[$name]}"
    ( cd "$ESTATE/$dir" &&
        find . \( -name .git -o -name node_modules -o -name target -o -name _build -o -name deps \) -prune -o \
            -type f -size -$((MAX_FILE_BYTES + 1))c -print0 |
        # hypatia: allow rsr/4.1.5 -- SHA-1 is a byte-equality lineage fingerprint here, never a security digest; collisions only merge identical-content candidates for review
        xargs -0 -r sha1sum -- 2>/dev/null |
        { grep -v '^\\' || true; } |
        awk '{ h = $1; sub(/^[^ ]+  \.\//, ""); print $0 "\t" h }' |
        sort -u ) > "$WORK/h/$name"
done < "$WORK/present.txt"

# 5. Lineage: parent <TAB> child, from the two templates.
: > "$WORK/lineage.tsv"
for tmpl in "$RSR_TEMPLATE" "$ISERISER"; do
    [ -f "$WORK/h/$tmpl" ] || echo "derive-transfer-order: note: no clone of $tmpl, so nothing derives from it" >&2
done
tcount() { wc -l < "$WORK/h/$1" | tr -d ' '; }
while IFS= read -r name; do
    parent=""
    # Coverage rule (template files found in the repo); the larger share wins
    # and a tie goes to the later template name, as in the audit.
    best_num=0 best_den=1
    for tmpl in "$ISERISER" "$RSR_TEMPLATE"; do
        [ "$tmpl" = "$name" ] && continue
        [ -f "$WORK/h/$tmpl" ] || continue
        tn=$(tcount "$tmpl"); [ "$tn" -gt 0 ] || continue
        ov=$(comm -12 "$WORK/h/$name" "$WORK/h/$tmpl" | wc -l | tr -d ' ')
        if [ $((ov * 100)) -ge $((RSR_COVERAGE_PERCENT * tn)) ]; then
            # share ov/tn >= best_num/best_den  <=>  ov*best_den >= best_num*tn
            if [ $((ov * best_den)) -ge $((best_num * tn)) ]; then
                best_num=$ov best_den=$tn parent="$tmpl"
            fi
        fi
    done
    # Own-share rule for iseriser, only when no parent was set.
    if [ -z "$parent" ] && [ "$name" != "$ISERISER" ] && [ -f "$WORK/h/$ISERISER" ]; then
        rn=$(tcount "$name")
        if [ "$rn" -gt 0 ]; then
            ov=$(comm -12 "$WORK/h/$name" "$WORK/h/$ISERISER" | wc -l | tr -d ' ')
            if [ $((ov * 100)) -ge $((ISER_SHARE_PERCENT * rn)) ]; then parent="$ISERISER"; fi
        fi
    fi
    [ -n "$parent" ] && printf '%s\t%s\n' "$parent" "$name" >> "$WORK/lineage.tsv"
done < "$WORK/present.txt"
sort -o "$WORK/lineage.tsv" "$WORK/lineage.tsv"

# 6. Levels. Edges: a depends on b ("a b"); lineage child depends on parent.
{
    cat "$WORK/hard.txt"
    awk -F'\t' 'NR == FNR { ok[$1] = 1; next } ok[$1] { print $2 " " $1 }' "$WORK/present.txt" "$WORK/lineage.tsv"
} | sort -u > "$WORK/edges.txt"

awk '
    NR == FNR { node[++n] = $1; alive[$1] = 1; next }
    { dep_on[$2] = dep_on[$2] " " $1; if (!(($2 " " $1) in seen)) { seen[$2 " " $1] = 1 } }
    END {
        left = n; level = 0
        while (left > 0) {
            cnt = 0
            for (i = 1; i <= n; i++) {
                v = node[i]; if (!alive[v]) continue
                blocked = 0
                m = split(dep_on[v], who, " ")
                for (j = 1; j <= m; j++) if (alive[who[j]]) { blocked = 1; break }
                if (!blocked) { pick[++cnt] = v }
            }
            if (cnt == 0) { print "cycle" > "/dev/stderr"; exit 2 }
            for (k = 1; k <= cnt; k++) { print level "\t" pick[k]; alive[pick[k]] = 0; left-- }
            level++
        }
    }
' "$WORK/present.txt" "$WORK/edges.txt" > "$WORK/levels.tsv" || {
    echo "derive-transfer-order: dependency cycle among the candidates" >&2; exit 2; }

# 7. Table. depends_on and dependents come from the merged edge list; edges
# are sorted "a b" pairs, so each repo's depends_on is already in order.
{
    printf 'level\trepo\tdepends_on\tdependents\tlineage_parent\ttier\tvisibility_target\n'
    awk -F'\t' '
        FILENAME == ARGV[1] { lvl[$2] = $1; next }
        FILENAME == ARGV[2] { tier[$1] = $2; vis[$1] = $3; next }
        FILENAME == ARGV[3] { split($0, e, " "); on[e[1]] = on[e[1]] (on[e[1]] == "" ? "" : ";") e[2]; by[e[2]]++; next }
        FILENAME == ARGV[4] { parent[$2] = $1; next }
        END {
            for (r in lvl)
                printf "%s\t%s\t%s\t%d\t%s\t%s\t%s\n", lvl[r], r, on[r], by[r] + 0, parent[r], tier[r], vis[r]
        }
    ' "$WORK/levels.tsv" "$WORK/candidates.tsv" "$WORK/edges.txt" "$WORK/lineage.tsv" |
        sort -t"$(printf '\t')" -k1,1n -k2,2
    while IFS= read -r name; do
        printf -- '-\t%s\t\t\t\t?\tno clone under --estate\n' "$name"
    done < "$WORK/missing.txt"
} > "$WORK/table.tsv"

mkdir -p "$(dirname "$OUT")"
# Show the catalog name, and the clone directory when it differs.
was=""
for n in "${!DIR_OF[@]}"; do
    [ "$n" != "${DIR_OF[$n]}" ] && was="$was$n=${DIR_OF[$n]},"
done
awk -F'\t' -v OFS='\t' -v was="$was" '
    BEGIN { m = split(was, d, ","); for (i = 1; i <= m; i++) if (d[i] != "") { split(d[i], kv, "="); old[kv[1]] = kv[2] } }
    NR > 1 && ($2 in old) { $2 = $2 " (was " old[$2] ")" }
    { print }
' "$WORK/table.tsv" > "$OUT"

total=$(( $(wc -l < "$OUT") - 1 ))
echo "derive-transfer-order: wrote $OUT ($total rows; $(wc -l < "$WORK/missing.txt" | tr -d ' ') without a clone)" >&2
