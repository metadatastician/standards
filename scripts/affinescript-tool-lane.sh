#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# affinescript-tool-lane.sh — build each AffineScript tool to a Bun ES module,
# run its AffineScript test suite under bun, and run its golden check.
#
# Two tools: the DEED printer, 1-formats/deed/tools/deed_fmt.affine, and the K9
# replay of rsr-template-repo #247, 1-formats/k9/tools/k9_replay.affine (WO-10
# of MIGRATION-1058). Used by the `AffineScript Verify` job of
# .github/workflows/affinescript-verify.yml and by `just deed-fmt-check` /
# `just deed-fmt` / `just k9-replay`, so CI and an author run the same steps.
#
# Modes
#   --detect   print `present=true|false` (and notice why) and exit 0. CI uses
#              it to skip the OCaml toolchain build while both tools are absent.
#   (default)  run the lane. Absent tool => loud SKIP of its part. Present tool =>
#              every step must pass; nothing is skipped, nothing is vacuous.
#   --check    `affinescript check` the .affine files named in ADDED_FILES (gating)
#              and MODIFIED_FILES (advisory unless LEGACY_BLOCKING=true).
#   --run FILE... after building, run the compiled printer on FILE... (what the
#              `just deed-fmt` recipe uses; extra args pass through, e.g.
#              `--run --check x_chora.deed`).
#   --run-k9 ARG... after building, run k9_replay with ARG... (`just k9-replay`).
#
# Environment (all optional)
#   AFFINESCRIPT   compiler command, default `affinescript`. CI sets it to the
#                  binary it just built. Needs a compiler with --bun-esm.
#   OUT_DIR        default out/deed_fmt. Generated JS lives ONLY here. /out/ is
#                  gitignored and the No-JS ratchet prunes */out/*, so compiled
#                  output is neither committed nor counted as hand-written JS.
#   BUN            default `bun`.
#   TOOL_SRC / TEST_SRC / FIXTURE   override the paths below (test seams).
#   K9_TOOL_SRC / K9_TEST_SRC / K9_OUT_DIR   the same for k9_replay (out/k9_replay).
#   K9_REPLAY_TEMPLATE  a clone of hyperpolymath/rsr-template-repo with history
#                  through K9_REPLAY_FIX. REQUIRED while k9_replay.affine exists:
#                  the template replay is its golden and may not be skipped.
#   K9_REPLAY_FIX  default 889f7f79aa99ee41f236fe9ee1d4ac13c5f8ac70 (#247).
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
K9_TOOL_SRC="${K9_TOOL_SRC:-1-formats/k9/tools/k9_replay.affine}"
K9_TEST_SRC="${K9_TEST_SRC:-1-formats/k9/tools/k9_replay_test.affine}"
K9_OUT_DIR="${K9_OUT_DIR:-out/k9_replay}"
K9_REPLAY_FIX="${K9_REPLAY_FIX:-889f7f79aa99ee41f236fe9ee1d4ac13c5f8ac70}"
AFFINESCRIPT="${AFFINESCRIPT:-affinescript}"
BUN="${BUN:-bun}"
MAX_LINE_OCTETS=998

MODE=lane
case "${1:-}" in
  --detect) MODE=detect; shift ;;
  --run) MODE=run; shift ;;
  --run-k9) MODE=run-k9; shift ;;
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

deed_present=false; [ -f "$TOOL_SRC" ] && deed_present=true
k9_present=false; [ -f "$K9_TOOL_SRC" ] && k9_present=true

if [ "$MODE" = detect ]; then
  if $deed_present || $k9_present; then emit_present true; exit 0; fi
  msg="neither $TOOL_SRC nor $K9_TOOL_SRC exists — lane SKIPPED (nothing built, nothing tested). This is not a pass; it starts gating the moment either file lands."
  echo "::notice title=AffineScript tool lane::$msg"
  emit_present false
  summary "### ⏭️ AffineScript tool lane — SKIPPED" "$msg"
  exit 0
fi
if [ "$MODE" = run ] && ! $deed_present; then
  echo "deed_fmt is not available: $TOOL_SRC does not exist yet." >&2
  exit 2
fi
if [ "$MODE" = run-k9 ] && ! $k9_present; then
  echo "k9_replay is not available: $K9_TOOL_SRC does not exist." >&2
  exit 2
