#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
#
# Tests for .githooks/validate-sha-pins.sh.
#
# ⚠ TESTS 1 AND 6 ARE THE POINT. Test 1 is the planted positive -- a fully pinned
# workflow must exit 0, which is the only way to tell a working gate from one that
# dies (or passes) on everything. Test 6 is the regression this file exists for: a
# fixture directory holding ONLY root-level *.yml workflows. The old find() bound
# -print to the *.yaml clause alone, so that exact shape printed zero paths and
# the hook certified "All workflow actions are SHA-pinned" while 26 refs in this
# repo floated on tags. Any gate that can scan nothing must fail loudly.
set -uo pipefail
HOOK="${HOOK:-$(cd "$(dirname "$0")/../.." && pwd)/.githooks/validate-sha-pins.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/.github/workflows" "$T/.github/actions"
pass=0; fail=0

ck() { # name expected_exit staged_files
  local out rc
  out="$(cd "$T" && INPUT_STAGED_FILES="$3" bash "$HOOK" 2>&1)"; rc=$?
  if [ "$rc" = "$2" ]; then printf '  ok    %s (exit %s)\n' "$1" "$rc"; pass=$((pass+1))
  else printf '  FAIL  %s (expected exit %s, got %s) output=%s\n' "$1" "$2" "$rc" "${out:-<none>}"; fail=$((fail+1)); fi
}
ckf() { # name expected_exit dir  -- fallback mode (no staged list), scanning $3
  local out rc
  out="$(cd "$3" && INPUT_PATH="$3" bash "$HOOK" 2>&1)"; rc=$?
  if [ "$rc" = "$2" ]; then printf '  ok    %s (exit %s)\n' "$1" "$rc"; pass=$((pass+1))
  else printf '  FAIL  %s (expected exit %s, got %s) output=%s\n' "$1" "$2" "$rc" "${out:-<none>}"; fail=$((fail+1)); fi
}

S40=3d3c42e5aac5ba805825da76410c181273ba90b1

printf 'name: pinned\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v7.0.1\n' "$S40" \
  > "$T/.github/workflows/pinned.yml"
printf 'name: tag\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v7.0.1\n' \
  > "$T/.github/workflows/tag.yml"
printf 'name: mixed\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v7.0.1\n      - uses: actions/cache@v6.1.0\n' "$S40" \
  > "$T/.github/workflows/mixed.yml"
printf 'name: branch\non: push\njobs:\n  a:\n    steps:\n      - uses: hyperpolymath/thing@main\n' \
  > "$T/.github/workflows/branch.yml"
printf 'name: local\non: push\njobs:\n  a:\n    steps:\n      - uses: ./local-action\n      - uses: ./.github/actions/signed-push\n' \
  > "$T/.github/workflows/local.yml"
printf 'name: docker\non: push\njobs:\n  a:\n    container:\n      image: node:20\n    steps:\n      - uses: docker://ghcr.io/org/img:1.2.3\n' \
  > "$T/.github/workflows/docker.yml"
printf 'name: short\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@abc123 # not a full SHA\n' \
  > "$T/.github/workflows/short.yml"

echo "validate-sha-pins.sh"
ck "PLANTED POSITIVE: fully pinned workflow must PASS" 0 ".github/workflows/pinned.yml"
ck "moving tag FAILS"          1 ".github/workflows/tag.yml"
ck "one unpinned among pinned FAILS (whole-file whitening)" 1 ".github/workflows/mixed.yml"
ck "branch ref FAILS"          1 ".github/workflows/branch.yml"
ck "short hex ref FAILS (40 required)" 1 ".github/workflows/short.yml"
ck "local ./ action ignored"   0 ".github/workflows/local.yml"
ck "docker:// ref ignored"     0 ".github/workflows/docker.yml"
ck "non-workflow staged file ignored" 0 "README.adoc"
ck "two valid files pass together" 0 ".github/workflows/pinned.yml
.github/workflows/local.yml"
ck "one bad among good still fails"  1 ".github/workflows/pinned.yml
.github/workflows/tag.yml"
printf 'name: c\nruns:\n  using: composite\n  steps:\n    - uses: actions/github-script@v9.0.0\n' > "$T/.github/actions/c.yml"
ck "composite action under .github/actions is checked" 1 ".github/actions/c.yml"

# Test 6: the empty-scan regression -- root-level .yml only, fallback mode.
mkdir -p "$T/ymlonly/.github/workflows"
printf 'name: t\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v7.0.1\n' > "$T/ymlonly/.github/workflows/a.yml"
printf 'name: t\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v7.0.1\n' "$S40" > "$T/ymlonly/.github/workflows/b.yml"
ckf "root-level *.yml IS scanned (find -print precedence)" 1 "$T/ymlonly"
mkdir -p "$T/nested/sub/.github/workflows"
printf 'name: t\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v7.0.1\n' > "$T/nested/sub/.github/workflows/a.yml"
ckf "nested .github/workflows is scanned too" 1 "$T/nested"
mkdir -p "$T/vend/rhodium-standard-repositories/satellites/x/.github/workflows"
printf 'name: t\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v7.0.1\n' > "$T/vend/rhodium-standard-repositories/satellites/x/.github/workflows/a.yml"
ckf "vendored RSR mirror is scoped out (see Debtfile)" 0 "$T/vend"
mkdir -p "$T/empty"
ckf "refuses to certify a tree with 0 workflow files" 1 "$T/empty"

