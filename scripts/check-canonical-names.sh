#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# check-canonical-names.sh — block REINTRODUCTION of deprecated names.
#
# 0-canon/CANONICAL-NAMES.adoc (owner mandate 2026-06-30) deprecates:
#   * 6a2                -> descriptiles
#   * agent_instructions -> bot_directives
#   * weft               -> spline (the joinery data-form layer)
# The bulk migration of existing occurrences is chartered separately; this guard
# stops NEW occurrences from landing in the meantime. It inspects only the
# ADDED lines of a diff (grandfathered existing text is untouched), so it can be
# wired into pre-commit and CI without tripping on the not-yet-migrated files.
#
# Usage: check-canonical-names.sh [base-ref]
#   base-ref default: origin/main (CI) then HEAD (pre-commit staged diff).
# Exit: 0 no new deprecated tokens · 1 a deprecated token was added · 2 usage

set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit

BASE="${1:-}"
if [ -z "$BASE" ]; then
  if git rev-parse --verify -q origin/main >/dev/null 2>&1; then BASE="origin/main"; else BASE="HEAD"; fi
fi

# Deprecated token -> canonical replacement (for the error message).
declare -A REPL=( ["6a2"]="descriptiles" ["agent_instructions"]="bot_directives" ["weft"]="spline" )

# Files that legitimately NAME the deprecated tokens (the mandate itself, this
# guard, migration/charter docs, and frozen archives whose records cite the
# paths of their day). Excluded from the check. The scorecard archive is
# excluded record by record (ruling R5, #837): its README is still checked.
# 9-archive/ is excluded whole: it is frozen history indexed by
# 9-archive/MOVED.adoc, and a record archived there must keep the names of
# its day. The anchored "9-archive/" prefix does not reach a sibling such as
# 9-archives/ or a nested .../9-archive/.
# The legacy A2ML ledger (.machine_readable/a2ml-legacy-allow.txt) names each
# live A2ML file by its real path, so it spells agent_instructions/ until those
# files are renamed or archived: a record of paths, not a new use.
is_excluded() {
  case "$1" in
    0-canon/CANONICAL-NAMES.adoc|scripts/check-canonical-names.sh|scripts/tests/*|\
    .machine_readable/a2ml-legacy-allow.txt|\
    *MIGRATION*|*migration*|*CHANGELOG*|\
    9-archive/*|\
    .machine_readable/archive/scorecards-v1/*.scorecard.a2ml) return 0 ;;
  esac
  return 1
}

# A line may NAME a deprecated token when it describes the rename. That is judged
# per token, so words about one name never excuse another on the same line. Token T
# is excused only when the line
#   * cites the mandate (CANONICAL-NAMES), or
#   * names T's own replacement AND has rename wording or an arrow, or
#   * has retirement wording and names no replacement at all ("the deprecated 6a2 dir").
# '_' counts as part of a word here, so identifiers such as `spline_config` or
# `deprecated_dir` are not evidence. The check is lexical: wording that names no
# replacement still excuses every token on its line.
RETIRED='deprecat(e|ed|es|ing|ion)|reintroduc(e|ed|es|ing|tion)|renam(e|ed|es|ing)|retir(e|ed|es|ing)|formerly|supersed(e|ed|es|ing)'
MOVED='replac(e|ed|es|ing)|instead of|migrat(e|ed|es|ing|ion)'

has_word() { # line alternation -> 0 if a whole word matches, in any case
  local re="(^|[^A-Za-z0-9_])($2)([^A-Za-z0-9_]|\$)" found=1
  shopt -s nocasematch
  [[ $1 =~ $re ]] && found=0
  shopt -u nocasematch
  return "$found"
}

describes_rename() { # line token
  [[ $1 == *CANONICAL-NAMES* ]] && return 0
  if has_word "$1" "${REPL[$2]}"; then
    [[ $1 == *'->'* || $1 == *'→'* ]] && return 0
    has_word "$1" "$RETIRED|$MOVED"
    return
  fi
  local repl
  for repl in "${REPL[@]}"; do
    has_word "$1" "$repl" && return 1
  done
  has_word "$1" "$RETIRED"
}

# Added lines in the working diff vs BASE, per file.
added_diff() { git diff "$BASE" -- . 2>/dev/null; }

rc=0
current_file=""
while IFS= read -r line; do
  case "$line" in
    "+++ b/"*)
      current_file="${line#+++ b/}"
      if ! is_excluded "$current_file" &&
         [[ "/$current_file/" == */.machine_readable/6a2/* ]]; then
        echo "❌ $current_file: reintroduces deprecated '.machine_readable/6a2/' — use '.machine_readable/descriptiles/' (0-canon/CANONICAL-NAMES.adoc)"
        rc=1
      fi
      ;;
    "+"*)
      is_excluded "$current_file" && continue
      body="${line#+}"
      for tok in "${!REPL[@]}"; do
        # word-ish boundary so e.g. 'v6a2ml' style false hits are limited
        re="(^|[^A-Za-z0-9])$tok([^A-Za-z0-9]|\$)"
        [[ $body =~ $re ]] || continue
        describes_rename "$body" "$tok" && continue
        echo "❌ $current_file: reintroduces deprecated '$tok' — use '${REPL[$tok]}' (0-canon/CANONICAL-NAMES.adoc)"
        echo "   + $body"
        rc=1
      done ;;
  esac
done < <(added_diff)

if [ "$rc" -eq 0 ]; then
  echo "✅ no deprecated names reintroduced (vs $BASE)"
fi
exit $rc
