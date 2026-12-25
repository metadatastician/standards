#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Refuse a workflow step that runs a repository file as a command while git
# tracks that file without its executable bit.
#
# Usage: check-script-exec-mode.sh [REPO]
#
# `scripts/x.sh` or `./scripts/x.sh` as a command runs the file itself, and a
# file tracked 100644 is checked out without +x: the step dies with
# "Permission denied", whatever the script would have done. `bash scripts/x.sh`
# does not need the bit, so it is not checked; most scripts here are run that
# way and are tracked 100644 on purpose.
#
# How it reads: every step with `run:` in .github/workflows/*.y{a,}ml and
# .github/actions/*/action.y{a,}ml is found by parsing the file as YAML, so a
# path under another key (`sparse-checkout:`) is not a command. Each `${{ }}`
# is replaced by a placeholder word, as Actions substitutes it before the
# shell starts, and the text is parsed by a real shell parser (shfmt, from
# mvdan/sh). The first word of every simple command is read wherever it
# stands: after `if`, `while`, `!`, `&&`, `|`, inside `$( )`, a function or a
# group. Assignments before the command are skipped, and so is a leading
# launcher: nohup; exec with -c, -l or -a NAME; command with -p (command -v
# and -V only look); env with -i, -0, -u NAME and its NAME=value words; sudo
# with no option. A launcher option not listed here leaves the command not
# read, and the summary counts it. A word is read only when it is written
# literally, bare or quoted; one that holds `$` or a backquote is not. Heredoc text, comments and arguments are not
# commands, so they are not read; nor is a string handed to `bash -c`.
#
# A word holding a `/` that does not start with one names a file relative to
# the step's working directory (the step's `working-directory:`, else the
# job's or the workflow's `defaults.run.working-directory`, else the
# repository root). If git tracks that file 100644, the run is refused. A file
# git does not track (one checked out from another repository) is not checked.
# A step in a shell other than bash or sh, whose working directory comes from
# `${{ }}`, or that runs cd, pushd or popd (its later paths have no fixed
# base) is not read; the summary counts those steps.
#
# Exit 0: every directly-run tracked file is 100755. Exit 1: at least one is
# not; each is named. Exit 2: the check could not run (no Go yq, shfmt or jq;
# a file yq cannot parse; a step shfmt cannot parse; REPO not a git work
# tree). A gate that cannot look must not report a pass.
set -euo pipefail

REPO="${1:-.}"
YQ="${YQ:-yq}"
SHFMT="${SHFMT:-shfmt}"
JQ="${JQ:-jq}"

die() { printf 'check-script-exec-mode: %s\n' "$1" >&2; exit 2; }

git -C "$REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$REPO is not a git work tree"
# The Python yq wrapper shares the name and reads the same filter differently.
yqv="$("$YQ" --version 2>/dev/null || true)"
[[ "$yqv" == *mikefarah* ]] || die "needs the Go yq (mikefarah/yq v4) as \$YQ or on PATH"
shv="$("$SHFMT" --version 2>/dev/null || true)"
[[ "$shv" == v3.* ]] || die "needs shfmt v3 (mvdan/sh) as \$SHFMT or on PATH"
"$JQ" --version >/dev/null 2>&1 || die "needs jq as \$JQ or on PATH"

