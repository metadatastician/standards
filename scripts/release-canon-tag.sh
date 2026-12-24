#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# release-canon-tag.sh — cut the SIGNED annotated release tag named by a stable
# canon.lock, so the lock and the tag cannot diverge (stuff-of-awe/.github#16).
#
# WHAT IT DOES (only when [canon] status = "stable")
#   1. Reads [canon] version/tag/commit; requires tag == canon-v<version>.
#   2. Requires the lock's `commit` (the artefact source) to be on main AND
#      carry a verified signature (GitHub's verification verdict).
#   3. Resolves the tag target from the lock's ONE explicit field [canon].tag_target:
#        "<40-hex>"     exactly that commit (on main, verified signed, with the
#                       artefact source as its ancestor or itself);
#        "publication"  the earliest first-parent commit on main from which the lock
#                       is continuously stable under this tag (a lock cannot contain
#                       its own publication commit's hash, so this is the only way
#                       to name it). It must be signed too.
#      Missing, duplicated or any other value FAILS CLOSED (exit 1).
#   3a. Requires every Gate A run (GATE_A_WORKFLOW, push or dispatch on main) whose
#      head is exactly the target to have finished, and the newest one (by creation and
#      by latest start, so re-runs count) to have concluded success. A red, pending or
#      missing gate refuses (exit 1); the tag is never cut over a failing lockstep.
#   4. If the tag already exists on the remote: same commit => idempotent
#      success (no write); different commit => FAIL LOUDLY (exit 1). Never move,
#      delete or re-create a tag.
#   5. Otherwise needs a signing key (SIGN_KEY_FILE). With none it STOPS (exit 3)
#      and creates nothing. There is no unsigned path and no API-forged tag.
#   6. Creates `git tag -s` (annotated, ssh-signed), verifies it locally against
#      the public key, pushes exactly that one ref, then re-reads the remote.
#
# EXIT CODES  0 ok/no-op/idempotent  1 refusal (policy)  2 usage/IO  3 missing prerequisite
#
# ENVIRONMENT
#   LOCK            lock path                     (default canon.lock)
#   REMOTE          git remote name               (default origin)
#   MAIN_REF        ref that means "main"         (default $REMOTE/main)
#   REPO            owner/name for GitHub API     (required unless SKIP_API_VERIFY=1 is never set in CI)
#   GH              gh binary                     (default gh)
#   GATE_A_WORKFLOW Gate A workflow file          (default canon-spine-lockstep.yml)
#   SIGN_KEY_FILE   ssh private key file (mode 600) used to sign the tag
#   SIGN_PUB        ssh public key line that must verify the tag (default: derived from the key)
#   SIGN_NAME / SIGN_EMAIL   tagger identity
#   DRY_RUN=1       do every check, create/push nothing
set -uo pipefail

LOCK="${LOCK:-canon.lock}"
REMOTE="${REMOTE:-origin}"
MAIN_REF="${MAIN_REF:-$REMOTE/main}"
GH="${GH:-gh}"
GATE_A_WORKFLOW="${GATE_A_WORKFLOW:-canon-spine-lockstep.yml}"
DRY_RUN="${DRY_RUN:-0}"
LOCK_REL="$(basename "$LOCK")"

die()  { echo "ERROR: $*" >&2; exit 1; }
need() { echo "BLOCKED (owner prerequisite): $*" >&2; exit 3; }