# YAML-POLICY Y-1: refs come from the parser, not a line grep. The old grep
# false-failed a quoted local ref, never saw a one-line flow step, read `uses:`
# text inside a `run:` body as a ref, and passed a file it could not parse.
cat > "$T/.github/workflows/kyaml.yml" <<EOF
# SPDX-License-Identifier: MPL-2.0
{
  name: "kyaml",
  on: "push",
  jobs: {
    a: {
      steps: [
        { uses: "actions/checkout@$S40", # v7.0.1
        },
        { uses: "./.github/actions/signed-push" },
      ],
    },
  },
}
EOF
cat > "$T/.github/workflows/kyaml-mutant.yml" <<EOF
{
  jobs: {
    a: {
      steps: [
        { uses: "actions/checkout@$S40" },
        { uses: "actions/cache@v6.1.0" },
      ],
    },
  },
}
EOF
printf 'name: q\non: push\njobs:\n  a:\n    steps:\n      - uses: "./local-action"\n' \
  > "$T/.github/workflows/quoted-local.yml"
printf 'name: flow\non: push\njobs:\n  a:\n    steps:\n      - { uses: actions/checkout@v7.0.1 }\n' \
  > "$T/.github/workflows/flow-step.yml"
printf 'name: decoy\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v7.0.1\n      - run: |\n          echo "uses: actions/cache@v6.1.0"\n' "$S40" \
  > "$T/.github/workflows/decoy.yml"
printf '{\n  jobs: {\n    a: { steps: [ { uses: "actions/checkout@v7.0.1" },\n' \
  > "$T/.github/workflows/broken.yml"
# The quote closes on a later line, so the file PARSES as one `name` scalar with
# no jobs (measured: 007-lang oracle-fuzz.yml). GitHub cannot run it.
printf 'name: "CHECK: swallowed\non: push\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v7.0.1\n      - run: echo hi"\n' \
  > "$T/.github/workflows/swallowed.yml"

ck "KYAML: pinned + quoted local ref PASSES" 0 ".github/workflows/kyaml.yml"
ck "KYAML mutant: an unpinned flow ref FAILS" 1 ".github/workflows/kyaml-mutant.yml"
ck "quoted local \"./x\" is a local ref, not unpinned" 0 ".github/workflows/quoted-local.yml"
ck "one-line { uses: } flow step with a tag FAILS" 1 ".github/workflows/flow-step.yml"
ck "uses: text inside a run: body is not a ref" 0 ".github/workflows/decoy.yml"
ck "unparseable workflow FAILS closed" 1 ".github/workflows/broken.yml"
ck "quote-swallowed workflow with no jobs FAILS closed" 1 ".github/workflows/swallowed.yml"

# #913: a `uses:` that climbs out of its directory is invalid syntax. GitHub kills
# the workflow at startup, with no job and no log. The old exemption for local
# paths let through any ref starting with `.` or `/`, so these passed.
printf 'name: up\non: push\njobs:\n  a:\n    steps:\n      - uses: ../../.github/actions/x\n' \
  > "$T/.github/workflows/parent.yml"
printf 'name: upq\non: push\njobs:\n  a:\n    steps:\n      - { uses: "../x" }\n' \
  > "$T/.github/workflows/parent-quoted.yml"
printf 'name: abs\non: push\njobs:\n  a:\n    steps:\n      - uses: /actions/x\n' \
  > "$T/.github/workflows/absolute.yml"
printf 'name: dollar\non: push\njobs:\n  a:\n    steps:\n      - uses: $/.github/actions/x\n' \
  > "$T/.github/workflows/dollar.yml"
ck "parent-relative ../ ref FAILS" 1 ".github/workflows/parent.yml"
printf 'name: upsha\non: push\njobs:\n  a:\n    uses: ../x/.github/workflows/y.yml@%s\n' "$S40" \
  > "$T/.github/workflows/parent-pinned.yml"
ck "a SHA does not excuse a ../ ref" 1 ".github/workflows/parent-pinned.yml"
ck "quoted flow-style ../ ref FAILS" 1 ".github/workflows/parent-quoted.yml"
ck "absolute /path ref FAILS" 1 ".github/workflows/absolute.yml"
ck "\$/ ref FAILS" 1 ".github/workflows/dollar.yml"
# The vendored mirror is excused from pinning, not from syntax: the 76 refs of
# #913 were in seeds that other repositories copy.
for shape in parent dollar; do
  V="$T/vend-$shape/rhodium-standard-repositories/satellites/x/.github/workflows"
  mkdir -p "$V"; cp "$T/.github/workflows/$shape.yml" "$V/a.yml"
  ckf "vendored mirror: $shape ref FAILS" 1 "$T/vend-$shape"
done
# The hook runs only on a developer's machine, so CI holds the tree here.
ckf "this repository's own tree is clean" 0 "$(cd "$(dirname "$0")/../.." && pwd)"

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
