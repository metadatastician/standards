#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# test_census_linear_history.sh -- scripts/census-linear-history.sh reads each
# default branch and records linear_history_ready; sync-class-properties.sh
# consumes the result. Cases:
#
#   1. a linear default branch -> true (LINEAR); a merge commit -> false (MERGES);
#      merges only on a non-default branch -> true (the default branch is read);
#      a merge inside a merged side branch is counted too (not first-parent only);
#   2. fail closed -> null (UNKNOWN): a repository that cannot be cloned, an
#      empty repository, a clone that times out, a truncated (--depth) history
#      with no merge; a merge inside a truncated history is still false;
#   3. 007 (any owner) and out-of-scope repositories are never read;
#   4. read-only: git is only cloned and walked, gh is never called;
#   5. refused input (exit 2, no output): missing --out, both or neither input,
#      a malformed name, a duplicate, a bad --depth;
#   6. sync-class-properties.sh --linear-history: measured values reach the
#      map with their source, a ruling wins over the census, null stays unknown,
#      a census entry outside the registry is ignored, a bad value is refused.
#
# No network: fixture repositories are served over file://, git is a logging
# wrapper around the real git, and gh is a stub that fails if called.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
census="$here/scripts/census-linear-history.sh"
sync="$here/scripts/sync-class-properties.sh"
seed="$here/tests/fixtures/settings/registry_praxis.deed"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "  PASS: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

real_git="$(command -v git)"
mkdir -p "$tmp/bin" "$tmp/remotes"
export GIT_LOG="$tmp/git.log" GH_LOG="$tmp/gh.log"
: > "$GIT_LOG"; : > "$GH_LOG"
cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "\$GIT_LOG"
# A clone of any repository named "slow" hangs, to exercise --timeout.
case "\$*" in clone*/slow\ *) exec sleep 30 ;; esac
exec "$real_git" "\$@"
STUB
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"; exit 1
STUB
chmod +x "$tmp/bin/git" "$tmp/bin/gh"

# ── Fixture remotes (built with the real git, outside the log) ────────────
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { "$real_git" -C "$w" "$@" >/dev/null 2>&1; }
newrepo() { # owner/name default-branch
  w="$tmp/work/$1"; mkdir -p "$w"; "$real_git" init -q -b "$2" "$w"
}
commit() { echo "$1" > "$w/$1.txt"; g add "$1.txt"; g commit -q -m "$1"; }
publish() { # owner/name
  mkdir -p "$tmp/remotes/${1%/*}"
  "$real_git" clone -q --bare "$w" "$tmp/remotes/$1" 2>/dev/null
  "$real_git" -C "$tmp/remotes/$1" config uploadpack.allowFilter true
}

newrepo orgx/proofy main; commit a; commit b; commit c; publish orgx/proofy          # linear
newrepo orgx/game main; commit a; g checkout -q -b side; commit s
g checkout -q main; commit m; g merge -q --no-ff -m merge side; commit after; publish orgx/game  # one merge
newrepo orgx/trunky trunk; commit a; commit b; g checkout -q -b other; g checkout -q -b x; commit x
g checkout -q other; commit o; g merge -q --no-ff -m merge-on-other x; g checkout -q trunk; publish orgx/trunky
newrepo orgx/deep main; commit a; g checkout -q -b f1; commit f; g checkout -q -b f2; commit f2
g checkout -q f1; commit f1b; g merge -q --no-ff -m inner f2; g checkout -q main; commit m1
g merge -q --no-ff -m outer f1; commit tip; publish orgx/deep      # 2 merges, 1 on the first-parent line
newrepo orgx/oldmerge main; commit a; g checkout -q -b s; commit s; g checkout -q main; commit m
g merge -q --no-ff -m merge s; commit t1; commit t2; commit t3; publish orgx/oldmerge
mkdir -p "$tmp/remotes/orgx"; "$real_git" init -q --bare "$tmp/remotes/orgx/empty"
newrepo orgx/slow main; commit a; publish orgx/slow
newrepo orgx/007 main; commit a; publish orgx/007
newrepo other/007 main; commit a; publish other/007

export PATH="$tmp/bin:$PATH" GIT_URL_BASE="file://$tmp/remotes"
run() { set +e; bash "$census" "$@" > "$tmp/out" 2> "$tmp/err"; rc=$?; set -e; }
val() { jq -c --arg r "$1" 'if has($r) then .[$r] else "absent" end' "$tmp/census.json"; }

cat > "$tmp/list.txt" <<'EOF'
# fixtures
orgx/proofy
orgx/game
orgx/trunky
orgx/deep
orgx/missing
orgx/empty
orgx/slow
orgx/007
other/007

EOF