toml_get_stdin() { # section key
  awk -v want="[$1]" -v key="$2" '
    /^[[:space:]]*\[/ { cur=$0; gsub(/[[:space:]]/,"",cur); next }
    cur == want {
      line=$0; sub(/#.*/,"",line)
      if (line ~ "^[[:space:]]*"key"[[:space:]]*=") {
        sub(/^[^=]*=[[:space:]]*/,"",line); gsub(/[[:space:]]*$/,"",line)
        gsub(/^"|"$/,"",line); v=line
      }
    }
    END { if (v != "") print v }'
}
lock_at() { git show "$1:$LOCK_REL" 2>/dev/null; }

[ -f "$LOCK" ] || { echo "ERROR: $LOCK not found" >&2; exit 2; }
status="$(toml_get_stdin canon status <"$LOCK")"
if [ "$status" != stable ]; then
  echo "canon.lock status is '${status:-unset}', not stable: nothing to release."; exit 0
fi
version="$(toml_get_stdin canon version <"$LOCK")"
tag="$(toml_get_stdin canon tag <"$LOCK")"
src="$(toml_get_stdin canon commit <"$LOCK")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "canon.version '$version' is not semver"
[ "$tag" = "canon-v$version" ] || die "tag '$tag' is not canon-v$version"
[[ "$src" =~ ^[0-9a-f]{40}$ && "$src" != 0000000000000000000000000000000000000000 ]] || die "canon.commit '$src' is not a real 40-hex sha"

git rev-parse --verify -q "$MAIN_REF^{commit}" >/dev/null || die "cannot resolve $MAIN_REF (fetch main first, full history)"
# The release must be defined by the lock that is MERGED to main, not by a working tree or an unmerged branch.
main_get() { lock_at "$MAIN_REF" | toml_get_stdin canon "$1"; }
for k in status version tag tag_target; do
  want="$(toml_get_stdin canon "$k" <"$LOCK")"
  [ "$(main_get "$k")" = "$want" ] || die "$LOCK $k differs between this checkout and $MAIN_REF; a release is only cut from the lock merged to main"
done
git cat-file -e "$src^{commit}" 2>/dev/null || die "canon.commit $src is not in this clone"
git merge-base --is-ancestor "$src" "$MAIN_REF" || die "canon.commit $src is not on $MAIN_REF"

signed() { # sha -> 0 if GitHub says verified
  local v
  v="$($GH api "repos/${REPO:?REPO is required}/commits/$1" --jq '.commit.verification.verified' 2>/dev/null)" || return 1
  [ "$v" = true ]
}
signed "$src" || die "canon.commit $src is not a verified-signed commit"

# tag_target: exactly one key in [canon], either 40-hex or the word `publication`.
count="$(awk '/^[[:space:]]*\[/{c=$0; gsub(/[[:space:]]/,"",c); next} c=="[canon]"{l=$0; sub(/#.*/,"",l); if (l ~ /^[[:space:]]*tag_target[[:space:]]*=/) n++} END{print n+0}' "$LOCK")"
[ "$count" = 1 ] || die "canon.lock must carry exactly one [canon].tag_target (found $count); the owner names the tag target explicitly. Failing closed."
tag_target="$(toml_get_stdin canon tag_target <"$LOCK")"
target=""
if [[ "$tag_target" =~ ^[0-9a-f]{40}$ && "$tag_target" != 0000000000000000000000000000000000000000 ]]; then
  git cat-file -e "$tag_target^{commit}" 2>/dev/null || die "tag_target $tag_target is not in this clone"
  git merge-base --is-ancestor "$tag_target" "$MAIN_REF" || die "tag_target $tag_target is not on $MAIN_REF"
  target="$tag_target"
elif [ "$tag_target" = publication ]; then
  # earliest first-parent commit on main from which canon.lock is continuously stable under this tag
  while read -r c; do
    t="$(lock_at "$c" | toml_get_stdin canon tag)"; s="$(lock_at "$c" | toml_get_stdin canon status)"
    if [ "$s" = stable ] && [ "$t" = "$tag" ]; then target="$c"; else break; fi
  done < <(git log --first-parent --format=%H "$MAIN_REF" -- "$LOCK_REL")
  [ -n "$target" ] || die "tag_target=publication but no commit on $MAIN_REF publishes a stable $LOCK_REL for $tag (is the lock merged to main?)"
else
  die "tag_target '$tag_target' is neither a 40-hex commit nor the word 'publication'. Failing closed."
fi
git merge-base --is-ancestor "$src" "$target" || die "artefact source $src is not an ancestor of tag_target $target"
signed "$target" || die "tag target $target is not a verified-signed commit"

# Gate A (owner ruling 2026-12-19): a tag is cut only at a commit where the canon/spine
# lockstep gate PASSED. Only push and workflow_dispatch runs on main whose head is exactly
# the target count (a pull_request or merge_group run tests another commit).
#   * Any such run still queued or running refuses: its verdict is unknown, and filtering
#     it out would let an older green stand in for it.
#   * Then the newest run by creation AND the newest by latest start must both be success.
#     A re-run keeps created_at and moves run_started_at, so a red re-run of an older run
#     is caught, and a green re-run of an older run cannot hide a newer red one.
# No run at all refuses: a red or missing gate never gets a tag.
gate_a_green() { # sha
  local sha="$1" runs unfinished newest
  runs="$($GH api "repos/${REPO:?REPO is required}/actions/workflows/$GATE_A_WORKFLOW/runs?head_sha=$sha&per_page=100" \
    --jq ".workflow_runs[] | select(.head_sha == \"$sha\" and .head_branch == \"main\" and (.head_repository.full_name // \"\") == \"$REPO\" and (.event == \"push\" or .event == \"workflow_dispatch\")) | \"\(.created_at) \(.run_started_at // .created_at) \(.id) \(.status) \(.conclusion)\"" 2>/dev/null)" \
    || die "cannot list $GATE_A_WORKFLOW runs for $sha (needs actions: read). Failing closed."
  [ -n "$runs" ] || die "Gate A ($GATE_A_WORKFLOW) never ran on main at $sha. Dispatch it (qualify_release) on that commit first."
  unfinished="$(printf '%s\n' "$runs" | awk '$4 != "completed" {print $3}' | tr '\n' ' ')"
  [ -z "$unfinished" ] || die "Gate A ($GATE_A_WORKFLOW) has not finished at $sha (run(s) ${unfinished% }). A tag waits for every gate run."
  for newest in "$(printf '%s\n' "$runs" | sort -k1,1 -k3,3n | tail -n 1)" \
                "$(printf '%s\n' "$runs" | sort -k2,2 -k3,3n | tail -n 1)"; do
    set -- $newest
    [ "$5" = success ] || die "Gate A ($GATE_A_WORKFLOW) run $3 at $sha concluded '$5', not success. A release tag is cut only where the lockstep gate passed."
  done
  echo "Gate A passed at $sha (run $3)"
}
gate_a_green "$target"
echo "release $tag: source=$src tag_target=$tag_target -> $target"

# An existing tag at the right commit only counts if it is an ANNOTATED tag whose SSH signature
# verifies against the expected public key. Lightweight or unsigned tags are refused (never moved).
verify_existing_tag() {
  local pub="${SIGN_PUB:-}" w ref="refs/release-check/$tag"
  if [ -z "$pub" ] && [ -n "${SIGN_KEY_FILE:-}" ] && [ -f "$SIGN_KEY_FILE" ]; then pub="$(ssh-keygen -y -f "$SIGN_KEY_FILE")"; fi
  [ -n "$pub" ] || need "tag $tag exists but there is no public key (SIGN_PUB or SIGN_KEY_FILE) to verify its signature. Refusing to call it released."
  git fetch -q "$REMOTE" "+refs/tags/$tag:$ref" || die "cannot fetch existing tag $tag"
  [ "$(git cat-file -t "$ref")" = tag ] || die "existing $tag is a lightweight tag, not a signed annotated tag. Refusing to accept or move it."
  w="$(mktemp -d)"; printf '%s namespaces="git" %s\n' "${SIGN_EMAIL:-signer}" "$pub" >"$w/allowed"
  if ! git -c gpg.format=ssh -c gpg.ssh.allowedSignersFile="$w/allowed" -c gpg.ssh.program=ssh-keygen verify-tag "$(git rev-parse "$ref")" >/dev/null 2>&1; then
    rm -rf "$w"; git update-ref -d "$ref"; die "existing $tag is not signed by the expected key. Refusing to accept or move it."
  fi
  rm -rf "$w"; git update-ref -d "$ref"
}

remote_tag="$(git ls-remote --tags "$REMOTE" "refs/tags/$tag" "refs/tags/$tag^{}")" || die "cannot list tags on $REMOTE"
if [ -n "$remote_tag" ]; then
  peeled="$(printf '%s\n' "$remote_tag" | awk '/\^\{\}$/{print $1}')"
  [ -n "$peeled" ] || peeled="$(printf '%s\n' "$remote_tag" | awk '{print $1}')"
  if [ "$peeled" = "$target" ]; then
    verify_existing_tag
    echo "tag $tag already exists at $target, annotated and signature verified: idempotent no-op."; exit 0
  fi
  die "tag $tag already exists at $peeled, expected $target. Refusing to move or recreate a tag."
fi

[ -n "${SIGN_KEY_FILE:-}" ] && [ -f "$SIGN_KEY_FILE" ] || need "no tag-signing key (SIGN_KEY_FILE). Refusing to create an unsigned or API-forged tag."
[ "$DRY_RUN" = 1 ] && { echo "DRY_RUN: would sign and push $tag at $target"; exit 0; }

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
pub="${SIGN_PUB:-$(ssh-keygen -y -f "$SIGN_KEY_FILE")}"
printf '%s namespaces="git" %s\n' "${SIGN_EMAIL:-signer}" "$pub" >"$work/allowed"
git -c user.name="${SIGN_NAME:-canon-release}" -c user.email="${SIGN_EMAIL:-signer}" \
    -c gpg.format=ssh -c gpg.ssh.program=ssh-keygen -c user.signingkey="$SIGN_KEY_FILE" \
    tag -s -m "canon $version (stable, released $(toml_get_stdin canon released <"$LOCK"))" "$tag" "$target" || die "git tag -s failed"
git -c gpg.format=ssh -c gpg.ssh.allowedSignersFile="$work/allowed" -c gpg.ssh.program=ssh-keygen \
    tag -v "$tag" >/dev/null 2>&1 || { git tag -d "$tag" >/dev/null; die "tag signature did not verify against the expected public key"; }
git push "$REMOTE" "refs/tags/$tag:refs/tags/$tag" || die "push of $tag refused (ruleset? token not a bypass actor?)"
after="$(git ls-remote --tags "$REMOTE" "refs/tags/$tag^{}" | awk '{print $1}')"
[ "$after" = "$target" ] || die "after push $tag is at '${after:-nothing}', expected $target"
echo "cut signed tag $tag at $target"
