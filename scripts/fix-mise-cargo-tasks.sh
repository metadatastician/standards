#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# fix-mise-cargo-tasks.sh — point mise build and test tasks that run cargo,
# in a repository with no Cargo.toml for them, at the repository's real
# toolchain.
#
# WHY THIS EXISTS
# ---------------
# The estate's mise.toml template shipped `cargo build --release` and
# `cargo test` under `[alias]`, where mise never ran them. Moving them to
# `[tasks.build]` and `[tasks.test]` (the [alias] -> [tasks] fix) made them
# runnable, and so exposed that many repositories have no Cargo.toml at all:
# Julia packages, Phoenix apps, Zig libraries, repos whose crates sit in
# subdirectories. Measured 2026-12-05: 23 open PRs flagged by CodeRabbit or
# Codex for exactly this. One owner ruling, one sweep, instead of 23 hand edits.
#
# WHAT IT DOES
# ------------
# For each repository directory given, it reads mise.toml and looks only at the
# `run` line of `[tasks.build]` and `[tasks.test]`. A task is a FINDING when its
# run is a single-line string that invokes cargo, the task sets no `dir`, and the
# repository root has no Cargo.toml. For each finding the replacement is the
# first that applies, in this order:
#
#   julia   Project.toml           julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.build()'
#                                  julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()'
#   mix     mix.exs                mix compile / mix test
#   gleam   gleam.toml             gleam build / gleam test
#   just    Justfile recipe of the task's own name (build / test)
#                                  just build / just test
#   zig     build.zig              zig build / zig build test
#   cargo   exactly one Cargo.toml below the root (depth 3; target/, vendor/,
#           deps/, node_modules/ and .git/ excluded)
#                                  cargo build --release --manifest-path P /
#                                  cargo test --manifest-path P
#
# Anything else is MANUAL: reported, never guessed. So are a run that is an
# array or spans lines, and more than one nested Cargo.toml (a workspace choice
# is an owner's, not a script's).
#
# It changes nothing else: not the tool list, not other tasks, not comments.
#
# OUTPUT: one TSV row per task: repo, task, status, kind, new run.
#   status: OK (nothing to do) | FIX (would change; written with --write) |
#           FIXED (written) | MANUAL (needs a human)
#
# USAGE
#   fix-mise-cargo-tasks.sh [--write] REPO_DIR...
#
# EXIT
#   0 = every task OK, FIX or FIXED
#   1 = at least one MANUAL row
#   2 = usage error
#
# TESTS: scripts/tests/fix-mise-cargo-tasks-test.sh
set -uo pipefail

WRITE=0
DIRS=()
for a in "$@"; do
  case "$a" in
    --write) WRITE=1 ;;
    -h|--help) sed -n '2,60p' "$0"; exit 0 ;;
    -*) echo "fix-mise-cargo-tasks: unknown option $a" >&2; exit 2 ;;
    *) DIRS+=("$a") ;;
  esac
done
[ "${#DIRS[@]}" -gt 0 ] || { echo "usage: fix-mise-cargo-tasks.sh [--write] REPO_DIR..." >&2; exit 2; }

manual=0

