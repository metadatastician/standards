#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# affinescript-tool-lane.sh — build an AffineScript tool to a Bun ES module,
# run its AffineScript test suite under bun, and run its golden check.
#
# One tool today: the DEED printer, 1-formats/deed/tools/deed_fmt.affine.
# Used by the `AffineScript Verify` job of .github/workflows/affinescript-verify.yml and
# by `just deed-fmt-check` / `just deed-fmt`, so CI and a deed author run the
# same steps.
#
# Modes
#   --detect   print `present=true|false` (and notice why) and exit 0. CI uses
#              it to skip the OCaml toolchain build while the tool is absent.
#   (default)  run the lane. Absent tool => loud SKIP, exit 0. Present tool =>
#              every step must pass; nothing is skipped, nothing is vacuous.
#   --check    `affinescript check` the .affine files named in ADDED_FILES (gating)
#              and MODIFIED_FILES (advisory unless LEGACY_BLOCKING=true).
#   --run FILE... after building, run the compiled printer on FILE... (what the
#              `just deed-fmt` recipe uses; extra args pass through, e.g.
#              `--run --check x_chora.deed`).
#
# Environment (all optional)
#   AFFINESCRIPT   compiler command, default `affinescript`. CI sets it to the
#                  binary it just built. Needs a compiler with --bun-esm.
#   OUT_DIR        default out/deed_fmt. Generated JS lives ONLY here. /out/ is
#                  gitignored and the No-JS ratchet prunes */out/*, so compiled
#                  output is neither committed nor counted as hand-written JS.
#   BUN            default `bun`.
#   TOOL_SRC / TEST_SRC / FIXTURE   override the paths below (test seams).
#
# Contract this lane holds the printer and its tests to (deed_fmt.js reference):
#   * `bun deed_fmt.bun.js [--check|--write] FILE...`; --check exits 1 if any
#     file would change; --write rewrites in place.
#   * the test module compiles on its own, exits non-zero on any failed
#     assertion, and PRINTS its results (silent output counts as a vacuous
#     pass and fails the lane).
#   * the golden: fixtures/fmt/template-wrap_chora.deed has one clause hand
#     wrapped over several lines. The lane joins the continuation lines back
#     into one line (> 998 octets), formats it, and demands the fixture back
#     byte for byte. The fixture itself must also be a --check fixpoint.
set -uo pipefail

TOOL_DIR="${TOOL_DIR:-1-formats/deed/tools}"
TOOL_SRC="${TOOL_SRC:-$TOOL_DIR/deed_fmt.affine}"
TEST_SRC="${TEST_SRC:-$TOOL_DIR/deed_fmt_test.affine}"
FIXTURE="${FIXTURE:-$TOOL_DIR/fixtures/fmt/template-wrap_chora.deed}"
OUT_DIR="${OUT_DIR:-out/deed_fmt}"
AFFINESCRIPT="${AFFINESCRIPT:-affinescript}"
BUN="${BUN:-bun}"
MAX_LINE_OCTETS=998

MODE=lane
case "${1:-}" in
  --detect) MODE=detect; shift ;;
  --run) MODE=run; shift ;;
  --check) MODE=check; shift ;;
esac

# emit_present true|false: to $GITHUB_OUTPUT in CI (so the ::notice above never lands in it), else stdout.
emit_present() { if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "present=$1" >> "$GITHUB_OUTPUT"; else echo "present=$1"; fi; }
summary() { [ -n "${GITHUB_STEP_SUMMARY:-}" ] && printf '%s\n' "$@" >> "$GITHUB_STEP_SUMMARY"; return 0; }
fail() {
  echo "::error title=AffineScript tool lane::$*"
  summary "### ❌ AffineScript tool lane failed" "$*"
  exit 1
}