echo "1. linear and merge histories"
run --list "$tmp/list.txt" --out "$tmp/census.json" --timeout 3
[ "$rc" -eq 0 ] && pass "exit 0" || bad "exit $rc: $(cat "$tmp/err")"
[ "$(val orgx/proofy)" = true ] && grep -q $'^LINEAR\torgx/proofy\t0\t3' "$tmp/out" && pass "linear -> true (LINEAR, 3 commits)" || bad "proofy: $(val orgx/proofy) $(grep proofy "$tmp/out")"
[ "$(val orgx/game)" = false ] && grep -q $'^MERGES\torgx/game\t1\t' "$tmp/out" && pass "merge -> false (MERGES, 1)" || bad "game: $(val orgx/game) $(grep game "$tmp/out")"
[ "$(val orgx/trunky)" = true ] && pass "merges only off the default branch (trunk) -> true" || bad "trunky: $(val orgx/trunky)"
[ "$(val orgx/deep)" = false ] && grep -q $'^MERGES\torgx/deep\t2\t' "$tmp/out" \
  && pass "every merge counted, not only the first-parent line (2)" || bad "deep: $(val orgx/deep) $(grep deep "$tmp/out")"

echo "2. fail closed"
[ "$(val orgx/missing)" = null ] && grep -q $'^UNKNOWN\torgx/missing\t.*clone failed' "$tmp/out" && pass "unreadable -> null" || bad "missing: $(val orgx/missing)"
[ "$(val orgx/empty)" = null ] && grep -q $'^UNKNOWN\torgx/empty\t.*empty repository' "$tmp/out" && pass "empty -> null" || bad "empty: $(val orgx/empty) $(grep empty "$tmp/out")"
[ "$(val orgx/slow)" = null ] && grep -q $'^UNKNOWN\torgx/slow\t.*timed out' "$tmp/out" && pass "timeout -> null" || bad "slow: $(val orgx/slow)"
[ "$(jq '[.[] | select(. == true)] | length' "$tmp/census.json")" -eq 2 ] && pass "true only where the whole history was read" || bad "true count wrong: $(cat "$tmp/census.json")"
printf '%s\n' orgx/oldmerge orgx/proofy > "$tmp/depth.txt"
run --list "$tmp/depth.txt" --out "$tmp/census.json" --depth 2
[ "$(val orgx/oldmerge)" = null ] && grep -q $'^UNKNOWN\torgx/oldmerge\t0\t2\t.*truncated' "$tmp/out" && pass "--depth: no merge in a truncated history -> null" || bad "oldmerge depth 2: $(val orgx/oldmerge)"
[ "$(val orgx/proofy)" = null ] && pass "--depth: a linear repo longer than the depth -> null, never true" || bad "proofy depth 2: $(val orgx/proofy)"
run --list "$tmp/depth.txt" --out "$tmp/census.json" --depth 5
[ "$(val orgx/oldmerge)" = false ] && pass "--depth: a merge inside the window -> false" || bad "oldmerge depth 5: $(val orgx/oldmerge)"
[ "$(val orgx/proofy)" = true ] && pass "--depth: the whole history inside the window -> true" || bad "proofy depth 5: $(val orgx/proofy)"

echo "3. 007 and out-of-scope never read"
: > "$GIT_LOG"
run --list "$tmp/list.txt" --out "$tmp/census.json" --timeout 3
[ "$(val orgx/007)" = '"absent"' ] && [ "$(val other/007)" = '"absent"' ] && pass "007 not in the census" || bad "007 in the census"
grep -q $'^SKIP\torgx/007' "$tmp/out" && grep -q $'^SKIP\tother/007' "$tmp/out" && pass "007 SKIP rows" || bad "no SKIP for 007"
grep -q '/007' "$GIT_LOG" && bad "007 was read" || pass "007 never cloned"
jq -n '{version: 1, repos: {"orgx/proofy": {class: "sole-mpl"}, "orgx/game": {class: "out-of-scope"},
        "orgx/007": {class: "sole-mpl"}, "orgx/loose": {class: null}}}' > "$tmp/map.json"
: > "$GIT_LOG"
run --class-map "$tmp/map.json" --out "$tmp/census.json"
[ "$rc" -eq 0 ] && pass "--class-map exit 0" || bad "--class-map exit $rc: $(cat "$tmp/err")"
grep -q $'^SKIP\torgx/game\t.*out-of-scope' "$tmp/out" && ! grep -q 'orgx/game' "$GIT_LOG" && pass "out-of-scope SKIP, never cloned" || bad "out-of-scope read"
[ "$(val orgx/proofy)" = true ] && [ "$(val orgx/loose)" = null ] && pass "class map keys read (unclassified too; missing remote -> null)" || bad "map census: $(cat "$tmp/census.json")"

echo "4. read-only"
[ -x "$census" ] && pass "census is executable (the workflow runs it directly)" || bad "census is not executable"
[ ! -s "$GH_LOG" ] && pass "gh never called" || bad "gh called: $(cat "$GH_LOG")"
verbs="$(awk '{ if ($1 == "-C") print $3; else print $1 }' "$GIT_LOG" | sort -u | paste -sd, -)"
[ "$verbs" = "clone,log,rev-list,rev-parse" ] || [ "$verbs" = "clone,rev-list,rev-parse" ] \
  && pass "git verbs only clone/rev-list/rev-parse/log ($verbs)" || bad "unexpected git verbs: $verbs"
