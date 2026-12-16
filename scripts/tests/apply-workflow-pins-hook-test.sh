#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# apply-workflow-pins-hook-test.sh — offline known-answer tests for the
# post-pin-bump hook phases of scripts/apply-workflow-pins-remote.sh (owner
# ruling 2026-12-01; 3-practice/ACTION-PINS-APPLIER.adoc):
#   phase 1  awp_defer defers a hook repository (no PR), as a checkout with the
#            re-pointed files laid over it;
#   phase 2  the REAL hook_prepare of scripts/regen-dependabot-locks.sh runs a
#            REAL hook (HOOK_SANDBOX=none, the offline mode) on that deferral;
#   phase 3  awp_hook_land treats the result as untrusted: re-derives, refuses
#            stale or forged results, and lands either the re-point plus the
#            allow-listed hook files, or the re-point alone as a labelled
#            REVIEW ITEM.
# `gh` is a stub and the clone comes from a local fixture; the rest is real.
# A refusal is only a pass when nothing at all was committed.
#
# Run: bash scripts/tests/apply-workflow-pins-hook-test.sh

# Hook bodies are single-quoted on purpose: they run later, in the hook.
# SC2034: the globals set here are read by the sourced applier. SC2015: ok/bad
# always return 0, so `test && ok || bad` is safe.
# shellcheck disable=SC2016,SC1091,SC2034,SC2015
set -uo pipefail
unset GITHUB_ACTIONS GIT_DIR GIT_WORK_TREE

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APPLIER="$SCRIPT_DIR/../apply-workflow-pins-remote.sh"
REGEN="$SCRIPT_DIR/../regen-dependabot-locks.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }
expect() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — expected '$2', got '$3'"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 — '$2' not in '$3'" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 — '$2' found" ;; *) ok "$1" ;; esac; }

# --- gh stub ------------------------------------------------------------------
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
if [ "$1 $2" = "api graphql" ]; then
  cat > "$GH_CAPTURE"; echo graphql >> "$GH_LOG"
  echo '{"data":{"createCommitOnBranch":{"commit":{"oid":"2222222222222222222222222222222222222222"}}}}'; exit 0
fi
if [ "$1 $2" = "pr create" ]; then echo "POST-PR" >> "$GH_LOG"; echo "https://github.com/o/r/pull/42"; exit 0; fi
if [ "$1 $2 $3" = "api -X POST" ] || [ "$1 $3 $4" = "api -X POST" ]; then
  p="$4"; [ "$2" = -X ] || p="$2"
  case "$p" in
    repos/o/r/git/refs) exit 0 ;;
    repos/o/r/issues/42/labels) echo "LABEL $6" >> "$GH_LOG"; [ "${LABEL_FAIL:-0}" = 1 ] && exit 1; exit 0 ;;
  esac
  exit 1
fi
if [ "$1 $2 $3" = "api -X DELETE" ]; then exit 0; fi
if [ "$1" = api ]; then
  case "$2 ${3:-} ${4:-}" in
    "repos/o/r --jq .visibility") echo "${VIS:-public}"; exit 0 ;;
    "repos/o/r --jq .default_branch") echo main; exit 0 ;;
    "repos/o/r/commits/main --jq .sha") echo "$MAIN_SHA"; exit 0 ;;
    "repos/o/r/contents/scripts/post-pin-bump.sh --jq .type") [ "${HAS_HOOK:-1}" = 1 ] && { echo file; exit 0; }; exit 1 ;;
    "repos/o/r/git/ref/heads/"*) echo '{"message":"Not Found"}'; exit 1 ;;
  esac
fi
exit 1
EOF
chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH" GH_LOG="$WORK/gh.log" GH_CAPTURE="$WORK/payload.json"

# shellcheck source=../apply-workflow-pins-remote.sh
source "$APPLIER"
TARGET_SHA=7777777777777777777777777777777777777777
# Clone the local fixture instead of github.com; everything else is real code.
awp_clone() { git clone -q "$FIXTURE" "$1" 2>/dev/null; }