shopt -s nullglob
cd "$REPO"
files=(.github/workflows/*.yml .github/workflows/*.yaml .github/actions/*/action.yml .github/actions/*/action.yaml)
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

# Each step as three NUL-ended fields: shell, working directory, run text.
# The ${{ }} pattern steps over '...' strings, which may hold a }.
steps_q='
  def ghx: gsub("\\$\\{\\{(?:[^\u0027}]|\u0027[^\u0027]*\u0027|\\}[^}])*\\}\\}"; "__GHEXPR__");
  def out: map(. + "\u0000") | add;
  (. as $wf | (.jobs // {}) | .[] as $j | ($j.steps // []) | .[] | select(has("run"))
    | [(.shell // $j.defaults.run.shell // $wf.defaults.run.shell // "bash"),
       (.["working-directory"] // $j.defaults.run["working-directory"] // $wf.defaults.run["working-directory"] // ""),
       (.run | ghx)] | out),
  ((.runs.steps // []) | .[] | select(has("run"))
    | [(.shell // ""), (.["working-directory"] // ""), (.run | ghx)] | out)
'

# What each simple command runs, one line per command: the path, when its first
# word is written literally; CD when the step changes directory, so the paths
# after it cannot be resolved; ? when a launcher has an option not modelled
# here, so what it runs is not known.
cmds_q='
  def part: if .Type == "Lit" or .Type == "SglQuoted" then .Value
    elif .Type == "DblQuoted" and all(.Parts[]?; .Type == "Lit") then [.Parts[]?.Value] | join("")
    else null end;
  def word: [.Parts[]? | part] as $p
    | if ($p | length) > 0 and all($p[]; . != null) then $p | join("") else null end;
  # Skip a launcher option list. $k maps each modelled option to the number of
  # operands it takes. -- ends the list; any other option gives ["?"].
  def opts($k): if length > 0 and (.[0] | type) == "string" and (.[0] | startswith("-")) then
      .[0] as $o
      | if $o == "--" then .[1:]
        elif ($k | has($o)) then .[(1 + $k[$o]):] | opts($k)
        else ["?"] end
    else . end;
  def strip: if length > 0 and (.[0] | type) == "string" then
      .[0] as $w
      | if $w | test("^[A-Za-z_][A-Za-z0-9_]*=") then .[1:] | strip
        elif $w == "nohup" then .[1:] | strip
        elif $w == "exec" then .[1:] | opts({"-c": 0, "-l": 0, "-a": 1}) | strip
        elif $w == "command" then .[1:]
          | if (.[0] | IN("-v", "-V")) then [] else opts({"-p": 0}) | strip end
        elif $w == "env" then .[1:]
          | opts({"-i": 0, "--ignore-environment": 0, "-": 0, "-0": 0, "--null": 0, "-u": 1, "--unset": 1}) | strip
        elif $w == "sudo" then .[1:] | opts({}) | strip
        else . end
    else . end;
  .. | objects | select(.Type? == "CallExpr")
  | [.Args[]? | word] | strip | .[0]
  | select(type == "string")
  | if IN("cd", "pushd", "popd") then "CD"
    elif . == "?" or (contains("/") and (startswith("/") | not)) then .
    else empty end
'

bad=0 seen=0 unread=0 unknown=0
for f in "${files[@]}"; do
  # Write each stage to a file first, so a failed stage stops the check
  # instead of reading as a workflow with no commands.
  "$YQ" -o json '.' "$f" >"$tmp/json" 2>/dev/null || die "cannot parse $f"
  [ -s "$tmp/json" ] || die "cannot parse $f"
  "$JQ" -j "$steps_q" "$tmp/json" >"$tmp/steps" || die "cannot read the steps of $f"
  while IFS= read -r -d '' sh && IFS= read -r -d '' wd && IFS= read -r -d '' run; do
    sh="${sh%% *}"
    if [[ -n "$sh" && "$sh" != bash && "$sh" != sh ]] || [[ "$wd" == *'${{'* ]]; then
      unread=$((unread+1)); continue
    fi
    case "$wd" in /*) continue ;; esac
    printf '%s\n' "$run" | "$SHFMT" -ln bash --to-json >"$tmp/ast" 2>"$tmp/err" \
      || die "cannot parse the shell of a step in $f: $(head -n1 "$tmp/err")"
    "$JQ" -r "$cmds_q" "$tmp/ast" >"$tmp/cmds" || die "cannot read the commands of a step in $f"
    # A step that changes directory is not read: its paths have no fixed base.
    if grep -qx CD "$tmp/cmds"; then unread=$((unread+1)); continue; fi
    while IFS= read -r p; do
      if [ "$p" = "?" ]; then unknown=$((unknown+1)); continue; fi
      rel="$(realpath -m --relative-to=. -- "${wd:+$wd/}$p")"
      case "$rel" in ..|../*) continue ;; esac
      mode="$(git ls-files -s -- ":(literal)$rel" | awk -F'\t' -v p="$rel" '$2 == p { split($1, a, " "); print a[1] }')"
      [ -n "$mode" ] || continue
      seen=$((seen+1))
      if [ "$mode" = 100644 ]; then
        bad=$((bad+1))
        printf 'NOT EXECUTABLE %s runs %s directly, but git tracks it %s\n' "$f" "$rel" "$mode"
      fi
    done <"$tmp/cmds"
  done <"$tmp/steps"
done
note=""
[ "$unread" -eq 0 ] || note="; $unread step(s) not read (another shell, a working directory from \${{ }}, or a cd)"
[ "$unknown" -eq 0 ] || note="$note; $unknown command(s) not read (a launcher option not modelled here)"
if [ "$bad" -gt 0 ]; then
  printf 'check-script-exec-mode: %d direct run(s) of a script without +x%s. Fix with: git update-index --chmod=+x <path> (or run it with bash)\n' "$bad" "$note"
  exit 1
fi
printf 'check-script-exec-mode: OK, %d direct run(s) of tracked scripts, all 100755%s\n' "$seen" "$note"
