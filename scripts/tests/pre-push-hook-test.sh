#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# pre-push-hook-test.sh: .githooks/pre-push must hand its validators the files of
# every commit being pushed, under their real names, and must look for secrets in
# those commits rather than in the index, which is empty at push time.
#
# Real repositories, a real bare remote and real pushes. Only the validators are
# replaced, by one that writes down the list it was given.
#
# Run: bash scripts/tests/pre-push-hook-test.sh
#      TARGET=/path/to/other/pre-push bash scripts/tests/pre-push-hook-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TARGET="${TARGET:-$HERE/../../.githooks/pre-push}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
SEEN="$WORK/seen"

pass=0
fail=0
# Count a passing case named $1.
ok() { echo "PASS: $1"; pass=$((pass + 1)); }
# Count a failing case named $1.
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }
# saw LABEL PATH: the validator was given PATH.
saw() { if grep -qxF -- "$2" "$SEEN"; then ok "$1"; else bad "$1 (not given: $2)"; fi; }
# not_seen LABEL PATH: the validator was not given PATH.
not_seen() { if grep -qxF -- "$2" "$SEEN"; then bad "$1 (given: $2)"; else ok "$1"; fi; }

# Start a new repository in $R with a bare remote and one pushed commit. The
# commit is pushed before the hook is installed.
fresh() {
  R="$WORK/$1"
  git init -q --bare "$R.git"
  git init -q -b main "$R"
  cd "$R"
  git config user.name t
  git config user.email t@example.invalid
  git remote add origin "$R.git"
  mkdir .githooks
  cp "$TARGET" .githooks/pre-push
  # shellcheck disable=SC2016  # expanded when the stub runs
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$INPUT_STAGED_FILES" >> "$SEEN"\n' > .githooks/validate-spdx.sh
  chmod +x .githooks/*
  echo base > base.txt
  git add -A
  git commit -qm base
  git push -q origin main 2>/dev/null
  git config core.hooksPath .githooks
}
# commit FILE [CONTENT]: commit one file.
commit() { printf '%s\n' "${2:-x}" > "$1"; git add -A; git commit -qm "add $1"; }
# push ARG...: push, and keep the output and the exit status.
push() { : > "$SEEN"; RC=0; SEEN="$SEEN" git push origin "$@" > "$WORK/out" 2>&1 || RC=$?; }

fresh several
commit first.rs; commit second.rs; commit third.rs
push main
saw "first of three commits is checked" first.rs
saw "last of three commits is checked" third.rs
not_seen "a file already on the remote is not checked again" base.txt

fresh names
commit 'café.rs'; commit 'two words.rs'
push main
saw "a name outside ASCII arrives unquoted" 'café.rs'
saw "a name with a space arrives whole" 'two words.rs'

fresh newbranch
git checkout -q -b topic
commit a.rs; commit b.rs
push topic
saw "new branch: its first commit is checked" a.rs
not_seen "new branch: the shared history is not" base.txt

fresh otherbranch
git checkout -q -b topic; commit topic.rs
git checkout -q main; commit main.rs
push topic
saw "the branch that is pushed is checked, not the one checked out" topic.rs
not_seen "a commit that is not pushed is left alone" main.rs

# A commit another remote already has is still news to this one, for example when
# work from a private remote goes to a public one.
fresh tworemotes
commit private.rs
git push -q --no-verify origin main
git init -q --bare "$R.public.git"
git remote add public "$R.public.git"
: > "$SEEN"; SEEN="$SEEN" git push -q public main > "$WORK/out" 2>&1 || true
saw "a commit only another remote has is checked" private.rs
: > "$SEEN"; git update-ref -d refs/remotes/public/main 2>/dev/null || true
commit second.rs
SEEN="$SEEN" git push -q "$R.public.git" main > "$WORK/out" 2>&1 || true
saw "a push to a bare address checks what is new there" second.rs

fresh deletion
git push -q --no-verify origin main:refs/heads/old
commit later.rs
push --delete old
if [ "$RC" -eq 0 ] && ! git ls-remote --exit-code -q origin refs/heads/old >/dev/null; then
  ok "deleting a branch succeeds"
else
  bad "deleting a branch succeeds (exit $RC)"
fi
not_seen "deleting a branch checks no commit" later.rs

if command -v gitleaks >/dev/null 2>&1; then
  fresh secret
  # Built from two halves so that this file holds no key itself.
  commit conf.txt "aws_access_key_id = AKIA""Z7QXWVN4KTPLMR2D"
  commit clean.txt
  push main
  if [ "$RC" -ne 0 ]; then ok "a key in an earlier commit stops the push"; else bad "a key in an earlier commit stops the push"; fi
  fresh nosecret
  commit clean.txt
  push main
  if [ "$RC" -eq 0 ]; then ok "a clean push goes through"; else bad "a clean push goes through (exit $RC)"; fi
else
  echo "NOT RUN: the two secret cases need gitleaks"
fi

fresh notool
commit clean.txt
mkdir "$WORK/bin"
for tool in bash git grep sed sort tr cat dirname env; do ln -s "$(command -v "$tool")" "$WORK/bin/$tool"; done
PATH="$WORK/bin" push main
if grep -q 'NOT scanned' "$WORK/out"; then ok "without gitleaks it says that nothing was scanned"; else bad "without gitleaks it says that nothing was scanned"; fi

echo "pre-push-hook-test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