OLD=1111111111111111111111111111111111111111
# fixture <name> <hook body|-> <allow-list|->: a repository whose workflow calls a
# standards reusable workflow at $OLD, with a hook and an allow-list.
fixture() {
  local d="$WORK/repo-$1"
  rm -rf "$d"; mkdir -p "$d/.github/workflows" "$d/scripts/lib"
  git -C "$d" init -q -b main
  printf 'jobs:\n  g:\n    uses: metadatastician/standards/.github/workflows/governance-reusable.yml@%s\n' "$OLD" > "$d/.github/workflows/ci.yml"
  printf "workflows: {}\n" > "$d/.github/workflows/actions.lock"
  echo '{"attested":"old"}' > "$d/scripts/lib/pinned.json"
  [ "$2" = - ] || printf '%s\n' "$2" > "$d/scripts/post-pin-bump.sh"
  [ "$3" = - ] || printf '%s\n' "$3" > "$d/.github/post-pin-bump.paths"
  git -C "$d" add -A; git -C "$d" -c user.name=t -c user.email=t@t commit -q -m init
  printf '%s' "$d"
}
# rdir: what the applier's fetch + rewrite + relock produced (the re-pointed files).
mk_rdir() {
  local r="$WORK/rdir-$1"; rm -rf "$r"; mkdir -p "$r"
  printf 'jobs:\n  g:\n    uses: metadatastician/standards/.github/workflows/governance-reusable.yml@%s\n' "$TARGET_SHA" > "$r/ci.yml"
  printf "workflows: {relocked: %s}\n" "${2:-x}" > "$r/actions.lock"
  printf '%s' "$r"
}
ALLOW='scripts/lib/pinned.json'
GOOD_HOOK='sed -i "s/old/$(grep -o "@[0-9a-f]\{12\}" .github/workflows/ci.yml | head -1)/" scripts/lib/pinned.json'
REFUSE_HOOK='echo "REFUSED: SOURCE-BLOB differs" >&2; echo "{\"tampered\":1}" > scripts/lib/pinned.json; exit 1'

# pipeline <name> <hook> <allow>: phase 1 and the REAL phase 2; leaves DEFER, RES, RDIR.
pipeline() {
  FIXTURE="$(fixture "$1" "$2" "$3")"; MAIN_SHA="$(git -C "$FIXTURE" rev-parse HEAD)"; export MAIN_SHA
  RDIR="$(mk_rdir "$1")"
  DEFER="$WORK/defer-$1"; RES="$WORK/res-$1"; rm -rf "$DEFER" "$RES"; mkdir -p "$DEFER"
  HOOK_DEFER_DIR="$DEFER"; HOOK_RESULT_DIR=""
  P1="$(awp_defer o/r "$RDIR" ci.yml actions.lock)"
  HOOK_PHASE=prepare HOOK_SANDBOX=none HOOK_DEFER_DIR="$DEFER" HOOK_RESULT_DIR="$RES" bash "$REGEN" >/dev/null 2>&1
  : > "$GH_LOG"; rm -f "$GH_CAPTURE"
}
# phase3 [rdir]: run phase 3 for o/r; output in OUT.
phase3() {
  HOOK_DEFER_DIR="$DEFER"; HOOK_RESULT_DIR="$RES"; AWP_HOOK_FAILED=0; AWP_SEEN=()
  OUT="$(awp_hook_land o/r "${1:-$RDIR}" ci.yml actions.lock; echo "failed=$AWP_HOOK_FAILED")"
}
res1() { find "$RES" -mindepth 1 -maxdepth 1 -type d | head -1; }
def1() { find "$DEFER" -mindepth 1 -maxdepth 1 -type d | head -1; }
commit_paths() { jq -r '.variables.input.fileChanges.additions | map(.path) | sort | join(",")' "$GH_CAPTURE" 2>/dev/null; }
commit_body() { jq -r '.variables.input.message.body' "$GH_CAPTURE" 2>/dev/null; }
committed_file() { jq -r --arg p "$1" '.variables.input.fileChanges.additions[] | select(.path == $p) | .contents' "$GH_CAPTURE" | base64 -d; }
nothing_committed() { [ ! -e "$GH_CAPTURE" ] && ! grep -q '^POST-PR$' "$GH_LOG"; }

# === shape ====================================================================
bash -n "$APPLIER" && ok "the applier parses" || bad "the applier does not parse"
out="$(bash "$APPLIER" --hook-defer "$WORK" 2>&1)"; rc=$?
expect "--hook-defer without --fix is a usage error" 2 "$rc"
has "…and says so" "need --fix" "$out"
out="$(bash "$APPLIER" --fix --hook-result "$WORK" 2>&1)"; rc=$?
expect "--hook-result without --hook-defer is a usage error" 2 "$rc"
out="$(bash "$APPLIER" --fix --hook-defer "$WORK/nope" 2>&1)"; rc=$?
expect "a missing deferral directory is a usage error" 2 "$rc"

