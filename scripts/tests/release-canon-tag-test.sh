#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# release-canon-tag-test.sh — behavioural tests for scripts/release-canon-tag.sh.
# Real git against a local bare remote, a throwaway ed25519 key, and a stub `gh`
# whose verdict list is controlled per case (the stub's refusals are planted
# positives, so "signed" is not vacuously true).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/release-canon-tag.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

ssh-keygen -q -t ed25519 -N '' -f "$W/key" -C test >/dev/null
cat >"$W/gh" <<'STUB'
#!/usr/bin/env bash
# stub: gh api repos/X/commits/<sha> --jq ... ; UNSIGNED holds space-separated shas that are NOT verified
# stub: gh api repos/X/actions/workflows/W/runs?head_sha=<sha>... --jq EXPR : applies the script's
#   REAL jq filter to a runs listing. GATE_A_RUNS names a JSON file to serve; unset serves one
#   successful push run on main at the queried sha (so planted failures are the negatives).
case "$2" in
  */actions/workflows/*/runs\?*)
    [ -n "${GATE_A_API_DOWN:-}" ] && { echo "HTTP 403" >&2; exit 1; }
    sha="${2#*head_sha=}"; sha="${sha%%&*}"
    if [ -n "${GATE_A_RUNS:-}" ]; then sed "s/@SHA@/$sha/g" "$GATE_A_RUNS"
    else printf '{"workflow_runs":[{"id":1,"head_sha":"%s","head_branch":"main","head_repository":{"full_name":"o/r"},"event":"push","status":"completed","conclusion":"success","created_at":"2026-12-18T18:00:00Z"}]}' "$sha"
    fi | jq -r "$4"; exit ;;
esac
sha="${2##*/}"
case " ${UNSIGNED:-} " in *" $sha "*) echo false;; *) echo true;; esac
STUB
chmod +x "$W/gh"

lock() { # status tag version commit [tag_target-line-or-empty]
  printf '[canon]\nversion = "%s"\nstatus = "%s"   # x\nreleased = "2026-12-08"\ncommit = "%s"\ntag = "%s"\n%s' "$3" "$1" "$4" "$2" "${5-tag_target = \"publication\"
}"
}
# mkrepo NAME -> builds $W/NAME (work) + $W/NAME.git (remote); sets SRC (artefact) PUB (publishing commit)
mkrepo() {
  rm -rf "$W/$1" "$W/$1.git"; git init -q --bare "$W/$1.git"
  git init -q -b main "$W/$1"; cd "$W/$1" || exit 2
  git config user.email t@t; git config user.name t; git config commit.gpgsign false
  git remote add origin "$W/$1.git"
  echo a >a; lock draft canon-v2.1.5 2.1.5 0000000000000000000000000000000000000000 >canon.lock
  git add -A; git commit -qm c1
  echo b >a; git commit -qam artefact; SRC="$(git rev-parse HEAD)"
  lock stable canon-v2.1.5 2.1.5 "$SRC" >canon.lock; git commit -qam publish; PUB="$(git rev-parse HEAD)"
  echo c >c; git add c; git commit -qm later   # main moves on after publication
  git push -q origin main; git fetch -q origin
}
run() { REPO=o/r GH="$W/gh" SIGN_KEY_FILE="${KEY-$W/key}" SIGN_NAME=T SIGN_EMAIL=t@t bash "$SCRIPT" 2>"$W/err" >"$W/out"; echo $?; }
remote_tag() { git ls-remote --tags origin "refs/tags/canon-v2.1.5^{}" | awk '{print $1}'; }

# 1 positive: cuts a SIGNED annotated tag at the publishing commit (not the later HEAD, not the source)
mkrepo p; rc="$(run)"
[ "$rc" = 0 ] && [ "$(remote_tag)" = "$PUB" ] && ok "positive: tag cut at publishing commit" || { bad "positive rc=$rc tag=$(remote_tag)"; cat "$W/err"; }
git fetch -q origin "refs/tags/canon-v2.1.5:refs/tags/canon-v2.1.5"
[ "$(git cat-file -t canon-v2.1.5)" = tag ] && ok "positive: tag is annotated" || bad "tag not annotated"
printf 't@t namespaces="git" %s\n' "$(ssh-keygen -y -f "$W/key")" >"$W/allowed"
git -c gpg.format=ssh -c gpg.ssh.allowedSignersFile="$W/allowed" -c gpg.ssh.program=ssh-keygen tag -v canon-v2.1.5 >/dev/null 2>&1 \
  && ok "positive: tag signature verifies" || bad "tag signature does not verify"