# task_field FILE TASK FIELD: print the raw value line of FIELD inside
# [tasks.TASK], or nothing.
task_field() {
  awk -v sec="[tasks.$2]" -v key="$3" '
    /^[[:space:]]*\[/ { cur = $0; gsub(/[[:space:]]/, "", cur); next }
    cur == sec && $0 ~ "^[[:space:]]*" key "[[:space:]]*=" { print; exit }
  ' "$1"
}

# just_has DIR RECIPE: true when the repo's justfile defines RECIPE.
just_has() {
  local f
  for f in "$1/Justfile" "$1/justfile" "$1/.justfile"; do
    [ -f "$f" ] && grep -Eq "^@?$2([[:space:]][^:=]*)?:([^=]|$)" "$f" && return 0
  done
  return 1
}

# nested_cargo DIR: print the single nested Cargo.toml path, or nothing.
nested_cargo() {
  local found
  found="$(cd "$1" && find . -mindepth 2 -maxdepth 4 -name Cargo.toml \
    -not -path '*/target/*' -not -path '*/vendor/*' -not -path '*/deps/*' \
    -not -path '*/node_modules/*' -not -path '*/.git/*' 2>/dev/null | sed 's|^\./||' | sort)"
  [ -n "$found" ] && [ "$(printf '%s\n' "$found" | wc -l)" -eq 1 ] && printf '%s' "$found"
}

# choose DIR TASK: print "kind<TAB>run" for the replacement, or nothing.
choose() {
  local d="$1" t="$2" p
  if [ -f "$d/Project.toml" ]; then
    if [ "$t" = build ]; then
      printf 'julia\t%s' "julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.build()'"
    else
      printf 'julia\t%s' "julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()'"
    fi
  elif [ -f "$d/mix.exs" ]; then
    [ "$t" = build ] && printf 'mix\tmix compile' || printf 'mix\tmix test'
  elif [ -f "$d/gleam.toml" ]; then
    printf 'gleam\tgleam %s' "$t"
  elif just_has "$d" "$t"; then
    printf 'just\tjust %s' "$t"
  elif [ -f "$d/build.zig" ]; then
    [ "$t" = build ] && printf 'zig\tzig build' || printf 'zig\tzig build test'
  elif p="$(nested_cargo "$d")" && [ -n "$p" ]; then
    [ "$t" = build ] && printf 'cargo\tcargo build --release --manifest-path %s' "$p" \
                     || printf 'cargo\tcargo test --manifest-path %s' "$p"
  fi
}

# rewrite FILE TASK NEWRUN: replace the run line inside [tasks.TASK].
rewrite() {
  local tmp
  tmp="$(mktemp)"
  NEWRUN="$3" awk -v sec="[tasks.$2]" '
    /^[[:space:]]*\[/ { cur = $0; gsub(/[[:space:]]/, "", cur) }
    cur == sec && !done && /^[[:space:]]*run[[:space:]]*=/ {
      v = ENVIRON["NEWRUN"]; gsub(/\\/, "\\\\", v); gsub(/"/, "\\\"", v)
      print "run = \"" v "\""; done = 1; next
    }
    { print }
  ' "$1" > "$tmp" && cat "$tmp" > "$1"
  rm -f "$tmp"
}

for d in "${DIRS[@]}"; do
  m="$d/mise.toml"
  [ -f "$m" ] || continue
  for t in build test; do
    line="$(task_field "$m" "$t" run)"
    if [ -z "$line" ] || ! printf '%s' "$line" | grep -Eq '(^|[^[:alnum:]_-])cargo([[:space:]]|$)'; then
      continue
    fi
    if [ -f "$d/Cargo.toml" ] || [ -n "$(task_field "$m" "$t" dir)" ]; then
      printf '%s\t%s\tOK\t-\t-\n' "$d" "$t"; continue
    fi
    if ! printf '%s' "$line" | grep -Eq '^[[:space:]]*run[[:space:]]*=[[:space:]]*"[^"]*"[[:space:]]*(#.*)?$'; then
      printf '%s\t%s\tMANUAL\t-\trun is not a single-line string\n' "$d" "$t"; manual=1; continue
    fi
    pick="$(choose "$d" "$t")"
    if [ -z "$pick" ]; then
      printf '%s\t%s\tMANUAL\t-\tno Project.toml, mix.exs, gleam.toml, just recipe, build.zig or single nested Cargo.toml\n' "$d" "$t"
      manual=1; continue
    fi
    kind="${pick%%$'\t'*}"; run="${pick#*$'\t'}"
    if [ "$WRITE" = 1 ]; then
      rewrite "$m" "$t" "$run"
      printf '%s\t%s\tFIXED\t%s\t%s\n' "$d" "$t" "$kind" "$run"
    else
      printf '%s\t%s\tFIX\t%s\t%s\n' "$d" "$t" "$kind" "$run"
    fi
  done
done
exit "$manual"
