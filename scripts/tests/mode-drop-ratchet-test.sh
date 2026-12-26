#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Proves check-mode-drop-ratchet.sh refuses an undeclared loss of +x, accepts
# a declared one, and never reads "could not look" as a pass.
set -euo pipefail
SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/check-mode-drop-ratchet.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
git init -q .
git config user.email t@example.com; git config user.name T
git config commit.gpgsign false
# Rename detection is git's default, and a repository can turn it off. The
# check must ask for it, so the test turns it off.
git config diff.renames false
mkdir -p scripts tools
for f in scripts/a.sh scripts/b.sh "tools/sp ace.sh" scripts/a.sh.bak; do
  printf '#!/bin/sh\necho %s\n' "$f" > "$f"
done
printf 'plain\n' > notes.txt
git add -A
git update-index --chmod=+x scripts/a.sh scripts/b.sh "tools/sp ace.sh" scripts/a.sh.bak
git commit -q -m base
BASE="$(git rev-parse HEAD)"

pass=0 fail=0
# expect <exit> <label> [fixed string the output must hold]
expect() {
  local want="$1" label="$2" needle="${3:-}" got=0 out
  out="$(env -u GITHUB_EVENT_PATH bash "$SCRIPT" "$BASE" 2>&1)" || got=$?
  if [ "$got" != "$want" ]; then
    echo "FAIL [$label]: exit $got, wanted $want"; printf '%s\n' "$out" | sed 's/^/    /'
    fail=$((fail + 1)); return
  fi
  if [ -n "$needle" ] && [[ "$out" != *"$needle"* ]]; then
    echo "FAIL [$label]: output lacks: $needle"; printf '%s\n' "$out" | sed 's/^/    /'
    fail=$((fail + 1)); return
  fi
  echo "ok   [$label]"; pass=$((pass + 1))
}
# Each case starts from BASE with a clean tree.
reset() { git reset -q --hard "$BASE"; }
drop() { git update-index --chmod=-x "$@"; }
commit() { git commit -q --allow-empty -m "$1"; }

reset
expect 0 "nothing changed" "0 executable bit(s) dropped, 0 declared (0 changed path(s) read)"

reset; printf 'x\n' >> scripts/a.sh; git add scripts/a.sh; commit "content only"
expect 0 "content change keeps +x" "(1 changed path(s) read)"

reset; drop scripts/a.sh; commit "drop it"
expect 1 "undeclared drop is refused" "DROPPED   scripts/a.sh"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: scripts/a.sh — sourced by run.sh, never run on its own"
expect 0 "declared with an em dash" "declared  scripts/a.sh"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: scripts/a.sh -- sourced only"
expect 0 "declared with --"

reset; drop scripts/a.sh; commit "drop it

ratchet-exception: scripts/a.sh: sourced only"
expect 0 "lower-case key, colon separator"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: scripts/a.sh:  "
expect 1 "a colon against the path with no reason declares nothing"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception(scripts/a.sh): sourced only"
expect 0 "parenthesised form"

reset; drop "tools/sp ace.sh"; commit "drop it

Ratchet-exception(tools/sp ace.sh): sourced only"
expect 0 "parenthesised form with a space in the path"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: scripts/a.sh"
expect 1 "a declaration with no reason declares nothing"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: scripts/a.sh —   "
expect 1 "a separator with only spaces after it declares nothing"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: scripts/a.sh because"
expect 1 "no separator after the path declares nothing"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: scripts/a.sh.bak — the backup"
expect 1 "a longer path does not declare a shorter one" "DROPPED   scripts/a.sh:"

reset; drop scripts/a.sh.bak; commit "drop it

Ratchet-exception: scripts/a.sh — wrong file"
expect 1 "a shorter path does not declare a longer one" "DROPPED   scripts/a.sh.bak"

reset; drop scripts/a.sh; commit "drop it

  Ratchet-exception: scripts/a.sh — indented"
expect 1 "an indented line is not a declaration"

reset; drop scripts/a.sh; commit "drop it