grep -q -- '--filter=tree:0' "$GIT_LOG" && grep -q -- '--bare' "$GIT_LOG" && pass "treeless bare clone" || bad "clone not treeless/bare"

echo "5. refused input"
for c in 'no-out|--list LIST' 'both|--list LIST --class-map MAP --out OUT' 'neither|--out OUT' \
         'depth0|--list LIST --out OUT --depth 0' 'timeoutx|--list LIST --out OUT --timeout x'; do
  n="${c%%|*}"; a="${c#*|}"; a="${a//LIST/$tmp/list.txt}"; a="${a//MAP/$tmp/map.json}"; a="${a//OUT/$tmp/r-$n.json}"
  # shellcheck disable=SC2086
  run $a; [ "$rc" -eq 2 ] && [ ! -e "$tmp/r-$n.json" ] && pass "$n refused" || bad "$n accepted ($rc)"
done
printf '%s\n' 'orgx/proofy' 'not a name' > "$tmp/badname.txt"
run --list "$tmp/badname.txt" --out "$tmp/r.json"; [ "$rc" -eq 2 ] && [ ! -e "$tmp/r.json" ] && pass "malformed name refused" || bad "malformed name accepted ($rc)"
printf '%s\n' orgx/proofy orgx/proofy > "$tmp/dup.txt"
run --list "$tmp/dup.txt" --out "$tmp/r.json"; [ "$rc" -eq 2 ] && [ ! -e "$tmp/r.json" ] && pass "duplicate refused" || bad "duplicate accepted ($rc)"

echo "6. sync-class-properties --linear-history"
for f in canary gcrypt; do : > "$tmp/$f.txt"; done
cat > "$tmp/lhr.json" <<'J'
{"repos": {"orgx/game": {"value": true, "ruling": "test: squash-only from now on"}}}
J
cat > "$tmp/c.json" <<'J'
{"orgx/proofy": true, "orgx/game": false, "orgx/loose": null, "me/userrepo": false, "orgx/gone": true}
J
sync_run() { set +e; LHR_CFG="$tmp/lhr.json" CANARY="$tmp/canary.txt" GCRYPT="$tmp/gcrypt.txt" \
  bash "$sync" --seed "$seed" --emit-map "$tmp/smap.json" --map-only "$@" > "$tmp/out" 2> "$tmp/err"; rc=$?; set -e; }
sync_run --linear-history "$tmp/c.json"
[ "$rc" -eq 0 ] && pass "sync exit 0" || bad "sync exit $rc: $(cat "$tmp/err")"
lh() { jq -c --arg r "$1" '.repos[$r] | [.linear_history_ready, .linear_history_source]' "$tmp/smap.json"; }
[ "$(lh orgx/proofy)" = '[true,"census"]' ] && pass "measured true reaches the map (source census)" || bad "proofy: $(lh orgx/proofy)"
[ "$(lh me/userrepo)" = '[false,"census"]' ] && pass "user-arm repo carries the census too" || bad "userrepo: $(lh me/userrepo)"
[ "$(lh orgx/game)" = '[true,"ruling"]' ] && grep -q 'ruling kept over the census: orgx/game (ruled true, census false)' "$tmp/err" \
  && pass "ruling wins over the census, and the difference is reported" || bad "game: $(lh orgx/game) $(cat "$tmp/err")"
[ "$(jq -c '.repos["orgx/loose"] | has("linear_history_ready")' "$tmp/smap.json")" = false ] && pass "null stays unknown (no key)" || bad "loose got a value"
[ "$(jq -c '.repos["orgx/done"] | has("linear_history_ready")' "$tmp/smap.json")" = false ] && pass "a repo the census does not name stays unknown" || bad "done got a value"
grep -q 'census entries not in the registry, ignored: orgx/gone' "$tmp/err" && [ "$(jq '.repos | has("orgx/gone")' "$tmp/smap.json")" = false ] \
  && pass "census entry outside the registry ignored and reported" || bad "stray census: $(cat "$tmp/err")"
[ "$(jq -r '.generated_from.linear_history_census.sha256' "$tmp/smap.json")" = "$(sha256sum "$tmp/c.json" | cut -d' ' -f1)" ] \
  && pass "map records the census it was built from" || bad "no census provenance"
for c in 'string|{"orgx/proofy": "yes"}' 'array|[true]' 'number|{"orgx/proofy": 1}'; do
  n="${c%%|*}"; printf '%s\n' "${c#*|}" > "$tmp/c-$n.json"; rm -f "$tmp/smap.json"
  sync_run --linear-history "$tmp/c-$n.json"
  [ "$rc" -eq 2 ] && [ ! -e "$tmp/smap.json" ] && pass "census $n refused before any map" || bad "census $n accepted ($rc)"
done
sync_run --linear-history "$tmp/nowhere.json"; [ "$rc" -eq 2 ] && pass "missing census file refused" || bad "missing census accepted ($rc)"

[ "$fail" -eq 0 ] && echo "ALL PASS" || { echo "FAILURES"; exit 1; }
