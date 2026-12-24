#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Fixtures for scripts/check-grammar-layout.sh: one conforming tree, then one
# mutant per rule (L1 to L4), each of which must fail with that rule's id.
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
GATE="$HERE/../check-grammar-layout.sh"
PASS=0 FAIL=0
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
# Versioned names are built from this part so that this file does not itself
# name a versioned grammar, which the gate (rule L4) would report.
V=_v

grammar() { # FILE VERSION [CHANGELOG-TARGET]
  mkdir -p "$(dirname "$1")"
  { printf '; SPDX-License-Identifier: MPL-2.0\n;\n; Fixture Grammar, v%s\n;\n' "$2"
    [ -n "${3:-}" ] && printf '; CHANGELOG (v0.9.0 -> v%s):\n;   - a change\n;\n' "$3"
    printf 'fixture = "x"\n'; } > "$1"
}

tree() { # NAME: a fresh conforming tree
  local d="$WORK/$1"
  mkdir -p "$d"
  git -C "$d" init -q
  grammar "$d/spec/abnf/fixture.abnf" 1.1.0 1.1.0
  grammar "$d/spec/abnf/archive/fixture.abnf_v1.0.0" 1.0.0
  printf 'The grammar is spec/abnf/fixture.abnf.\n' > "$d/README.adoc"
  printf 'Pinned: https://example.test/blob/%s/spec/abnf/%s\n' "$(printf 'a%.0s' {1..40})" "fixture${V}1.0.abnf" > "$d/PINNED.adoc"
  mkdir -p "$d/docs/reorg" && printf 'Then: %s\n' "fixture${V}1.0.abnf" > "$d/docs/reorg/old.adoc"
  git -C "$d" add -A
  echo "$d"
}

expect() { # LABEL WANT-EXIT RULE-ID-OR-EMPTY DIR
  local out rc
  out="$(bash "$GATE" "$4" 2>&1)"; rc=$?
  if [ "$rc" -eq "$2" ] && { [ -z "$3" ] || grep -q "^FAIL $3:" <<< "$out"; }; then
    PASS=$((PASS + 1)); echo "ok   $1"
  else
    FAIL=$((FAIL + 1)); echo "FAIL $1 (exit $rc)"; sed 's/^/     /' <<< "$out"
  fi
}

d="$(tree good)"; expect "a conforming tree passes (pinned URL and dated record exempt)" 0 "" "$d"

d="$(tree l1)"; git -C "$d" mv spec/abnf/fixture.abnf "spec/abnf/fixture${V}1.1.abnf"
expect "L1: a live grammar with a version in its name fails" 1 L1 "$d"

d="$(tree l2-title)"; sed -i 's/, v1.1.0$//' "$d/spec/abnf/fixture.abnf"
expect "L2: a live grammar with no title version fails" 1 L2 "$d"

d="$(tree l2-changelog)"; grammar "$d/spec/abnf/fixture.abnf" 1.1.0 1.2.0
expect "L2: a title behind its newest CHANGELOG entry fails" 1 L2 "$d"

d="$(tree l3-version)"; grammar "$d/spec/abnf/archive/fixture.abnf_v1.0.0" 0.9.0
expect "L3: an archive whose title disagrees with its name fails" 1 L3 "$d"

d="$(tree l3-orphan)"; git -C "$d" mv spec/abnf/archive/fixture.abnf_v1.0.0 spec/abnf/archive/other.abnf_v1.0.0
sed -i 's/Fixture Grammar/Other Grammar/' "$d/spec/abnf/archive/other.abnf_v1.0.0"
expect "L3: an archive with no live grammar beside it fails" 1 L3 "$d"

d="$(tree l3-name)"; grammar "$d/spec/abnf/archive/fixture.abnf" 1.0.0; git -C "$d" add -A
expect "L3: an archived *.abnf without its version suffix fails" 1 L3 "$d"

d="$(tree l4)"; printf 'See spec/abnf/%s.\n' "fixture${V}1.0.abnf" >> "$d/README.adoc"
expect "L4: a live reference to a versioned grammar name fails" 1 L4 "$d"

expect "a missing directory is a usage error" 2 "" "$WORK/absent"

echo "check-grammar-layout-test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