Ratchet-exception: .hypatia-baseline.json — another ledger"
expect 1 "a ledger declaration does not cover a file"

reset; drop scripts/a.sh scripts/b.sh; commit "drop both

Ratchet-exception: scripts/a.sh — sourced only"
expect 1 "two drops, one declared: refused and counted" "1 of 2 executable bit(s) dropped"

reset; drop scripts/a.sh; commit "drop"; printf 'y\n' >> notes.txt; git add notes.txt; commit "later

Ratchet-exception: scripts/a.sh — declared in a later commit"
expect 0 "a declaration in any commit of the range counts"

reset; git mv scripts/a.sh scripts/moved.sh; drop scripts/moved.sh; commit "move and drop"
expect 1 "rename plus drop is still a drop" "DROPPED   scripts/moved.sh"

reset; git mv scripts/a.sh scripts/moved.sh; commit "move only"
expect 0 "rename that keeps +x"

reset; git rm -q scripts/a.sh; commit "delete"
expect 0 "deleting an executable file is not a drop"

reset; printf '#!/bin/sh\n' > scripts/new.sh; git add scripts/new.sh; commit "add 644"
expect 0 "adding a 100644 file is not a drop"

reset; git update-index --chmod=+x notes.txt; commit "gain +x"
expect 0 "gaining +x is not a drop"

reset; drop scripts/a.sh; commit "drop it"
printf '{"pull_request":{"body":"Why:\\r\\nRatchet-exception: scripts/a.sh \\u2014 squash merge\\r\\n"}}' > "$WORK/event.json"
got=0; out="$(GITHUB_EVENT_PATH="$WORK/event.json" bash "$SCRIPT" "$BASE" 2>&1)" || got=$?
if [ "$got" = 0 ] && [[ "$out" == *"declared  scripts/a.sh"* ]]; then
  echo "ok   [declared in the pull request body, CRLF line ends]"; pass=$((pass + 1))
else
  echo "FAIL [declared in the pull request body]: exit $got"; printf '%s\n' "$out" | sed 's/^/    /'; fail=$((fail + 1))
fi
printf '{"pull_request":{"body":"Ratchet-exception: scripts/a.sh \\u2014\\r\\n"}}' > "$WORK/cr.json"
got=0; GITHUB_EVENT_PATH="$WORK/cr.json" bash "$SCRIPT" "$BASE" >/dev/null 2>&1 || got=$?
if [ "$got" = 1 ]; then
  echo "ok   [a CRLF body line with no reason declares nothing]"; pass=$((pass + 1))
else
  echo "FAIL [a CRLF body line with no reason]: exit $got, wanted 1"; fail=$((fail + 1))
fi
printf 'not json' > "$WORK/bad.json"
got=0; GITHUB_EVENT_PATH="$WORK/bad.json" bash "$SCRIPT" "$BASE" >/dev/null 2>&1 || got=$?
if [ "$got" = 2 ]; then
  echo "ok   [an unreadable event file exits 2]"; pass=$((pass + 1))
else
  echo "FAIL [an unreadable event file]: exit $got, wanted 2"; fail=$((fail + 1))
fi

# Cannot look: never 0, never 1.
reset
for args in "" "a b" "0000000000000000000000000000000000000000" "no-such-ref"; do
  got=0
  # shellcheck disable=SC2086 # word splitting of the arguments is the point
  env -u GITHUB_EVENT_PATH bash "$SCRIPT" $args >/dev/null 2>&1 || got=$?
  if [ "$got" = 2 ]; then
    echo "ok   [exit 2 for arguments '${args}']"; pass=$((pass + 1))
  else
    echo "FAIL [arguments '${args}']: exit $got, wanted 2"; fail=$((fail + 1))
  fi
done
got=0; (cd "$(mktemp -d)" && bash "$SCRIPT" HEAD >/dev/null 2>&1) || got=$?
if [ "$got" = 2 ]; then
  echo "ok   [exit 2 outside a git work tree]"; pass=$((pass + 1))
else
  echo "FAIL [outside a git work tree]: exit $got, wanted 2"; fail=$((fail + 1))
fi

echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