FIXTURE="$(fixture hashook 'true' "$ALLOW")"; MAIN_SHA="$(git -C "$FIXTURE" rev-parse HEAD)"; export MAIN_SHA
awp_has_hook o/r && ok "a repository with the hook script is detected" || bad "the hook script was not detected"
HAS_HOOK=0 awp_has_hook o/r && bad "a repository without the hook was taken for one" || ok "…and one without it is not"

# === phase 1 ==================================================================
pipeline p1 "$GOOD_HOOK" "$ALLOW"
has "a hook repository is deferred, not given a PR" "HOOK-DEFERRED" "$P1"
d="$(def1)"
expect "…the deferral carries a tree and a meta row" yes "$([ -f "$d/tree.tar" ] && [ -f "$d/meta.tsv" ] && echo yes || echo no)"
expect "…the row names repo, branch, head and a pin hash" "o/r main $MAIN_SHA 1" "$(awk -F'\t' '{print $1, $2, $3, ($4 ~ /^[0-9a-f]{64}$/)}' "$d/meta.tsv")"
tree_ci="$(tar -xOf "$d/tree.tar" ./.github/workflows/ci.yml)"
has "…the tree has the re-pointed workflow laid over the checkout" "@$TARGET_SHA" "$tree_ci"
has "…and the relocked lock" "relocked" "$(tar -xOf "$d/tree.tar" ./.github/workflows/actions.lock)"
hasnt "…and no .git" "./.git/" "$(tar -tf "$d/tree.tar")"
expect "…the real hook-prepare ran the hook: ok" ok "$(cat "$(res1)/status")"

FIXTURE="$(fixture p1priv 'true' "$ALLOW")"; MAIN_SHA="$(git -C "$FIXTURE" rev-parse HEAD)"
mkdir -p "$WORK/defer-priv"; HOOK_DEFER_DIR="$WORK/defer-priv"
out="$(VIS=private awp_defer o/r "$(mk_rdir priv)" ci.yml actions.lock)"
has "a private repository is refused by name, never deferred" "HOOK-REFUSED-NONPUBLIC" "$out"
expect "…and nothing was written" 0 "$(find "$WORK/defer-priv" -mindepth 1 | wc -l)"

FIXTURE="$(fixture p1moved 'true' "$ALLOW")"; MAIN_SHA=3333333333333333333333333333333333333333
mkdir -p "$WORK/defer-moved"; HOOK_DEFER_DIR="$WORK/defer-moved"
out="$(awp_defer o/r "$(mk_rdir moved)" ci.yml actions.lock)"
has "a branch that moves between the API read and the clone is not deferred" "HOOK-DEFER-FAILED	the default branch moved" "$out"

# === pairing of deferrals and results ========================================
pipeline pair "$GOOD_HOOK" "$ALLOW"
HOOK_DEFER_DIR="$DEFER"; HOOK_RESULT_DIR="$RES"
awp_hook_check 2>/dev/null && ok "one deferral, one result: paired" || bad "a good pair was refused"
mkdir -p "$RES/d.extra"
awp_hook_check 2>/dev/null && bad "a result no deferral asked for was accepted" || ok "a result no deferral asked for is refused"
rm -rf "$RES/d.extra"; rm -rf "$(res1)"
awp_hook_check 2>/dev/null && bad "a deferral with no result was accepted" || ok "a deferral with no result is refused"

# === phase 3: the hook re-attested ===========================================
pipeline ok3 "$GOOD_HOOK" "$ALLOW"
phase3
has "a hook that re-attested lands the re-point and its file" "PR-OPENED	https://github.com/o/r/pull/42 (+1 hook file(s))" "$OUT"
has "…the run does not fail" "failed=0" "$OUT"
expect "…one commit: the workflow, the lock and the allow-listed file" ".github/workflows/actions.lock,.github/workflows/ci.yml,scripts/lib/pinned.json" "$(commit_paths)"
has "…the file is the hook's" "@777777777777" "$(committed_file scripts/lib/pinned.json)"
has "…the commit says where it came from" "allows them:" "$(commit_body)"
hasnt "…no label on a re-attested PR" "LABEL" "$(cat "$GH_LOG")"

