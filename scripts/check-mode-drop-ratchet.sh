#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# check-mode-drop-ratchet.sh: a tracked file may lose its executable bit only
# when the change says why.
#
# WHY THIS EXISTS
# ---------------
# #1875 committed scripts/apply-workflow-pins-remote.sh as 100644 where it had
# been 100755, and "Repo self-tests (heavy)" went red on main for every pull
# request after it (fixed in #1889). check-script-exec-mode.sh catches the
# case where a workflow runs such a script directly. It cannot catch a script
# run directly from somewhere it does not read: another script, a justfile, a
# hook, a person's shell. This check covers those, from the other side: it
# does not ask who runs the file, only whether the pull request took the bit
# away.
#
# WHAT IT DOES
# ------------
# Compares BASE with HEAD (`git diff --raw -M`, so a file renamed and dropped
# in the same change is still seen) and lists every path whose mode goes from
# 100755 to 100644. Each one must be declared in a commit message between
# BASE and HEAD, or in the pull request body (a squash merge drops the commit
# messages), on a line in column 0:
#
#     Ratchet-exception: <path> — <why>
#     Ratchet-exception(<path>): <why>
#
# The separator after the path may be an em dash, `--`, `-` or `:` (the colon
# may be written against the path, as in `scripts/x.sh: why`). The path
# must match exactly (not as a substring), and the reason may not be empty:
# a bare `Ratchet-exception: scripts/x.sh` declares nothing. A path holding
# spaces needs the second form. This is the trailer
# check-exemption-ratchet.sh reads; there it names a ledger, here a file, and
# neither check reads the other's.
#
# Adding a file at 100644, deleting an executable file, and giving a file +x
# are all allowed: only the loss of the bit on a file that stays is a drop.
#
# EXIT CODES
#   0  no drop, or every drop declared
#   1  an undeclared drop
#   2  cannot look: bad usage, not a git work tree, BASE not a commit, or
#      `git diff` failed. Never a pass.
set -euo pipefail

BASE_REF="${1:-}"
if [ -z "$BASE_REF" ] || [ "$#" -ne 1 ]; then
  echo "usage: check-mode-drop-ratchet.sh <base-ref>" >&2
  exit 2
fi
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "check-mode-drop-ratchet: not inside a git work tree; nothing was checked" >&2
  exit 2
fi
if ! base="$(git rev-parse --verify --quiet "${BASE_REF}^{commit}")"; then
  echo "check-mode-drop-ratchet: '${BASE_REF}' is not a commit here (a shallow clone has no base); nothing was checked" >&2
  exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# The declarations, from the commits and from the pull request body. A failed
# `git log` is not "no declarations": it would turn every declared drop into a
# refusal, which is loud, but it also means the range was not read, so say so.
if ! git log --format=%B "${base}..HEAD" > "$tmp/msgs"; then
  echo "check-mode-drop-ratchet: cannot read the commit messages of ${base}..HEAD; nothing was checked" >&2
  exit 2
fi
if [ -n "${GITHUB_EVENT_PATH:-}" ] && [ -f "${GITHUB_EVENT_PATH}" ]; then
  if ! jq -r '.pull_request.body // ""' "${GITHUB_EVENT_PATH}" >> "$tmp/msgs"; then
    echo "check-mode-drop-ratchet: cannot read the pull request body from GITHUB_EVENT_PATH; nothing was checked" >&2
    exit 2
  fi
fi
# One declared path per line: "<path>". Lines that name no path, or give no
# reason, declare nothing. CR is stripped: a PR body edited in a browser ends
# its lines with CRLF. LC_ALL=C makes awk count bytes, so the em dash is the
# three bytes it is in UTF-8, whatever the runner's locale.
tr -d '\r' < "$tmp/msgs" | LC_ALL=C awk '
  tolower(substr($0, 1, 17)) != "ratchet-exception" { next }
  {
    rest = substr($0, 18)
    if (substr(rest, 1, 1) == "(") {
      close_at = index(rest, "):")
      if (close_at < 3) next
      path = substr(rest, 2, close_at - 2)
      why = substr(rest, close_at + 2)
    } else if (substr(rest, 1, 1) == ":") {
      rest = substr(rest, 2)
      sub(/^[ \t]+/, "", rest)
      n = match(rest, /[ \t]/)
      if (n == 0) next
      path = substr(rest, 1, n - 1)
      why = substr(rest, n)
      sub(/^[ \t]+/, "", why)
      # "<path>: <why>": the colon is written against the path.
      if (substr(path, length(path), 1) == ":") path = substr(path, 1, length(path) - 1)
      else if (substr(why, 1, 3) == "\342\200\224") why = substr(why, 4)
      else if (substr(why, 1, 2) == "--") why = substr(why, 3)
      else if (substr(why, 1, 1) == "-" || substr(why, 1, 1) == ":") why = substr(why, 2)
      else next
    } else next
    gsub(/^[ \t]+|[ \t]+$/, "", why)
    if (path == "" || why == "") next
    print path
  }' > "$tmp/declared"

# `--raw -z`: ":<old mode> <new mode> <old sha> <new sha> <status>\0<path>\0",
# with a second path for a rename or copy. -M pairs a rename with its source,
# so a file moved and dropped in one change is not read as a delete plus an
# add at 100644. --no-ext-diff and no textconv: only modes are read.
if ! git diff --raw -z -M --no-ext-diff --no-textconv "$base" HEAD > "$tmp/raw"; then
  echo "check-mode-drop-ratchet: git diff ${base} HEAD failed; nothing was checked" >&2
  exit 2
fi

changed=0 drops=0 declared=0 bad=0
while IFS= read -r -d '' meta; do
  status="${meta##* }"
  IFS= read -r -d '' path || { echo "check-mode-drop-ratchet: truncated git diff output; nothing was checked" >&2; exit 2; }
  case "$status" in
    R*|C*)
      IFS= read -r -d '' path || { echo "check-mode-drop-ratchet: truncated git diff output; nothing was checked" >&2; exit 2; } ;;
  esac
  changed=$((changed + 1))
  read -r old_mode new_mode _ <<<"${meta#:}"
  if [ "$old_mode" != "100755" ] || [ "$new_mode" != "100644" ]; then continue; fi
  drops=$((drops + 1))
  if grep -qxF -- "$path" "$tmp/declared"; then
    declared=$((declared + 1))
    printf '  declared  %s: 100755 -> 100644\n' "$path"
  else
    bad=$((bad + 1))
    printf '  DROPPED   %s: 100755 -> 100644, and no Ratchet-exception names it\n' "$path"
  fi
done < "$tmp/raw"

if [ "$bad" -gt 0 ]; then
  cat <<MSG
check-mode-drop-ratchet: FAILED. ${bad} of ${drops} executable bit(s) dropped without a reason (${changed} changed path(s) read).

If the file should stay executable, restore the bit:

    git update-index --chmod=+x <path>

If it really should not be executable any more, say why in a commit message
or the pull request body, in column 0:

    Ratchet-exception: <path> — <why>
MSG
  exit 1
fi
echo "check-mode-drop-ratchet: OK. ${drops} executable bit(s) dropped, ${declared} declared (${changed} changed path(s) read)."