# --check: `affinescript check` every changed .affine file. ADDED_FILES gate
# hard (new code has no excuse not to compile); MODIFIED_FILES are legacy ports
# and advisory until LEGACY_BLOCKING=true. Both are newline-separated lists in
# the environment. A compiler that cannot be found or cannot run is a FAILURE,
# never a skip: the only clean skip is "no .affine file changed", decided by
# the caller before it builds anything.
if [ "$MODE" = check ]; then
  command -v "${AFFINESCRIPT%% *}" >/dev/null 2>&1 || [ -x "${AFFINESCRIPT%% *}" ] \
    || fail "compiler '$AFFINESCRIPT' not found; changed .affine files cannot be verified, and that is a failure, not a skip."
  # shellcheck disable=SC2086 # AFFINESCRIPT may be a multi-word command
  $AFFINESCRIPT --version >/dev/null 2>&1 \
    || fail "compiler '$AFFINESCRIPT' cannot run (--version failed); changed .affine files cannot be verified."
  added_fail=""; legacy_fail=""; checked=0
  check_list() { # check_list KIND LIST
    while IFS= read -r f; do
      f="${f#"${f%%[![:space:]]*}"}"
      [ -z "$f" ] && continue
      checked=$((checked + 1))
      echo "::group::check $f"
      # shellcheck disable=SC2086
      if $AFFINESCRIPT check "$PWD/$f" 2>&1; then
        echo "✅ $f"
      elif [ "$1" = added ]; then
        echo "::error file=$f::AffineScript check failed (ADDED file — blocking)"
        added_fail="$added_fail$f"$'\n'
      else
        echo "::warning file=$f::AffineScript check failed (legacy port — advisory until backlog clears)"
        legacy_fail="$legacy_fail$f"$'\n'
      fi
      echo "::endgroup::"
    done <<< "$2"
  }
  check_list added "${ADDED_FILES:-}"
  check_list legacy "${MODIFIED_FILES:-}"
  [ "$checked" -gt 0 ] || fail "--check was given no .affine files; the caller must skip explicitly instead of calling it empty."
  {
    echo "### AffineScript check (changed .affine files)"
    if [ -z "$added_fail" ] && [ -z "$legacy_fail" ]; then
      echo "All $checked changed \`.affine\` file(s) passed \`affinescript check\`."
    fi
    [ -n "$added_fail" ] && { echo "#### ❌ ADDED files failing (BLOCKING)"; printf '%s' "$added_fail" | sed '/^$/d; s/^/- /'; }
    [ -n "$legacy_fail" ] && { echo "#### ⚠️ Legacy ports failing (advisory until LEGACY_BLOCKING=true)"; printf '%s' "$legacy_fail" | sed '/^$/d; s/^/- /'; }
  } | { if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then cat >> "$GITHUB_STEP_SUMMARY"; else cat; fi; }
  [ -z "$added_fail" ] || fail "affinescript check failed for ADDED file(s) (blocking): $(printf '%s' "$added_fail" | tr '\n' ' ')"
  if [ -n "$legacy_fail" ] && [ "${LEGACY_BLOCKING:-false}" = true ]; then
    fail "legacy port failure(s) are blocking (LEGACY_BLOCKING=true): $(printf '%s' "$legacy_fail" | tr '\n' ' ')"
  fi
  echo "AffineScript check: OK ($checked file(s))"
  exit 0
fi

if [ ! -f "$TOOL_SRC" ]; then
  msg="$TOOL_SRC does not exist yet — lane SKIPPED (nothing built, nothing tested). This is not a pass; it starts gating the moment the file lands."
  if [ "$MODE" = detect ]; then
    echo "::notice title=AffineScript tool lane::$msg"
    emit_present false
    summary "### ⏭️ AffineScript tool lane — SKIPPED" "$msg"
    exit 0
  fi
  if [ "$MODE" = run ]; then
    echo "deed_fmt is not available: $TOOL_SRC does not exist yet." >&2
    exit 2
  fi
  echo "::notice title=AffineScript tool lane::$msg"
  summary "### ⏭️ AffineScript tool lane — SKIPPED" "$msg"
  exit 0
fi

[ "$MODE" = detect ] && { emit_present true; exit 0; }

command -v "${AFFINESCRIPT%% *}" >/dev/null 2>&1 || [ -x "${AFFINESCRIPT%% *}" ] \
  || fail "compiler '$AFFINESCRIPT' not found; $TOOL_SRC exists so the lane may not skip. Set AFFINESCRIPT to an affinescript with --bun-esm."