fi
if [ "$MODE" = lane ] && ! $deed_present && ! $k9_present; then
  msg="neither $TOOL_SRC nor $K9_TOOL_SRC exists — lane SKIPPED (nothing built, nothing tested). This is not a pass."
  echo "::notice title=AffineScript tool lane::$msg"
  summary "### ⏭️ AffineScript tool lane — SKIPPED" "$msg"
  exit 0
fi

command -v "${AFFINESCRIPT%% *}" >/dev/null 2>&1 || [ -x "${AFFINESCRIPT%% *}" ] \
  || fail "compiler '$AFFINESCRIPT' not found; a tool exists so the lane may not skip. Set AFFINESCRIPT to an affinescript with --bun-esm."
command -v "$BUN" >/dev/null 2>&1 || fail "'$BUN' not found; install bun (https://bun.sh)."

CLEANUP=()
trap 'rm -rf "${CLEANUP[@]}"' EXIT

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

run_tests() { # run_tests TEST_SRC TEST_JS PASS_LINE
  echo "::group::run AffineScript tests under bun ($1)"
  test_out="$("$BUN" "$2" 2>&1)"; rc=$?
  printf '%s\n' "$test_out"
  echo "::endgroup::"
  [ "$rc" -eq 0 ] || fail "$1 failed under bun (exit $rc)."
  [ -n "$test_out" ] || fail "$1 printed nothing: a silent test run is a vacuous pass. The suite must print its results."
  printf '%s\n' "$test_out" | grep -qxF "$3" || fail "$1 did not print its pass line '$3'."
}

# ── deed_fmt ────────────────────────────────────────────────────────────────
deed_fmt_lane() {
mkdir -p "$OUT_DIR" || fail "cannot create $OUT_DIR"
TOOL_JS="$OUT_DIR/deed_fmt.bun.js"
TEST_JS="$OUT_DIR/deed_fmt_test.bun.js"

compile "$TOOL_SRC" "$TOOL_JS"

if [ "$MODE" = run ]; then
  exec "$BUN" "$TOOL_JS" "$@"
fi

[ -f "$TEST_SRC" ] || fail "$TOOL_SRC exists but its test suite $TEST_SRC does not. A tool without tests may not pass this lane."
[ -f "$FIXTURE" ] || fail "golden fixture $FIXTURE is missing."

compile "$TEST_SRC" "$TEST_JS"
run_tests "$TEST_SRC" "$TEST_JS" "deed_fmt: all tests passed"

echo "::group::golden check $FIXTURE"
work="$(mktemp -d)" || fail "mktemp failed"
CLEANUP+=("$work")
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

summary "### ✅ AffineScript tool lane: deed_fmt" \
  "Built \`$TOOL_SRC\` and \`$TEST_SRC\` with \`compile --bun-esm\`; tests passed under bun; golden \`$FIXTURE\` restored byte for byte (joined line was $longest octets)." \
  "Generated JS lived only in \`$OUT_DIR\` (gitignored, pruned by the No-JS scan)."
echo "deed_fmt lane: OK"
}

# ── k9_replay ───────────────────────────────────────────────────────────────
# The golden is the template replay (proof obligation of WO-10): a scratch
# clone of rsr-template-repo at the fix's parent, migrated by the tool, must
# carry every K9 path of the fix commit byte for byte (same mode, same blob, same
# path set), and a second run must change nothing.
k9_paths() { # k9_paths LISTING -> "mode blob path" for K9 records and .in templates
  awk -F'\t' '{ split($1, m, " "); p = $2
                if (p ~ /\.k9$/ || p ~ /\.k9\.ncl$/ || p ~ /\.k9\.ncl\.in$/) print m[1], m[2], p }' | LC_ALL=C sort
}

