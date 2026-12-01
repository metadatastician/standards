#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# post-pin-bump-hook.sh — the parts of the post-pin-bump hook contract that BOTH
# pin writers share: the action pins applier (scripts/regen-dependabot-locks.sh)
# and the standards pin applier (scripts/apply-workflow-pins-remote.sh). The
# contract is 3-practice/ACTION-PINS-APPLIER.adoc.
#
# Source it; do not execute it. It defines constants and functions only.
#
# What lives here is the JUDGEMENT of an untrusted hook result: which paths a
# hook may write, how an allow-list is read, whether each changed file is an
# acceptable regular file, and the text of a review item. Running the hook
# (the token-less, sandboxed hook-prepare phase) stays in
# regen-dependabot-locks.sh, which both appliers' workflows call for it.

HOOK_SCRIPT="scripts/post-pin-bump.sh"
HOOK_PATHS=".github/post-pin-bump.paths"
HOOK_TIMEOUT="${HOOK_TIMEOUT:-300}"
HOOK_MAX_FILES=200
HOOK_MAX_BYTES=1048576
# Label put on a bump PR whose reusable-workflow move the hook did not re-attest.
REVIEW_LABEL="${REVIEW_LABEL:-needs-source-review}"

# Hash of every file under .github/workflows and .github/actions in checkout $1:
# what the bump and the lock decided, so hook-apply can tell a stale hook result
# from a current one.
pin_hash() {
  (cd "$1" && { find .github/workflows .github/actions -type f -print0 2>/dev/null \
                  | LC_ALL=C sort -z | xargs -0 -r sha256sum; } | sha256sum | cut -d' ' -f1)
}

# git on a tree a hook has written: nothing from the runner's git config or the
# tree itself may steer it (no global or system config, no hooks, no lfs
# filters, no fsmonitor, no external attributes file).
hook_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git \
    -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.attributesFile=/dev/null \
    -c filter.lfs.process= -c filter.lfs.smudge= -c filter.lfs.clean= -c filter.lfs.required=false \
    "$@"
}

# A path a hook may ever be allowed to write: relative, clean, no control
# characters, nothing inside .git.
hook_path_safe() {
  case "$1" in
    ''|/*|*//*|./*|../*|*/./*|*/../*|*/.|*/..|.|..|.git|.git/*|*/.git|*/.git/*) return 1 ;;
  esac
  case "$1" in *[[:cntrl:]]*) return 1 ;; esac
  return 0
}

# Reserved: the applier re-derives these itself, and a hook may not rewrite its
# own script or its own allow-list.
hook_path_reserved() {
  case "$1" in
    .github/workflows/*|.github/actions/*|"$HOOK_SCRIPT"|"$HOOK_PATHS") return 0 ;;
  esac
  return 1
}

# True when root $1 holds relative path $2 as a regular file reached through no
# symlink at any component.
plain_file() {
  local root="$1" rel="$2" cur="$1" part
  local -a parts
  IFS=/ read -r -a parts <<< "$rel"
  for part in "${parts[@]}"; do
    cur="$cur/$part"
    [ ! -L "$cur" ] || return 1
  done
  [ -f "$cur" ]
}

# True when no component of relative path $2 below root $1 is a symlink (the
# last one may be missing).
no_symlink_parents() {
  local cur="$1" part
  local -a parts
  IFS=/ read -r -a parts <<< "$2"
  for part in "${parts[@]}"; do
    cur="$cur/$part"
    [ ! -L "$cur" ] || return 1
  done
  return 0
}

# Read allow-list lines from stdin and print the valid ones; print nothing and
# return 1 on the first invalid line. A line is a file path, or a directory
# prefix ending in `/`. No globs. Blank lines and `#` comments are ignored. A
# pattern that could reach a reserved path is invalid.
hook_allowlist() {
  local line bare r
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|'#'*) continue ;; esac
    bare="${line%/}"
    hook_path_safe "$bare" || return 1
    case "$line" in
      */) for r in .github/workflows/x .github/actions/x "$HOOK_SCRIPT" "$HOOK_PATHS"; do
            case "$r" in "$line"*) return 1 ;; esac
          done ;;
      *) ! hook_path_reserved "$line" || return 1 ;;
    esac
    printf '%s\n' "$line"
  done
}

# Whether path $1 is covered by the allow-list lines in $2.
hook_allowed() {
  local path="$1" pat
  while IFS= read -r pat; do
    case "$pat" in
      */) case "$path" in "$pat"*) return 0 ;; esac ;;
      *)  [ "$path" = "$pat" ] && return 0 ;;
    esac
  done <<< "$2"
  return 1
}