command -v "$BUN" >/dev/null 2>&1 || fail "'$BUN' not found; install bun (https://bun.sh)."

mkdir -p "$OUT_DIR" || fail "cannot create $OUT_DIR"
TOOL_JS="$OUT_DIR/deed_fmt.bun.js"
TEST_JS="$OUT_DIR/deed_fmt_test.bun.js"

compile() { # compile SRC OUT
  echo "::group::compile $1"
  rm -f "$2"   # never let a stale build satisfy the output check
  # shellcheck disable=SC2086 # AFFINESCRIPT may be a multi-word command
  $AFFINESCRIPT compile "$1" -o "$2" --bun-esm
  rc=$?
  echo "::endgroup::"
  [ "$rc" -eq 0 ] || fail "affinescript compile --bun-esm failed for $1 (exit $rc)"
  [ -s "$2" ] || fail "affinescript compile produced no output for $1 (expected $2)"
}

compile "$TOOL_SRC" "$TOOL_JS"

if [ "$MODE" = run ]; then
  exec "$BUN" "$TOOL_JS" "$@"
fi

[ -f "$TEST_SRC" ] || fail "$TOOL_SRC exists but its test suite $TEST_SRC does not. A tool without tests may not pass this lane."
[ -f "$FIXTURE" ] || fail "golden fixture $FIXTURE is missing."

compile "$TEST_SRC" "$TEST_JS"

echo "::group::run AffineScript tests under bun"
test_out="$("$BUN" "$TEST_JS" 2>&1)"; rc=$?
printf '%s\n' "$test_out"
echo "::endgroup::"
[ "$rc" -eq 0 ] || fail "$TEST_SRC failed under bun (exit $rc)."
[ -n "$test_out" ] || fail "$TEST_SRC printed nothing: a silent test run is a vacuous pass. The suite must print its results."

echo "::group::golden check $FIXTURE"
work="$(mktemp -d)" || fail "mktemp failed"
trap 'rm -rf "$work"' EXIT
joined="$work/$(basename "$FIXTURE")"   # keep the name: deed_lint dispatches on it
# Join each wrapped continuation line (six spaces then a keyword) onto the
# line before it with a single space: the form the fixture was cut from.
awk 'BEGIN{prev=""; have=0}
     /^      :/ { sub(/^ +/, ""); prev = prev " " $0; next }
     { if (have) print prev; prev = $0; have = 1 }
     END { if (have) print prev }' "$FIXTURE" > "$joined"
longest="$(LC_ALL=C awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }' "$joined")"
[ "$longest" -gt "$MAX_LINE_OCTETS" ] \
  || fail "golden setup is vacuous: the joined fixture's longest line is $longest octets, not over $MAX_LINE_OCTETS."

"$BUN" "$TOOL_JS" --check "$FIXTURE"
[ $? -eq 0 ] || fail "the golden fixture itself is not a fixpoint: deed_fmt --check $FIXTURE exited non-zero."

"$BUN" "$TOOL_JS" --check "$joined" >/dev/null
[ $? -ne 0 ] || fail "deed_fmt --check accepted a ${longest}-octet line; it must report it would change."

"$BUN" "$TOOL_JS" --write "$joined"
[ $? -eq 0 ] || fail "deed_fmt --write failed on the re-joined fixture."
if ! diff -u "$FIXTURE" "$joined"; then
  echo "::endgroup::"
  fail "golden mismatch: deed_fmt did not restore $FIXTURE byte for byte (diff above)."
fi
echo "::endgroup::"

summary "### ✅ AffineScript tool lane" \
  "Built \`$TOOL_SRC\` and \`$TEST_SRC\` with \`compile --bun-esm\`; tests passed under bun; golden \`$FIXTURE\` restored byte for byte (joined line was $longest octets)." \
  "Generated JS lived only in \`$OUT_DIR\` (gitignored, pruned by the No-JS scan)."
echo "AffineScript tool lane: OK"
