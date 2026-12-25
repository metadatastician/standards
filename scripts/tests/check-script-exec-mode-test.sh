#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Proves check-script-exec-mode.sh CAN FAIL, for the right reason: a script run
# directly from a workflow step while git tracks it 100644 is refused; the same
# script run with bash, or tracked 100755, passes; a path that is not a command
# (a sparse-checkout entry, a comment, heredoc text, an argument, an assignment)
# is not read as one; and a check that cannot look exits 2. Last, this
# repository passes it.
#
# Needs the Go yq (mikefarah/yq v4), shfmt v3 and jq on PATH (or in $YQ,
# $SHFMT, $JQ).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$HERE/scripts/check-script-exec-mode.sh"
YQ="${YQ:-yq}"
yqv="$("$YQ" --version 2>/dev/null || true)"
if [[ "$yqv" != *mikefarah* ]]; then
  echo "check-script-exec-mode-test: needs the Go yq (mikefarah/yq v4) as \$YQ or on PATH" >&2
  exit 2
fi
SHFMT="${SHFMT:-shfmt}"
shv="$("$SHFMT" --version 2>/dev/null || true)"
if [[ "$shv" != v3.* ]]; then
  echo "check-script-exec-mode-test: needs shfmt v3 (mvdan/sh) as \$SHFMT or on PATH" >&2
  exit 2
fi
export YQ SHFMT
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { pass=$((pass+1)); echo "  ok    $1"; }
bad() { fail=$((fail+1)); echo "  FAIL  $1"; sed 's/^/        /' "$WORK/out"; }
# expect <exit> <label> [fixed string the output must hold]
expect() {
  local want="$1" label="$2" got=0
  "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 || got=$?
  if [ "$got" != "$want" ]; then bad "$label (wanted exit $want, got $got)"; return; fi
  if [ -n "${3:-}" ] && ! grep -qF -- "$3" "$WORK/out"; then bad "$label (output lacks: $3)"; return; fi
  ok "$label"
}
# expect_only <exit> <label> <the whole output>
expect_only() {
  local got=0
  "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 || got=$?
  if [ "$got" = "$1" ] && [ "$(cat "$WORK/out")" = "$3" ]; then ok "$2"; else bad "$2 (exit $got)"; fi
}
# fresh <mode of scripts/x.sh>: a git repo holding scripts/x.sh at that mode.
fresh() {
  rm -rf "$WORK/r"; mkdir -p "$WORK/r/scripts" "$WORK/r/.github/workflows"
  printf '#!/bin/sh\necho x\n' > "$WORK/r/scripts/x.sh"
  git -C "$WORK/r" init -q
  git -C "$WORK/r" add scripts/x.sh
  git -C "$WORK/r" update-index --chmod="$1" scripts/x.sh
}
# step <run text>: one workflow whose only step runs that text.
step() {
  { printf 'on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: |\n'
    printf '%s\n' "$1" | sed 's/^/          /'; } > "$WORK/r/.github/workflows/w.yml"
}

