#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -uo pipefail
#
# Wave-6 regression: the canonical-names reintroduction guard must block a NEW
# deprecated token while leaving grandfathered existing occurrences alone.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHK="$ROOT/scripts/check-canonical-names.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
ok()  { echo "  ✅ $1"; pass=$((pass + 1)); }
bad() { echo "  ❌ $1"; fail=$((fail + 1)); }

# Exercise the guard in a private repository so unrelated changes in the caller's
# worktree cannot turn the clean-name case into a false failure.
mkdir -p "$TMP/repo/scripts"
cp "$CHK" "$TMP/repo/scripts/check-canonical-names.sh"
cd "$TMP/repo" || exit
git init -q
git config user.name "Standards regression test"
git config user.email "standards-regression@example.invalid"
git add scripts/check-canonical-names.sh
git commit -qm "baseline"
CHK="$TMP/repo/scripts/check-canonical-names.sh"

echo "== guard blocks a newly-added deprecated token =="
f="wave6_guard_probe.txt"
printf 'this file uses the 6a2 layout\n' > "$f"
git add "$f" 2>/dev/null
if bash "$CHK" HEAD >/dev/null 2>&1; then bad "new '6a2' token not blocked"; else ok "new '6a2' token blocked"; fi
# agent_instructions too
printf 'agent_instructions live here\n' > "$f"
git add "$f" 2>/dev/null
if bash "$CHK" HEAD >/dev/null 2>&1; then bad "new 'agent_instructions' not blocked"; else ok "new 'agent_instructions' blocked"; fi
# weft, the joinery layer renamed to spline
printf 'the weft layer carries the data\n' > "$f"
git add "$f" 2>/dev/null
if bash "$CHK" HEAD >/dev/null 2>&1; then bad "new 'weft' not blocked"; else ok "new 'weft' blocked"; fi
# a word that only contains it is not the deprecated name
printf 'a weftless line\n' > "$f"
git add "$f" 2>/dev/null
bash "$CHK" HEAD >/dev/null 2>&1 && ok "'weftless' not mistaken for 'weft'" || bad "'weftless' wrongly blocked"
# a line naming the rename (weft and spline together) describes it, not uses it
printf 'spline was renamed from weft\n' > "$f"
git add "$f" 2>/dev/null
bash "$CHK" HEAD >/dev/null 2>&1 && ok "line describing the weft rename passes" || bad "line describing the weft rename wrongly blocked"
git reset -q "$f" 2>/dev/null; rm -f "$f"


echo "== an exemption covers one token only, and only with evidence of the rename =="
# blocked NAME LINE / allowed NAME LINE
probe() { printf '%s\n' "$2" > "$f"; git add "$f" 2>/dev/null; bash "$CHK" HEAD >/dev/null 2>&1; }
blocked() { if probe "$1" "$2"; then bad "$1: not blocked"; else ok "$1: blocked"; fi; }
allowed() { if probe "$1" "$2"; then ok "$1: allowed"; else bad "$1: wrongly blocked"; fi; }
f="wave6_guard_probe.txt"
# Codex P2 on #1847: an unrelated 'spline' must not switch the other checks off.
blocked "spline setting using agent_instructions" 'spline_config = ".machine_readable/agent_instructions/config.toml"'
blocked "bare 'spline' beside weft" 'spline_dir = "weft"'
blocked "bare 'spline' beside 6a2" 'spline reads .machine_readable/6a2/STATE.a2ml'
# Non-interference: naming one token's replacement never excuses a different token.
for pair in "6a2 bot_directives" "6a2 spline" "agent_instructions descriptiles" "agent_instructions spline" "weft descriptiles" "weft bot_directives"; do
  read -r tok other <<<"$pair"
  blocked "'$other' does not excuse '$tok'" "moved $tok -> $other"
done
# The words that used to exempt a line on their own are not evidence.
blocked "'canonical' alone" 'canonical_path = ".machine_readable/agent_instructions/"'
blocked "replacement alone, no rename wording" 'for d in descriptiles 6a2; do load "$d"; done'
blocked "'deprecated' inside an identifier" 'deprecated_dir = ".machine_readable/6a2/"'
blocked "one token described, another used" 'weft was renamed to spline; see agent_instructions/'
# Real descriptions of a rename stay allowed.
allowed "arrow from old to new" '| .machine_readable/6a2/ | -> .machine_readable/descriptiles/ |'
allowed "deprecation wording" 'fall back to the deprecated 6a2 dir during the transition'
allowed "reintroduction wording" 'reintroduce 6a2 or agent_instructions'
allowed "pointer to the mandate" 'see 0-canon/CANONICAL-NAMES.adoc about weft'
allowed "both names with migration wording" 'Migrated agent_instructions to bot_directives'
allowed "formerly" 'the spline layer (formerly weft)'
git reset -q "$f" 2>/dev/null; rm -f "$f"
echo "== guard blocks a newly-added deprecated directory =="
legacy_dir=".machine_readable/6a2"
mkdir -p "$legacy_dir"
printf '[metadata]\nstatus = "probe"\n' > "$legacy_dir/STATE.a2ml"
git add "$legacy_dir/STATE.a2ml" 2>/dev/null
if bash "$CHK" HEAD >/dev/null 2>&1; then bad "new deprecated directory not blocked"; else ok "new deprecated directory blocked"; fi
git reset -q "$legacy_dir/STATE.a2ml" 2>/dev/null
rm -rf "$legacy_dir"

