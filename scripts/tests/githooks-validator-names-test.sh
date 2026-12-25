#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# githooks-validator-names-test.sh — every validator a hook names exists, and
# is committed executable. (standards#904)
#
# run_validator in .githooks/pre-commit is fail-open by design: a validator
# that is not there prints a yellow line and returns 0. So a hook that names a
# file nobody shipped is a check that passes for ever. This compares the names
# the hooks call with the files git records, and reads the mode from the index
# rather than the working tree: a hook committed 0644 runs locally through
# `bash` and dies in CI at exit 126.
#
# Run: bash scripts/tests/githooks-validator-names-test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }

# Prints "<hook> <validator>" for every call that names a validator: the
# helpers run_validator and run_validator_required (pre-commit) and run
# (pre-push), each called as: helper "label" "script" ...
# A call whose script is not a plain quoted *.sh name is printed as "?", so a
# spelling this cannot read is a failure and not a gap.
named_validators() {
  local repo="$1" hook
  for hook in pre-commit pre-push; do
    [ -f "$repo/.githooks/$hook" ] || continue
    sed -nE \
      -e '/^[[:space:]]*(run_validator|run_validator_required|run)[[:space:]]*\(\)/d' \
      -e "s/^[[:space:]]*(run_validator|run_validator_required|run)[[:space:]]+\"[^\"]*\"[[:space:]]+\"([A-Za-z0-9._-]+\.sh)\".*/$hook \2/p;t" \
      -e "s/^[[:space:]]*(run_validator|run_validator_required|run)[[:space:]].*/$hook ?/p" \
      "$repo/.githooks/$hook"
  done
}

# Succeeds when both hooks name at least one validator and every one is in the
# index of <repo> at mode 100755. Prints one line for each that is not.
check_repo() {
  local repo="$1" names hook script mode bad_count=0
  names="$(named_validators "$repo")"
  for hook in pre-commit pre-push; do
    if ! grep -q "^$hook " <<<"$names"; then
      echo "$hook: no validator call found; nothing was checked"
      bad_count=$((bad_count + 1))
    fi
  done
  while read -r hook script; do
    [ -n "$hook" ] || continue
    if [ "$script" = "?" ]; then
      echo "$hook: a validator call this test cannot read"
      bad_count=$((bad_count + 1))
      continue
    fi
    mode="$(git -C "$repo" ls-files -s -- ".githooks/$script" | cut -d' ' -f1)"
    if [ "$mode" != 100755 ]; then
      echo "$hook: .githooks/$script is ${mode:-not tracked} (want 100755)"
      bad_count=$((bad_count + 1))
    fi
  done <<<"$names"
  [ "$bad_count" -eq 0 ]
}

echo "=== this repository ==="
if out="$(check_repo "$ROOT")"; then
  ok "all $(named_validators "$ROOT" | wc -l) validator calls name a tracked 100755 file"
else
  bad "a hook names a validator that cannot run:"
  printf '%s\n' "$out"
fi

echo "=== mutants: each must be refused, and say which file ==="
# fixture <name>: a repository holding a copy of this one's .githooks.
fixture() {
  local r="$WORK/$1"
  mkdir -p "$r"
  cp -R "$ROOT/.githooks" "$r/.githooks"
  chmod +x "$r"/.githooks/*
  git -C "$r" init -q
  git -C "$r" add -A
  printf '%s' "$r"
}
# refused <label> <repo> <text the refusal must carry>
refused() {
  local out
  if out="$(check_repo "$2")"; then bad "$1: accepted"; return; fi
  if grep -qF "$3" <<<"$out"; then ok "$1"; else bad "$1: refused, but without '$3': $out"; fi
}

r="$(fixture control)"
if check_repo "$r" >/dev/null; then ok "control: an unchanged copy is accepted"; else bad "control: an unchanged copy was refused"; fi

# The six absent files of the original finding.
r="$(fixture six)"
for v in spdx spdx-workflows sha-pins permissions codeql bot-directives; do
  git -C "$r" rm -q --cached ".githooks/validate-$v.sh"
done
for v in spdx spdx-workflows sha-pins permissions codeql bot-directives; do
  refused "validate-$v.sh absent" "$r" "pre-commit: .githooks/validate-$v.sh is not tracked"
done

r="$(fixture mode)"
git -C "$r" update-index --chmod=-x .githooks/validate-k9.sh
refused "a validator committed 0644" "$r" ".githooks/validate-k9.sh is 100644"

r="$(fixture added)"
printf 'run_validator "New" "validate-new.sh" "staged"\n' >> "$r/.githooks/pre-commit"
refused "a new call with no file behind it" "$r" ".githooks/validate-new.sh is not tracked"

r="$(fixture required)"
git -C "$r" rm -q --cached .githooks/validate-gitleaks.sh
refused "a required validator absent" "$r" ".githooks/validate-gitleaks.sh is not tracked"

r="$(fixture unread)"
# shellcheck disable=SC2016 # the literal text $name is the fixture
printf 'run_validator "Computed" "$name" "staged"\n' >> "$r/.githooks/pre-commit"
refused "a computed name is not skipped" "$r" "cannot read"

r="$(fixture empty)"
sed -i -E '/^run_validator/d' "$r/.githooks/pre-commit"
refused "a hook with no calls left is not a pass" "$r" "pre-commit: no validator call found"

echo; echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