echo "refused: a 100644 script run as a command"
fresh -x; step 'scripts/x.sh --flag'
expect 1 "at the start of a line" "NOT EXECUTABLE .github/workflows/w.yml runs scripts/x.sh directly, but git tracks it 100644"
step './scripts/x.sh';                    expect 1 "as ./scripts/x.sh" "runs scripts/x.sh directly"
step 'true && scripts/x.sh';              expect 1 "after &&" "runs scripts/x.sh directly"
step 'echo a | scripts/x.sh';             expect 1 "after a pipe" "runs scripts/x.sh directly"
step 'out=$(scripts/x.sh)';               expect 1 "inside \$( )" "runs scripts/x.sh directly"
step 'if true; then scripts/x.sh; fi';    expect 1 "after then" "runs scripts/x.sh directly"
step 'FOO=1 BAR=$BAZ scripts/x.sh';       expect 1 "after VAR=value assignments" "runs scripts/x.sh directly"
step 'exec scripts/x.sh';                 expect 1 "after exec" "runs scripts/x.sh directly"
step 'FOO=scripts/y.sh scripts/x.sh';     expect 1 "a path in an assignment does not hide the command" "runs scripts/x.sh directly"
step 'if scripts/x.sh; then echo yes; fi'; expect 1 "as an if condition" "runs scripts/x.sh directly"
step 'while scripts/x.sh; do break; done'; expect 1 "as a while condition" "runs scripts/x.sh directly"
step 'until scripts/x.sh; do :; done';    expect 1 "as an until condition" "runs scripts/x.sh directly"
step '! scripts/x.sh';                    expect 1 "after !" "runs scripts/x.sh directly"
step '{ scripts/x.sh; } && (scripts/x.sh)'; expect 1 "in a group and a subshell" "2 direct run(s) of a script without +x"
step 'env A=1 scripts/x.sh';              expect 1 "after env and an assignment" "runs scripts/x.sh directly"
step 'time scripts/x.sh';                 expect 1 "after time" "runs scripts/x.sh directly"
step 'env -i scripts/x.sh';               expect 1 "after env -i" "runs scripts/x.sh directly"
step 'env -u HOME -- scripts/x.sh';       expect 1 "after env -u NAME --" "runs scripts/x.sh directly"
step 'exec -c scripts/x.sh';              expect 1 "after exec -c" "runs scripts/x.sh directly"
step 'command -p scripts/x.sh';           expect 1 "after command -p" "runs scripts/x.sh directly"
step 'scripts/x.sh ${{ inputs.a }}';      expect 1 "with a \${{ }} argument" "runs scripts/x.sh directly"
step "scripts/x.sh \${{ format('{0}}', inputs.a) }}"
expect 1 "with a \${{ }} that holds }} in a string" "runs scripts/x.sh directly"
mkdir -p "$WORK/r/tools"; printf '#!/bin/sh\n' > "$WORK/r/tools/t.sh"; git -C "$WORK/r" add tools/t.sh
step 'tools/t.sh';                        expect 1 "a file outside scripts/" "runs tools/t.sh directly"
printf 'on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - working-directory: scripts\n        run: ./x.sh\n' > "$WORK/r/.github/workflows/w.yml"
expect 1 "relative to the step's working-directory" "runs scripts/x.sh directly"
printf 'on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    defaults:\n      run:\n        working-directory: scripts\n    steps:\n      - run: ./x.sh\n' > "$WORK/r/.github/workflows/w.yml"
expect 1 "relative to the job's default working-directory" "runs scripts/x.sh directly"
step '"./scripts/x.sh" --flag';           expect 1 "in double quotes" "runs scripts/x.sh directly"
step "'scripts/x.sh'";                    expect 1 "in single quotes" "runs scripts/x.sh directly"
step 'scripts/x.sh; scripts/x.sh'
expect 1 "each direct run is counted" "2 direct run(s) of a script without +x"
rm "$WORK/r/.github/workflows/w.yml"; mkdir -p "$WORK/r/.github/actions/a"
printf 'name: a\nruns:\n  using: composite\n  steps:\n    - shell: bash\n      run: scripts/x.sh\n' > "$WORK/r/.github/actions/a/action.yml"
expect 1 "in a composite action" "NOT EXECUTABLE .github/actions/a/action.yml runs scripts/x.sh"

echo "passed: not a direct run, or tracked 100755"
fresh -x; step 'bash scripts/x.sh';       expect 0 "run with bash" "OK, 0 direct run(s)"
step 'status=$(bash scripts/x.sh --q)';   expect 0 "an assignment of \$(bash ...) is not a direct run" "OK, 0"
step '# then scripts/x.sh';               expect 0 "a comment line" "OK, 0"
step 'true # note; scripts/x.sh';          expect 0 "a trailing comment" "OK, 0"
step '# note; scripts/x.sh';                expect 0 "a comment line holding a separator" "OK, 0"
step 'shellcheck scripts/x.sh';           expect 0 "an argument of another command" "OK, 0"
step 'echo canon/scripts/x.sh';           expect 0 "a longer path that ends the same way" "OK, 0"
step 'scripts/y.sh'
expect 0 "a path git does not track" "OK, 0"
printf 'on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n        with:\n          sparse-checkout: |\n            scripts/x.sh\n' \
  > "$WORK/r/.github/workflows/w.yml"
expect 0 "a sparse-checkout entry is not a command" "OK, 0"
fresh +x; step 'scripts/x.sh && ./scripts/x.sh'
expect 0 "a direct run of a 100755 script" "OK, 2 direct run(s) of tracked scripts, all 100755"
fresh -x; printf '#!/bin/sh\nbash "$1"\n' > "$WORK/r/scripts/w.sh"; git -C "$WORK/r" add scripts/w.sh; git -C "$WORK/r" update-index --chmod=+x scripts/w.sh
step 'scripts/w.sh scripts/x.sh'
expect 0 "a script path passed as an argument is not a direct run" "OK, 1 direct run(s) of tracked scripts, all 100755"
step "cat <<'EOF'
scripts/x.sh
EOF";                                     expect 0 "a line of heredoc text" "OK, 0"
step 'command -v scripts/x.sh';           expect_only 0 "command -v only looks" "check-script-exec-mode: OK, 0 direct run(s) of tracked scripts, all 100755"
step 'command -V scripts/x.sh';           expect_only 0 "command -V only looks" "check-script-exec-mode: OK, 0 direct run(s) of tracked scripts, all 100755"
step 'cd sub; scripts/x.sh';              expect 0 "a step that changes directory is counted as not read" "OK, 0 direct run(s) of tracked scripts, all 100755; 1 step(s) not read"
step 'cd scripts && ./x.sh';              expect 0 "a cd into the script's directory is counted as not read" "1 step(s) not read"
step 'sudo -u bob scripts/x.sh';          expect 0 "a launcher option not modelled is counted as not read" "OK, 0 direct run(s) of tracked scripts, all 100755; 1 command(s) not read"
step 'cp a \
   scripts/x.sh dest';                    expect 0 "an argument on a continued line" "OK, 0"