# 2 idempotent re-run: success, no change
before="$(remote_tag)"; rc="$(run)"
[ "$rc" = 0 ] && [ "$(remote_tag)" = "$before" ] && grep -q idempotent "$W/out" && ok "idempotent re-run" || bad "idempotent rc=$rc"; [ "$rc" = 0 ] || cat "$W/err" >&2

# 3 negative: tag exists at the WRONG commit -> exit 1, tag untouched
mkrepo n; git tag -a -m wrong canon-v2.1.5 "$SRC"; git push -q origin canon-v2.1.5; wrong="$(remote_tag)"
rc="$(run)"
[ "$rc" = 1 ] && [ "$(remote_tag)" = "$wrong" ] && grep -q 'already exists at' "$W/err" && ok "negative: tag at wrong commit fails loudly, untouched" || bad "wrong-commit rc=$rc"

# 4 negative: lock commit unsigned
mkrepo u; UNSIGNED="$SRC" rc="$(UNSIGNED="$SRC" run)"
[ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && ok "negative: unsigned lock commit refused" || bad "unsigned-src rc=$rc"
# 5 negative: publishing commit unsigned
mkrepo v; rc="$(UNSIGNED="$PUB" run)"
[ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && ok "negative: unsigned publishing commit refused" || bad "unsigned-pub rc=$rc"
# 6 negative: lock commit not on main
mkrepo m; git checkout -q -b side "$SRC"; echo z >z; git add z; git commit -qm side; off="$(git rev-parse HEAD)"; git checkout -q main
sed -i "s/^commit = .*/commit = \"$off\"/" canon.lock; git commit -qam badlock; git push -q origin main; git fetch -q origin
rc="$(run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && ok "negative: commit not on main refused" || bad "off-main rc=$rc"
# 7 negative: tag name does not match version
mkrepo t; sed -i 's/^tag = .*/tag = "canon-v9.9.9"/' canon.lock; git commit -qam badtag; git push -q origin main; git fetch -q origin
rc="$(run)"; [ "$rc" = 1 ] && ok "negative: tag/version mismatch refused" || bad "mismatch rc=$rc"
# 8 no signing key: stops with exit 3 and creates NOTHING
mkrepo k; rc="$(KEY= run)"
[ "$rc" = 3 ] && [ -z "$(remote_tag)" ] && [ -z "$(git tag)" ] && ok "no key: BLOCKED (exit 3), no tag created anywhere" || bad "no-key rc=$rc"
# 9 draft lock: no-op
mkrepo d; sed -i 's/^status = "stable"/status = "draft"/' canon.lock
rc="$(run)"; [ "$rc" = 0 ] && [ -z "$(remote_tag)" ] && ok "draft lock: no-op" || bad "draft rc=$rc"
# 10 dry run creates nothing
mkrepo y; rc="$(DRY_RUN=1 run)"; [ "$rc" = 0 ] && [ -z "$(remote_tag)" ] && ok "dry run writes nothing" || bad "dry rc=$rc"

# --- tag_target (owner ruling 2026-12-15): one explicit field, fail closed ---
setlock() { # NEW_TAG_TARGET_LINES : rewrite the lock on main with the given tag_target text (may be empty or multi-line)
  lock stable canon-v2.1.5 2.1.5 "$SRC" "$1" >canon.lock; git commit -qam "lock edit"; git push -q origin main; git fetch -q origin; }
mkrepo tm; setlock ""
rc="$(run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && grep -q "exactly one" "$W/err" && ok "tag_target missing: fails closed, no tag" || bad "missing tag_target rc=$rc"
mkrepo td; setlock $'tag_target = "publication"\ntag_target = "'"$SRC"$'"\n'
rc="$(run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && grep -q "exactly one" "$W/err" && ok "tag_target duplicated (ambiguous): fails closed" || bad "dup tag_target rc=$rc"
mkrepo tg; setlock $'tag_target = "latest"\n'
rc="$(run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && grep -q "neither a 40-hex" "$W/err" && ok "tag_target garbage value: fails closed" || bad "garbage tag_target rc=$rc"
mkrepo th; setlock "tag_target = \"$SRC\"
"
rc="$(run)"; [ "$rc" = 0 ] && [ "$(remote_tag)" = "$SRC" ] && ok "tag_target hex: tag cut at exactly that commit" || bad "hex tag_target rc=$rc tag=$(remote_tag)"
mkrepo ti; first="$(git rev-list --max-parents=0 HEAD)"; setlock "tag_target = \"$first\"
"
rc="$(run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && grep -q "not an ancestor of tag_target" "$W/err" && ok "tag_target before the artefact source: refused" || bad "pre-source tag_target rc=$rc"
mkrepo tj; git checkout -q -b side2 "$SRC"; echo q >q; git add q; git commit -qm side; off="$(git rev-parse HEAD)"; git checkout -q main; setlock "tag_target = \"$off\"
"
rc="$(run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && ok "tag_target not on main: refused" || bad "off-main tag_target rc=$rc"
mkrepo tk; setlock "tag_target = \"$SRC\"
"; rc="$(UNSIGNED="$SRC" run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && ok "tag_target unsigned: refused" || bad "unsigned tag_target rc=$rc"

# --- review hardening: an existing tag only counts if annotated AND signed by the expected key ---
mkrepo xl; git tag canon-v2.1.5 "$PUB"; git push -q origin canon-v2.1.5; before="$(git ls-remote --tags origin | sort | md5sum)"
rc="$(run)"; [ "$rc" = 1 ] && grep -q "lightweight" "$W/err" && [ "$(git ls-remote --tags origin | sort | md5sum)" = "$before" ] && ok "existing LIGHTWEIGHT tag at the target is refused, untouched" || bad "lightweight rc=$rc"
mkrepo xu; git tag -a -m unsigned canon-v2.1.5 "$PUB"; git push -q origin canon-v2.1.5
rc="$(run)"; [ "$rc" = 1 ] && grep -q "not signed by the expected key" "$W/err" && ok "existing UNSIGNED annotated tag at the target is refused" || bad "unsigned-existing rc=$rc"
mkrepo xk; run >/dev/null; ssh-keygen -q -t ed25519 -N "" -f "$W/other" -C other >/dev/null
rc="$(KEY="$W/other" run)"; [ "$rc" = 1 ] && grep -q "not signed by the expected key" "$W/err" && ok "existing tag signed by a DIFFERENT key is refused" || bad "other-key rc=$rc"
mkrepo xn; git tag -a -m unsigned canon-v2.1.5 "$PUB"; git push -q origin canon-v2.1.5
rc="$(KEY= run)"; [ "$rc" = 3 ] && ok "existing tag and no key to verify it: BLOCKED, not green" || bad "no-key-existing rc=$rc"
# --- the release lock must be the one merged to main ---
mkrepo xm; sed -i 's/^version = .*/version = "2.1.6"/; s/^tag = .*/tag = "canon-v2.1.6"/' canon.lock
rc="$(run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && [ -z "$(git ls-remote --tags origin canon-v2.1.6)" ] && grep -q "merged to" "$W/err" && ok "unmerged lock (2.1.6 on a branch) cannot cut a tag" || bad "unmerged-lock rc=$rc"

# --- Gate A must have passed at the tag target (owner ruling 2026-12-19) ---
runs() { # one JSON run object per arg: "event branch status conclusion created_at [head [repo [started]]]"
  local out='{"workflow_runs":[' sep='' e b s c t h repo st
  for r in "$@"; do h=""; repo=""; st=""; read -r e b s c t h repo st <<<"$r"
    out="$out$sep{\"id\":${#sep}$RANDOM,\"head_sha\":\"${h:-@SHA@}\",\"head_branch\":\"$b\",\"head_repository\":{\"full_name\":\"${repo:-o/r}\"},\"event\":\"$e\",\"status\":\"$s\",\"conclusion\":\"$c\",\"created_at\":\"$t\",\"run_started_at\":\"${st:-$t}\"}"; sep=,
  done; printf '%s]}' "$out" >"$W/runs.json"; }
gate_case() { # name expect_rc grep_pattern run-specs...
  local name="$1" want="$2" pat="$3"; shift 3; mkrepo "g$RANDOM"; runs "$@"
  local rc; rc="$(GATE_A_RUNS="$W/runs.json" run)"
  local tag_ok=1; if [ "$want" = 0 ]; then [ "$(remote_tag)" = "$PUB" ] || tag_ok=0; else [ -z "$(remote_tag)" ] || tag_ok=0; fi
  if [ "$rc" = "$want" ] && [ "$tag_ok" = 1 ] && grep -q "$pat" "$W/err" "$W/out"
  then ok "Gate A: $name"; else bad "Gate A: $name rc=$rc tag=$(remote_tag)"; cat "$W/err" >&2; fi; }
gate_case "red gate at target refuses, no tag" 1 "concluded 'failure'" "push main completed failure 2026-12-18T18:00:00Z"
gate_case "no run at target refuses" 1 "never ran on main" "push main completed success 2026-12-18T18:00:00Z 0123456789012345678901234567890123456789"
gate_case "only a pending run refuses" 1 "has not finished" "push main in_progress null 2026-12-18T18:00:00Z"
gate_case "older green hidden by newer red refuses" 1 "concluded 'failure'" "push main completed success 2026-12-18T18:00:00Z" "workflow_dispatch main completed failure 2026-12-19T09:00:00Z"
gate_case "a pull_request run does not count" 1 "never ran on main" "pull_request main completed success 2026-12-18T18:00:00Z"
gate_case "a run on another branch does not count" 1 "never ran on main" "push side completed success 2026-12-18T18:00:00Z"
gate_case "a run from a fork repository does not count" 1 "never ran on main" "push main completed success 2026-12-18T18:00:00Z @SHA@ fork/r"
gate_case "cancelled gate refuses" 1 "concluded 'cancelled'" "push main completed cancelled 2026-12-18T18:00:00Z"
gate_case "newer green dispatch after a red push passes" 0 "Gate A passed" "push main completed failure 2026-12-18T18:00:00Z" "workflow_dispatch main completed success 2026-12-19T09:00:00Z"
mkrepo gz; rc="$(GATE_A_API_DOWN=1 run)"; [ "$rc" = 1 ] && [ -z "$(remote_tag)" ] && grep -q "Failing closed" "$W/err" && ok "Gate A: API failure fails closed" || bad "Gate A api-failure rc=$rc"
# A queued or running gate is an unknown verdict: no older or newer green may stand in for it.
G="push main completed success 2026-12-18T18:00:00Z"
gate_case "older green with a newer running run refuses" 1 "has not finished" "$G" "workflow_dispatch main in_progress null 2026-12-19T09:00:00Z"
gate_case "older green with a newer queued run refuses" 1 "has not finished" "$G" "workflow_dispatch main queued null 2026-12-19T09:00:00Z"
gate_case "newer green with an older run being re-run refuses" 1 "has not finished" "push main in_progress null 2026-12-18T18:00:00Z" "workflow_dispatch main completed success 2026-12-19T09:00:00Z"
# A re-run keeps created_at and moves run_started_at, so its red verdict is the latest one.
gate_case "older run re-run red after a newer green refuses" 1 "concluded 'failure'" "push main completed failure 2026-12-18T18:00:00Z @SHA@ o/r 2026-12-20T10:00:00Z" "workflow_dispatch main completed success 2026-12-19T09:00:00Z"
gate_case "older green re-run cannot hide a newer red" 1 "concluded 'failure'" "push main completed success 2026-12-18T18:00:00Z @SHA@ o/r 2026-12-20T10:00:00Z" "workflow_dispatch main completed failure 2026-12-19T09:00:00Z"

# Exhaustive over two runs: the tag is cut ONLY when both have finished and the newer one is green.
STATES="completed:success completed:failure completed:cancelled in_progress:null queued:null"
for older in $STATES; do for newer in $STATES; do
  want=1
  case "$older $newer" in completed:*" completed:success") want=0 ;; esac
  mkrepo "x$RANDOM"
  runs "push main ${older%:*} ${older#*:} 2026-12-18T18:00:00Z" "workflow_dispatch main ${newer%:*} ${newer#*:} 2026-12-19T09:00:00Z"
  rc="$(GATE_A_RUNS="$W/runs.json" run)"
  got_tag="$(remote_tag)"
  if [ "$rc" = "$want" ] && { { [ "$want" = 0 ] && [ "$got_tag" = "$PUB" ]; } || { [ "$want" = 1 ] && [ -z "$got_tag" ]; }; }
  then ok "Gate A matrix: older $older, newer $newer -> rc $want"; else bad "Gate A matrix: older $older, newer $newer rc=$rc tag=$got_tag"; fi
done; done

echo "passed=$pass failed=$fail"; [ "$fail" -eq 0 ]