# hook_status_norm <status>: print the status a hook phase reported, reduced to
# the forms hook-prepare writes. The status is untrusted text; anything else is
# `unrecognised status`, an empty one `no status`. Never prints `ok` unless it
# was exactly `ok`.
hook_status_norm() {
  case "$1" in
    ok|hook-timeout|hook-error|no-hook) printf '%s' "$1" ;;
    'hook-failed rc='*) if [[ "$1" =~ ^hook-failed\ rc=[0-9]{1,3}$ ]]; then printf '%s' "$1"; else printf 'unrecognised status'; fi ;;
    '') printf 'no status' ;;
    *) printf 'unrecognised status' ;;
  esac
}

# hook_judge_files <result dir> <checkout> <head sha> <allow-list lines>: judge
# every path an UNTRUSTED hook result says it changed, against the allow-list
# read from the default-branch commit and the checkout at <head sha>. On success
# HOOK_ACCEPTED holds the paths, in order, and it returns 0. On the first refusal
# HOOK_WHY holds `hook-refused: <reason>` and it returns 1. Nothing is copied.
# Call it in the current shell (not in $(…)), or the arrays are lost.
# HOOK_ACCEPTED and HOOK_WHY are read by the caller.
# shellcheck disable=SC2034
hook_judge_files() {
  local res="$1" root="$2" sha="$3" allow="$4" n=0 mode path tmode want size
  HOOK_ACCEPTED=(); HOOK_WHY=""
  [ -f "$res/changed.nul" ] || return 0
  while IFS= read -r -d '' mode && IFS= read -r -d '' path; do
    n=$((n + 1))
    if [ "$n" -gt "$HOOK_MAX_FILES" ]; then
      HOOK_WHY="hook-refused: more than $HOOK_MAX_FILES changed paths"; return 1
    fi
    if ! hook_path_safe "$path" || hook_path_reserved "$path"; then
      HOOK_WHY="hook-refused: path not allowed: ${path//[[:cntrl:]]/?}"; return 1
    fi
    if [ -z "$allow" ] || ! hook_allowed "$path" "$allow"; then
      HOOK_WHY="hook-refused: not in $HOOK_PATHS: $path"; return 1
    fi
    case "$mode" in
      100644|100755) ;;
      000000) HOOK_WHY="hook-refused: deletion: $path"; return 1 ;;
      *) HOOK_WHY="hook-refused: not a regular file (mode $mode): $path"; return 1 ;;
    esac
    # The mode cannot be set through createCommitOnBranch: an existing file
    # keeps its own, and a new file is 100644.
    tmode="$(git -C "$root" ls-tree "$sha" -- "$path" | awk '{print $1}')"
    if [ -n "$tmode" ]; then want="$tmode"; else want=100644; fi
    if [ "$mode" != "$want" ]; then
      HOOK_WHY="hook-refused: file mode change: $path"; return 1
    fi
    if [ -L "$res/files" ] || ! plain_file "$res/files" "$path" || ! no_symlink_parents "$root" "$path"; then
      HOOK_WHY="hook-refused: unreadable or symlinked: $path"; return 1
    fi
    size="$(stat -c %s "$res/files/$path")"
    if [ "$size" -gt "$HOOK_MAX_BYTES" ]; then
      HOOK_WHY="hook-refused: over $HOOK_MAX_BYTES bytes: $path"; return 1
    fi
    HOOK_ACCEPTED+=("$path")
  done < "$res/changed.nul"
  return 0
}

# hook_review_section <moved pins, one "- …" line each> <status> <run link|''>:
# print the review-item section of a PR body for reusable-workflow pins the
# repository's hook did not re-attest. Only text the applier derived itself goes
# in: never anything the hook wrote.
hook_review_section() {
  printf '%s\n\n%s\n%s\n\n%s' \
    "Review item: reusable-workflow source NOT re-attested" \
    "This change moves these reusable-workflow pins:" "$1" \
    "This repository's $HOOK_SCRIPT did not re-attest them (hook status: $2), so no file it derives is in this PR. The applier never attests a workflow file that changed: a person reviews the called workflow at the new commit, and its own \`uses:\` edges, then updates the attestation by hand (in gitbot-fleet: scripts/lib/pinned-reusable-sources.json and scripts/lib/lock-closure-receipts.tsv). Until then this repository's source-closure check is expected to fail. The hook's log is in the hook-result artifact of the applier run${3}."
}