step '"$DIR/scripts/x.sh"';               expect 0 "a word holding \$ is not read" "OK, 0"
printf 'on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - shell: pwsh\n        run: scripts/x.sh\n' > "$WORK/r/.github/workflows/w.yml"
expect 0 "a step in another shell is counted as not read" "OK, 0 direct run(s) of tracked scripts, all 100755; 1 step(s) not read"
printf 'on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - working-directory: ${{ inputs.wd }}\n        run: scripts/x.sh\n' > "$WORK/r/.github/workflows/w.yml"
expect 0 "a working directory from \${{ }} is counted as not read" "1 step(s) not read"

echo "cannot look: exit 2"
printf '#!/bin/sh\necho "yq 0.0.0"\n' > "$WORK/fakeyq"; chmod +x "$WORK/fakeyq"
YQ="$WORK/fakeyq" "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 2 ] && grep -qF 'needs the Go yq' "$WORK/out"; then ok "a yq that is not the Go yq"; else bad "a yq that is not the Go yq (got $got)"; fi
# A yq that fails to convert a workflow must not read as "no commands".
fresh -x; step 'scripts/x.sh'
printf '#!/bin/sh\ncase "$*" in *--version*) echo "yq (https://github.com/mikefarah/yq/) version v4.54.1";; *-o*) exit 1;; *) exit 0;; esac\n' > "$WORK/failyq"; chmod +x "$WORK/failyq"
YQ="$WORK/failyq" "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 2 ] && grep -qF 'cannot parse .github/workflows/w.yml' "$WORK/out"; then ok "a failed conversion to JSON"; else bad "a failed conversion to JSON (got $got)"; fi
# A yq that exits 0 but prints nothing must not read as "no steps".
printf '#!/bin/sh\ncase "$*" in *--version*) echo "yq (https://github.com/mikefarah/yq/) version v4.54.1";; esac\nexit 0\n' > "$WORK/emptyyq"; chmod +x "$WORK/emptyyq"
YQ="$WORK/emptyyq" "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 2 ] && grep -qF 'cannot parse .github/workflows/w.yml' "$WORK/out"; then ok "an empty conversion to JSON"; else bad "an empty conversion to JSON (got $got)"; fi
fresh -x; step 'scripts/x.sh'
printf '#!/bin/sh\necho "shfmt 0.0.0"\n' > "$WORK/fakeshfmt"; chmod +x "$WORK/fakeshfmt"
SHFMT="$WORK/fakeshfmt" "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 2 ] && grep -qF 'needs shfmt v3' "$WORK/out"; then ok "no shfmt v3"; else bad "no shfmt v3 (got $got)"; fi
JQ="$WORK/nosuchjq" "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 2 ] && grep -qF 'needs jq' "$WORK/out"; then ok "no jq"; else bad "no jq (got $got)"; fi
# A jq that answers --version but fails a query must not read as "no commands".
printf '#!/bin/sh\ncase "$*" in *--version*) echo jq-1.7;; *) exit 1;; esac\n' > "$WORK/failjq"; chmod +x "$WORK/failjq"
JQ="$WORK/failjq" "$SCRIPT" "$WORK/r" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 2 ] && grep -qF 'cannot read the steps of .github/workflows/w.yml' "$WORK/out"; then ok "a failed step query"; else bad "a failed step query (got $got)"; fi
step 'if then (('
expect 2 "a step shfmt cannot parse" "cannot parse the shell of a step in .github/workflows/w.yml"
printf 'jobs: [unclosed\n' > "$WORK/r/.github/workflows/w.yml"
expect 2 "a workflow yq cannot parse" "cannot parse .github/workflows/w.yml"
rm -rf "$WORK/nogit"; mkdir -p "$WORK/nogit"
"$SCRIPT" "$WORK/nogit" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 2 ] && grep -qF 'is not a git work tree' "$WORK/out"; then ok "not a git work tree"; else bad "not a git work tree (got $got)"; fi

echo "this repository"
"$SCRIPT" "$HERE" >"$WORK/out" 2>&1 && got=0 || got=$?
if [ "$got" = 0 ]; then ok "every script this repository's workflows run directly is tracked 100755"; else bad "this repository (exit $got)"; fi

echo "check-script-exec-mode-test: passed $pass, failed $fail"
[ "$fail" = 0 ]