k9_replay_lane() {
mkdir -p "$K9_OUT_DIR" || fail "cannot create $K9_OUT_DIR"
K9_JS="$K9_OUT_DIR/k9_replay.bun.js"
K9_TEST_JS="$K9_OUT_DIR/k9_replay_test.bun.js"

compile "$K9_TOOL_SRC" "$K9_JS"

if [ "$MODE" = run-k9 ]; then
  exec "$BUN" "$K9_JS" "$@"
fi

[ -f "$K9_TEST_SRC" ] || fail "$K9_TOOL_SRC exists but its test suite $K9_TEST_SRC does not. A tool without tests may not pass this lane."
compile "$K9_TEST_SRC" "$K9_TEST_JS"
run_tests "$K9_TEST_SRC" "$K9_TEST_JS" "k9_replay: all tests passed"

echo "::group::golden: replay rsr-template-repo ${K9_REPLAY_FIX:0:7} onto its parent"
[ -n "${K9_REPLAY_TEMPLATE:-}" ] \
  || fail "K9_REPLAY_TEMPLATE is not set: the k9_replay golden needs a clone of hyperpolymath/rsr-template-repo with history through ${K9_REPLAY_FIX}. It may not be skipped."
git -C "$K9_REPLAY_TEMPLATE" cat-file -e "${K9_REPLAY_FIX}^{commit}" 2>/dev/null \
  || fail "$K9_REPLAY_TEMPLATE does not hold commit $K9_REPLAY_FIX."
kwork="$(mktemp -d)" || fail "mktemp failed"
CLEANUP+=("$kwork")
scratch="$kwork/template-at-parent"
git clone -q --no-hardlinks "$K9_REPLAY_TEMPLATE" "$scratch" || fail "cannot clone $K9_REPLAY_TEMPLATE"
git -C "$scratch" checkout -q --detach "${K9_REPLAY_FIX}^" || fail "cannot check out ${K9_REPLAY_FIX}^"
G=(git -C "$scratch" -c user.name=k9-replay-golden -c user.email=k9-replay-golden@example.invalid -c commit.gpgsign=false)

"$BUN" "$K9_JS" --template "$K9_REPLAY_TEMPLATE" --fix "$K9_REPLAY_FIX" --repo "$scratch" >/dev/null \
  || fail "k9_replay dry run on the template's parent exited non-zero."
[ -z "$(git -C "$scratch" status --porcelain)" ] || fail "k9_replay wrote in a dry run."

"$BUN" "$K9_JS" --template "$K9_REPLAY_TEMPLATE" --fix "$K9_REPLAY_FIX" --repo "$scratch" --write --skip-validation \
  || fail "k9_replay --write on the template's parent exited non-zero."
"${G[@]}" add -A || fail "git add failed"
got="$(git -C "$scratch" ls-files -s | sed 's/ [0-9]\t/\t/' | k9_paths)"
want="$(git -C "$K9_REPLAY_TEMPLATE" ls-tree -r "$K9_REPLAY_FIX" | sed 's/ blob / /' | k9_paths)"
n="$(printf '%s\n' "$want" | grep -c . || true)"
[ "$n" -gt 0 ] || fail "golden setup is vacuous: the fix commit has no K9 paths."
if [ "$got" != "$want" ]; then
  diff <(printf '%s\n' "$want") <(printf '%s\n' "$got")
  echo "::endgroup::"
  fail "golden mismatch: the replay did not reproduce the fix's K9 files byte for byte (diff above: < fix, > replay)."
fi
"${G[@]}" commit -q -m "k9_replay golden: first run" || fail "git commit failed"
"$BUN" "$K9_JS" --template "$K9_REPLAY_TEMPLATE" --fix "$K9_REPLAY_FIX" --repo "$scratch" --write --skip-validation >/dev/null \
  || fail "k9_replay second --write exited non-zero."
[ -z "$(git -C "$scratch" status --porcelain)" ] || { git -C "$scratch" status --porcelain; fail "k9_replay is not idempotent: a second run changed the files above."; }
echo "::endgroup::"

summary "### ✅ AffineScript tool lane: k9_replay" \
  "Built \`$K9_TOOL_SRC\` and \`$K9_TEST_SRC\` with \`compile --bun-esm\`; tests passed under bun." \
  "Golden: replaying \`${K9_REPLAY_FIX:0:7}\` onto its parent reproduced all $n K9 paths of the fix byte for byte, and a second run changed nothing." \
  "Generated JS lived only in \`$K9_OUT_DIR\` (gitignored, pruned by the No-JS scan)."
echo "k9_replay lane: OK"
}

case "$MODE" in
  run) deed_fmt_lane "$@" ;;
  run-k9) k9_replay_lane "$@" ;;
  lane)
    if $deed_present; then deed_fmt_lane; else echo "::notice title=AffineScript tool lane::$TOOL_SRC does not exist; its part of the lane is SKIPPED."; fi
    if $k9_present; then k9_replay_lane; else echo "::notice title=AffineScript tool lane::$K9_TOOL_SRC does not exist; its part of the lane is SKIPPED."; fi
    echo "AffineScript tool lane: OK"
    ;;
esac