echo "== guard passes with no offending additions =="
printf 'a perfectly canonical descriptiles + bot_directives line\n' > "$f"
git add "$f" 2>/dev/null
bash "$CHK" HEAD >/dev/null 2>&1 && ok "canonical names pass" || bad "canonical names wrongly blocked"
git reset -q "$f" 2>/dev/null; rm -f "$f"

echo "== the frozen scorecard archive is excluded record by record =="
# The real move: a record is renamed into the archive AND one line of it is
# edited, so the diff carries a rename with a '+' line under the new path.
old=".machine_readable/scorecards/probe.scorecard.a2ml"
arc=".machine_readable/archive/scorecards-v1"
mkdir -p "$(dirname "$old")" "$arc"
printf '[scorecard]\nspec_id = "probe"\nversion = "0.1.0"\nassessor = "estate-audit"\nevidence = "x"\n' > "$old"
git add "$old" && git commit -qm "scorecard fixture"
git mv "$old" "$arc/probe.scorecard.a2ml"
sed -i 's#^evidence = "x"$#evidence = ".machine_readable/6a2/STATE.a2ml"#' "$arc/probe.scorecard.a2ml"
git add "$arc/probe.scorecard.a2ml"
if bash "$CHK" HEAD >/dev/null 2>&1; then ok "archived scorecard record (moved + edited) excluded"; else bad "archived scorecard record wrongly blocked"; fi
# Planted positives: the exclusion must not reach the archive's README or a
# sibling archive. Without these, an exclusion of the whole tree would pass.
printf 'see .machine_readable/6a2/STATE.a2ml\n' > "$arc/README.adoc"
git add "$arc/README.adoc"
if bash "$CHK" HEAD >/dev/null 2>&1; then bad "archive README escaped the guard"; else ok "archive README still guarded"; fi
git rm -q --cached "$arc/README.adoc"; rm -f "$arc/README.adoc"
sib=".machine_readable/archive/scorecards-v2"
mkdir -p "$sib"
printf 'evidence = ".machine_readable/6a2/STATE.a2ml"\n' > "$sib/probe.scorecard.a2ml"
git add "$sib/probe.scorecard.a2ml"
if bash "$CHK" HEAD >/dev/null 2>&1; then bad "sibling archive escaped the guard"; else ok "sibling archive still guarded"; fi
git rm -q --cached "$sib/probe.scorecard.a2ml"; rm -rf "$sib"

echo "== 9-archive/ is frozen history and excluded whole =="
# A record archived at its original path keeps the names of its day.
frozen="9-archive/a2ml/.machine_readable/6a2/STATE.a2ml"
mkdir -p "$(dirname "$frozen")"
printf '[metadata]\nstatus = "frozen"\nsee = ".machine_readable/6a2/STATE.a2ml"\n' > "$frozen"
git add "$frozen"
if bash "$CHK" HEAD >/dev/null 2>&1; then ok "record under 9-archive/ excluded"; else bad "record under 9-archive/ wrongly blocked"; fi
git rm -q --cached "$frozen"; rm -rf 9-archive
# Planted positives: the prefix is anchored. A sibling that merely starts
# with the name, and a nested .../9-archive/, are both still guarded.
for probe in "9-archives/STATE.a2ml" "docs/9-archive/STATE.a2ml"; do
  mkdir -p "$(dirname "$probe")"
  printf 'see .machine_readable/6a2/STATE.a2ml\n' > "$probe"
  git add "$probe"
  if bash "$CHK" HEAD >/dev/null 2>&1; then bad "$probe escaped the guard"; else ok "$probe still guarded"; fi
  git rm -q --cached "$probe"; rm -rf "${probe%%/*}"
done

echo "== the legacy A2ML ledger names real legacy paths and is excluded =="
grep -qF '.machine_readable/a2ml-legacy-allow.txt|' "$CHK" && ok "legacy A2ML ledger is excluded from the guard" || bad "legacy A2ML ledger not excluded"

echo "== the guard excludes 0-canon/CANONICAL-NAMES.adoc itself =="
grep -q '0-canon/CANONICAL-NAMES.adoc' "$CHK" && ok "mandate doc is excluded from the guard" || bad "mandate doc not excluded"

echo
echo "Wave-6 canonical-names regression: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
