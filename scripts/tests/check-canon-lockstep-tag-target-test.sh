#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# The lockstep gate must refuse a stable publication whose canon.lock has no
# [canon].tag_target, two of them, or a malformed one (release-canon-tag.sh
# fails closed on the same cases; the gate must not accept what it refuses).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(mktemp -d)"; trap 'cd "$ROOT"; git -C "$ROOT" worktree remove --force "$W/wt" >/dev/null 2>&1; rm -rf "$W"' EXIT
git -C "$ROOT" worktree add -q --detach "$W/wt" HEAD || { echo "cannot create worktree"; exit 2; }
cd "$W/wt" || exit 2
cp "$ROOT/scripts/check-canon-lockstep.sh" scripts/
cp "$ROOT/canon.lock" canon.lock
# The rule under test is about a STABLE publication. Between releases the live
# lock is a draft, for which the gate rightly asks for no tag_target, so the
# copy is made stable here instead of taking the state of the day.
sed -i 's/^status\([[:space:]]*\)= "[a-z]*"/status\1= "stable"/' canon.lock
grep -q '^status[[:space:]]*= "stable"' canon.lock || { echo "FAIL: could not make the lock copy stable"; exit 1; }
# The worktree shares this repository's config, so `git config` here would
# leave the fixture identity, with signing off, on the real checkout.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }
# strip any tag_target, then apply the case; each case commits so the lock differs from --base.
gate() { bash scripts/check-canon-lockstep.sh --canon "$W/wt" --spine /nonexistent --base HEAD~1 --strict 2>&1; }
case_() { # label, lines-to-add, expected-grep, want(1=message present,0=absent)
  sed -i '/^tag_target[[:space:]]*=/d' canon.lock
  [ -n "$2" ] && sed -i "s|^tag  *= \"canon-v[0-9.]*\"|&\n$2|" canon.lock
  printf "# case: %s\n" "$1" >>canon.lock; git -c commit.gpgsign=false commit -qam "$1"; out="$(gate)"
  if grep -qE "$3" <<<"$out"; then [ "$4" = 1 ] && ok "$1" || bad "$1 (unexpected: $3)"
  else [ "$4" = 0 ] && ok "$1" || bad "$1 (missing: $3)"; fi
}
case_ "missing tag_target is refused"    ""                                   "needs one explicit|exactly one \[canon\]\.tag_target" 1
case_ "duplicate tag_target is refused"  "tag_target = \"publication\"\ntag_target = \"publication\"" "exactly one \[canon\]\.tag_target \(found 2\)" 1
case_ "malformed tag_target is refused"  "tag_target = \"latest\""             "needs one explicit" 1
case_ "single publication is accepted"   "tag_target = \"publication\""        "tag_target" 0
case_ "single 40-hex is accepted"        "tag_target = \"$(printf 'a%.0s' $(seq 40))\"" "tag_target" 0
echo "passed=$pass failed=$fail"; [ "$fail" -eq 0 ]
