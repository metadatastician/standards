#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# ci-pipeline-nickel-step-test.sh: the "Nickel format check + typecheck +
# evaluate" step of .github/workflows/ci-pipeline.yml, run as GitHub runs it
# (standards#999, ruling D169).
#
# The step body is extracted with yq, never copied, and run with the real
# pinned nickel. `nickel typecheck` passes a file that calls a function which
# does not exist, so before the evaluate stage the gate was green over a file
# nothing could evaluate.
#
# Proves: such a file fails the step when evaluation blocks, and is reported as
# a warning when it does not, even when a schema earlier in the same file would
# stop a whole-file export; a schema or a function alone is counted, not
# reported; and this repository's own files pass with evaluation blocking.
#
# Needs nickel and yq (mikefarah v4), and fails without them.
# Run: bash scripts/tests/nickel/ci-pipeline-nickel-step-test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
WF="${WF:-$ROOT/.github/workflows/ci-pipeline.yml}"
for t in nickel yq jq; do
  command -v "$t" >/dev/null || { echo "FAIL: $t is required; nothing was checked" >&2; exit 1; }
done
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0 fail=0

STEP="$WORK/step.sh"
yq -e '.jobs.nickel.steps[] | select(.name | test("^Nickel format check")) | .run' "$WF" > "$STEP" \
  || { echo "FAIL: could not extract the step body from $WF" >&2; exit 1; }

# run_step <dir> <blocks> [seconds] [KB]: run the step in <dir>, with those
# limits per nickel run; sets RC and OUT. The step itself is cut off after 60 seconds, so a
# hang is a failed case (rc 124), not a hung suite.
run_step() {
  RC=0
  OUT="$(cd "$1" && EVALUATION_BLOCKS="$2" GITHUB_STEP_SUMMARY="$WORK/summary" \
    EVAL_TIMEOUT="${3:-60}" EVAL_MEMORY_KB="${4:-4194304}" timeout 60 bash --noprofile --norc -eo pipefail "$STEP" 2>&1)" || RC=$?
}
# fixture <name>: a git repo tracking the files on stdin, "== path" per file.
fixture() {
  local d="$WORK/$1" line out=""
  mkdir -p "$d"; git -C "$d" init -q
  while IFS= read -r line; do
    case "$line" in
      '== '*) out="$d/${line#== }"; mkdir -p "$(dirname "$out")"; : > "$out" ;;
      *) printf '%s\n' "$line" >> "$out" ;;
    esac
  done
  find "$d" -name '*.ncl' -exec nickel format {} +
  git -C "$d" add -A
  DIR="$d"
}
check() { # label want-rc needle|!needle
  local good=1
  [ "$RC" -eq "$2" ] || good=0
  case "$3" in
    '!'*) grep -qF -- "${3#!}" <<< "$OUT" && good=0 ;;
    *)    grep -qF -- "$3" <<< "$OUT" || good=0 ;;
  esac
  if [ "$good" = 1 ]; then echo "PASS: $1"; pass=$((pass + 1))
  else echo "FAIL: $1 (rc=$RC, want $2 and: $3)"; printf '%s\n' "$OUT" | sed 's/^/      | /'; fail=$((fail + 1)); fi
}

fixture merge <<'NCL'
== config.ncl
{
  a_schema | not_exported = { x | String },
  b_schema = { x | String },
  z_env = std.record.merge { a = 1 } { b = 2 },
}
NCL
# The premise: if typecheck ever learns to catch this, the case proves nothing.
if nickel typecheck "$DIR/config.ncl" >/dev/null 2>&1; then
  echo "PASS: premise: the broken file typechecks"; pass=$((pass + 1))
else echo "FAIL: premise gone: typecheck now rejects the broken file"; fail=$((fail + 1)); fi
run_step "$DIR" true
check "a call to a missing function fails the step" 1 "::error file=config.ncl::typechecks but does not evaluate (field \"z_env\"): error: missing field \`merge\`"
check "…behind schemas that are counted, not reported" 1 "0 evaluated, 2 not evaluable alone, 1 failed"
run_step "$DIR" false
check "…and only warns where evaluation does not block" 0 "::warning file=config.ncl::typechecks but does not evaluate"
run_step "$DIR" ""
check "…which is also what an unset input does" 0 "::warning file=config.ncl::"

fixture whole <<'NCL'
== broken.ncl
let x = std.record.merge { a = 1 } { b = 2 } in x
NCL
run_step "$DIR" true
check "a file whose fields cannot be listed is evaluated whole" 1 "does not evaluate (whole file): error: missing field \`merge\`"

fixture library <<'NCL'
== schema.ncl
{ Person = { name | String }, greet = fun n => "hi " ++ n, version = "1" }
== fn.ncl
fun x => x
NCL
run_step "$DIR" true
check "schemas and functions pass" 0 "1 evaluated, 3 not evaluable alone, 0 failed"

fixture names <<'NCL'
== a dir/odd%{name}.ncl
{ "odd-name" = 1, "dotted.name" = 2 }
NCL
run_step "$DIR" true
check "odd paths and field names are evaluated, not misread" 0 "2 evaluated, 0 not evaluable alone, 0 failed"

# Codex on #1925: a file that never finishes must not take the job with it.
LOOP='let rec go = fun x => go (x + 1) in go 0'
fixture hang <<NCL
== hang.ncl
$LOOP
NCL
run_step "$DIR" false 1
check "a file that hangs while its fields are listed only warns by default" 0 "::warning file=hang.ncl::typechecks but does not evaluate (listing its fields): no result within 1 seconds and 4194304 KB"
run_step "$DIR" true 1
check "…and fails the step where evaluation blocks" 1 "::error file=hang.ncl::"
run_step "$DIR" false 40 500000
check "…and running out of memory first is the same, not a dead runner" 0 "no result within 40 seconds and 500000 KB"

fixture hangs <<NCL
== a.ncl
{ a = $LOOP, b = $LOOP, c = $LOOP }
== b.ncl
$LOOP
== c.ncl
$LOOP
== d.ncl
{ fine = 1 }
NCL
run_step "$DIR" false 1
check "a file is left after its first timeout" 0 "0 evaluated, 0 not evaluable alone, 3 failed"
check "…and evaluation stops after 3 hung files, saying what it left out" 0 "::warning::Nickel evaluation stopped after 3 files gave no result within the limits; 1 further file(s) were not evaluated."
run_step "$DIR" true 1
check "…which fails the step where evaluation blocks" 1 "::error::Nickel evaluation stopped after 3 files"

run_step "$ROOT" true
check "this repository's live Nickel files pass" 0 " 0 failed to evaluate"
check "…and some of them were really evaluated" 0 "!Nickel fields: 0 evaluated"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