# === phase 3: review items ====================================================
pipeline rv "$REFUSE_HOOK" "$ALLOW"
expect "the hook refused (the standards workflow changed)" "hook-failed rc=1" "$(cat "$(res1)/status")"
phase3
has "a hook that did not re-attest becomes a review item" "REVIEW-ITEM	https://github.com/o/r/pull/42 hook hook-failed rc=1" "$OUT"
has "…not a failure" "failed=0" "$OUT"
expect "…the commit carries the re-point only, never the hook's file" ".github/workflows/actions.lock,.github/workflows/ci.yml" "$(commit_paths)"
has "…labelled for review" "LABEL labels[]=needs-source-review" "$(cat "$GH_LOG")"
body="$(commit_body)"
has "…the body names the review item" "Review item: reusable-workflow source NOT re-attested" "$body"
has "…lists the moved workflow" "- .github/workflows/ci.yml: metadatastician/standards reusable-workflow pins -> 777777777777" "$body"
hasnt "…not the lock as a moved pin" "- .github/workflows/actions.lock" "$body"
has "…gives the hook status" "(hook status: hook-failed rc=1)" "$body"
hasnt "…and never the hook's own output" "SOURCE-BLOB" "$body"

pipeline rvlabel "$REFUSE_HOOK" "$ALLOW"
LABEL_FAIL=1 phase3
has "a label that cannot be applied is named" "(label needs-source-review NOT applied)" "$OUT"
has "…and the review item still stands" "failed=0" "$OUT"

pipeline forged "$REFUSE_HOOK" "$ALLOW"
printf 'ok\n## forged' > "$(res1)/status"
phase3
has "a forged status is never read as ok" "REVIEW-ITEM	https://github.com/o/r/pull/42 hook unrecognised status" "$OUT"
hasnt "…and its text is dropped" "forged" "$(commit_body)"

# === phase 3: refusals (nothing committed, the run fails) =====================
pipeline stale "$GOOD_HOOK" "$ALLOW"
echo more >> "$FIXTURE/scripts/lib/pinned.json"; git -C "$FIXTURE" -c user.name=t -c user.email=t@t commit -qam move
MAIN_SHA="$(git -C "$FIXTURE" rev-parse HEAD)"; phase3
has "a result for an older head is stale" "HOOK-STALE-HEAD" "$OUT"
has "…the run fails" "failed=1" "$OUT"
expect "…with nothing committed" yes "$(nothing_committed && echo yes || echo no)"

pipeline pins "$GOOD_HOOK" "$ALLOW"
phase3 "$(mk_rdir pins2 other)"
has "a re-derivation that differs from the deferral is stale" "HOOK-STALE-PINS" "$OUT"
expect "…with nothing committed" yes "$(nothing_committed && echo yes || echo no)"

pipeline mm "$GOOD_HOOK" "$ALLOW"
printf 'x/y\tmain\t%s\t%064d\n' "$MAIN_SHA" 0 > "$(res1)/meta.tsv"
phase3
has "a result row that differs from its deferral is refused" "HOOK-RESULT-MISMATCH" "$OUT"
expect "…with nothing committed" yes "$(nothing_committed && echo yes || echo no)"

pipeline outside 'echo x > README.adoc' "$ALLOW"
phase3
has "a file outside the allow-list is refused" "HOOK-REFUSED	hook-refused: not in .github/post-pin-bump.paths: README.adoc" "$OUT"
has "…the run fails" "failed=1" "$OUT"
expect "…with nothing committed" yes "$(nothing_committed && echo yes || echo no)"

pipeline wf 'echo "# x" >> .github/workflows/ci.yml' "$ALLOW"
phase3
has "a hook that edits a workflow is refused, whatever the allow-list says" "hook-refused: path not allowed: .github/workflows/ci.yml" "$OUT"
expect "…with nothing committed" yes "$(nothing_committed && echo yes || echo no)"

pipeline badallow "$GOOD_HOOK" '.github/'
phase3
has "an allow-list that could reach the workflows is itself invalid" "HOOK-REFUSED	invalid .github/post-pin-bump.paths" "$OUT"
expect "…with nothing committed" yes "$(nothing_committed && echo yes || echo no)"

pipeline nodef "$GOOD_HOOK" "$ALLOW"
rm -rf "${DEFER:?}"/* "${RES:?}"/*; phase3
has "a repository phase 1 did not defer is not landed in phase 3" "HOOK-NOT-DEFERRED" "$OUT"
expect "…with nothing committed" yes "$(nothing_committed && echo yes || echo no)"

echo
echo "Total: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
