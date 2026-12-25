#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Refuse a workflow step that runs a repository script as a command while git
# tracks that script without its executable bit.
#
# Usage: check-script-exec-mode.sh [REPO]
#
# `scripts/x.sh` or `./scripts/x.sh` in command position runs the file itself,
# and a file tracked 100644 is checked out without +x: the step dies with
# "Permission denied", whatever the script would have done. `bash scripts/x.sh`
# does not need the bit, so it is not checked; most scripts here are run that
# way and are tracked 100644 on purpose.
#
# What is read: the `run:` text of every step in .github/workflows/*.y{a,}ml
# and .github/actions/*/action.y{a,}ml, parsed as YAML (a path listed under
# another key, such as `sparse-checkout:`, is not a command). Each line is cut
# into commands at ; & | && || $( ` ( {, and a command is read from its start:
# an optional then, do or else, any VAR=value assignments (a value holding ( or
# a backquote is a command substitution, read on its own), an optional exec,
# env, sudo or time, then the script path, bare or in ' or " quotes. Only the
# first word of a command is read, so a script path passed as an argument
# (`scripts/wrapper.sh scripts/x.sh`) is not a direct run. A path inside a
# quoted string that follows a | is read as a command too: the check errs
# towards asking for +x, which is harmless.
# A path git does not track (a script checked out from another repository) is
# not checked.
#
# Exit 0: every directly-run script is tracked 100755. Exit 1: at least one is
# not; each is named. Exit 2: the check could not run (no Go yq, a file yq
# cannot parse or query, REPO not a git work tree). A gate that cannot look
# must not report a pass.
set -euo pipefail

REPO="${1:-.}"
YQ="${YQ:-yq}"

die() { printf 'check-script-exec-mode: %s\n' "$1" >&2; exit 2; }

git -C "$REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$REPO is not a git work tree"
# The Python yq wrapper shares the name and reads the same filter differently.
yqv="$("$YQ" --version 2>/dev/null || true)"
[[ "$yqv" == *mikefarah* ]] || die "needs the Go yq (mikefarah/yq v4) as \$YQ or on PATH"

shopt -s nullglob
cd "$REPO"
files=(.github/workflows/*.yml .github/workflows/*.yaml .github/actions/*/action.yml .github/actions/*/action.yaml)
runs="$(mktemp)"; trap 'rm -f "$runs"' EXIT

# One command, read from its start: keyword, assignments, wrapper, then a
# script path, bare or quoted, ending the word.
kw='((then|do|else)[[:space:]]+)?'
assign='([A-Za-z_][A-Za-z0-9_]*=[^[:space:]`(]*[[:space:]]+)*'
wrap='((exec|env|sudo|time)[[:space:]]+)?'
path="[\"']?(\\./)?scripts/[A-Za-z0-9_./-]+\\.sh[\"']?([[:space:];&|)}\`]|\$)"
re="^[[:space:]]*${kw}${assign}${wrap}${path}"
nl=$'\n'
bad=0 seen=0
for f in "${files[@]}"; do
  # Write the run text to a file first, so a failed query stops the check
  # instead of reading as a workflow with no commands.
  "$YQ" -0 '(.jobs[]?.steps[]?, .runs.steps[]?) | select(has("run")) | .run' "$f" >"$runs" 2>/dev/null \
    || die "cannot parse $f"
  while IFS= read -r -d '' run; do
    while IFS= read -r line; do
      # A shell comment: from a # that starts a word to the end of the line.
      # (A # inside quotes that follows a blank is cut too; such a line could
      # hide a direct run after it, a gap kept for a readable rule.)
      [[ "$line" =~ ^[[:space:]]*# ]] && continue
      line="${line%%[[:space:]]#*}"
      for sep in '$(' '&&' '||' ';' '|' '&' '`' '(' '{'; do
        line="${line//"$sep"/"$sep$nl"}"
      done
      while IFS= read -r cmd; do
        [[ "$cmd" =~ $re ]] || continue
        [[ "${BASH_REMATCH[0]}" =~ scripts/[A-Za-z0-9_./-]+\.sh ]]
        p="${BASH_REMATCH[0]}"
        mode="$(git ls-files -s -- "$p" | awk 'NR==1{print $1}')"
        [ -n "$mode" ] || continue
        seen=$((seen+1))
        if [ "$mode" != 100755 ]; then
          bad=$((bad+1))
          printf 'NOT EXECUTABLE %s runs %s directly, but git tracks it %s\n' "$f" "$p" "$mode"
        fi
      done <<<"$line"
    done <<<"$run"
  done <"$runs"
done
if [ "$bad" -gt 0 ]; then
  printf 'check-script-exec-mode: %d direct run(s) of a script without +x. Fix with: git update-index --chmod=+x <path> (or run it with bash)\n' "$bad"
  exit 1
fi
printf 'check-script-exec-mode: OK, %d direct run(s) of tracked scripts, all 100755\n' "$seen"
