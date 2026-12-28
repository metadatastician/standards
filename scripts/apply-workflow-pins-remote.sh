#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# apply-workflow-pins-remote.sh — the scheduled APPLIER for standards
#   reusable-workflow pins across the whole estate.
#
# WHY THIS EXISTS, and why it is not `propagate-workflow-pins.sh`:
#
#   `scripts/propagate-workflow-pins.sh` already holds the proven rewrite core,
#   but it walks LOCAL CHECKOUTS and deliberately never commits. That makes it a
#   human-driven, one-repo-at-a-time tool. A cure landed in `standards` therefore
#   does NOT propagate: measured 2026-09-15, 28 of 29 live remote callers are
#   SHA-pinned and exactly one (`affinescript`) tracks `@main`. A pinned caller
#   never sees a fix until something re-points its pin.
#
#   This script is that something. It is an APPLIER, not a sweep (owner ruling
#   STD-R-3): it runs on a cadence, re-points pins, and is expected to run again.
#   A sweep is a one-shot mass mutation; an applier converges.
#
# WHAT A PIN CAN BE (four classes, not one — this is the hard-won part):
#   FRESH      pinned at the target SHA. Nothing to do.
#   BEHIND     pinned at some other real standards commit. Re-point.
#   DEAD-REF   pinned at a SHA that is NOT a commit in standards at all. These
#              exist (e.g. `awesome-idris2`). Cause: a squash-merge made the
#              intermediate commit unaddressable as a cross-repo workflow ref.
#              The workflow fails with `failure`, 0 jobs, and name == path — the
#              same signature as three other faults, so the signature alone
#              never proves the cause.
#   ILLEGAL    `uses: ../../...` or `uses: $/...`. Rejected at PARSE time, so the
#              run dies before any job starts. Seeded into repos by RSR templates
#              (issue #808). Repaired only under --repair-illegal. Owner ruling
#              2026-11-14: a plain `./` local action is never ILLEGAL, and `$/`
#              is legal (not reported, not repaired) in a workflow whose header
#              says `# This workflow is managed by gh actions-lock.`; `../` is
#              ILLEGAL even there.
#   MOVED      a SHA pin still under the former owner (`hyperpolymath/standards/…`).
#              GitHub does not follow the transfer for `jobs.<id>.uses`, so the
#              run dies at plan time ("workflow was not found") even when the SHA
#              is FRESH. Rewritten to the canonical owner with the same relock.
#              Combines with FRESH or BEHIND; a repo moves all its pins at once.
#   TRACKING   `@main` or another non-SHA ref. Gets cures for free; also
#              unpinned, which the estate's own policy forbids. Reported, not
#              rewritten, because re-pointing it is a policy change, not a fix.
#   OWNER-ID-STALE  (own row, WORKFLOW column `actions.lock`) a lock record for a
#              standards commit still carries the former owner's account id
#              (6759885, hyperpolymath). Standards moved to metadatastician; a
#              record written before the move keeps the old identity. Census
#              only, in every mode: reported, never rewritten here. The count and
#              the records (owner/standards@8-hex) are in DETAIL. The repo slug
#              is compared case-insensitively (GitHub slugs are).
#   OWNER-ID-UNREAD (own row, WORKFLOW column `actions.lock`) the tree lists an
#              actions.lock that could not be read as text, so it was not judged.
#              Never read as "this repository has no lock".
#   DEED-OVERCAP (own row, WORKFLOW column = the deed's file name) a ROOT deed
#              (any `<stem>_chora.deed` but `estate`; the stem need not be the
#              repository's name) has a line longer than 998 OCTETS (the deed grammar's
#              limit). Census only, in every mode: reported, never rewritten. DETAIL
#              gives the count and each offending line as L<line>=<octets>. Deeds
#              under .machine_readable/ are not read. A repository with no root
#              deed gets no row.
#   DEED-OVERCAP-UNREAD  a root deed exists but could not be read whole (a blob
#              without text, truncated, too large for the raw endpoint), or, in the
#              REST fallback, the repository root could not be listed (WORKFLOW column
#              `(root listing)`): not judged, and never read as "no over-cap line".
#
# ENV-VAR PINS (own rows, WORKFLOW column = the workflow file; census only, every
# mode, READ-ONLY by design). A literal `STANDARDS_PIN:` or `CANON_REF:` assignment
# is counted beside the `uses:` pins, one row per assignment, DETAIL = NAME, line,
# first 8 hex. Such a pin names the commit a script is fetched from; the applier
# never moves it (that is the repository's decision, not a re-point). It does not
# count as a BEHIND pin for --fix, and no lock is touched for it.
#   ENV-PIN-FRESH    a 40-hex commit equal to the target
#   ENV-PIN-BEHIND   a 40-hex commit that is not the target
#   ENV-PIN-DYNAMIC  an expression (`${{ ... }}`): not judged
#   ENV-PIN-UNJUDGED any other value (branch name, short SHA, empty): never read as
#                    FRESH or BEHIND
# Comment lines are skipped. A `CANON_REF=...` written to $GITHUB_ENV inside a run:
# step is not an assignment of the env: map and is not read.
# Only a direct child of a block-style `env:` mapping counts (found by indentation):
# a same-named key under `with:` or `inputs:`, the body of a `run: |` block, a flow
# style `env: {…}` get no row. A quoted key (`"CANON_REF":`) is the same key and is read. A flow collection (also one
# that runs over several lines) is tracked to its closing bracket and never read as
# keys; a tracked key whose own value is one gets an ENV-PIN-UNJUDGED row. Node
# properties on a key (`&pin CANON_REF:`) are dropped before the key is read; trailing
# whitespace and CR are ignored; the quote state of a flow collection carries across lines. A `#` inside a quoted value is part of
# A sequence item that is a block scalar (`- |`) is skipped like a mapping value. A pin
# value is held until the next significant line: a more indented line continues the plain
# scalar (folded), so it is reported ENV-PIN-UNJUDGED ("value continues on the next
# line"), never FRESH or BEHIND. YAML explicit mapping keys (`? key`) are NOT parsed: one
# ENV-PIN-UNJUDGED row, with `(explicit key)` in place of a name, says so for the file.
# An alias key (`*pin: value`) is not resolved: one ENV-PIN-UNJUDGED row, `(alias key)` in place of a name,
# says so for the file; so does an env map supplied by an alias (`env: *pins`, `<<: *pins`), and
# any `<<:` merge written as a flow collection (`<<: [*a, *b]`, also over several lines).
# A sequence item is its own place (`[i]`) in the path of the refresh
# comparison. `\UXXXXXXXX` escapes are decoded like `\x` and `\u`; a decoded character that is
# not printable ASCII (or is a backslash) is kept as its own escape (`\x0a`), so a value stays
# lossless and one row never spans two lines; a literal backslash in a single-quoted or plain
# value is written the same way (`\x5c`) in the refresh comparison. A `#` right after `,`, `[`
# or `{` starts a comment inside a flow collection.
# A key under `strategy: matrix:` is matrix data (a job that is merely named `matrix` is not), not an environment map, and gets no row. A
# double-quoted pin value is decoded (\xHH, \uHHHH in ASCII, \\ \" \/) before it is judged.
# An empty `KEY:` whose value is an indented node on the next line is reported UNJUDGED ("value is on the
# next line"), never as an empty value.
# --fix-content replaces a stale stamped copy with the template, so an env pin may move
# with it: the census reads the refreshed copy, and one ENV-PIN-REFRESH-MOVED row per
# such file gives before and after (NAME STATUS value, shortened for the row only), so the
# move is never silent. The comparison itself is on COMPLETE values, never the shortened ones.
# the value. The target is compared case-insensitively. A tracked key with a block
# scalar or multi-line quoted value gets an ENV-PIN-UNJUDGED row; the lines of a
# multi-line quoted scalar are not read as keys.
#
# HEALTH BLOCK (own rows, WORKFLOW column = the workflow file; read-only, every
# mode, on by default, --no-health turns it off). For EVERY repository walked,
# whether or not it has a standards pin, the applier reads that repository's last
# HEALTH_WINDOW completed Actions runs (ONE request) and lists the workflow files
# whose recent runs never started a job. It LISTS; it never skips, defers or
# excludes a repository because of what it finds (a repo that cannot start its
# workflows is exactly the one a pin move must not be judged blind about).
#   HEALTH-STARTUP-FAILURE  one or more recent runs of the file ended with the
#              conclusion `startup_failure`. DETAIL: how many of the window, the
#              latest such run, and what the latest completed run of that file was.
#   HEALTH-ZERO-JOB  the latest FAILED run of the file has name == path (the shape
#              GitHub gives a run it could not plan) AND the jobs endpoint says it
#              ran 0 jobs. The shape alone is not the cause (a dead pin, a
#              forbidden ref, a bot-authored run all look the same): the row says
#              what was SEEN, not why.
#   HEALTH-LOCK-FAILURE  the latest failed run of the file has a failed job whose
#              NAME contains "lock" (case-insensitive). Matched by job name only:
#              no log is read, so this is a pointer, not a diagnosis.
#   HEALTH-UNREAD  the run list (WORKFLOW column `(actions runs)`) or one run's jobs
#              could not be read, or the per-repository jobs-read cap
#              (HEALTH_JOBS_CAP) was reached, or a run has more jobs than the first page
#              (100) so some were not seen. Never read as "healthy".
# A repository with no such row had no startup failure, no 0-job failure and no
# lock-named job failure among those runs: NOT "all green". Cost: one request per
# repository plus one per workflow file whose latest run failed, up to the cap.
#
# SAFETY PROPERTIES (do not weaken any of these):
#   * READ-ONLY by default. --fix is required to write anything.
#   * The target SHA is proven REACHABLE FROM standards' main before any write.
#     Mere existence is NOT enough: on 2026-09-04 a squash-merged intermediate
#     commit was addressable through the contents API but unusable as a
#     cross-repo reusable-workflow ref, and pinning to it broke 251 active
#     workflow files across 70 repos.
#   * KNOWN-ANSWER CONTROLS run every time. If a control misclassifies, the run
#     ABORTS before writing. A census with no control is a census you cannot
#     distinguish from a broken one.
#   * Commits are made with createCommitOnBranch so they are GitHub-"Verified".
#     Measured 2026-09-15: required_signatures is the dominant campaign blocker
#     (6 of 9 campaign heads unsigned). An unsigned applier opens PRs that can
#     never merge, which is worse than opening none.
#   * Shell-only: no Python, no Ruby.
#   * THE LOCK FOLLOWS THE PINS. A repo's actions.lock is fetched with its
#     workflows and re-keyed by scripts/relock-standards-pin.sh in the same
#     commit; a lock that cannot follow (fail-closed refusal) means the repo is
#     reported LOCK-REFUSED and not landed. Pins without their lock stop the
#     workflows at startup, which is worse than leaving them behind.
#
# Usage:
#   bash scripts/apply-workflow-pins-remote.sh [options]
#     --fix               open PRs (default: audit only, writes nothing)
#     --repair-illegal    also rewrite ILLEGAL `../` refs (implies more risk)
#     --to <sha>          target SHA (default: resolved from standards main)
#     --owners <a,b>      owners to walk (default: hyperpolymath,metadatastician,catachresis-colloquium)
#     --only <repo>       restrict to one repo (for testing)
#     --out <file>        write the TSV census here (default: stdout)
#     --limit <n>         stop after n repos (for smoke runs). In --fix mode n
#                         counts repos the run tries to LAND a PR in, not repos
#                         walked: a canary of 5 that walks 5 already-FRESH repos
#                         and opens nothing tests nothing.
#     --ensure-squabbler  also add the CICD Squabbler gate (a thin caller of
#                         standards' cicd-squabbler-reusable.yml at the target)
#                         where a repo has none, in the SAME PR as the re-pin
#     --proven-sha <sha>  also report stamped proven-cicd content (see below)
#                         against proven/manifest.json of
#                         hyperpolymath/proven-cicd-and-workflows at this
#                         40-hex commit. READ-ONLY unless --fix-content.
#     --fix-content       CONTENT-ONLY write mode: refresh each BEHIND-CONTENT
#                         copy from its template at --proven-sha and open a PR
#                         with only those files. Never re-points a standards pin,
#                         never relocks, never adds a squabbler caller; refuses
#                         to combine with --fix or --ensure-squabbler, and needs
#                         --proven-sha. (Owner ruling 2026-11-14: content-only,
#                         so the hold on pin moves is untouched.)
#     --no-health         do not read Actions runs (see HEALTH BLOCK); saves the
#                         per-repository requests when the API budget is short
#     --hook-defer <dir>  with --fix: DEFER every repository that carries
#                         scripts/post-pin-bump.sh (phase 1; see POST-PIN-BUMP
#                         HOOK below). Without it, --fix lands no such repository.
#     --hook-result <dir> with --fix --hook-defer --to <target.sha>: phase 3, land
#                         the deferred repositories after judging the hook result.
#     --ci-gate           dry run: what re-pinning ci-gate.yml would change in each
#                         repository with a gate profile. Writes nothing.
#     --fix-ci-gate       open those pull requests as drafts. Never labels,
#                         marks ready or merges.
#     --suite <dir>       with either: a full local clone of
#                         hyperpolymath/proven-cicd-and-workflows (required)
#     --suite-sha <sha>   the commit to pin (default: 682c767, proven-cicd#264);
#                         it must contain 6544e30, where the guard joined CI/gate
#     --skip <a/b,c/d>    repositories to leave out
#                         (--only and --limit apply too, and --owners when given)
#     --self-test         run the pure-function controls and exit
#
# PROVEN CONTENT (--proven-sha):
#   proven-cicd-and-workflows publishes stamped workflow bodies. A stamped copy's
#   stamp is `# proven-cicd: <artifact>@<MAJOR.MINOR.PATCH> sha256:<hex>`, on line
#   2 under the SPDX line (proven-cicd #116), or on line 1 in the legacy layout
#   (stamp_line_of, mirroring proven-cicd scripts/proven-stamp.sh).
#   The copy itself detects edits (drift); only a sweep against the published
#   manifest can see that a copy is STALE. Each stamped file gets its own census
#   row, with a status of its own, never joined to the pin status column:
#     BEHIND-CONTENT     stamp version older than the manifest's
#     CONTENT-CURRENT    stamp version equal to the manifest's
#     CONTENT-AHEAD      stamp version newer than the manifest at --proven-sha
#     CONTENT-UNLISTED   the manifest does not list the artifact
#     CONTENT-MALFORMED  a stamp-position line that is not a valid stamp, a stamp on any
#                        other line, or a "Stamped copy of" header with no stamp (never
#                        silence: only a file with none of these has no content row)
#   An unreadable or invalid manifest at --proven-sha degrades loudly: the pin
#   census still runs, one CONTENT-CENSUS-FAILED row replaces the content rows,
#   and the run exits 1 at the end. A content census with no manifest is not
#   evidence, and an outage at proven-cicd must not blind the pin census.
#   Under --fix-content a BEHIND-CONTENT copy is refreshed and gets one more row:
#     CONTENT-REFRESHED        <artifact>@<have> -> <want>; it lands in the PR
#     CONTENT-REFRESH-REFUSED  <why>; left exactly as it was
#   The refresh takes the template at --proven-sha (its stamp must name the
#   manifest's artifact and version, and its body must match that stamp),
#   carries the copy's local lines over one for one (the lines after each
#   `proven-cicd:local-next` marker, e.g. a `uses:` SHA Dependabot moved), and
#   moves only the suite pin `PROVEN_SHA:` to --proven-sha. It is refused when
#   the marker counts or the local-line keys differ, or when the workflow is in
#   the repository's actions.lock and its `uses:` set would change (content mode
#   never relocks). The result's stamp line and hashed body are checked equal to
#   the template's before anything is written.
#   A stamped copy detects edits to its hashed body by sha256. proven-cicd's
#   stamped bodies carry no standards reusable pins in that region; if one ever
#   did, a --fix re-pin here would trip the copy's own drift check, so stamped
#   files are refreshed only by --fix-content, never re-pinned by --fix.
#
# ENSURE-SQUABBLER (why it rides with the re-pin, never ahead of it):
#   The squabbler's `chains` job FAILS on a dead upstream. Added to a repo that
#   still calls a dead standards pin (a bad-lock SHA, or the former owner), it
#   would add one more red check to every such repo. So it is added only when,
#   after this run's rewrite, every standards pin in the repo is at the target:
#   a repo with a TRACKING ref, or an ILLEGAL ref this run will not repair, is
#   reported SQUABBLER-DEFERRED and left without it. Forks are third-party code
#   and are never given one (SQUABBLER-FORK). A repo that already has a
#   squabbler workflow is SQUABBLER-PRESENT. The new file is relocked with the
#   pins (relock-standards-pin.sh adds its lock entry), so it lands whole or
#   not at all.

set -uo pipefail

# The shared ancestry assertion (D5c): every pin bumper calls the same one.
# shellcheck source-path=SCRIPTDIR source=lib/pin-ancestry.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/pin-ancestry.sh"

# The canonical owner since the transfer (standards#1390). Pins under the
# former owner never resolve as `jobs.<id>.uses`, so the applier moves them.
STANDARDS_REPO="metadatastician/standards"
FORMER_OWNER="hyperpolymath"
TARGET_SHA="${STANDARDS_TARGET_SHA:-}"
DO_FIX=0
# --fix-content: rewrite stale stamped proven-cicd copies only (never pins).
DO_FIX_CONTENT=0
REPAIR_ILLEGAL=0
OWNERS="hyperpolymath,metadatastician,catachresis-colloquium"
ONLY_REPO=""
OUT_FILE=""
LIMIT=0
ENSURE_SQUABBLER=0
# Health block (see HEALTH BLOCK): on by default; the window of completed runs read
# per repository and the cap on per-run jobs reads.
HEALTH=1
HEALTH_WINDOW=30
HEALTH_JOBS_CAP=6
SQUABBLER_FILE="cicd-squabbler.yml"
BRANCH_NAME="chore/re-point-standards-workflow-pins"
# The standards checkout this script runs from: the relock reads reusables and
# standards' own actions.lock AT THE TARGET from it.
STANDARDS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELOCK="$(dirname "${BASH_SOURCE[0]}")/relock-standards-pin.sh"
# Proven content (--proven-sha). Empty PROVEN_SHA means the content census is off.
PROVEN_REPO="hyperpolymath/proven-cicd-and-workflows"
PROVEN_SHA=""
PROVEN_MANIFEST=""
# Templates fetched at --proven-sha, one file per artifact (--fix-content).
PROVEN_TEMPLATES=""

# POST-PIN-BUMP HOOK (owner ruling 2026-12-01; contract and reasoning in
# 3-practice/ACTION-PINS-APPLIER.adoc). A repository that carries
# scripts/post-pin-bump.sh attests something derived from its pins (gitbot-fleet
# attests every reusable workflow it calls). Re-pointing its standards pins
# without re-running that hook leaves the attestation stale, so under --fix such
# a repository is never landed directly. It goes through three phases, the same
# ones as the action pins applier:
#   phase 1  --fix --hook-defer DIR        (token, no repo code) re-points and
#            relocks, then DEFERS: a depth-1 clone of the default branch with the
#            re-pointed files laid over it, as DIR/<d>/tree.tar plus meta.tsv
#            (repo, branch, head, pin hash). DIR/target.sha records the target.
#   phase 2  HOOK_PHASE=prepare scripts/regen-dependabot-locks.sh   (NO token)
#            runs each hook in its own sandbox and records what it changed.
#   phase 3  --fix --to <target.sha> --hook-defer DIR --hook-result RES   (token,
#            no repo code) walks only the deferred repositories, re-derives the
#            re-point, refuses a stale head or stale pins, and then lands EITHER
#            the re-point plus the hook's allow-listed files (hook ok) OR the
#            re-point alone as a REVIEW ITEM labelled $REVIEW_LABEL (hook did not
#            re-attest: the standards workflow changed, which is the usual case).
# Without --hook-defer, --fix lands no hook repository: HOOK-NOT-DEFERRED.
# shellcheck source-path=SCRIPTDIR source=lib/post-pin-bump-hook.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/post-pin-bump-hook.sh"
HOOK_DEFER_DIR=""
HOOK_RESULT_DIR=""
# The CI-gate re-pin (--ci-gate, --fix-ci-gate): see the library for its rows
# and refusals.
# shellcheck source-path=SCRIPTDIR source=lib/ci-gate-repin.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/ci-gate-repin.sh"
CG_MODE=0
CG_FIX=0
CG_SUITE=""
CG_SHA=""
CG_SKIP=""
CG_OWNERS_GIVEN=0
# What land_pr adds beyond the re-pointed workflow files (phase 3 only): paths
# relative to the repository, read from LAND_EXTRA_ROOT; text for the PR body;
# a label for the PR.
LAND_EXTRA=()
LAND_EXTRA_ROOT=""
LAND_EXTRA_BODY=""
LAND_LABEL=""
# Phase 3 bookkeeping: repositories landed or refused, and whether any refused.
declare -A AWP_SEEN=()
AWP_HOOK_FAILED=0

# awp_has_hook <repo>: true when the default branch carries the hook script.
awp_has_hook() {
  [ "$(gh api "repos/$1/contents/${HOOK_SCRIPT}" --jq .type 2>/dev/null)" = file ]
}

# awp_clone <dest> <repo> <branch>: a depth-1 clone of the branch. Read-only
# data: nothing in it is run here. The offline tests replace this function.
awp_clone() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
    git -c core.hooksPath=/dev/null clone -q --depth 1 --branch "$3" "https://github.com/$2" "$1" 2>/dev/null
}

# awp_tree <repo> <rdir> <dest> <changed name>...: the default branch as a
# checkout in <dest>, with each re-pointed file from <rdir> laid over
# .github/workflows/. Sets AWP_BASE (branch) and AWP_SHA (head). On failure sets
# AWP_WHY and returns 1.
awp_tree() {
  local repo="$1" rdir="$2" dest="$3" f
  shift 3
  AWP_WHY=""; AWP_BASE=""; AWP_SHA=""
  AWP_BASE=$(gh api "repos/${repo}" --jq .default_branch 2>/dev/null) || AWP_BASE=""
  [[ "$AWP_BASE" =~ ^[A-Za-z0-9._/-]+$ ]] || { AWP_WHY="default branch unreadable"; return 1; }
  AWP_SHA=$(gh api "repos/${repo}/commits/${AWP_BASE}" --jq .sha 2>/dev/null) || AWP_SHA=""
  [[ "$AWP_SHA" =~ ^[0-9a-f]{40}$ ]] || { AWP_WHY="default-branch head unreadable"; return 1; }
  awp_clone "$dest" "$repo" "$AWP_BASE" || { AWP_WHY="clone failed"; return 1; }
  [ "$(git -C "$dest" rev-parse HEAD 2>/dev/null)" = "$AWP_SHA" ] \
    || { AWP_WHY="the default branch moved during the run"; return 1; }
  mkdir -p "$dest/.github/workflows"
  for f in "$@"; do
    case "$f" in ''|.|..|*/*) AWP_WHY="unexpected changed name"; return 1 ;; esac
    cp -- "${rdir}/${f}" "$dest/.github/workflows/${f}" || { AWP_WHY="cannot lay ${f} over the checkout"; return 1; }
  done
  return 0
}

# awp_defer <repo> <rdir> <changed name>... (phase 1): print one census
# `STATUS<TAB>DETAIL` for the deferral of a hook repository.
awp_defer() {
  local repo="$1" rdir="$2" vis t d
  shift 2
  # The deferral is a whole checkout in a workflow artifact of this PUBLIC
  # repository: only a public repository may be deferred.
  vis=$(gh api "repos/${repo}" --jq .visibility 2>/dev/null) || vis=unknown
  if [ "$vis" != public ]; then
    printf 'HOOK-REFUSED-NONPUBLIC\tvisibility is %s; its tree would be published in a public artifact\n' "${vis:-unknown}"; return 0
  fi
  t=$(mktemp -d)
  if ! awp_tree "$repo" "$rdir" "$t/r" "$@"; then
    printf 'HOOK-DEFER-FAILED\t%s\n' "$AWP_WHY"; rm -rf "$t"; return 0
  fi
  if d=$(mktemp -d "${HOOK_DEFER_DIR}/d.XXXXXX") \
     && tar -C "$t/r" --exclude=./.git -cf "$d/tree.tar" . \
     && printf '%s\t%s\t%s\t%s\n' "$repo" "$AWP_BASE" "$AWP_SHA" "$(pin_hash "$t/r")" > "$d/meta.tsv"; then
    printf 'HOOK-DEFERRED\t%s at %s\n' "${d##*/}" "${AWP_SHA:0:12}"
  else
    [ -n "${d:-}" ] && rm -rf "$d"
    printf 'HOOK-DEFER-FAILED\tcannot write the deferral\n'
  fi
  rm -rf "$t"
}

# awp_deferrals: print `name<TAB>repo` for each deferral directory.
awp_deferrals() {
  local d
  for d in "$HOOK_DEFER_DIR"/*/; do
    [ -f "${d}meta.tsv" ] || continue
    printf '%s\t%s\n' "$(basename -- "${d%/}")" "$(cut -f1 "${d}meta.tsv" | head -c 200)"
  done
}

# awp_hook_check (phase 3, before any walk): the deferrals are the authority.
# Every result directory must name a deferral, and every deferral must have one.
# Returns 1, naming each fault, when they do not pair up.
awp_hook_check() {
  local r name bad=0
  local -A want=()
  while IFS=$'\t' read -r name _; do want["$name"]=1; done < <(awp_deferrals)
  for r in "$HOOK_RESULT_DIR"/* "$HOOK_RESULT_DIR"/.[!.]*; do
    [ -e "$r" ] || [ -L "$r" ] || continue
    name=$(basename -- "$r")
    if [ -z "${want[$name]:-}" ]; then
      log "FATAL: hook-result-extra: result '${name//[^A-Za-z0-9_.-]/?}' matches no deferral"; bad=1
    fi
  done
  for name in "${!want[@]}"; do
    if [ -L "$HOOK_RESULT_DIR/$name" ] || [ ! -d "$HOOK_RESULT_DIR/$name" ]; then
      log "FATAL: hook-result-missing: no result for deferral '$name'"; bad=1
    fi
  done
  return "$bad"
}

# awp_hook_land <repo> <rdir> <changed name>... (phase 3): judge the hook result
# for this repository against a fresh re-derivation, then land. Print one census
# `STATUS<TAB>DETAIL`. A refusal sets AWP_HOOK_FAILED and lands nothing.
awp_hook_land() {
  local repo="$1" rdir="$2" def="" name d res repo_row base sha pins status allow t moved run_link="" url f
  shift 2
  AWP_SEEN["$repo"]=1
  while IFS=$'\t' read -r name repo_row; do
    [ "$repo_row" = "$repo" ] || continue
    if [ -n "$def" ]; then printf 'HOOK-REFUSED\tmore than one deferral for this repository\n'; AWP_HOOK_FAILED=1; return 0; fi
    def="$HOOK_DEFER_DIR/$name"
  done < <(awp_deferrals)
  if [ -z "$def" ]; then
    printf 'HOOK-NOT-DEFERRED\tnot deferred in phase 1 of this run; not landed\n'; return 0
  fi
  name=$(basename -- "$def"); res="$HOOK_RESULT_DIR/$name"
  if ! cmp -s "$def/meta.tsv" "$res/meta.tsv"; then
    printf 'HOOK-RESULT-MISMATCH\tthe result row differs from the deferral\n'; AWP_HOOK_FAILED=1; return 0
  fi
  IFS=$'\t' read -r _ base sha pins < "$def/meta.tsv"
  if ! { [[ "$sha" =~ ^[0-9a-f]{40}$ ]] && [[ "$pins" =~ ^[0-9a-f]{64}$ ]] && [[ "$base" =~ ^[A-Za-z0-9._/-]+$ ]]; }; then
    printf 'HOOK-REFUSED\tmalformed deferral row\n'; AWP_HOOK_FAILED=1; return 0
  fi
  # Re-derive: nothing of the hook phase's tree is used, only its result files.
  t=$(mktemp -d)
  if ! awp_tree "$repo" "$rdir" "$t/r" "$@"; then
    printf 'HOOK-REFUSED\t%s\n' "$AWP_WHY"; AWP_HOOK_FAILED=1; rm -rf "$t"; return 0
  fi
  if [ "$AWP_SHA" != "$sha" ]; then
    printf 'HOOK-STALE-HEAD\tdeferred at %s, now %s\n' "${sha:0:12}" "${AWP_SHA:0:12}"; AWP_HOOK_FAILED=1; rm -rf "$t"; return 0
  fi
  if [ "$(pin_hash "$t/r")" != "$pins" ]; then
    printf 'HOOK-STALE-PINS\tthe re-derived workflows differ from the deferred ones\n'; AWP_HOOK_FAILED=1; rm -rf "$t"; return 0
  fi
  if ! git -C "$t/r" cat-file -e "${sha}:${HOOK_SCRIPT}" 2>/dev/null; then
    printf 'HOOK-REFUSED\tthe default branch has no %s\n' "$HOOK_SCRIPT"; AWP_HOOK_FAILED=1; rm -rf "$t"; return 0
  fi
  status=$(hook_status_norm "$(head -c 100 "$res/status" 2>/dev/null)")
  LAND_EXTRA=(); LAND_EXTRA_ROOT=""; LAND_EXTRA_BODY=""; LAND_LABEL=""
  if [ "$status" = ok ]; then
    # The allow-list comes from the default-branch commit, never from the hook's tree.
    allow=$(git -C "$t/r" show "${sha}:${HOOK_PATHS}" 2>/dev/null) || allow=""
    if ! allow=$(printf '%s\n' "$allow" | hook_allowlist); then
      printf 'HOOK-REFUSED\tinvalid %s\n' "$HOOK_PATHS"; AWP_HOOK_FAILED=1; rm -rf "$t"; return 0
    fi
    if ! hook_judge_files "$res" "$t/r" "$sha" "$allow"; then
      printf 'HOOK-REFUSED\t%s\n' "$HOOK_WHY"; AWP_HOOK_FAILED=1; rm -rf "$t"; return 0
    fi
    LAND_EXTRA=("${HOOK_ACCEPTED[@]}"); LAND_EXTRA_ROOT="$res/files"
    if [ "${#LAND_EXTRA[@]}" -gt 0 ]; then
      LAND_EXTRA_BODY=$(printf 'Regenerated by the repository'"'"'s own %s in a token-less job, and accepted only because %s on the default branch allows them:\n%s' \
        "$HOOK_SCRIPT" "$HOOK_PATHS" "$(printf -- '- %s\n' "${LAND_EXTRA[@]}")")
    fi
  else
    # Every file this applier changes carries standards reusable-workflow pins,
    # so a hook that did not re-attest is a review item, never a silent landing.
    moved=""
    for f in "$@"; do
      [ "$f" = actions.lock ] && continue
      moved="${moved}- .github/workflows/${f}: ${STANDARDS_REPO} reusable-workflow pins -> ${TARGET_SHA:0:12}"$'\n'
    done
    moved="${moved%$'\n'}"
    [ -n "${GITHUB_RUN_ID:-}" ] && run_link=" (${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-$STANDARDS_REPO}/actions/runs/${GITHUB_RUN_ID})"
    LAND_EXTRA_BODY=$(hook_review_section "$moved" "$status" "$run_link")
    LAND_LABEL="$REVIEW_LABEL"
  fi
  rm -rf "$t"
  if url=$(land_pr "$repo" "$rdir" "$@"); then
    if [ "$status" = ok ]; then
      printf 'PR-OPENED\t%s (+%s hook file(s))\n' "$url" "${#LAND_EXTRA[@]}"
    else
      log "::warning::apply-workflow-pins: review item for ${repo}: hook ${status}"
      printf 'REVIEW-ITEM\t%s hook %s\n' "$url" "$status"
    fi
  else
    printf 'PR-FAILED\t-\n'; AWP_HOOK_FAILED=1
  fi
  LAND_EXTRA=(); LAND_EXTRA_ROOT=""; LAND_EXTRA_BODY=""; LAND_LABEL=""
  return 0
}

log() { printf '%s\n' "$*" >&2; }

# ---------------------------------------------------------------------------
# PURE CORE — no network, no filesystem outside the file argument.
# Everything below this banner is unit-testable offline, and tests/ does so.
# ---------------------------------------------------------------------------

# A standards reusable-workflow reference, pinned to a hex SHA.
PIN_RE='(hyperpolymath|metadatastician)/standards/\.github/workflows/[A-Za-z0-9._-]+\.ya?ml@[0-9a-fA-F]{7,40}'
# The same reference pinned to anything at all (SHA, branch, tag).
ANYREF_RE='(hyperpolymath|metadatastician)/standards/\.github/workflows/[A-Za-z0-9._-]+\.ya?ml@[A-Za-z0-9._/-]+'
# A `uses:` that can never parse: a parent-relative `../` reference, or the `$/`
# form that `gh actions-lock` once invented. Both are rejected before any job
# starts. Owner ruling 2026-11-14 (relayed by the hub): a plain `./` local action
# is never ILLEGAL, and `$/` is legal in a workflow that `gh actions-lock` manages
# (see actions_lock_managed); `../` is ILLEGAL everywhere.
ILLEGAL_RE='^[[:space:]]*uses:[[:space:]]*['"'"'"]?(\.\./|\$/)'
# The `$/` alternative on its own: the part of ILLEGAL_RE a managed file is exempt from.
DOLLAR_USES_RE='^[0-9]*:?[[:space:]]*uses:[[:space:]]*['"'"'"]?\$/'
# The header `gh actions-lock` writes at the top of every workflow it manages.
ACTIONS_LOCK_MANAGED_RE='^# This workflow is managed by gh actions-lock\.'

# Echo every standards pin SHA found in $1, one per line.
pin_shas() {
  grep -hoE "$PIN_RE" "$1" 2>/dev/null | sed -E 's/.*@([0-9a-fA-F]+)$/\1/'
}

# Echo every standards ref that is NOT a hex SHA (branch/tag tracking).
tracking_refs() {
  grep -hoE "$ANYREF_RE" "$1" 2>/dev/null \
    | sed -E 's/.*@(.+)$/\1/' \
    | grep -vE '^[0-9a-fA-F]{7,40}$' || true
}

# True when $1 is managed by `gh actions-lock`: its header is in the first lines.
actions_lock_managed() {
  head -n 5 "$1" 2>/dev/null | grep -qE "$ACTIONS_LOCK_MANAGED_RE"
}

# Echo every illegal `uses:` line in $1 (line-number prefixed). In a file that
# `gh actions-lock` manages, a `$/` line is its own local-action syntax and is
# not illegal; a `../` line is illegal there too.
illegal_uses() {
  local hits
  hits=$(grep -nE "$ILLEGAL_RE" "$1" 2>/dev/null || true)
  if [ -n "$hits" ] && actions_lock_managed "$1"; then
    hits=$(printf '%s\n' "$hits" | grep -vE "$DOLLAR_USES_RE" || true)
  fi
  printf '%s\n' "$hits"
}

# classify_file <file> <target_sha>
# Echoes ONE token per distinct condition found, newline separated, from:
#   ILLEGAL TRACKING BEHIND FRESH MOVED NONE
# A file can be several at once (e.g. BEHIND and ILLEGAL); every applicable
# token is emitted. NONE means the file references standards not at all.
#
# NOTE: DEAD-REF is deliberately NOT decided here. Distinguishing a real-but-old
# commit from one that does not exist requires the network, and keeping this
# function pure is what makes it testable. refine_behind() upgrades it later.
classify_file() {
  local f="$1" target="$2" emitted=0

  if [ -n "$(illegal_uses "$f")" ]; then
    echo ILLEGAL; emitted=1
  fi
  if [ -n "$(tracking_refs "$f")" ]; then
    echo TRACKING; emitted=1
  fi

  local sha behind=0 fresh=0
  while IFS= read -r sha; do
    [ -n "$sha" ] || continue
    # A short pin is compared on its own length: `@abc1234` and the 40-char
    # target are the same commit when the short form is a prefix. Treating a
    # legitimate short pin as BEHIND would rewrite it every single run and the
    # applier would never converge.
    if [ "${target:0:${#sha}}" = "$sha" ]; then fresh=1; else behind=1; fi
  done < <(pin_shas "$f")

  [ "$behind" -eq 1 ] && { echo BEHIND; emitted=1; }
  [ "$fresh"  -eq 1 ] && { echo FRESH;  emitted=1; }
  # A SHA pin still under the former owner never resolves as a job-level
  # `uses:` ("workflow was not found"), even at the target SHA, so it needs a
  # rewrite on its own. Tracking refs are reported, not moved (see TRACKING).
  if grep -qE "${FORMER_OWNER}/standards/\.github/workflows/[A-Za-z0-9._-]+\.ya?ml@[0-9a-fA-F]{7,40}" "$f" 2>/dev/null; then
    echo MOVED; emitted=1
  fi
  [ "$emitted" -eq 0 ] && echo NONE
  return 0
}

# --- proven content (pure) ----------------------------------------------------

# A valid stamp line, as proven-cicd-and-workflows scripts/proven-stamp.sh writes it.
# Each version component is bounded to nine digits: version_cmp compares them
# as shell integers, which wrap at 2^63, so an unbounded component could make a
# copy far ahead (or a stale copy against such a manifest) read CURRENT.
STAMP_RE='^# proven-cicd: ([a-z0-9][a-z0-9-]*)@([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9}) sha256:[0-9a-f]{64}$'

# version_cmp <a> <b> — echo lt, eq or gt, comparing MAJOR.MINOR.PATCH as
# numbers. A lexical compare reads 0.10.0 as older than 0.9.0.
version_cmp() {
  local a="$1" b="$2" i x y
  local -a av bv
  IFS=. read -r -a av <<< "$a"
  IFS=. read -r -a bv <<< "$b"
  for i in 0 1 2; do
    x=$((10#${av[$i]})); y=$((10#${bv[$i]}))
    if [ "$x" -lt "$y" ]; then echo lt; return 0; fi
    if [ "$x" -gt "$y" ]; then echo gt; return 0; fi
  done
  echo eq
}

# manifest_tsv <manifest.json> — validate a proven-cicd/manifest/v1 document
# and echo `artifact<TAB>version<TAB>template` per artifact (the template is a
# path under templates/ in proven-cicd-and-workflows). Non-zero, and nothing on
# stdout, when the document is not a valid manifest: the caller fails closed.
manifest_tsv() {
  jq -er '
    if .schema == "proven-cicd/manifest/v1"
       and (.artifacts | type == "array" and length > 0)
       and all(.artifacts[]; (.artifact | type == "string" and test("^[a-z0-9][a-z0-9-]*$"))
                             and (.version | type == "string" and test("^[0-9]{1,9}\\.[0-9]{1,9}\\.[0-9]{1,9}$"))
                             and (.template | type == "string" and test("^templates/[A-Za-z0-9._-]+\\.ya?ml$")))
       and ([.artifacts[].artifact] | length == (unique | length))
    then .artifacts[] | "\(.artifact)\t\(.version)\t\(.template)"
    else error("not a valid proven-cicd/manifest/v1") end' "$1" 2>/dev/null
}

# content_state <file> <manifest-tsv-file> — for a stamped file, echo ONE line
# `STATUS<TAB>DETAIL`. A file whose stamp is missing from its line is never
# passed over in silence: a `# proven-cicd:` stamp line anywhere else, or a
# copy's own "Stamped copy of hyperpolymath/proven-cicd-and-workflows" header
# with no stamp, is CONTENT-MALFORMED with the reason. Only a file with neither
# (a pin-only workflow) echoes nothing. Statuses are listed under PROVEN CONTENT
# in the header.
content_state() {
  local f="$1" m="$2" first artifact have want stray
  first=$(stamp_text "$f")
  case "$first" in
    "# proven-cicd:"*) ;;
    *)
      stray=$(grep -n -m1 '^# proven-cicd: ' "$f" 2>/dev/null | cut -d: -f1 || true)
      if [ -n "$stray" ]; then
        printf 'CONTENT-MALFORMED\tstamp on line %s, not on line 2 under the SPDX line (or legacy line 1)\n' "$stray"
      elif grep -q '^# Stamped copy of hyperpolymath/proven-cicd-and-workflows ' "$f" 2>/dev/null; then
        printf 'CONTENT-MALFORMED\ta stamped copy with no stamp on line 2 under the SPDX line (or legacy line 1)\n'
      fi
      return 0 ;;
  esac
  if ! [[ $first =~ $STAMP_RE ]]; then
    printf 'CONTENT-MALFORMED\t-\n'; return 0
  fi
  artifact="${BASH_REMATCH[1]}"
  have="${BASH_REMATCH[2]}.${BASH_REMATCH[3]}.${BASH_REMATCH[4]}"
  want=$(awk -F'\t' -v a="$artifact" '$1 == a { print $2; exit }' "$m")
  if [ -z "$want" ]; then
    printf 'CONTENT-UNLISTED\t%s@%s\n' "$artifact" "$have"; return 0
  fi
  case "$(version_cmp "$have" "$want")" in
    lt) printf 'BEHIND-CONTENT\t%s@%s -> %s\n' "$artifact" "$have" "$want" ;;
    eq) printf 'CONTENT-CURRENT\t%s@%s\n' "$artifact" "$have" ;;
    gt) printf 'CONTENT-AHEAD\t%s@%s > %s\n' "$artifact" "$have" "$want" ;;
    # Unreachable while version_cmp answers lt, eq or gt; fail loud if it ever does not.
    *)  printf 'CONTENT-MALFORMED\t-\n' ;;
  esac
}

# --- lock owner ids (pure) ---------------------------------------------------

# The former owner's account id. Standards moved from hyperpolymath to
# metadatastician; a lock record for a standards commit that still carries this
# owner_id was written before the move (or copied from a lock that was).
STALE_OWNER_ID=6759885

# DEED_LINE_CAP — the deed grammar's line limit, in OCTETS (not characters).
DEED_LINE_CAP=998

# deed_overcap <deed file> — echo ONE line `DEED-OVERCAP<TAB>DETAIL` when any line is
# longer than DEED_LINE_CAP octets, else nothing. DETAIL is the count and every
# offending line as `L<line>=<octets>`. LC_ALL=C makes awk's length() count bytes,
# so a multi-byte character cannot hide an over-cap line. The line terminator is
# not counted.
deed_overcap() {
  LC_ALL=C awk -v cap="$DEED_LINE_CAP" '
    { line = $0; sub(/\r$/, "", line); n = length(line)
      if (n > cap) { out = out (out == "" ? "" : " ") "L" NR "=" n; cnt++ } }
    END { if (cnt > 0) printf "DEED-OVERCAP\t%d line(s) over %d octets: %s\n", cnt, cap, out }
  ' "$1"
}

#
# Known limits (this is a line scanner, not a YAML parser; the owner has been asked whether to
# replace it with a real parse). It is fail-loud for what it recognises (an UNJUDGED row rather
# than silence) but, for these exotic shapes, a later real assignment can still go unreported
# or a false row can appear: a terminal `&anchor` on `env:` with its mapping on the next line;
# a plain scalar that begins on the line after its key and continues with a flow indicator; an
# explicit `? key` inside `strategy.matrix`; a standalone block-scalar skip inside a nested
# explicit key; an anchored quoted scalar in a flow collection (`[&a "[", b]`); and a `#` that
# YAML itself would reject as a comment (no white space before it) after `]`, `}` or a quote.
# Refresh comparison (ENV-PIN-REFRESH-MOVED, diagnostic only) also ignores alias values, folded
# continuation text, blank lines inside block scalars and bare-dash sequence items.
# env_pin_rows <file> <target_sha> — one `STATUS<TAB>DETAIL` line per literal
# `STANDARDS_PIN:` / `CANON_REF:` assignment (a workflow env: entry), so a pin held
# in an environment variable is COUNTED beside the `uses:` pins. READ-ONLY by
# design: nothing here is ever rewritten (such a pin names the commit a script is
# fetched from, so moving it is a decision for the repository, not a re-point).
#   ENV-PIN-FRESH    a 40-hex commit equal to the target
#   ENV-PIN-BEHIND   a 40-hex commit that is not the target
#   ENV-PIN-DYNAMIC  an expression (`${{ ... }}`); not judged
#   ENV-PIN-UNJUDGED any other value (a branch name, a short SHA, an empty value);
#                    never read as FRESH or BEHIND
# Comment lines are skipped. What counts as an assignment, and how a value is read:
# Only a key that is a direct child of an `env:` mapping (block style) counts: the
# parent is found by indentation, so `with:` / `inputs:` keys of the same name and
# the body of a block scalar (`run: |`) are never read. Flow style (`env: {…}`) and
# quoted keys are the same keys (`"with":` still scopes its children). A `#` inside a quoted value is
# part of the value, not a comment; a quoted value followed by anything but a
# comment is UNJUDGED. The target is compared case-insensitively (a SHA is hex).
# Whitespace after the colon is not part of the value. A tracked key whose value is a
# block scalar (`>-`, `|`) or a quoted scalar that runs over several lines is
# UNJUDGED (one row, never silence); the lines of a multi-line quoted scalar are never
# read as keys. An anchor or tag before a scalar (`&pin <sha>`, `!!str <sha>`, `run: &s "...`)
# is dropped first, so the scalar style underneath decides how the value is read.
ENV_PIN_NAMES='STANDARDS_PIN|CANON_REF'
env_pin_rows() {
  LC_ALL=C awk -v target="$2" -v names="$ENV_PIN_NAMES" -v full="${3:-}" '
    # outr: print one row; with a third argument the row carries a third TAB field, the
    # COMPLETE value (or a marker for a value that is not read), so two copies of a
    # workflow can be compared without the 8-hex / 24-char abbreviations of the report.
    function outr(row, fv) { if (full != "") row = row "\t" cp "\034" fv; print row }
    # capadd / capflush: a tracked block scalar or multi-line quoted value is UNJUDGED, but its
    # text is kept (trimmed, newline-joined) so a refresh that changes it is still seen. The
    # row is printed when the scalar ends.
    function capadd(t) { gsub(/\t/, " ", t); sub(/^[[:space:]]+/, "", t); capv = capv "\\n" t }
    function capflush(   sv) { if (capk != "") { sv = cp; cp = capcp; outr(capk, capv); cp = sv; capk = "" } }
    # flushp: print a held row with the mapping path it was found under (cp has moved on).
    function flushp(r,   sv) { sv = cp; cp = pcp; outr(r, pv); cp = sv }
    # qclose: does this text hold the closing quote of a scalar opened with q?
    # (double quotes: an unescaped ", single quotes: a lone ; a doubled is an escape)
    function qclose(line, q,   t) {
      t = line
      if (q == "\"") gsub(/\\./, "", t); else gsub(/\047\047/, "", t)
      return index(t, q) > 0
    }
    # qend: position of the closing quote of the scalar that starts at s[1] (a quote), or
    # 0. Escape-aware: a backslash escape in double quotes, a doubled quote in single quotes.
    function qend(s,   i, n, c, ch) {
      c = substr(s, 1, 1); n = length(s)
      for (i = 2; i <= n; i++) {
        ch = substr(s, i, 1)
        if (c == "\"") { if (ch == "\\") i++; else if (ch == "\"") return i }
        else if (ch == "\047") { if (substr(s, i + 1, 1) == "\047") i++; else return i }
      }
      return 0
    }
    # hexv: value of a hex string, or -1. unesc: decode the escapes of a double-quoted key
    # that matter for a NAME (\xHH, \uHHHH in the ASCII range, \\, \", \/); others stay as
    # written, so a key that cannot be decoded simply does not equal a tracked name.
    function hexv(h,   i, c, v) {
      v = 0; h = tolower(h)
      for (i = 1; i <= length(h); i++) { c = index("0123456789abcdef", substr(h, i, 1)); if (c == 0) return -1; v = v * 16 + c - 1 }
      return v
    }
    function unesc(s,   o, i, n, ch, h, v) {
      o = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (ch != "\\") { o = o ch; continue }
        ch = substr(s, ++i, 1)
        if (ch == "x" || ch == "u" || ch == "U") {
          h = substr(s, i + 1, (ch == "x") ? 2 : (ch == "u") ? 4 : 8); v = hexv(h)
          if (v < 0) o = o "\\" ch h
          else if (v >= 32 && v < 127 && v != 92) o = o sprintf("%c", v)
          else o = o ((v > 255) ? sprintf("\\u%04x", v) : sprintf("\\x%02x", v))
          i += length(h)
        }
        else if (ch == "\\") o = o "\\x5c"
        else if (ch == "\"" || ch == "/") o = o ch
        else o = o "\\" ch
      }
      return o
    }
    # props: drop YAML node properties (an anchor `&name`, a tag `!tag` / `!!str`) that
    # precede a scalar, so the scalar style underneath is what gets tested.
    function props(s) {
      while (match(s, /^(&[^[:space:]]+|![^[:space:]]*)[[:space:]]+/)) s = substr(s, RLENGTH + 1)
      return s
    }
    # depth: net open flow brackets in a line (a flow collection `{...}` or `[...]` may
    # run over several lines). Scanned character by character: a bracket inside a quoted
    # scalar, or after a `#` that starts a comment (at the line start or after
    # whitespace), is text, not structure. The quote still open at the end of the line
    # is kept in fq, so a quoted scalar that runs over several lines is followed.
    function depth(line,   i, n, ch, q, d, prev, isb, pl, nx, jq) {
      n = length(line); q = fq; d = 0; prev = " "; pl = fpl; cq = 0
      for (i = 1; i <= n; i++) {
        ch = substr(line, i, 1)
        jq = cq; cq = 0
        # A quote opens a quoted scalar only at a scalar boundary: after whitespace, `{`, `,`,
        # `:`, `[` or `?`, and never while a plain scalar is still open (pl). pl survives
        # whitespace and the end of a line: a quote that starts a continuation line of a plain
        # scalar is content.
        isb = (prev ~ /[[:space:]{,:[?]/) && !pl
        if (q != "") {
          if (ch == "\\" && q == "\"") i++
          else if (ch == q) { if (q == "\047" && substr(line, i + 1, 1) == "\047") i++; else { q = ""; pl = 0; cq = 1 } }
        }
        else if ((ch == "\047" || ch == "\"") && isb) q = ch
        else if (ch == "#" && prev ~ /[[:space:],\[{]/) break
        else if (ch == "{" || ch == "[") { d++; pl = 0 }
        else if (ch == "}" || ch == "]") { d--; pl = 0 }
        else if (ch == "," || (ch == "?" && !pl)) pl = 0
        else if (ch == ":") {
          # A colon ends a plain scalar only as a key/value delimiter (followed by space, a
          # flow indicator or the end of the line, or right after a quoted key); inside a
          # plain scalar (`http:x`) it is content.
          nx = substr(line, i + 1, 1)
          pl = (nx == "" || nx ~ /[[:space:],\]}]/ || jq) ? 0 : 1
        }
        else if (ch !~ /[[:space:]]/) pl = 1
        prev = ch
      }
      fpl = (q == "") ? pl : 0
      fq = q
      return d
    }
    BEGIN { tgt = tolower(target); top = 0; skip = -1; inq = "" ; flow = 0; fq = ""; pend = ""; xwarn = 0; awarn = 0; fpl = 0; cp = ""; pcp = ""; capk = ""; capv = ""; capcp = ""; pc = -1; cq = 0 }
    NR == 1 { sub("^\357\273\277", "") }
    { sub(/[[:space:]]+$/, "") }
    inq != "" { if (capk != "") capadd($0); if (qclose($0, inq)) { inq = ""; capflush() } next }
    flow > 0 { flow += depth($0); if (flow <= 0) { flow = 0; fq = "" } next }
    /^[[:space:]]*$/ { next }
    # A `#` line inside the body of a block scalar is content, not a comment.
    skip >= 0 && /^[[:space:]]*#/ { match($0, /^[[:space:]]*/); if (RLENGTH > skip && capk != "") capadd($0); next }
    /^[[:space:]]*#/ { next }
    {
      s = $0
      match(s, /^[[:space:]]*/); n = RLENGTH
      # A classified pin value is held until the next significant line: a more indented
      # line continues the plain scalar (folded), so the value is not what it looked like.
      if (pend != "") {
        # A more indented line is part of the scalar (folded), not structure: it is consumed.
        if (n > pn) { flushp(pcont); pend = ""; pc = -1; skip = pn; next }
        else { flushp(pend); pend = "" }
      }
      # The value of any other key is a plain scalar: a more indented line continues it (YAML
      # folds it), so it is text and is consumed, never read as structure.
      if (pc >= 0) { if (n > pc) { skip = pc; pc = -1; next } pc = -1 }
      if (skip >= 0) { if (n > skip) { if (capk != "") capadd(s); next }; skip = -1; capflush() }
      body = substr(s, n + 1); n0 = n
      while (match(body, /^-[[:space:]]+/)) { n += RLENGTH; body = substr(body, RLENGTH + 1) }
      bp = props(body); c0 = substr(bp, 1, 1)
      # Explicit mapping keys (? key / : value) are not parsed: say so once, never silently.
      if (bp ~ /^\?([[:space:]]|$)/) {
        if (!xwarn) { xwarn = 1; outr(sprintf("ENV-PIN-UNJUDGED\t(explicit key) L%d YAML explicit mapping keys (? key) are not parsed; env pins in this file may be missed", NR), "(explicit)") }
        next
      }
      # Alias keys (`*name: value`) are not resolved: say so once, never silently.
      if (bp ~ /^\*[^[:space:]]+[[:space:]]*:([[:space:]]|$)/) {
        am = 0; for (k = 1; k <= top; k++) if (ind[k] < n && knm[k] == "matrix" && k > 1 && knm[k - 1] == "strategy") am = 1
        if (!awarn && !am) { awarn = 1; outr(sprintf("ENV-PIN-UNJUDGED\t(alias key) L%d YAML alias keys (*name:) are not resolved; env pins in this file may be missed", NR), "(alias)") }
        next
      }
      # An alias node on its own line under `env:` (or `<<:`): the env map is the anchored one,
      # which is not resolved. Say so, never silently.
      ab = bp; sub(/[[:space:]]+#.*$/, "", ab)
      if (ab ~ /^\*[^[:space:]]+$/ && top > 0 && ind[top] < n && (knm[top] == "env" || knm[top] == "<<")) {
        outr(sprintf("ENV-PIN-UNJUDGED\t(alias env) L%d an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed", NR), "(alias env)")
        next
      }
      # A block scalar as a sequence item (- | or - >): skip its body.
      bq = bp; sub(/[[:space:]]+#.*$/, "", bq)
      if (n > n0 && bq ~ /^[|>][-+0-9]*$/) { skip = n0; next }
      # The value half of an explicit key (`: |`), or an indicator alone on the line after
      # an empty `key:`: the body is text, never keys.
      if (bq ~ /^:[[:space:]]+/) { eb = bq; sub(/^:[[:space:]]+/, "", eb); eb = props(eb); if (eb ~ /^[|>][-+0-9]*$/) { skip = n0; next }
        if (eb ~ /^["\047]/ && !qclose(substr(eb, 2), substr(eb, 1, 1))) { inq = substr(eb, 1, 1); next } }
      if (n == n0 && bq ~ /^[|>][-+0-9]*$/ && (top == 0 || ind[top] < n)) { skip = (top > 0) ? ind[top] : 0; next }
      if (c0 == "{" || c0 == "[") { fq = ""; fpl = 0; d = depth(bp); if (d > 0) flow = d; else fq = ""; next }
      if ((c0 == "\047" || c0 == "\"") && !qclose(substr(bp, 2), c0)) { inq = c0; next }
      if (!(match(bp, /^"([^"\\]|\\.)*"[[:space:]]*:([[:space:]]|$)/) || match(bp, /^\047([^\047]|\047\047)*\047[[:space:]]*:([[:space:]]|$)/) || match(bp, /^(<<|[A-Za-z_][A-Za-z0-9_.-]*)[[:space:]]*:([[:space:]]|$)/))) next
      kl = RLENGTH
      key = substr(bp, 1, kl); sub(/[[:space:]]*:[[:space:]]*$/, "", key)
      if (substr(key, 1, 1) == "\"") key = unesc(substr(key, 2, length(key) - 2))
      else if (substr(key, 1, 1) == "\047") { key = substr(key, 2, length(key) - 2); gsub(/\047\047/, "\047", key) }
      rest = substr(bp, kl + 1); sub(/^[[:space:]]+/, "", rest); rest = props(rest)
      # A key that opens a sequence item (`- key:`) lives under that item: the item gets its
      # own path component `[i]` (its position among the items of that sequence), so two
      # sequence elements are never the same place.
      if (n > n0) {
        while (top > 0 && ind[top] >= n0) top--
        cpb = ""; for (kk = 1; kk <= top; kk++) cpb = cpb "." knm[kk]
        top++; ind[top] = n0; knm[top] = "[" (++seqc[cpb "|" n0]) "]"
      }
      while (top > 0 && ind[top] >= n) top--
      parent = (top > 0) ? knm[top] : ""
      inmx = 0; for (k = 1; k <= top; k++) if (knm[k] == "matrix" && k > 1 && knm[k - 1] == "strategy") inmx = 1
      top++; ind[top] = n; knm[top] = key
      cp = ""; for (kk = 1; kk < top; kk++) cp = cp "." knm[kk]
      tracked = (key ~ ("^(" names ")$") && parent == "env" && !inmx)
      # An env map supplied by an alias (`env: *pins`, or `<<: *pins` inside `env:`) is not
      # resolved: say so, never silently skip a map that may hold a pin.
      if (!inmx && (key == "env" || (key == "<<" && parent == "env")) && (rest ~ /^\*[^[:space:]]+/ || (key == "<<" && rest ~ /^[\[\{]/)))
        outr(sprintf("ENV-PIN-UNJUDGED\t(alias env) L%d an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed", NR), "(alias env)")
      if (rest ~ /^[\{\[]/) {
        if (tracked) outr(sprintf("ENV-PIN-UNJUDGED\t%s L%d value is a flow collection; not judged", key, NR), "(flow) " rest)
        fq = ""; fpl = 0; d = depth(rest); if (d > 0) flow = d; else fq = ""
        next
      }
      r2 = rest; sub(/[[:space:]]+#.*$/, "", r2)
      if (r2 ~ /^[|>][-+0-9]*$/) {
        if (tracked) { capk = sprintf("ENV-PIN-UNJUDGED\t%s L%d value is a block scalar; not judged", key, NR); capv = "(block)"; capcp = cp }
        skip = n; next
      }
      c = substr(rest, 1, 1)
      if ((c == "\047" || c == "\"") && !qclose(substr(rest, 2), c)) {
        inq = c
        if (tracked) { capk = sprintf("ENV-PIN-UNJUDGED\t%s L%d value is a multi-line quoted scalar; not judged", key, NR); capv = "(multiline) " rest; capcp = cp }
        next
      }
      if (r2 != "" && c != "\047" && c != "\"") pc = n
      if (!tracked) next
      val = rest; bad = 0
      if (c == "\047" || c == "\"") {
        q = qend(val)
        if (q == 0) bad = 1
        else {
          tail = substr(val, q + 1); val = substr(val, 2, q - 2)
          if (c == "\"") val = unesc(val)
          if (c == "\047") gsub(/\047\047/, "\047", val)
          if (tail !~ /^[[:space:]]*(#.*)?$/) bad = 1
        }
      } else {
        sub(/[[:space:]]+#.*$/, "", val); sub(/[[:space:]]+$/, "", val)
        if (val ~ /^#/) val = ""
      }
      # The value as compared across a refresh: a backslash in a single-quoted or plain scalar is
      # literal, so it is written as the escape \x5c, exactly as a decoded one in a double-quoted
      # scalar is; the two styles can then never produce the same text for different values.
      fvv = val; if (c != "\"") gsub(/\\/, "\\x5c", fvv); gsub(/\t/, "\\x09", fvv)
      low = tolower(val)
      if (!bad && length(low) == 40 && low ~ /^[0-9a-f]+$/) {
        if (low == tgt) row = sprintf("ENV-PIN-FRESH\t%s L%d %s", key, NR, substr(low, 1, 8))
        else row = sprintf("ENV-PIN-BEHIND\t%s L%d %s (target %s); read-only: never re-pointed here", key, NR, substr(low, 1, 8), substr(tgt, 1, 8))
        if (c == "\047" || c == "\"") outr(row, low)
        else { pend = row; pv = low; pcp = cp; pn = n; pcont = sprintf("ENV-PIN-UNJUDGED\t%s L%d value continues on the next line (a folded plain scalar); not judged", key, NR) }
      } else if (!bad && val ~ /\$\{\{/) {
        outr(sprintf("ENV-PIN-DYNAMIC\t%s L%d is an expression; not judged", key, NR), fvv)
      } else if (val == "" && !bad && c != "\047" && c != "\"") {
        # An empty value may be completed by an indented node on the next line: hold the row.
        pend = sprintf("ENV-PIN-UNJUDGED\t%s L%d value is not a 40-hex commit: (empty)", key, NR); pv = ""; pcp = cp; pn = n
        pcont = sprintf("ENV-PIN-UNJUDGED\t%s L%d value is on the next line (an indented node); not judged", key, NR)
      } else {
        gsub(/[\t]/, " ", val)
        outr(sprintf("ENV-PIN-UNJUDGED\t%s L%d value is not a 40-hex commit: %s", key, NR, (val == "" ? "(empty)" : substr(val, 1, 24))), fvv)
      }
    }
    END { capflush(); if (pend != "") flushp(pend) }
  ' "$1"
}

# env_pin_values <file> <target_sha> — the tracked assignments as sorted
# `NAME<TAB>STATUS<TAB>PATH<US>VALUE` lines, sorted (line numbers dropped, nothing
# abbreviated, the mapping path of each assignment kept), so two copies of a workflow can
# be compared for what each job pins: exchanging two values between jobs is a change, while
# merely reordering the jobs is not (each record carries its own path).
# env_pin_brief shortens such lines for the report only.
env_pin_values() {
  env_pin_rows "$1" "$2" full | awk -F'\t' '{
    split($2, a, " "); st = $1; sub(/^ENV-PIN-/, "", st)
    printf "%s\t%s\t%s\n", a[1], st, $3
  }' | LC_ALL=C sort
}
env_pin_brief() {
  awk -F'\t' 'NF == 0 { next } {
    split($3, z, "\034"); v = z[2]
    if (v ~ /^[0-9a-fA-F]+$/ && length(v) == 40) v = substr(v, 1, 12)
    else v = "[value not shown]"
    printf "%s %s %s;", $1, $2, v
  }'
}

# health_summary <runs.json> — one TAB-separated line per workflow file seen in a
# `actions/runs` response, newest run first within the file (empty fields are `-`,
# never empty, so `read` cannot collapse them):
#   file total nstart start_id start_at start_sha nzs fail_id fail_at fail_sha fail_zs last
# total = completed runs of the file in the window; nstart = those with conclusion
# startup_failure (start_* = the latest); nzs = failures whose name equals the path
# (the unplannable-run shape); fail_* = the latest conclusion `failure`; fail_zs = 1
# when that run has the unplannable shape; last = the latest run's conclusion.
# Only the `path` suffix after `@` (a ref) is dropped when comparing name to path. A
# run with no path is kept under the file name `(unknown workflow)` (never dropped), and
# is never given the unplannable shape. Runs of one file are ordered by created_at then
# id, so runs created in the same second still pick the newest.
health_summary() {
  jq -r '
    def d: if . == null or . == "" then "-" else . end;
    def base: ((.path // "") | sub("@.*$"; "") | sub("^.*/"; "")) | if . == "" then "(unknown workflow)" else . end;
    def full: (.path // "") | sub("@.*$"; "");
    [.workflow_runs[]? | select(.status == "completed") | . + {f: base}]
    | group_by(.f)[]
    | (sort_by([.created_at, .id]) | reverse) as $r
    | ($r | map(select(.conclusion == "startup_failure"))) as $s
    | ($r | map(select(.conclusion == "failure"))) as $fl
    | ($fl | map(select(full != "" and (.name // "") == full))) as $z
    | [ $r[0].f, ($r | length), ($s | length), ($s[0].id | d), ($s[0].created_at | d),
        (($s[0].head_sha // "")[0:8] | d), ($z | length), ($fl[0].id | d),
        ($fl[0].created_at | d), (($fl[0].head_sha // "")[0:8] | d),
        (if ($fl[0] != null and ($fl[0] | full) != "" and (($fl[0].name // "") == ($fl[0] | full))) then 1 else 0 end),
        ($r[0].conclusion | d) ] | @tsv
  ' "$1"
}

# lock_owner_state <actions.lock> — echo ONE line `OWNER-ID-STALE<TAB>DETAIL` when a
# record keyed `<owner>/standards@<ref>` carries owner_id STALE_OWNER_ID, else
# nothing. Only standards records are judged: another action's owner_id may
# legitimately be the same account's (hyperpolymath/cicd-suite, say).
lock_owner_state() {
  awk -v old="$STALE_OWNER_ID" '
    /^    [\047"][^\047"]+[\047"]:[ \t]*$/ {
      k = $0; sub(/^    [\047"]/, "", k); sub(/[\047"]:[ \t]*$/, "", k); cur = k; next
    }
    /^    [^ ]/ { cur = "" }
    $1 == "owner_id:" && cur != "" && $2 == old {
      n = split(cur, a, "@")
      if (n == 2 && tolower(a[1]) ~ /^(hyperpolymath|metadatastician)\/standards$/) {
        recs = recs (recs == "" ? "" : " ") a[1] "@" substr(a[2], 1, 8); cnt++
      }
    }
    END { if (cnt > 0) printf "OWNER-ID-STALE\t%d standards record(s) carry owner_id %s: %s\n", cnt, old, recs }
  ' "$1"
}

# --- proven content refresh (pure; --fix-content) -----------------------------

# A line that marks the next line as local (outside the stamp's hash).
MARKER_ERE='^[[:space:]]*# proven-cicd:local-next[[:space:]]*$'

# The SPDX line that heads a stamped copy in the current layout.
SPDX_ERE='^# SPDX-License-Identifier: [^[:space:]].*$'

# stamp_line_of <file> — the line that carries the proven-cicd stamp, found as
# proven-cicd-and-workflows scripts/proven-stamp.sh finds it: 2 when line 1 is
# an SPDX line and line 2 starts `# proven-cicd:` (the layout since proven-cicd
# #116, which keeps `head -1` the SPDX line for consumer linters), 1 when line 1
# starts it (the legacy layout), 0 for neither.
stamp_line_of() {
  local l1 l2
  l1=$(sed -n 1p "$1" 2>/dev/null) || { echo 0; return 0; }
  case "$l1" in "# proven-cicd:"*) echo 1; return 0 ;; esac
  l2=$(sed -n 2p "$1" 2>/dev/null)
  if [[ $l1 =~ $SPDX_ERE ]]; then
    case "$l2" in "# proven-cicd:"*) echo 2; return 0 ;; esac
  fi
  echo 0
}

# stamp_text <file> — the stamp line itself (see stamp_line_of), or nothing.
stamp_text() {
  local sl; sl=$(stamp_line_of "$1")
  if [ "$sl" -gt 0 ]; then sed -n "${sl}p" "$1"; fi
}

# stamp_region_sha <file> — sha256 of the stamp's hashed region, exactly as
# proven-cicd-and-workflows scripts/proven-stamp.sh computes it: every line
# except the stamp line (line 2, or line 1 in the legacy layout) and each line
# directly after a local-next marker.
stamp_region_sha() {
  awk -v sl="$(stamp_line_of "$1")" 'NR == sl { next }
       skip { skip = 0; next }
       /^[[:space:]]*# proven-cicd:local-next[[:space:]]*$/ { print; skip = 1; next }
       { print }' "$1" | sha256sum | cut -d' ' -f1
}

# template_ok <template> <artifact> <version> — true when the template's stamp
# line (stamp_line_of) is `<artifact>@<version> sha256:<h>` and its hashed
# region hashes to <h>. Echoes the reason when it is not.
template_ok() {
  local t="$1" a="$2" v="$3" first want
  [ -r "$t" ] || { echo "template unreadable"; return 1; }
  first=$(stamp_text "$t")
  [[ $first =~ $STAMP_RE ]] || { echo "template has no valid stamp line"; return 1; }
  [ "${BASH_REMATCH[1]}" = "$a" ] && [ "${BASH_REMATCH[2]}.${BASH_REMATCH[3]}.${BASH_REMATCH[4]}" = "$v" ] ||
    { echo "template is ${BASH_REMATCH[1]}@${BASH_REMATCH[2]}.${BASH_REMATCH[3]}.${BASH_REMATCH[4]}, manifest says $a@$v"; return 1; }
  want=${first##*sha256:}
  [ "$(stamp_region_sha "$t")" = "$want" ] || { echo "template body does not match its own stamp"; return 1; }
}

# refresh_body <copy> <template> <proven_sha> <out> — write to <out> the
# template with the copy's local lines carried over, one for one, in marker
# order: those are the values that legitimately differ per repository (for
# example a third-party `uses:` SHA that Dependabot moved). The one exception is
# the suite pin `PROVEN_SHA:`, which moves to <proven_sha>, the commit whose
# manifest and template are being installed. Refuses (exit 1, reason on stdout)
# when the copy and the template have different numbers of markers, or when a
# local line does not name the same key as the template's line (`uses: owner/x`
# against `uses: owner/x`, `PROVEN_SHA:` against `PROVEN_SHA:`). On success the
# result's hashed region is the template's, byte for byte, and its stamp line
# is the template's; both are checked, not assumed. (The region check cannot
# fire while the merge copies every hashed line from the template verbatim;
# a mutant that removes it survives the suite for that reason. It stays as the
# assertion a future edit to the merge must still satisfy.)
refresh_body() {
  local copy="$1" tpl="$2" sha="$3" out="$4" cm tm why
  cm=$(grep -cE "$MARKER_ERE" "$copy" || true); tm=$(grep -cE "$MARKER_ERE" "$tpl" || true)
  [ "$cm" = "$tm" ] || { echo "local-region markers differ: copy has $cm, template has $tm"; return 1; }
  if ! why=$(awk -v sha="$sha" '
      function key(s,   k) { k = s; if (match(k, /@/)) k = substr(k, 1, RSTART - 1); else if (match(k, /:/)) k = substr(k, 1, RSTART); sub(/[[:space:]]+$/, "", k); return k }
      NR == FNR { if (take) { loc[++n] = $0; take = 0; next }
                  if ($0 ~ /^[[:space:]]*# proven-cicd:local-next[[:space:]]*$/) take = 1
                  next }
      take { i++; take = 0
             if (key(loc[i]) != key($0)) { print "local line " i " is \"" key(loc[i]) "\", the template has \"" key($0) "\"" > "/dev/stderr"; bad = 1; exit 1 }
             if ($0 ~ /^[[:space:]]*PROVEN_SHA: "/) { t = $0; sub(/"[^"]*"/, "\"" sha "\"", t); print t } else print loc[i]
             next }
      /^[[:space:]]*# proven-cicd:local-next[[:space:]]*$/ { take = 1 }
      { print }' "$copy" "$tpl" 2>&1 >"$out"); then
    echo "${why:-could not merge the local lines}"; return 1
  fi
  { [ "$(stamp_line_of "$out")" = "$(stamp_line_of "$tpl")" ] && [ "$(stamp_text "$out")" = "$(stamp_text "$tpl")" ]; } || { echo "refreshed stamp line differs from the template's"; return 1; }
  [ "$(stamp_region_sha "$out")" = "$(stamp_region_sha "$tpl")" ] || { echo "refreshed body differs from the template's"; return 1; }
}

# uses_set <file> — the sorted, distinct `uses:` references in a workflow.
uses_set() {
  grep -oE "uses:[[:space:]]*['\"]?[^[:space:]'\"#]+" "$1" 2>/dev/null \
    | sed -E "s/uses:[[:space:]]*['\"]?//" | LC_ALL=C sort -u
}

# refresh_copy <repo-dir> <workflow> — --fix-content's step for one
# BEHIND-CONTENT copy. Echo ONE line `CONTENT-REFRESHED<TAB>detail` after
# rewriting the copy in place, or `CONTENT-REFRESH-REFUSED<TAB>why` leaving it
# untouched. The template is read once per run from PROVEN_REPO at PROVEN_SHA,
# at the path the manifest names (manifest_tsv admits only templates/*.yml).
refresh_copy() {
  local rdir="$1" wf="$2" first artifact have want tpl_path tpl out why
  refused() { printf 'CONTENT-REFRESH-REFUSED\t%s\n' "$1"; }
  first=$(stamp_text "$wf")
  [[ $first =~ $STAMP_RE ]] || { refused "no valid stamp line"; return 0; }
  artifact="${BASH_REMATCH[1]}"; have="${BASH_REMATCH[2]}.${BASH_REMATCH[3]}.${BASH_REMATCH[4]}"
  IFS=$'\t' read -r _ want tpl_path < <(awk -F'\t' -v a="$artifact" '$1 == a { print; exit }' "$PROVEN_MANIFEST")
  [ -n "${tpl_path:-}" ] || { refused "the manifest does not list $artifact"; return 0; }
  tpl="${WORKDIR}/proven-templates/$(basename "$tpl_path")"
  if [ ! -s "$tpl" ]; then
    mkdir -p "${WORKDIR}/proven-templates"
    if ! gh api "repos/${PROVEN_REPO}/contents/${tpl_path}?ref=${PROVEN_SHA}" \
           -H 'Accept: application/vnd.github.raw' > "$tpl.part" 2>/dev/null; then
      rm -f "$tpl.part"; refused "${tpl_path} unreadable at ${PROVEN_REPO}@${PROVEN_SHA}"; return 0
    fi
    mv "$tpl.part" "$tpl"
  fi
  why=$(template_ok "$tpl" "$artifact" "$want") || { refused "${tpl_path}: $why"; return 0; }
  out=$(mktemp)
  if ! why=$(refresh_body "$wf" "$tpl" "$PROVEN_SHA" "$out"); then rm -f "$out"; refused "$why"; return 0; fi
  # Content mode never relocks: a refresh that changes the `uses:` set of a
  # repository that carries actions.lock would start with a lock that no longer
  # matches, so it is left for the pin mode (or a human) to land with a relock.
  if [ -f "$rdir/actions.lock" ] && [ "$(uses_set "$wf")" != "$(uses_set "$out")" ]; then
    rm -f "$out"; refused "the refresh changes the uses: set and the repository carries actions.lock; content mode never relocks"; return 0
  fi
  mv "$out" "$wf"
  printf 'CONTENT-REFRESHED\t%s@%s -> %s\n' "$artifact" "$have" "$want"
}

# needs_rewrite <classification> — true when fix mode must re-point the file's
# pins: some pin is BEHIND the target, or still under the former owner (MOVED).
needs_rewrite() {
  case ",$1," in *,BEHIND,*|*,MOVED,*) return 0 ;; esac
  return 1
}

# rewrite_pins <file> <target_sha> — re-point every standards SHA pin, in place,
# under the canonical owner. Only a standards reusable path and the SHA after
# its `@` are touched. Idempotent.
rewrite_pins() {
  local f="$1" target="$2"
  sed -E -i "s#(hyperpolymath|metadatastician)/standards/(\.github/workflows/[A-Za-z0-9._-]+\.ya?ml@)[0-9a-fA-F]{7,40}#${STANDARDS_REPO}/\2${target}#g" "$f"
}

# rewrite_illegal <file> <target_sha> — turn an unparseable relative ref into a
# legal cross-repo pin. `../../.github/workflows/X.yml` was always MEANT to be
# the standards copy: RSR templates seeded it, and a relative `uses:` to a
# reusable workflow has no legal meaning in GitHub Actions at all (only
# `./.github/workflows/x.yml` and `owner/repo/...@ref` parse).
rewrite_illegal() {
  local f="$1" target="$2"
  sed -E -i \
    "s#(uses:[[:space:]]*)['\"]?(\.\./)+\.github/workflows/([A-Za-z0-9._-]+\.ya?ml)['\"]?#\1${STANDARDS_REPO}/.github/workflows/\3@${target}#g" \
    "$f"
  # A `$/` line in a file `gh actions-lock` manages is legal (see illegal_uses),
  # so the repair leaves it alone.
  if ! actions_lock_managed "$f"; then
    sed -E -i \
      "s#(uses:[[:space:]]*)['\"]?\\\$/\.github/workflows/([A-Za-z0-9._-]+\.ya?ml)['\"]?#\1${STANDARDS_REPO}/.github/workflows/\2@${target}#g" \
      "$f"
  fi
}

# squabbler_state <dir> <target_sha> <repair_illegal 0|1>, PRESENT, MISSING,
# or DEFERRED:<class,...>. Pure: reads the workflow files in <dir> only. Read
# after this run's rewrite, BEHIND and MOVED are gone; in audit mode they are
# still there but the same fix run would clear them, so they do not defer.
squabbler_state() {
  local dir="$1" t="$2" repair="$3" f cls blockers="" body
  shopt -s nullglob
  for f in "$dir"/*.yml "$dir"/*.yaml; do
    # PRESENT only when a non-comment line runs the gate: a `uses:` of
    # cicd-squabbler (reusable or action), `squabble chains`, or the template's
    # local action (.github/actions/squabble/). A file name or a comment that
    # mentions the squabbler is not a gate.
    # Inline comments are stripped first, and `squabble chains` or the local
    # action count only in command position (start of a run: value or after
    # ; && ||), so `echo "squabble chains"` is not a gate either.
    # One sed drops comment lines and strips inline comments; its output is
    # captured, then matched, because a pipe into grep -q let the writer die
    # of SIGPIPE on a large file (status 141) and a present gate read MISSING.
    body=$(sed -E -e '/^[[:space:]]*#/d' -e 's/[[:space:]]+#.*$//' "$f")
    if grep -qiE "^[[:space:]]*(-[[:space:]]+)?[\"']?uses[\"']?[[:space:]]*:[[:space:]]*[\"']?([^[:space:]]*cicd-squabbler|\./\.github/actions/squabble)|(^[[:space:]]*(-[[:space:]]+)?(run[[:space:]]*:[[:space:]]*)?|[;&|][[:space:]]*)(bash[[:space:]]+|sh[[:space:]]+)?(\./)?(squabble[[:space:]]+chains|\.github/actions/squabble/)" <<<"$body"; then
      shopt -u nullglob; echo PRESENT; return 0
    fi
    for cls in $(classify_file "$f" "$t"); do
      case "$cls" in
        TRACKING) blockers="${blockers},TRACKING" ;;
        ILLEGAL) [ "$repair" -eq 1 ] || blockers="${blockers},ILLEGAL" ;;
      esac
    done
  done
  shopt -u nullglob
  if [ -n "$blockers" ]; then
    echo "DEFERRED:$(printf '%s' "${blockers#,}" | tr ',' '\n' | sort -u | paste -sd, -)"
  else
    echo MISSING
  fi
}

# write_squabbler_caller <file> <target_sha>, the estate caller of the CICD
# Squabbler gate, pinned like every other standards reusable. Mirrors
# standards' own cicd-squabbler.yml (grants, the one optional credential,
# never `secrets: inherit`) minus its weekly schedule: hundreds of callers on
# one cron would all start in the same minute.
write_squabbler_caller() {
  cat > "$1" <<EOF
# SPDX-License-Identifier: MPL-2.0
# CICD Squabbler gate (doctrine 5: squabble, don't bypass). Added by the
# standards pin applier (scripts/apply-workflow-pins-remote.sh
# --ensure-squabbler); the applier keeps this pin current. \`chains\` blocks a
# dependency cycle or a dead upstream; \`fight\` reports and runs only with
# the optional Administration-read credential.
name: CICD Squabbler

on:
  pull_request:
  push:
    branches: [main, master]
  workflow_dispatch:

concurrency:
  group: \${{ github.workflow }}-\${{ github.ref }}
  cancel-in-progress: true

permissions:
  contents: read

jobs:
  squabble:
    permissions:
      contents: read
      pull-requests: read
      attestations: read
    uses: ${STANDARDS_REPO}/.github/workflows/cicd-squabbler-reusable.yml@$2
    with:
      pr-number: \${{ github.event.pull_request.number && format('{0}', github.event.pull_request.number) || '' }}
    secrets:
      ADMINISTRATION_READ_TOKEN: \${{ secrets.HYPATIA_SCAN_PAT }}
EOF
}

# ---------------------------------------------------------------------------
# SELF-TEST of the pure core. Runs offline. `--self-test` exits after this.
# These are the KNOWN-ANSWER CONTROLS: if any fails, every census this script
# could produce is untrustworthy, so it refuses to produce one.
# ---------------------------------------------------------------------------
self_test() {
  local d rc=0 t="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  d=$(mktemp -d)

  printf 'jobs:\n  a:\n    uses: metadatastician/standards/.github/workflows/x.yml@%s\n' "$t" > "$d/fresh.yml"
  printf 'jobs:\n  a:\n    uses: metadatastician/standards/.github/workflows/x.yml@%s\n' "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" > "$d/behind.yml"
  printf 'jobs:\n  a:\n    uses: ../../.github/workflows/x.yml\n' > "$d/illegal.yml"
  # Owner ruling 2026-11-14: `./` local actions are never ILLEGAL; `$/` is legal in a
  # file `gh actions-lock` manages and ILLEGAL elsewhere; `../` is ILLEGAL even in a
  # managed file.
  printf 'jobs:\n  a:\n    uses: ./.github/workflows/local.yml\n  b:\n    steps:\n      - name: l\n        uses: ./.github/actions/local\n' > "$d/dot-local.yml"
  printf '# This workflow is managed by gh actions-lock.\njobs:\n  a:\n    steps:\n      - name: m\n        uses: "$/actions/manifest-check"\n' > "$d/dollar-managed.yml"
  printf 'jobs:\n  a:\n    steps:\n      - name: m\n        uses: "$/actions/manifest-check"\n' > "$d/dollar-unmanaged.yml"
  printf '# This workflow is managed by gh actions-lock.\njobs:\n  a:\n    uses: ../../.github/workflows/x.yml\n' > "$d/dollar-managed-parent.yml"
  printf 'jobs:\n  a:\n    uses: metadatastician/standards/.github/workflows/x.yml@main\n' > "$d/tracking.yml"
  printf 'jobs:\n  a:\n    runs-on: ubuntu-latest\n' > "$d/none.yml"
  printf 'jobs:\n  a:\n    uses: metadatastician/standards/.github/workflows/x.yml@%s\n' "${t:0:7}" > "$d/short.yml"
  # Former-owner pins: dead as job-level `uses:` even at the target SHA.
  printf 'jobs:\n  a:\n    uses: hyperpolymath/standards/.github/workflows/x.yml@%s\n' "$t" > "$d/moved-fresh.yml"
  printf 'jobs:\n  a:\n    uses: hyperpolymath/standards/.github/workflows/x.yml@%s\n' "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" > "$d/moved-behind.yml"
  printf 'jobs:\n  a:\n    uses: hyperpolymath/standards/.github/workflows/x.yml@main\n' > "$d/moved-tracking.yml"
  # An unrelated repository that merely ends in /standards is not a standards pin.
  printf 'jobs:\n  a:\n    uses: someone/standards/.github/workflows/x.yml@%s\n' "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" > "$d/other-owner.yml"

  check() {
    local file="$1" want="$2" got
    got=$(classify_file "$d/$file" "$t" | sort | tr '\n' ',' )
    if [ "$got" = "$want" ]; then
      echo "  PASS $file -> $got"
    else
      echo "  FAIL $file -> got '$got' want '$want'" >&2; rc=1
    fi
  }
  echo "control: classify_file"
  check fresh.yml    "FRESH,"
  check behind.yml   "BEHIND,"
  check illegal.yml  "ILLEGAL,"
  check dot-local.yml             "NONE,"
  check dollar-managed.yml        "NONE,"
  check dollar-unmanaged.yml      "ILLEGAL,"
  check dollar-managed-parent.yml "ILLEGAL,"
  check tracking.yml "TRACKING,"
  check none.yml     "NONE,"
  # A short pin that PREFIXES the target is FRESH, not BEHIND. Without this the
  # applier rewrites the same file every run and never converges.
  check short.yml    "FRESH,"
  # A former-owner pin needs a rewrite even when its SHA is the target.
  check moved-fresh.yml    "FRESH,MOVED,"
  check moved-behind.yml   "BEHIND,MOVED,"
  # Tracking refs are reported, never rewritten, under either owner.
  check moved-tracking.yml "TRACKING,"
  check other-owner.yml    "NONE,"

  echo "control: needs_rewrite decides fix mode"
  local cls want_rw got_rw ok_rw=1
  for cls in "FRESH:no" "BEHIND:yes" "FRESH,MOVED:yes" "BEHIND,MOVED:yes" \
             "TRACKING:no" "ILLEGAL:no" "NONE:no" "BEHIND,DEAD-REF:yes"; do
    want_rw="${cls##*:}"; cls="${cls%:*}"
    if needs_rewrite "$cls"; then got_rw=yes; else got_rw=no; fi
    [ "$got_rw" = "$want_rw" ] || { echo "  FAIL needs_rewrite '$cls' -> $got_rw, want $want_rw" >&2; ok_rw=0; rc=1; }
  done
  [ "$ok_rw" -eq 1 ] && echo "  PASS rewrite for BEHIND or MOVED only"

  echo "control: rewrite_pins moves the owner and is then FRESH"
  rewrite_pins "$d/moved-fresh.yml" "$t"
  rewrite_pins "$d/moved-behind.yml" "$t"
  if grep -q "uses: metadatastician/standards/.github/workflows/x.yml@$t" "$d/moved-fresh.yml" \
     && grep -q "uses: metadatastician/standards/.github/workflows/x.yml@$t" "$d/moved-behind.yml" \
     && ! grep -q "hyperpolymath/" "$d/moved-fresh.yml" "$d/moved-behind.yml" \
     && [ "$(classify_file "$d/moved-behind.yml" "$t" | sort | tr '\n' ',')" = "FRESH," ]; then
    echo "  PASS former-owner pins moved to the canonical owner at the target"
  else
    echo "  FAIL owner move: $(cat "$d/moved-fresh.yml" "$d/moved-behind.yml")" >&2; rc=1
  fi

  echo "control: rewrite_pins is idempotent"
  rewrite_pins "$d/behind.yml" "$t"
  local after1 after2
  after1=$(cat "$d/behind.yml")
  rewrite_pins "$d/behind.yml" "$t"
  after2=$(cat "$d/behind.yml")
  if [ "$after1" = "$after2" ] && grep -q "@$t" "$d/behind.yml"; then
    echo "  PASS rewrite is idempotent and hit the target"
  else
    echo "  FAIL rewrite not idempotent" >&2; rc=1
  fi

  # A rewrite anchored on the SHA rather than on the standards reusable PATH
  # silently re-points every THIRD-PARTY action pin in the file as well. Nothing
  # else in this suite would notice: such a rewrite is still idempotent and the
  # file still contains the target SHA, so both other controls stay green.
  echo "control: rewrite_pins does not touch third-party pins"
  {
    echo 'jobs:'
    echo '  a:'
    echo '    steps:'
    echo '      - uses: actions/checkout@cccccccccccccccccccccccccccccccccccccccc'
    echo '    uses: hyperpolymath/standards/.github/workflows/x.yml@dddddddddddddddddddddddddddddddddddddddd'
  } > "$d/mixed.yml"
  rewrite_pins "$d/mixed.yml" "$t"
  if grep -q 'actions/checkout@cccccccccccccccccccccccccccccccccccccccc' "$d/mixed.yml" \
     && grep -q "standards/.github/workflows/x.yml@$t" "$d/mixed.yml"; then
    echo "  PASS third-party pin untouched, standards pin re-pointed"
  else
    echo "  FAIL rewrite overreached onto a third-party pin:" >&2
    sed 's/^/      /' "$d/mixed.yml" >&2; rc=1
  fi

  # #792: the two pin-census defects. A third-party `uses:` ahead of the
  # reusable must not be read as the pin, and the SHA carries no trailing comment.
  printf 'jobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v7\n  b:\n    uses: metadatastician/standards/.github/workflows/x.yml@%s # main\n' \
    "cccccccccccccccccccccccccccccccccccccccc" "$t" > "$d/census.yml"
  if [ "$(pin_shas "$d/census.yml")" = "$t" ]; then
    echo "  PASS pin read is the reusable's SHA alone, without its comment"
  else
    echo "  FAIL pin_shas read: $(pin_shas "$d/census.yml")" >&2; rc=1
  fi

  # The mutation input must be an OBJECT: a JSON-encoded string is rejected by
  # GitHub, and that defect made every --fix run fail until 2026-10-02.
  echo "control: commit_payload sends input as an object"
  local payload
  payload=$(commit_payload "o/r" "$t" 'head "q"' $'line1\nline2' "$d" fresh.yml)
  if printf '%s' "$payload" | jq -e --arg t "$t" '
       (.variables.input | type == "object")
       and .variables.input.expectedHeadOid == $t
       and .variables.input.message.headline == "head \"q\""
       and .variables.input.message.body == "line1\nline2"
       and (.variables.input.fileChanges.additions
            | length == 1 and .[0].path == ".github/workflows/fresh.yml")' >/dev/null \
     && [ "$(printf '%s' "$payload" | jq -r '.variables.input.fileChanges.additions[0].contents' | base64 -d)" = "$(cat "$d/fresh.yml")" ]; then
    echo "  PASS payload is an object with exact headline, body and contents"
  else
    echo "  FAIL commit_payload produced: $payload" >&2; rc=1
  fi

  echo "control: rewrite_illegal produces a LEGAL ref"
  rewrite_illegal "$d/illegal.yml" "$t"
  if grep -qE "uses: $PIN_RE" "$d/illegal.yml" && ! grep -qE "$ILLEGAL_RE" "$d/illegal.yml"; then
    echo "  PASS illegal ref became a legal pin"
  else
    echo "  FAIL illegal repair did not yield a legal pin: $(cat "$d/illegal.yml")" >&2; rc=1
  fi
  # The repair leaves a managed file's legal `$/` line alone, and still repairs an
  # unmanaged `$/.github/workflows/` reference.
  printf '# This workflow is managed by gh actions-lock.\njobs:\n  a:\n    uses: $/.github/workflows/x.yml\n' > "$d/dollar-managed-wf.yml"
  cp "$d/dollar-managed-wf.yml" "$d/dollar-managed-wf.before"
  rewrite_illegal "$d/dollar-managed-wf.yml" "$t"
  if cmp -s "$d/dollar-managed-wf.yml" "$d/dollar-managed-wf.before"; then
    echo "  PASS repair leaves a managed file's legal \$/ line untouched"
  else
    echo "  FAIL repair rewrote a managed file's legal \$/ line: $(cat "$d/dollar-managed-wf.yml")" >&2; rc=1
  fi
  printf 'jobs:\n  a:\n    uses: $/.github/workflows/x.yml\n' > "$d/dollar-unmanaged-wf.yml"
  rewrite_illegal "$d/dollar-unmanaged-wf.yml" "$t"
  if grep -qE "uses: $PIN_RE" "$d/dollar-unmanaged-wf.yml" && [ -z "$(illegal_uses "$d/dollar-unmanaged-wf.yml" | tr -d '\n')" ]; then
    echo "  PASS repair still turns an unmanaged \$/ reusable reference into a legal pin"
  else
    echo "  FAIL repair did not fix an unmanaged \$/ reference: $(cat "$d/dollar-unmanaged-wf.yml")" >&2; rc=1
  fi

  # The relock is what keeps a fix-mode PR from desyncing actions.lock; a
  # missing relock must stop the run, not silently land pins without locks.
  # Its own known-answer suite is scripts/tests/relock-standards-pin-test.sh.
  echo "control: squabbler_state and write_squabbler_caller"
  local sq ok_sq=1; mkdir -p "$d/sq"
  cp "$d/fresh.yml" "$d/sq/"; cp "$d/behind.yml" "$d/sq/"; cp "$d/moved-fresh.yml" "$d/sq/"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = MISSING ] || { echo "  FAIL BEHIND/MOVED must not defer (one run clears them)" >&2; ok_sq=0; }
  cp "$d/tracking.yml" "$d/sq/"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = "DEFERRED:TRACKING" ] || { echo "  FAIL a TRACKING ref must defer" >&2; ok_sq=0; }
  rm "$d/sq/tracking.yml"; printf 'jobs:\n  a:\n    uses: ../../.github/workflows/x.yml\n' > "$d/sq/ill.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = "DEFERRED:ILLEGAL" ] || { echo "  FAIL an unrepaired ILLEGAL ref must defer" >&2; ok_sq=0; }
  [ "$(squabbler_state "$d/sq" "$t" 1)" = MISSING ] || { echo "  FAIL an ILLEGAL ref this run repairs must not defer" >&2; ok_sq=0; }
  rm "$d/sq/ill.yml"; printf 'name: x\njobs:\n  a:\n    steps:\n      - run: squabble chains .\n' > "$d/sq/gate.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = PRESENT ] || { echo "  FAIL an existing squabble workflow must count as PRESENT" >&2; ok_sq=0; }
  rm "$d/sq/gate.yml"; printf 'on: push\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = MISSING ] || { echo "  FAIL a squabble*.yml file that runs no gate must not count as PRESENT" >&2; ok_sq=0; }
  printf '# see cicd-squabbler and squabble chains\non: push\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = MISSING ] || { echo "  FAIL a comment naming the squabbler must not count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    steps:\n      - run: bash .github/actions/squabble/run.sh\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = PRESENT ] || { echo "  FAIL the template local squabble action must count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    steps:\n      - run: echo "squabble chains ."\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = MISSING ] || { echo "  FAIL squabble chains inside an echo argument must not count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    steps:\n      - run: echo ready # squabble chains\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = MISSING ] || { echo "  FAIL squabble chains in an inline comment must not count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    steps:\n      - run: |\n          squabble chains . --follow 1\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = PRESENT ] || { echo "  FAIL squabble chains run in a block must count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    uses: hyperpolymath/cicd-squabbler/.github/workflows/x.yml@abc\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = PRESENT ] || { echo "  FAIL a uses: of cicd-squabbler must count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    uses : hyperpolymath/cicd-squabbler/.github/workflows/x.yml@abc\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = PRESENT ] || { echo "  FAIL a uses with whitespace before the colon must count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    steps:\n      - run : squabble chains .\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = PRESENT ] || { echo "  FAIL a run with whitespace before the colon must count as PRESENT" >&2; ok_sq=0; }
  printf 'jobs:\n  s:\n    steps:\n      - run: echo "uses : org/cicd-squabbler@main"\n' > "$d/sq/squabble.yml"
  [ "$(squabbler_state "$d/sq" "$t" 0)" = MISSING ] || { echo "  FAIL an echoed uses : line inside a run: value must not count as PRESENT" >&2; ok_sq=0; }
  # A gate on the first line of a workflow above the pipe buffer is still PRESENT.
  # The test used to pipe the comment-stripped file into grep -q: grep -q exited
  # at the match, the filter still writing died of SIGPIPE, the pipeline reported
  # 141 under pipefail and a present gate read as MISSING. Five runs.
  local sqrun
  { printf 'jobs:\n  s:\n    uses: hyperpolymath/cicd-squabbler/.github/workflows/x.yml@abc\n'
    for sqrun in $(seq 1 3000); do printf '  k%d: a value line long enough to fill the pipe buffer quickly\n' "$sqrun"; done
  } > "$d/sq/squabble.yml"
  for sqrun in 1 2 3 4 5; do
    [ "$(squabbler_state "$d/sq" "$t" 0)" = PRESENT ] || { echo "  FAIL a cicd-squabbler uses: before ~200 KB of workflow must count as PRESENT (run $sqrun)" >&2; ok_sq=0; }
  done
  rm "$d/sq/squabble.yml"
  write_squabbler_caller "$d/sqc.yml" "$t"
  sq=$(classify_file "$d/sqc.yml" "$t" | sort | tr '\n' ',')
  if [ "$sq" != "FRESH," ] \
     || ! grep -qE "^    uses: ${STANDARDS_REPO}/\.github/workflows/cicd-squabbler-reusable\.yml@$t\$" "$d/sqc.yml" \
     || grep -q 'secrets: inherit' "$d/sqc.yml" || grep -q 'schedule:' "$d/sqc.yml" \
     || ! grep -qF '${{ secrets.HYPATIA_SCAN_PAT }}' "$d/sqc.yml"; then
    echo "  FAIL the squabbler caller is not a FRESH canonical pin with only the named credential:" >&2
    sed 's/^/      /' "$d/sqc.yml" >&2; ok_sq=0
  fi
  [ "$ok_sq" -eq 1 ] && echo "  PASS state is PRESENT/MISSING/DEFERRED as specified; caller is FRESH, canonical, no inherit, no cron" || rc=1

  # Proven content: the manifest is validated, and each stamped copy gets the
  # one status its version earns. 0.10.0 against 0.9.0 catches a lexical compare.
  echo "control: proven content"
  local h; h=$(printf 'c%.0s' $(seq 64))
  cat > "$d/manifest.json" <<'JSON'
{"schema":"proven-cicd/manifest/v1","artifacts":[
 {"artifact":"proven-lock-gate","version":"0.1.0","sha256":"x","template":"templates/x.yml","install_path":"p"},
 {"artifact":"wide-gate","version":"0.10.0","sha256":"x","template":"templates/x.yml","install_path":"p"}]}
JSON
  if manifest_tsv "$d/manifest.json" > "$d/manifest.tsv" \
     && [ "$(cat "$d/manifest.tsv")" = "$(printf 'proven-lock-gate\t0.1.0\ttemplates/x.yml\nwide-gate\t0.10.0\ttemplates/x.yml')" ]; then
    echo "  PASS manifest.json -> 2 artifacts"
  else
    echo "  FAIL manifest.json was not read as 2 artifacts" >&2; rc=1
  fi
  printf '{"schema":"proven-cicd/manifest/v2","artifacts":[{"artifact":"a","version":"1.0.0","template":"templates/x.yml"}]}' > "$d/bad-schema.json"
  printf '{"schema":"proven-cicd/manifest/v1","artifacts":[{"artifact":"a","version":"1.0","template":"templates/x.yml"}]}' > "$d/bad-version.json"
  printf '{"schema":"proven-cicd/manifest/v1","artifacts":[{"artifact":"a","version":"1.0.0","template":"templates/x.yml"},{"artifact":"a","version":"1.0.1","template":"templates/x.yml"}]}' > "$d/bad-dup.json"
  printf '{"schema":"proven-cicd/manifest/v1","artifacts":[]}' > "$d/bad-empty.json"
  printf 'not json' > "$d/bad-json.json"
  # 2^64 + 1: a shell integer wraps to 1, so an unbounded component compares equal.
  printf '{"schema":"proven-cicd/manifest/v1","artifacts":[{"artifact":"a","version":"18446744073709551617.0.0","template":"templates/x.yml"}]}' > "$d/bad-huge.json"
  # A template outside templates/ (or not YAML) could make --fix-content fetch
  # and install an arbitrary file of proven-cicd's, so it is not a manifest.
  printf '{"schema":"proven-cicd/manifest/v1","artifacts":[{"artifact":"a","version":"1.0.0","template":"scripts/x.sh"}]}' > "$d/bad-template.json"
  printf '{"schema":"proven-cicd/manifest/v1","artifacts":[{"artifact":"a","version":"1.0.0","template":"templates/../x.yml"}]}' > "$d/bad-traversal.json"
  printf '{"schema":"proven-cicd/manifest/v1","artifacts":[{"artifact":"a","version":"1.0.0"}]}' > "$d/bad-no-template.json"
  local bad
  for bad in bad-schema bad-version bad-dup bad-empty bad-json bad-huge bad-template bad-traversal bad-no-template; do
    if manifest_tsv "$d/$bad.json" >/dev/null; then
      echo "  FAIL $bad.json was accepted as a manifest" >&2; rc=1
    else
      echo "  PASS $bad.json refused"
    fi
  done
  printf '# proven-cicd: proven-lock-gate@0.0.9 sha256:%s\nname: g\n' "$h" > "$d/content-behind.yml"
  printf '# proven-cicd: proven-lock-gate@0.1.0 sha256:%s\nname: g\n' "$h" > "$d/content-current.yml"
  printf '# proven-cicd: proven-lock-gate@0.2.0 sha256:%s\nname: g\n' "$h" > "$d/content-ahead.yml"
  printf '# proven-cicd: wide-gate@0.9.0 sha256:%s\nname: g\n' "$h" > "$d/content-wide.yml"
  printf '# proven-cicd: other-gate@1.0.0 sha256:%s\nname: g\n' "$h" > "$d/content-unlisted.yml"
  printf '# proven-cicd: proven-lock-gate@0.1 sha256:%s\nname: g\n' "$h" > "$d/content-malformed.yml"
  printf 'name: g\n# proven-cicd: proven-lock-gate@0.0.9 sha256:%s\n' "$h" > "$d/content-not-first.yml"
  printf '# proven-cicd: proven-lock-gate@18446744073709551617.0.0 sha256:%s\nname: g\n' "$h" > "$d/content-huge.yml"
  # The current layout (proven-cicd #116): the stamp is line 2, under the SPDX line.
  printf '# SPDX-License-Identifier: MPL-2.0\n# proven-cicd: proven-lock-gate@0.0.9 sha256:%s\nname: g\n' "$h" > "$d/content-l2-behind.yml"
  printf '# SPDX-License-Identifier: MPL-2.0\n# proven-cicd: proven-lock-gate@0.1.0 sha256:%s\nname: g\n' "$h" > "$d/content-l2-current.yml"
  printf '# SPDX-License-Identifier: MPL-2.0\n# proven-cicd: proven-lock-gate@0.1 sha256:%s\nname: g\n' "$h" > "$d/content-l2-malformed.yml"
  # Line 2 is a stamp only under an SPDX line, and line 3 is never one.
  printf '# a comment\n# proven-cicd: proven-lock-gate@0.0.9 sha256:%s\nname: g\n' "$h" > "$d/content-l2-no-spdx.yml"
  printf '# SPDX-License-Identifier: MPL-2.0\nname: g\n# proven-cicd: proven-lock-gate@0.0.9 sha256:%s\n' "$h" > "$d/content-l3.yml"
  ccheck() {
    local file="$1" want="$2" got
    got=$(content_state "$d/$file" "$d/manifest.tsv" | cut -f1)
    if [ "$got" = "$want" ]; then
      echo "  PASS $file -> ${got:-(none)}"
    else
      echo "  FAIL $file -> got '$got' want '$want'" >&2; rc=1
    fi
  }
  ccheck content-behind.yml    BEHIND-CONTENT
  ccheck content-current.yml   CONTENT-CURRENT
  ccheck content-ahead.yml     CONTENT-AHEAD
  ccheck content-wide.yml      BEHIND-CONTENT
  ccheck content-unlisted.yml  CONTENT-UNLISTED
  ccheck content-malformed.yml CONTENT-MALFORMED
  # A component past nine digits would wrap in version_cmp and read CURRENT.
  ccheck content-huge.yml      CONTENT-MALFORMED
  ccheck content-l2-behind.yml    BEHIND-CONTENT
  ccheck content-l2-current.yml   CONTENT-CURRENT
  ccheck content-l2-malformed.yml CONTENT-MALFORMED
  # A stamp sits on line 1, or on line 2 under the SPDX line, and nowhere else.
  # A stamp anywhere else, or a copy header with no stamp, is said, not skipped;
  # only a pin-only workflow has no content row.
  printf '# SPDX-License-Identifier: MPL-2.0\n# Stamped copy of hyperpolymath/proven-cicd-and-workflows templates/proven-lock-gate.yml.\nname: g\n' > "$d/content-unstamped-copy.yml"
  ccheck content-not-first.yml      CONTENT-MALFORMED
  ccheck content-l2-no-spdx.yml     CONTENT-MALFORMED
  ccheck content-l3.yml             CONTENT-MALFORMED
  ccheck content-unstamped-copy.yml CONTENT-MALFORMED
  if [ "$(content_state "$d/content-l3.yml" "$d/manifest.tsv" | cut -f2)" = "stamp on line 3, not on line 2 under the SPDX line (or legacy line 1)" ]; then
    echo "  PASS content-l3.yml names the line its stamp is on"
  else
    echo "  FAIL content-l3.yml: the MALFORMED row does not name the stamp's line" >&2; rc=1
  fi
  ccheck fresh.yml                  ""

  # Content refresh: the template's body comes in whole, the copy's local lines
  # (one per local-next marker) are carried over, PROVEN_SHA moves to the
  # installed commit, and the result's stamp and hashed body are the template's.
  echo "control: proven content refresh"
  local A B C P0 P1 PN
  A=$(printf 'a%.0s' $(seq 40)); B=$(printf 'b%.0s' $(seq 40)); C=$(printf 'c%.0s' $(seq 40))
  P0=$(printf '0%.0s' $(seq 40)); P1=$(printf '1%.0s' $(seq 40)); PN=$(printf 'e%.0s' $(seq 40))
  mkstamped() { # OUT ARTIFACT VERSION BODY
    printf '%s' "$4" > "$1.body"
    printf '# proven-cicd: %s@%s sha256:%s\n' "$2" "$3" "$(stamp_region_sha "$1.body")" > "$1"
    cat "$1.body" >> "$1"; rm -f "$1.body"
  }
  local tbody cbody
  tbody=$(printf 'name: gate\nenv:\n  # proven-cicd:local-next\n  PROVEN_SHA: "%s"\njobs:\n  x:\n    steps:\n      # proven-cicd:local-next\n      - uses: actions/checkout@%s # v4\n      - run: echo new\n' "$P0" "$A")
  cbody=$(printf 'name: gate\nenv:\n  # proven-cicd:local-next\n  PROVEN_SHA: "%s"\njobs:\n  x:\n    steps:\n      # proven-cicd:local-next\n      - uses: actions/checkout@%s # v5\n      - run: echo old\n' "$P1" "$B")
  mkstamped "$d/tpl.yml" proven-lock-gate 0.2.0 "$tbody"$'\n'
  mkstamped "$d/copy.yml" proven-lock-gate 0.1.0 "$cbody"$'\n'
  local why
  if why=$(template_ok "$d/tpl.yml" proven-lock-gate 0.2.0); then echo "  PASS template_ok accepts a template that matches its stamp"
  else echo "  FAIL template_ok refused a good template: $why" >&2; rc=1; fi
  if why=$(template_ok "$d/tpl.yml" proven-lock-gate 0.3.0); then echo "  FAIL template_ok accepted a template for another version" >&2; rc=1
  else echo "  PASS template_ok refuses another version: $why"; fi
  { cat "$d/tpl.yml"; echo '      - run: injected'; } > "$d/tpl-edited.yml"
  if why=$(template_ok "$d/tpl-edited.yml" proven-lock-gate 0.2.0); then echo "  FAIL template_ok accepted an edited body" >&2; rc=1
  else echo "  PASS template_ok refuses an edited body: $why"; fi
  if why=$(refresh_body "$d/copy.yml" "$d/tpl.yml" "$PN" "$d/out.yml") \
     && grep -qxF "      - uses: actions/checkout@$B # v5" "$d/out.yml" \
     && grep -qxF "  PROVEN_SHA: \"$PN\"" "$d/out.yml" \
     && grep -qxF '      - run: echo new' "$d/out.yml" && ! grep -q 'echo old' "$d/out.yml" \
     && [ "$(stamp_text "$d/out.yml")" = "$(stamp_text "$d/tpl.yml")" ] \
     && [ "$(stamp_region_sha "$d/out.yml")" = "$(stamp_region_sha "$d/tpl.yml")" ]; then
    echo "  PASS refresh_body: template body, the copy's local uses: kept, PROVEN_SHA moved, stamp holds"
  else
    echo "  FAIL refresh_body did not produce the refreshed copy (${why:-no reason}):" >&2; sed 's/^/      /' "$d/out.yml" >&2; rc=1
  fi
  # Mutants: each must be refused, and must leave nothing it claims is good.
  rmut() { # NAME COPY
    if why=$(refresh_body "$2" "$d/tpl.yml" "$PN" "$d/mut.yml"); then
      echo "  FAIL refresh_body accepted $1" >&2; rc=1
    else
      echo "  PASS refresh_body refuses $1: $why"
    fi
  }
  sed '0,/# proven-cicd:local-next/{/# proven-cicd:local-next/d}' "$d/copy.yml" > "$d/copy-fewer.yml"
  rmut 'a copy with fewer markers' "$d/copy-fewer.yml"
  sed "s#actions/checkout@$B#evil/checkout@$C#" "$d/copy.yml" > "$d/copy-otherkey.yml"
  rmut 'a local line naming another action' "$d/copy-otherkey.yml"
  sed 's#^  PROVEN_SHA: .*#  OTHER_SHA: "x"#' "$d/copy.yml" > "$d/copy-otherenv.yml"
  rmut 'a local line naming another key' "$d/copy-otherenv.yml"
  if [ "$(uses_set "$d/out.yml")" = "actions/checkout@$B" ] && [ "$(uses_set "$d/copy.yml")" = "$(uses_set "$d/out.yml")" ]; then
    echo "  PASS uses_set: the refresh keeps the copy's uses: set"
  else
    echo "  FAIL uses_set: got '$(uses_set "$d/out.yml")'" >&2; rc=1
  fi

  # The current layout (proven-cicd #116): an SPDX line 1, the stamp on line 2,
  # and the SPDX line inside the hashed region. A template in this layout must
  # be accepted, and a legacy copy refreshes into it.
  echo "control: proven content, stamp on line 2"
  mkstamped2() { # OUT ARTIFACT VERSION BODY (the body's first line is the SPDX line)
    printf '%s' "$4" > "$1.body"
    { sed -n 1p "$1.body"
      printf '# proven-cicd: %s@%s sha256:%s\n' "$2" "$3" "$(stamp_region_sha "$1.body")"
      sed -n '2,$p' "$1.body"; } > "$1"
    rm -f "$1.body"
  }
  local sl
  for sl in "copy.yml:1" "tpl.yml:1" "content-not-first.yml:0" "content-l2-behind.yml:2" "content-l2-no-spdx.yml:0" "content-l3.yml:0"; do
    if [ "$(stamp_line_of "$d/${sl%%:*}")" = "${sl##*:}" ]; then echo "  PASS stamp_line_of ${sl%%:*} -> ${sl##*:}"
    else echo "  FAIL stamp_line_of ${sl%%:*} -> $(stamp_line_of "$d/${sl%%:*}"), want ${sl##*:}" >&2; rc=1; fi
  done
  mkstamped2 "$d/tpl2.yml" proven-lock-gate 0.3.0 "# SPDX-License-Identifier: MPL-2.0"$'\n'"$tbody"$'\n'
  if why=$(template_ok "$d/tpl2.yml" proven-lock-gate 0.3.0); then echo "  PASS template_ok accepts a line-2 template that matches its stamp"
  else echo "  FAIL template_ok refused a good line-2 template: $why" >&2; rc=1; fi
  sed '1s/MPL-2.0/AGPL-3.0-or-later/' "$d/tpl2.yml" > "$d/tpl2-spdx.yml"
  if why=$(template_ok "$d/tpl2-spdx.yml" proven-lock-gate 0.3.0); then echo "  FAIL template_ok accepted a line-2 template whose SPDX line changed" >&2; rc=1
  else echo "  PASS template_ok refuses a changed SPDX line (it is hashed): $why"; fi
  if why=$(refresh_body "$d/copy.yml" "$d/tpl2.yml" "$PN" "$d/out2.yml") \
     && [ "$(stamp_line_of "$d/out2.yml")" = 2 ] \
     && [ "$(sed -n 1p "$d/out2.yml")" = "# SPDX-License-Identifier: MPL-2.0" ] \
     && grep -qxF "      - uses: actions/checkout@$B # v5" "$d/out2.yml" \
     && grep -qxF "  PROVEN_SHA: \"$PN\"" "$d/out2.yml" \
     && [ "$(stamp_region_sha "$d/out2.yml")" = "$(stamp_region_sha "$d/tpl2.yml")" ] \
     && [ "$(stamp_text "$d/out2.yml")" = "# proven-cicd: proven-lock-gate@0.3.0 sha256:$(stamp_region_sha "$d/tpl2.yml")" ]; then
    echo "  PASS refresh_body: a legacy copy refreshes into the line-2 layout, local lines kept, stamp holds"
  else
    echo "  FAIL refresh_body legacy -> line-2 (${why:-no reason}):" >&2; sed 's/^/      /' "$d/out2.yml" >&2; rc=1
  fi

  # Lock owner ids: only a standards record with the former owner's id is
  # stale. Another action's record with that same id is the same account's own
  # and is fine; a standards record with the current id is fine.
  echo "control: lock owner ids"
  local S1 S2
  S1=$(printf 'a%.0s' $(seq 40)); S2=$(printf 'b%.0s' $(seq 40))
  printf "version: 'v0.0.3'\ndependencies:\n    'metadatastician/standards@%s':\n        ref: '%s'\n        owner_id: 6759885\n        repo_id: 1\n    'hyperpolymath/standards@%s':\n        ref: '%s'\n        owner_id: 6759885\n" "$S1" "$S1" "$S2" "$S2" > "$d/owner-stale.lock"
  printf "version: 'v0.0.3'\ndependencies:\n    'metadatastician/standards@%s':\n        ref: '%s'\n        owner_id: 297579217\n        repo_id: 1\n" "$S1" "$S1" > "$d/owner-clean.lock"
  printf "version: 'v0.0.3'\ndependencies:\n    'hyperpolymath/cicd-suite@%s':\n        ref: 'main'\n        owner_id: 6759885\n    'actions/checkout@%s':\n        ref: 'v1'\n        owner_id: 44036562\n" "$S1" "$S2" > "$d/owner-nonstandards.lock"
  printf "version: 'v0.0.3'\ndependencies:\n    'metadatastician/standards@main':\n        ref: 'main'\n        owner_id: 6759885\n" > "$d/owner-tag-key.lock"
  printf "version: 'v0.0.3'\ndependencies:\n    'Metadatastician/Standards@%s':\n        ref: '%s'\n        owner_id: 6759885\n" "$S1" "$S1" > "$d/owner-mixed-case.lock"
  ocheck() {
    local file="$1" want="$2" got
    got=$(lock_owner_state "$d/$file" | cut -f2 | sed -E 's/^([0-9]+) .*/\1/')
    got=${got:-0}
    if [ "$got" = "$want" ]; then
      echo "  PASS $file -> $got stale"
    else
      echo "  FAIL $file -> got '$got' want '$want'" >&2; rc=1
    fi
  }
  ocheck owner-stale.lock        2
  ocheck owner-clean.lock        0
  ocheck owner-nonstandards.lock 0
  ocheck owner-tag-key.lock      1
  ocheck owner-mixed-case.lock   1

  echo "control: deed_overcap counts OCTETS, excludes the terminator, and reports every over-cap line"
  rep() { head -c "$1" /dev/zero | tr '\0' "$2"; }
  { printf 'ok line\n'; printf 'ok line\n'; } > "$d/deed-ok.deed"
  { printf 'a\n'; printf 'b\n'; rep 1159 a; printf '\n'; printf 'c\n'; rep 999 b; printf '\n'; } > "$d/deed-over.deed"
  { rep 998 a; printf '\n'; } > "$d/deed-exact.deed"
  { rep 999 a; printf '\n'; } > "$d/deed-exact-plus1.deed"
  # 500 two-octet characters = 1000 octets but only 500 characters.
  { i=0; while [ $i -lt 500 ]; do printf '\303\251'; i=$((i+1)); done; printf '\n'; } > "$d/deed-multibyte.deed"
  { rep 998 a; printf '\r\n'; } > "$d/deed-crlf.deed"
  dcheck() {
    local file="$1" want="$2" got
    got=$(deed_overcap "$d/$file" | cut -f2)
    if [ "$got" = "$want" ]; then
      echo "  PASS $file -> ${got:-no row}"
    else
      echo "  FAIL $file -> got '${got}' want '${want}'" >&2; rc=1
    fi
  }
  dcheck deed-ok.deed           ""
  dcheck deed-over.deed         "2 line(s) over 998 octets: L3=1159 L5=999"
  dcheck deed-exact.deed        ""
  dcheck deed-exact-plus1.deed  "1 line(s) over 998 octets: L1=999"
  dcheck deed-multibyte.deed    "1 line(s) over 998 octets: L1=1000"
  dcheck deed-crlf.deed         ""

  echo "control: env_pin_rows counts literal STANDARDS_PIN / CANON_REF assignments and never judges what it cannot read"
  local eb="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  {
    printf 'env:\n'
    printf "  STANDARDS_PIN: '%s'\n" "$t"
    printf '  CANON_REF: "%s" # pinned\n' "$eb"
    printf '  # STANDARDS_PIN: %s\n' "$eb"
    printf '  STANDARDS_PIN: ${{ inputs.pin }}\n'
    printf '  CANON_REF: main\n'
    printf '  STANDARDS_PIN: %s\n' "${eb:0:12}"
    printf '  OTHER_STANDARDS_PIN: %s\n' "$eb"
    printf '    run: echo "CANON_REF=%s" >> "$GITHUB_ENV"\n' "$eb"
    printf '  CANON_REF:\n'
    printf '  STANDARDS_PIN: %s\n' "${t^^}"
    printf 'with:\n'
    printf '  CANON_REF: %s\n' "$eb"
    printf 'inputs:\n'
    printf '  STANDARDS_PIN:\n'
    printf 'env:\n'
    printf '  CANON_REF: "%s # not a sha"\n' "$t"
    printf 'run: |\n'
    printf '  STANDARDS_PIN: %s\n' "$eb"
    printf 'env:\n'
    printf '  STANDARDS_PIN: %s\n' "$t"
    printf 'steps:\n'
    printf '  - env:\n'
    printf '      CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  STANDARDS_PIN:  %s\n' "$t"
    printf '  CANON_REF: >-\n'
    printf '    %s\n' "$t"
    printf '  STANDARDS_PIN: "starts here\n'
    printf '    env:\n'
    printf '      CANON_REF: %s"\n' "$eb"
    printf '  CANON_REF: %s\n' "$eb"
    printf 'run: &script "echo\n'
    printf '  env:\n'
    printf '    CANON_REF: %s"\n' "$eb"
    printf 'env:\n'
    printf '  STANDARDS_PIN: &pin %s\n' "$t"
    printf '  CANON_REF: !!str %s\n' "$eb"
    printf '  STANDARDS_PIN: &blk >-\n'
    printf '    %s\n' "$t"
    printf 'steps:\n'
    printf '  - &s "multi\n'
    printf '    env:\n'
    printf '      CANON_REF: %s"\n' "$eb"
    printf 'env: {\n'
    printf '  CANON_REF: %s,\n' "$eb"
    printf '  STANDARDS_PIN: %s }\n' "$t"
    printf 'env:\n'
    printf '  STANDARDS_PIN: {a: b}\n'
    printf '  CANON_REF: %s\n' "$eb"
    printf 'env: { OTHER: x, # } harmless comment\n'
    printf '  CANON_REF: %s,\n' "$eb"
    printf '  STANDARDS_PIN: %s }\n' "$t"
    printf 'env: { A: "}", # note\n'
    printf '  CANON_REF: %s }\n' "$eb"
    printf 'env:\n'
    printf '  &pin CANON_REF: %s\n' "$eb"
    printf '&e env:\n'
    printf '  STANDARDS_PIN: %s\n' "$t"
    printf 'run: |   \n'
    printf '  env:\n'
    printf '    CANON_REF: %s\n' "$eb"
    printf 'run: >\r\n'
    printf '  env:\n'
    printf '    CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  OTHER: { A: "first\n'
    printf '    } text",\n'
    printf '  CANON_REF: %s }\n' "$eb"
    printf "env: { OTHER: don't }\n"
    printf 'env:\n'
    printf '  STANDARDS_PIN: %s\n' "$t"
    printf 'steps:\n'
    printf '  - env:\n'
    printf '      A: b\n'
    printf '    "with":\n'
    printf '      CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  "CANON_REF": %s\n' "$eb"
    printf 'env:\n'
    printf "  CANON_REF: '\${{ inputs.pin || ''main'' }}'\n"
    printf 'steps:\n'
    printf '  - |\n'
    printf '    env:\n'
    printf '      CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  STANDARDS_PIN: %s\n' "$t"
    printf '    folded\n'
    printf 'env:\n'
    printf '  CANON_REF: %s\n' "$eb"
    printf 'done: x\n'
    printf 'env: {\n'
    printf "  OTHER: 'it''s } text',\n"
    printf '  CANON_REF: %s }\n' "$eb"
    printf '"e\\x6ev":\n'
    printf '  "CANON\\u005fREF": %s\n' "$eb"
    printf 'strategy:\n'
    printf '  matrix:\n'
    printf '    env:\n'
    printf '      CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  STANDARDS_PIN: "%s\\x62"\n' "${eb:0:39}"
    printf 'run:\n'
    printf '  |\n'
    printf '  env:\n'
    printf '    CANON_REF: %s\n' "$eb"
    printf 'jobs:\n'
    printf '  matrix:\n'
    printf '    env:\n'
    printf '      CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  CANON_REF:\n'
    printf '    %s\n' "$eb"
    printf 'env:\n'
    printf '  "\\U00000043ANON_REF": %s\n' "$eb"
    printf 'env:\n'
    printf '  STANDARDS_PIN: "%s\\U00000062"\n' "${eb:0:39}"
    printf 'env: {\n'
    printf '  ?"OTHER}": x,\n'
    printf '  CANON_REF: %s }\n' "$eb"
    printf 'env: { OTHER: don\n'
    printf "  't, X: y }\n"
    printf 'env:\n'
    printf '  CANON_REF: %s\n' "$eb"
    printf 'jobs:\n'
    printf '  a:\n'
    printf '    env: *pins\n'
    printf '  b:\n'
    printf '    env:\n'
    printf '      <<: *pins\n'
    printf 'env:\n'
    printf '  STANDARDS_PIN: %s\n' "$t"
    printf '    {literal\n'
    printf '  CANON_REF: %s\n' "$eb"
    printf 'strategy:\n'
    printf '  matrix:\n'
    printf '    os: &axes [a, b]\n'
    printf '    env: *axes\n'
    printf 'env:\n'
    printf '  <<: [*base, *override]\n'
    printf 'env:\n'
    printf '  <<: [\n'
    printf '    *base\n'
    printf '  ]\n'
    printf "env: { OTHER: http:'abc, X: y }\n"
    printf 'env:\n'
    printf '  CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  CANON_REF: "main\\x0arelease"\n'
    printf 'env:\n'
    printf '  *pins\n'
    printf 'strategy:\n'
    printf '  matrix:\n'
    printf '    include:\n'
    printf '      - x: &pin CANON_REF\n'
    printf '        *pin: %s\n' "$eb"
    printf 'env:\n'
    printf '  *pins # inherited\n'
    printf 'jobs:\n'
    printf '  a:\n'
    printf '    run: echo\n'
    printf '      {literal\n'
    printf '    env:\n'
    printf '      CANON_REF: %s\n' "$eb"
    printf "env: { OTHER: abc':'x, X: y }\n"
    printf 'env:\n'
    printf '  CANON_REF: %s\n' "$eb"
    printf 'env:\n'
    printf '  CANON_REF: |-  \n'
    printf '    text\n'
    printf 'env: [foo,# comment with [\n'
    printf '  bar]\n'
    printf 'env:\n'
    printf '  CANON_REF: %s\n' "$eb"
  } > "$d/envpin.yml"
  local ep; ep=$(env_pin_rows "$d/envpin.yml" "$t" | tr '\t' '|')
  local epw="ENV-PIN-FRESH|STANDARDS_PIN L2 ${t:0:8}
ENV-PIN-BEHIND|CANON_REF L3 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-DYNAMIC|STANDARDS_PIN L5 is an expression; not judged
ENV-PIN-UNJUDGED|CANON_REF L6 value is not a 40-hex commit: main
ENV-PIN-UNJUDGED|STANDARDS_PIN L7 value is not a 40-hex commit: ${eb:0:12}
ENV-PIN-UNJUDGED|CANON_REF L10 value is not a 40-hex commit: (empty)
ENV-PIN-FRESH|STANDARDS_PIN L11 ${t:0:8}
ENV-PIN-UNJUDGED|CANON_REF L17 value is not a 40-hex commit: ${t:0:24}
ENV-PIN-FRESH|STANDARDS_PIN L21 ${t:0:8}
ENV-PIN-BEHIND|CANON_REF L24 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-FRESH|STANDARDS_PIN L26 ${t:0:8}
ENV-PIN-UNJUDGED|CANON_REF L27 value is a block scalar; not judged
ENV-PIN-UNJUDGED|STANDARDS_PIN L29 value is a multi-line quoted scalar; not judged
ENV-PIN-BEHIND|CANON_REF L32 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-FRESH|STANDARDS_PIN L37 ${t:0:8}
ENV-PIN-BEHIND|CANON_REF L38 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-UNJUDGED|STANDARDS_PIN L39 value is a block scalar; not judged
ENV-PIN-UNJUDGED|STANDARDS_PIN L49 value is a flow collection; not judged
ENV-PIN-BEHIND|CANON_REF L50 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-BEHIND|CANON_REF L57 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-FRESH|STANDARDS_PIN L59 ${t:0:8}
ENV-PIN-FRESH|STANDARDS_PIN L72 ${t:0:8}
ENV-PIN-BEHIND|CANON_REF L79 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-DYNAMIC|CANON_REF L81 is an expression; not judged
ENV-PIN-UNJUDGED|STANDARDS_PIN L87 value continues on the next line (a folded plain scalar); not judged
ENV-PIN-BEHIND|CANON_REF L90 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-BEHIND|CANON_REF L96 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-BEHIND|STANDARDS_PIN L102 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-BEHIND|CANON_REF L110 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-UNJUDGED|CANON_REF L112 value is on the next line (an indented node); not judged
ENV-PIN-BEHIND|CANON_REF L115 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-BEHIND|STANDARDS_PIN L117 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-BEHIND|CANON_REF L124 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-UNJUDGED|(alias env) L127 an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed
ENV-PIN-UNJUDGED|(alias env) L130 an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed
ENV-PIN-UNJUDGED|STANDARDS_PIN L132 value continues on the next line (a folded plain scalar); not judged
ENV-PIN-BEHIND|CANON_REF L134 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-UNJUDGED|(alias env) L140 an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed
ENV-PIN-UNJUDGED|(alias env) L142 an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed
ENV-PIN-BEHIND|CANON_REF L147 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-UNJUDGED|CANON_REF L149 value is not a 40-hex commit: main\\x0arelease
ENV-PIN-UNJUDGED|(alias env) L151 an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed
ENV-PIN-UNJUDGED|(alias env) L158 an env map supplied by an alias (*name) is not resolved; env pins in this file may be missed
ENV-PIN-BEHIND|CANON_REF L164 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-BEHIND|CANON_REF L167 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here
ENV-PIN-UNJUDGED|CANON_REF L169 value is a block scalar; not judged
ENV-PIN-BEHIND|CANON_REF L174 ${eb:0:8} (target ${t:0:8}); read-only: never re-pointed here"
  if [ "$ep" = "$epw" ]; then echo "  PASS envpin-rows -> $(printf '%s\n' "$ep" | wc -l) row(s)"
  else echo "  FAIL envpin-rows -> got:
$ep
want:
$epw" >&2; rc=1; fi
  # The target compared case-insensitively: an uppercase --to must not turn a pin at
  # the target commit into BEHIND.
  local epu; epu=$(env_pin_rows "$d/envpin.yml" "${t^^}" | tr '\t' '|')
  if [ "$epu" = "$epw" ]; then echo "  PASS envpin-target-case"
  else echo "  FAIL envpin-target-case -> an uppercase target changed the rows:
$epu" >&2; rc=1; fi
  # YAML explicit mapping keys are not parsed: that must be said (one row), never silence.
  printf 'env:\n  ? CANON_REF\n  : %s\n' "$eb" > "$d/explicit.yml"
  if [ "$(env_pin_rows "$d/explicit.yml" "$t" | tr '\t' '|')" = "ENV-PIN-UNJUDGED|(explicit key) L2 YAML explicit mapping keys (? key) are not parsed; env pins in this file may be missed" ]; then echo "  PASS envpin-explicit-key"
  else echo "  FAIL envpin-explicit-key -> an explicit key was silently skipped" >&2; rc=1; fi
  # The value of an explicit key can be a block scalar: its body is text, never keys.
  printf 'jobs:\n  ? run\n  : |\n    env:\n      CANON_REF: %s\n' "$eb" > "$d/explicit2.yml"
  if [ "$(env_pin_rows "$d/explicit2.yml" "$t" | tr '\t' '|')" = "ENV-PIN-UNJUDGED|(explicit key) L2 YAML explicit mapping keys (? key) are not parsed; env pins in this file may be missed" ]; then echo "  PASS envpin-explicit-block"
  else echo "  FAIL envpin-explicit-block -> the body of an explicit key's block scalar was read as keys" >&2; rc=1; fi
  printf 'jobs:\n  ? run\n  : &script |\n    env:\n      CANON_REF: %s\n' "$eb" > "$d/explicit3.yml"
  if [ "$(env_pin_rows "$d/explicit3.yml" "$t" | tr '\t' '|')" = "ENV-PIN-UNJUDGED|(explicit key) L2 YAML explicit mapping keys (? key) are not parsed; env pins in this file may be missed" ]; then echo "  PASS envpin-explicit-props"
  else echo "  FAIL envpin-explicit-props -> a block scalar with a node property after an explicit key was read as keys" >&2; rc=1; fi
  # An alias used as a key is not resolved: that must be said (one row), never silence.
  printf 'env:\n  OTHER: &pin CANON_REF\n  *pin: %s\n' "$eb" > "$d/alias.yml"
  if [ "$(env_pin_rows "$d/alias.yml" "$t" | tr '\t' '|')" = "ENV-PIN-UNJUDGED|(alias key) L3 YAML alias keys (*name:) are not resolved; env pins in this file may be missed" ]; then echo "  PASS envpin-alias-key"
  else echo "  FAIL envpin-alias-key -> an alias key was silently skipped" >&2; rc=1; fi
  printf 'jobs:\n  ? run\n  : "echo\n    env:\n      CANON_REF: %s"\n' "$eb" > "$d/explicit4.yml"
  if [ "$(env_pin_rows "$d/explicit4.yml" "$t" | tr '\t' '|')" = "ENV-PIN-UNJUDGED|(explicit key) L2 YAML explicit mapping keys (? key) are not parsed; env pins in this file may be missed" ]; then echo "  PASS envpin-explicit-quoted"
  else echo "  FAIL envpin-explicit-quoted -> the body of an explicit key's multi-line quoted value was read as keys" >&2; rc=1; fi
  printf '? run\n: &script\n  |\n  env:\n    CANON_REF: %s\n' "$eb" > "$d/explicit5.yml"
  if [ "$(env_pin_rows "$d/explicit5.yml" "$t" | tr '\t' '|')" = "ENV-PIN-UNJUDGED|(explicit key) L1 YAML explicit mapping keys (? key) are not parsed; env pins in this file may be missed" ]; then echo "  PASS envpin-explicit-propline"
  else echo "  FAIL envpin-explicit-propline -> a block scalar after a property-only explicit value was read as keys" >&2; rc=1; fi
  # A UTF-8 byte-order mark before the first key must not hide it.
  printf '\357\273\277env:\n  STANDARDS_PIN: %s\n' "$t" > "$d/bom.yml"
  if [ "$(env_pin_rows "$d/bom.yml" "$t" | tr '\t' '|')" = "ENV-PIN-FRESH|STANDARDS_PIN L2 ${t:0:8}" ]; then echo "  PASS envpin-bom"
  else echo "  FAIL envpin-bom -> a leading BOM hid the first key" >&2; rc=1; fi
  # The env pin sits in a standards-pin-looking line, but it is NOT a `uses:` pin:
  # the rewrite must leave it exactly as it was.
  cp "$d/envpin.yml" "$d/envpin-rw.yml"; rewrite_pins "$d/envpin-rw.yml" "$t"
  if cmp -s "$d/envpin.yml" "$d/envpin-rw.yml"; then echo "  PASS envpin-not-rewritten"
  else echo "  FAIL envpin-not-rewritten (rewrite_pins changed an env: pin)" >&2; rc=1; fi
  echo "control: health_summary reads startup failures, the unplannable-run shape, and the latest conclusion"
  local sh1="1111111111111111111111111111111111111111" sh2="2222222222222222222222222222222222222222" sh5="5555555555555555555555555555555555555555" sh7="7777777777777777777777777777777777777777"
  jq -n --arg s1 "$sh1" --arg s2 "$sh2" --arg s5 "$sh5" --arg s7 "$sh7" '{workflow_runs: [
    {id: 1, status: "completed", conclusion: "startup_failure", name: "A", path: ".github/workflows/a.yml", created_at: "2026-11-10T00:00:00Z", head_sha: $s1},
    {id: 2, status: "completed", conclusion: "startup_failure", name: "A", path: ".github/workflows/a.yml", created_at: "2026-11-12T00:00:00Z", head_sha: $s2},
    {id: 3, status: "completed", conclusion: "success", name: "A", path: ".github/workflows/a.yml", created_at: "2026-11-13T00:00:00Z", head_sha: $s1},
    {id: 4, status: "completed", conclusion: "failure", name: ".github/workflows/b.yml", path: ".github/workflows/b.yml", created_at: "2026-11-11T00:00:00Z", head_sha: $s1},
    {id: 5, status: "completed", conclusion: "failure", name: "B", path: ".github/workflows/b.yml", created_at: "2026-11-12T00:00:00Z", head_sha: $s5},
    {id: 6, status: "completed", conclusion: "success", name: "C", path: ".github/workflows/c.yml", created_at: "2026-11-12T00:00:00Z", head_sha: $s1},
    {id: 7, status: "completed", conclusion: "failure", name: ".github/workflows/d.yml", path: ".github/workflows/d.yml@refs/heads/main", created_at: "2026-11-12T00:00:00Z", head_sha: $s7},
    {id: 8, status: "in_progress", conclusion: null, name: "E", path: ".github/workflows/e.yml", created_at: "2026-11-14T00:00:00Z", head_sha: $s1}
  ]}' > "$d/runs.json"
  local hs; hs=$(health_summary "$d/runs.json")
  hcheck() {
    local label="$1" file="$2" want="$3" got
    got=$(printf '%s\n' "$hs" | awk -F'\t' -v f="$file" '$1 == f' | tr '\t' '|')
    if [ "$got" = "$want" ]; then echo "  PASS $label -> ${got:-no line}"
    else echo "  FAIL $label -> got '${got}' want '${want}'" >&2; rc=1; fi
  }
  hcheck health-startup      a.yml "a.yml|3|2|2|2026-11-12T00:00:00Z|22222222|0|-|-|-|0|success"
  hcheck health-zero-shape   b.yml "b.yml|2|0|-|-|-|1|5|2026-11-12T00:00:00Z|55555555|0|failure"
  hcheck health-healthy      c.yml "c.yml|1|0|-|-|-|0|-|-|-|0|success"
  hcheck health-ref-suffix   d.yml "d.yml|1|0|-|-|-|1|7|2026-11-12T00:00:00Z|77777777|1|failure"
  hcheck health-inprogress-ignored e.yml ""

  # Same-second runs: the higher id is the newer run, whatever order the API listed
  # them in. A run with no path is kept under a placeholder, never dropped.
  jq -n --arg s "$sh1" '{workflow_runs: [
    {id: 21, status: "completed", conclusion: "failure", name: "G", path: ".github/workflows/g.yml", created_at: "2026-11-12T00:00:00Z", head_sha: $s},
    {id: 20, status: "completed", conclusion: "success", name: "G", path: ".github/workflows/g.yml", created_at: "2026-11-12T00:00:00Z", head_sha: $s},
    {id: 30, status: "completed", conclusion: "startup_failure", name: null, path: null, created_at: "2026-11-12T00:00:00Z", head_sha: $s},
    {id: 31, status: "completed", conclusion: "failure", name: null, path: "", created_at: "2026-11-13T00:00:00Z", head_sha: $s}
  ]}' > "$d/runs2.json"
  hs=$(health_summary "$d/runs2.json")
  hcheck health-tie-break g.yml "g.yml|2|0|-|-|-|0|21|2026-11-12T00:00:00Z|11111111|0|failure"
  hcheck health-pathless "(unknown workflow)" "(unknown workflow)|2|1|30|2026-11-12T00:00:00Z|11111111|0|31|2026-11-13T00:00:00Z|11111111|0|failure"

  echo "control: the lock relock is present"
  if [ -f "$RELOCK" ] && bash -n "$RELOCK"; then
    echo "  PASS $(basename "$RELOCK") present and parses"
  else
    echo "  FAIL $RELOCK missing or unparseable" >&2; rc=1
  fi

  rm -rf "$d"
  return $rc
}

# ---------------------------------------------------------------------------
# NETWORK LAYER
# ---------------------------------------------------------------------------

gh_ok() { command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; }

# resolve_target — pick the SHA every consumer should point at.
# NEVER a feature-branch head: the applier would propagate unmerged work.
resolve_target() {
  [ -n "$TARGET_SHA" ] && { echo "$TARGET_SHA"; return 0; }
  gh api "repos/${STANDARDS_REPO}/commits/main" --jq '.sha' 2>/dev/null
}

# validate_target — prove the SHA is SAFE TO PIN A CALLER TO, in two halves.
#
# 1. Reachable from standards' main. Existence is not enough (see the
#    2026-09-04 squash-merge incident above). The comparison is done
#    SERVER-side so a shallow/partial clone cannot produce a false negative.
# 2. Self-consistent lock. GitHub validates every caller against the target's
#    OWN actions.lock, so a target whose lock carries a self-SHA leaf, an
#    unkeyed action ref or a dangling edge kills every repinned caller at
#    `Set up job` (standards fad242d3, 74d2f66f and 571cc734 are reachable and
#    each carry 10-12 self-SHA leaves; their callers fail with "invalid
#    lockfile pin"). lock-selfcheck.sh is the estate's answer to "is this SHA
#    safe to pin a caller to?"; a sweep onto a target it rejects turns N
#    quietly broken repos into N loudly broken ones. It reads git objects
#    only, so the target is fetched first when this checkout lacks it — in
#    audit mode too, since a census against an unsafe target is not evidence.
validate_target() {
  assert_pin_ancestry "$STANDARDS_REPO" "$1" main || return 1
  if ! git -C "$STANDARDS_ROOT" cat-file -e "${1}^{commit}" 2>/dev/null; then
    git -C "$STANDARDS_ROOT" fetch -q --depth=1 origin "$1" 2>/dev/null || {
      log "FATAL: ${1} is not in ${STANDARDS_ROOT} and could not be fetched; lock-selfcheck.sh needs it."
      return 1
    }
  fi
  if ! STANDARDS_DIR="$STANDARDS_ROOT" bash "$STANDARDS_ROOT/scripts/lock-selfcheck.sh" "$1" >&2; then
    log "FATAL: target ${1} fails lock-selfcheck.sh (or could not be examined); refusing to re-point any caller at it."
    return 1
  fi
}

# sha_is_commit <sha> — is this a real commit in standards?
# This is what separates BEHIND from DEAD-REF.
# target_has_squabbler <sha> - the squabbler reusable exists in standards at <sha>.
target_has_squabbler() {
  git -C "$STANDARDS_ROOT" cat-file -e "${1}:.github/workflows/cicd-squabbler-reusable.yml" 2>/dev/null
}

sha_is_commit() {
  gh api "repos/${STANDARDS_REPO}/commits/$1" --jq '.sha' >/dev/null 2>&1
}

# refine_behind <file> — echo DEAD-REF if ANY pin in the file names a SHA that
# is not a commit in standards; echo nothing otherwise.
refine_behind() {
  local sha
  while IFS= read -r sha; do
    [ -n "$sha" ] || continue
    if ! sha_is_commit "$sha"; then echo "DEAD-REF:$sha"; fi
  done < <(pin_shas "$1" | sort -u)
}

# list_repos — print every non-archived repository of the owners in OWNERS that
# this credential can see, one full_name per line, sorted and deduplicated.
#
# Every credential gets each owner's PUBLIC listing. Under a GitHub App
# installation token (prefix ghs_) the installation's own repositories are ADDED
# to it: users/<o>/repos and orgs/<o>/repos return public repositories only to an
# installation, so the private repositories the App can write never reached the
# census. The installation listing never REPLACES the public one, because
# GITHUB_TOKEN is ghs_ too and its installation is this one repository; a
# replacement would shrink the audit-mode census to standards alone.
#
# Returns 1 and prints nothing when any listing fails. A rate-limited owner that
# silently contributed zero repositories would read as an owner with nothing to
# re-point, which is the same fail-open fetch_workflows was cured of.
list_repos() {
  local owner all part tok="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  all=$(mktemp); part=$(mktemp)
  for owner in ${OWNERS//,/ }; do
    # users/<o>/repos covers a user; if that fails the owner may be an org.
    if gh api "users/${owner}/repos" --paginate \
         --jq '.[] | select(.archived == false) | .full_name' > "$part" \
       || gh api "orgs/${owner}/repos" --paginate \
         --jq '.[] | select(.archived == false) | .full_name' > "$part"; then
      cat "$part" >> "$all"
    else
      log "FATAL: could not list the repositories of ${owner}: users/${owner}/repos and orgs/${owner}/repos both failed."; rm -f "$all" "$part"; return 1
    fi
  done
  case "$tok" in
    ghs_*)
      gh api --paginate 'installation/repositories?per_page=100' \
        --jq '.repositories[] | select(.archived | not) | .full_name' > "$part" \
        || { log "FATAL: an App installation token could not list installation/repositories."; rm -f "$all" "$part"; return 1; }
      # One installation belongs to one account; keep only the owners being
      # walked, so --owners narrows the census under an App token as well.
      for owner in ${OWNERS//,/ }; do
        awk -v o="${owner,,}/" 'index(tolower($0), o) == 1' "$part" >> "$all"
      done
      ;;
  esac
  sort -u "$all"
  rm -f "$all" "$part"
}

# DEED_NAME_RE — a root deed file name: any non-empty stem but `estate` (the deed
# grammar's filename rule), in a safe character set. The stem is NOT assumed to equal
# the GitHub repository name (a renamed repository keeps its deed's name).
DEED_NAME_JQ='select(test("^[A-Za-z0-9._-]+_chora\\.deed$")) | select(. != "estate_chora.deed")'

# fetch_root_deed_rest <owner/repo> <file name> <destdir> — read one root deed through
# REST (raw) into <destdir>/.deed-<name>. A read that fails (a file too large for the
# raw endpoint, an error) leaves <destdir>/.deed-<name>.unread instead: not judged,
# and never read as "no over-cap line".
fetch_root_deed_rest() {
  local repo="$1" fname="$2" dest="$3"
  if gh api "repos/${repo}/contents/${fname}" -H 'Accept: application/vnd.github.raw' \
       > "${dest}/.deed-${fname}" 2>/dev/null; then
    return 0
  fi
  rm -f "${dest}/.deed-${fname}"
  : > "${dest}/.deed-${fname}.unread"
}

# fetch_workflows <owner/repo> <destdir> — download .github/workflows/*.yml,
# *.yaml and actions.lock, when present, into destdir.
# The REMOTE content is the only evidence: a local checkout can be arbitrarily
# stale, and reading one is what produced a false "285 callers track main"
# census on 2026-09-15.
# Returns 0 for a successful GraphQL response, including an empty tree. Blobs
# without text are skipped; decoding failures remove the destination file
# without changing the success status. In the REST fallback, returns 0 for
# a missing directory (HTTP 404), and 1 for other listing or download failures;
# files already downloaded remain in destdir on failure. Only a 404 is "no
# workflows": returning 0 on failure made a rate-limited repo vanish from the
# census while `walked N` still counted it (measured 2026-10-02, shared
# 5,000/h token exhausted mid-run).
fetch_workflows() {
  local repo="$1" dest="$2" owner="${1%%/*}" name="${1##*/}" resp
  mkdir -p "$dest"
  resp=$(mktemp)

  # ONE GraphQL call fetches every workflow file's text for a repo. The REST
  # contents API needs one call per FILE, which over 438 repos is ~2,600 calls
  # and roughly two hours; this is ~438 calls and minutes. The estate has a hard
  # 5,000/hour ceiling, so the cheaper shape is not an optimisation, it is what
  # makes an estate-wide census affordable at all.
  # The repository's root deed rides in the SAME call: the root tree's file NAMES
  # (`rootnames`) say which `*_chora.deed` exist (the stem is not assumed to be the
  # repository name), and the conventional `<name>_chora.deed` is read in the same
  # call (alias `deed`), so the usual case costs no second request. Only a deed whose
  # name differs from the repository's is read with one extra REST request.
  if gh api graphql \
       -f query='query($owner:String!,$name:String!,$deed:String!){
         repository(owner:$owner,name:$name){
           object(expression:"HEAD:.github/workflows"){
             ... on Tree { entries { name type object { ... on Blob { text } } } }
           }
           rootnames: object(expression:"HEAD:"){
             ... on Tree { entries { name type } }
           }
           deed: object(expression:$deed){
             ... on Blob { text isTruncated }
           }
         }
       }' \
       -F owner="$owner" -F name="$name" -f deed="HEAD:${name}_chora.deed" > "$resp" 2>/dev/null; then
    local n b64 dn
    # Every root deed: written when its text came back whole. A deed that exists but
    # came back without text, or truncated, is not a repository without one (and a
    # truncated read would under-count over-cap lines): leave a marker.
    while IFS= read -r dn; do
      [ -n "$dn" ] || continue
      if [ "$dn" = "${name}_chora.deed" ] \
         && jq -e '.data.repository.deed.text != null and ((.data.repository.deed.isTruncated // false) | not)' "$resp" >/dev/null 2>&1; then
        jq -r '.data.repository.deed.text' "$resp" > "${dest}/.deed-${dn}" 2>/dev/null \
          || { rm -f "${dest}/.deed-${dn}"; : > "${dest}/.deed-${dn}.unread"; }
      else
        fetch_root_deed_rest "$repo" "$dn" "$dest"
      fi
    done < <(jq -r "(.data.repository.rootnames.entries // [])[] | select(.type == \"blob\") | .name | ${DEED_NAME_JQ}" "$resp" 2>/dev/null)
    while IFS=$'\t' read -r n b64; do
      [ -n "$n" ] || continue
      printf '%s' "$b64" | base64 -d > "${dest}/${n}" 2>/dev/null || rm -f "${dest}/${n}"
    done < <(jq -r '
        (.data.repository.object.entries // [])[]
        | select(.type == "blob")
        | select((.name | test("\\.ya?ml$")) or .name == "actions.lock")
        | select(.object.text != null)
        | "\(.name)\t\(.object.text | @base64)"' "$resp" 2>/dev/null)
    # A lock the tree LISTS but this loop did not write (a blob without text, or
    # text that would not decode) is not a repository without a lock. Leave a
    # marker so the census says so, instead of reading the gap as "no lock".
    if [ ! -f "${dest}/actions.lock" ] \
       && jq -e '(.data.repository.object.entries // [])[] | select(.type == "blob" and .name == "actions.lock")' "$resp" >/dev/null 2>&1; then
      : > "${dest}/.actions.lock.unread"
    fi
    rm -f "$resp"
    # A repo with no .github/workflows yields an empty tree, which is a valid
    # answer, not a failure. Only fall back when the call itself failed.
    return 0
  fi
  rm -f "$resp"

  # REST fallback: slower, but survives a GraphQL outage or a repo shape the
  # query cannot express. The REMOTE content is the only evidence either way —
  # reading a local checkout is what produced a false "285 callers track main"
  # census on 2026-09-15.
  local fname listing
  # The root deeds, through REST: one listing of the root, then each `*_chora.deed`
  # (non-estate) raw. A repository with none gets no marker and no row. A root
  # listing that cannot be read leaves `.deed-LISTING.unread`, so the census says it
  # could not look, rather than reading the gap as "no deed".
  local rootlist dn
  if rootlist=$(gh api "repos/${repo}/contents" --jq '.[] | select(.type == "file") | .name' 2>/dev/null); then
    while IFS= read -r dn; do
      [ -n "$dn" ] || continue
      printf '%s\n' "$dn" | jq -R -e "${DEED_NAME_JQ}" >/dev/null 2>&1 || continue
      fetch_root_deed_rest "$repo" "$dn" "$dest"
    done <<< "$rootlist"
  else
    : > "${dest}/.deed-LISTING.unread"
  fi
  if ! listing=$(gh api "repos/${repo}/contents/.github/workflows" \
                   --jq '.[] | select(.type == "file") | .name' 2>&1); then
    case "$listing" in *"HTTP 404"*) return 0 ;; esac
    return 1
  fi
  for fname in $(printf '%s\n' "$listing" | grep -E '\.ya?ml$|^actions\.lock$'); do
    gh api "repos/${repo}/contents/.github/workflows/${fname}" \
       -H 'Accept: application/vnd.github.raw' > "${dest}/${fname}" 2>/dev/null \
      || { rm -f "${dest}/${fname}"; return 1; }
  done
  return 0
}

# repo_health <repo> <tsv> — append HEALTH-* rows (see HEALTH BLOCK) for one
# repository. READ-ONLY: it only issues GET requests, and it never changes what
# the caller does with the repository. Every failure to read is a HEALTH-UNREAD row.
repo_health() {
  local repo="$1" tsv="$2" resp lines jresp
  [ "$HEALTH" -eq 1 ] || return 0
  resp=$(mktemp)
  if ! gh api "repos/${repo}/actions/runs?status=completed&per_page=${HEALTH_WINDOW}" > "$resp" 2>/dev/null \
     || ! jq -e '(.workflow_runs | type) == "array"' "$resp" >/dev/null 2>&1; then
    printf '%s\t(actions runs)\tHEALTH-UNREAD\tthe repository'"'"'s recent Actions runs could not be read (no permission, rate limit, or a non-JSON answer); not judged\n' "$repo" >> "$tsv"
    rm -f "$resp"; return 0
  fi
  if ! lines=$(health_summary "$resp"); then
    printf '%s\t(actions runs)\tHEALTH-UNREAD\tthe Actions runs answer could not be summarised; not judged\n' "$repo" >> "$tsv"
    rm -f "$resp"; return 0
  fi
  rm -f "$resp"
  local f total nst sid sat ssha nzs fid fat fsha fzs last njobs=0 names jt jn
  while IFS=$'\t' read -r f total nst sid sat ssha nzs fid fat fsha fzs last; do
    [ -n "$f" ] || continue
    if [ "$nst" -gt 0 ]; then
      printf '%s\t%s\tHEALTH-STARTUP-FAILURE\t%s of the last %s completed run(s) of this file ended startup_failure; latest run %s at %s (%s); latest completed run of this file: %s\n' \
        "$repo" "$f" "$nst" "$total" "$sid" "$sat" "$ssha" "$last" >> "$tsv"
    fi
    [ "$fid" = "-" ] && continue
    if [ "$njobs" -ge "$HEALTH_JOBS_CAP" ]; then
      printf '%s\t%s\tHEALTH-UNREAD\tlatest failed run %s not inspected: the jobs-read cap (%s per repository) was reached\n' \
        "$repo" "$f" "$fid" "$HEALTH_JOBS_CAP" >> "$tsv"
      continue
    fi
    njobs=$((njobs+1))
    jresp=$(mktemp)
    if ! gh api "repos/${repo}/actions/runs/${fid}/jobs?per_page=100" > "$jresp" 2>/dev/null \
       || ! jq -e '(.jobs | type) == "array"' "$jresp" >/dev/null 2>&1; then
      printf '%s\t%s\tHEALTH-UNREAD\tthe jobs of latest failed run %s could not be read; not judged\n' "$repo" "$f" "$fid" >> "$tsv"
      rm -f "$jresp"; continue
    fi
    jt=$(jq -r '.total_count // (.jobs | length)' "$jresp")
    if [ "$fzs" = 1 ] && [ "$jt" = 0 ]; then
      printf '%s\t%s\tHEALTH-ZERO-JOB\t%s of the last %s completed run(s) of this file failed with name == path; latest failed run %s at %s (%s) ran 0 jobs; latest completed run of this file: %s\n' \
        "$repo" "$f" "$nzs" "$total" "$fid" "$fat" "$fsha" "$last" >> "$tsv"
    fi
    names=$(jq -r '[.jobs[]? | select(.conclusion == "failure" and ((.name // "") | test("lock"; "i"))) | .name | gsub("[\t\n]"; " ")] | join(", ")' "$jresp")
    if [ -n "$names" ]; then
      printf '%s\t%s\tHEALTH-LOCK-FAILURE\tfailed job(s) with "lock" in the name in latest failed run %s at %s (%s): %s (matched by job NAME; no log was read); latest completed run of this file: %s\n' \
        "$repo" "$f" "$fid" "$fat" "$fsha" "$names" "$last" >> "$tsv"
    fi
    # Only the first page (per_page=100) is read. A run with more jobs than that
    # (a large matrix) has jobs this census did not see: say so, never read the first
    # page as the whole run.
    jn=$(jq -r '(.jobs | length)' "$jresp")
    if [ "$jt" -gt "$jn" ] 2>/dev/null; then
      printf '%s\t%s\tHEALTH-UNREAD\tonly %s of the %s jobs of latest failed run %s were read (first page); a lock-named failed job beyond it would not be seen\n' \
        "$repo" "$f" "$jn" "$jt" "$fid" >> "$tsv"
    fi
    rm -f "$jresp"
  done <<< "$lines"
  return 0
}

# land_pr <repo> <dir> <files...> — create branch, commit VERIFIED, open PR.
# Uses createCommitOnBranch: it is cross-repo by construction and the resulting
# commit is GitHub-"Verified", which required_signatures rulesets demand.
land_pr() {
  local repo="$1" dir="$2"; shift 2
  local base_sha base_branch ref_exists head_oid created=0 resp oid pr

  base_branch=$(gh api "repos/${repo}" --jq '.default_branch' 2>/dev/null) || return 1
  base_sha=$(gh api "repos/${repo}/commits/${base_branch}" --jq '.sha' 2>/dev/null) || return 1

  ref_exists=$(gh api "repos/${repo}/git/ref/heads/${BRANCH_NAME}" --jq '.object.sha' 2>/dev/null || true)
  # On a 404 gh prints the error BODY on stdout, so "something came back" is not
  # "the branch exists": only a 40-hex SHA is.
  if [[ "$ref_exists" =~ ^[0-9a-f]{40}$ ]]; then
    head_oid="$ref_exists"
  else
    gh api "repos/${repo}/git/refs" -X POST \
      -f "ref=refs/heads/${BRANCH_NAME}" -f "sha=${base_sha}" >/dev/null 2>&1 || return 1
    head_oid="$base_sha"; created=1
  fi

  # The message names what THIS change does and the run that made it. It used
  # to end with one fixed claude.ai session link, so every PR the App opened
  # pointed at a conversation that had nothing to do with it.
  local f pins=0 sq=0 msg_head msg_body run_line=""
  for f in "$@"; do
    case "$f" in "$SQUABBLER_FILE") sq=1 ;; actions.lock) ;; *) pins=1 ;; esac
  done
  if [ "$DO_FIX_CONTENT" -eq 1 ]; then
    msg_head="chore(ci): refresh proven-cicd content to ${PROVEN_SHA:0:12}"
  elif [ "$sq" -eq 1 ] && [ "$pins" -eq 1 ]; then
    msg_head="chore(ci): re-point standards pins to ${TARGET_SHA:0:12}; add the CICD Squabbler gate"
  elif [ "$sq" -eq 1 ]; then
    msg_head="chore(ci): add the CICD Squabbler gate (standards ${TARGET_SHA:0:12})"
  else
    msg_head="chore(ci): re-point standards reusable-workflow pins to ${TARGET_SHA:0:12}"
  fi
  [ -n "${GITHUB_RUN_ID:-}" ] && run_line=$(printf '\n\nRun: %s/%s/actions/runs/%s' \
    "${GITHUB_SERVER_URL:-https://github.com}" "${GITHUB_REPOSITORY:-$STANDARDS_REPO}" "$GITHUB_RUN_ID")
  msg_body="Opened by the standards pin applier (scripts/apply-workflow-pins-remote.sh)."
  if [ "$DO_FIX_CONTENT" -eq 1 ]; then
    pins=0
    msg_body=$(printf '%s\n\nContent-only refresh (--fix-content): each stamped copy below takes its\ntemplate from %s at %s, keeps this repository'"'"'s\nlocal lines (the ones after a proven-cicd:local-next marker) and moves\nPROVEN_SHA to that commit. Its stamp and hashed body were checked equal to\nthe template'"'"'s before commit. No standards pin and no lock is changed.\n\n%s' \
      "$msg_body" "$PROVEN_REPO" "$PROVEN_SHA" "$(printf -- '- .github/workflows/%s\n' "$@")")
  fi
  [ "$pins" -eq 1 ] && msg_body=$(printf '%s\n\nRe-points this repository'"'"'s pinned references to %s reusable\nworkflows at %s, which is proven reachable from standards main and passes\nlock-selfcheck.sh.' "$msg_body" "$STANDARDS_REPO" "$TARGET_SHA")
  [ "$sq" -eq 1 ] && msg_body=$(printf '%s\n\nAdds .github/workflows/%s, the CICD Squabbler gate, pinned to the same\ncommit. Its chains job fails on a dependency cycle or a dead upstream.' "$msg_body" "$SQUABBLER_FILE")
  printf '%s\n' "$@" | grep -qx actions.lock && msg_body=$(printf '%s\n\nactions.lock is relocked in the same commit (scripts/relock-standards-pin.sh),\nso no workflow starts with a lock that does not match its pins.' "$msg_body")
  # Phase 3 of a hook repository: the hook's accepted files, or the review item.
  [ -n "$LAND_EXTRA_BODY" ] && msg_body=$(printf '%s\n\n%s' "$msg_body" "$LAND_EXTRA_BODY")
  msg_body="${msg_body}${run_line}"

  # The request body goes in whole via --input. `-F input=<json>` sends the
  # JSON as a STRING, which GitHub rejects as an invalid CreateCommitOnBranchInput
  # — that is how this path failed on every repo until 2026-10-02.
  resp=$(commit_payload "$repo" "$head_oid" "$msg_head" "$msg_body" "$dir" "$@" \
           | gh api graphql --input - 2>&1)
  oid=$(printf '%s' "$resp" | jq -r '.data.createCommitOnBranch.commit.oid // empty' 2>/dev/null)
  if ! [[ "$oid" =~ ^[0-9a-f]{40}$ ]]; then
    log "  land: createCommitOnBranch failed for ${repo}: $(printf '%s' "$resp" | head -c 300)"
    # Do not leave an empty branch behind for the next run to trip over.
    [ "$created" = 1 ] && gh api -X DELETE "repos/${repo}/git/refs/heads/${BRANCH_NAME}" >/dev/null 2>&1
    return 1
  fi

  pr=$(gh pr create --repo "$repo" --head "$BRANCH_NAME" --base "$base_branch" \
        --title "$msg_head" --body "$msg_body" \
        2>/dev/null) || { log "  land: PR already open or creation failed for ${repo}"; return 1; }
  # A review item carries its label. The labels API creates a missing label;
  # a failure is named after the URL, and the review item still stands.
  if [ -n "$LAND_LABEL" ]; then
    if ! gh api -X POST "repos/${repo}/issues/${pr##*/}/labels" -f "labels[]=${LAND_LABEL}" --silent >/dev/null 2>&1; then
      pr="${pr} (label ${LAND_LABEL} NOT applied)"
    fi
  fi
  echo "$pr"
}

# commit_payload <repo> <head_oid> <headline> <body> <dir> <files...> — print the
# complete createCommitOnBranch GraphQL request body, with `input` as an OBJECT.
commit_payload() {
  local repo="$1" head_oid="$2" headline="$3" body="$4" dir="$5"; shift 5
  local f
  {
  for f in "$@"; do
    jq -n --arg path ".github/workflows/$(basename "$f")" \
          --arg contents "$(base64 -w0 < "${dir}/${f}")" \
          '{path: $path, contents: $contents}'
  done
  # Phase 3 of a hook repository: its accepted files, at their own paths.
  for f in "${LAND_EXTRA[@]}"; do
    jq -n --arg path "$f" --arg contents "$(base64 -w0 < "${LAND_EXTRA_ROOT}/${f}")" \
          '{path: $path, contents: $contents}'
  done
  } | jq -s \
    --arg repo "$repo" --arg branch "$BRANCH_NAME" --arg oid "$head_oid" \
    --arg headline "$headline" --arg body "$body" '{
      query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
      variables: { input: {
        branch: { repositoryNameWithOwner: $repo, branchName: $branch },
        expectedHeadOid: $oid,
        message: { headline: $headline, body: $body },
        fileChanges: { additions: . } } } }'
}

# ---------------------------------------------------------------------------
# MAIN
# ---------------------------------------------------------------------------
# main [options] — audit remote standards pins and write a TSV census to
# stdout, or to --out. Under --fix, fetch the target commit locally if needed
# and create remote branches, commits and PRs for changed workflows and locks.
# Fetch, relock and PR failures become census statuses and processing continues;
# a relock failure prevents that repository's changes from being submitted.
# Recorded repository failures do not cause a non-zero exit status.
# Exits 1 on failed controls, authentication, target validation/fetch or repository
# enumeration, and 2 on an unknown option; --self-test exits with its test status.
main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --fix) DO_FIX=1 ;;
      --repair-illegal) REPAIR_ILLEGAL=1 ;;
      --to) TARGET_SHA="$2"; shift ;;
      --owners) OWNERS="$2"; CG_OWNERS_GIVEN=1; shift ;;
      --only) ONLY_REPO="$2"; shift ;;
      --out) OUT_FILE="$2"; shift ;;
      --limit) LIMIT="$2"; shift ;;
      --ensure-squabbler) ENSURE_SQUABBLER=1 ;;
      --no-health) HEALTH=0 ;;
      --proven-sha) PROVEN_SHA="$2"; shift ;;
      --fix-content) DO_FIX_CONTENT=1 ;;
      --hook-defer) HOOK_DEFER_DIR="$2"; shift ;;
      --hook-result) HOOK_RESULT_DIR="$2"; shift ;;
      --self-test) self_test; exit $? ;;
      -h|--help) sed -n '2,/^set -uo pipefail$/p' "$0" | sed '$d'; exit 0 ;;
      --ci-gate) CG_MODE=1 ;;
      --fix-ci-gate) CG_MODE=1; CG_FIX=1 ;;
      --suite) CG_SUITE="$2"; shift ;;
      --suite-sha) CG_SHA="$2"; shift ;;
      --skip) CG_SKIP="$2"; shift ;;
      *) log "unknown option: $1"; exit 2 ;;
    esac
    shift
  done

  # The CI-gate re-pin is its own mode too: it moves a proven-cicd pin and
  # never a standards pin, so it shares no pull request with the pin modes.
  if [ "$CG_MODE" -eq 1 ]; then
    if [ "$DO_FIX" -eq 1 ] || [ "$DO_FIX_CONTENT" -eq 1 ] || [ "$ENSURE_SQUABBLER" -eq 1 ] \
       || [ "$REPAIR_ILLEGAL" -eq 1 ] || [ -n "$PROVEN_SHA" ]; then
      log "--ci-gate and --fix-ci-gate cannot be combined with the pin or content modes."; exit 2
    fi
    gh_ok || { log "FATAL: gh is not authenticated. Probe with 'gh api user' by EXIT CODE."; exit 1; }
    cg_main "$CG_FIX"; exit $?
  fi
  if [ -n "$CG_SUITE$CG_SHA$CG_SKIP" ]; then log "--suite, --suite-sha and --skip need --ci-gate or --fix-ci-gate."; exit 2; fi

  # --fix-content is its own write mode: it touches stamped copies only, and
  # never a pin, a lock or a squabbler caller. Mixing it with the pin modes
  # would let one PR carry both, which is what the owner's hold forbids.
  if [ "$DO_FIX_CONTENT" -eq 1 ]; then
    if [ "$DO_FIX" -eq 1 ] || [ "$ENSURE_SQUABBLER" -eq 1 ] || [ "$REPAIR_ILLEGAL" -eq 1 ]; then
      log "--fix-content is content-only; it cannot be combined with --fix, --ensure-squabbler or --repair-illegal."; exit 2
    fi
    [ -n "$PROVEN_SHA" ] || { log "--fix-content needs --proven-sha <40-hex>: the commit whose templates are installed."; exit 2; }
    BRANCH_NAME="chore/refresh-proven-cicd-content"
  fi

  # The hook phases belong to the pin mode only (see POST-PIN-BUMP HOOK).
  if [ -n "$HOOK_DEFER_DIR" ] || [ -n "$HOOK_RESULT_DIR" ]; then
    [ "$DO_FIX" -eq 1 ] || { log "--hook-defer and --hook-result need --fix."; exit 2; }
    if [ -z "$HOOK_DEFER_DIR" ] || [ ! -d "$HOOK_DEFER_DIR" ]; then log "--hook-defer needs an existing directory."; exit 2; fi
    if [ -n "$HOOK_RESULT_DIR" ] && [ ! -d "$HOOK_RESULT_DIR" ]; then log "--hook-result needs an existing directory."; exit 2; fi
  fi

  # The controls run on EVERY invocation, not just --self-test. A census whose
  # classifier is broken is worse than no census, because it looks like data.
  log "== known-answer controls =="
  if ! self_test >&2; then
    log "FATAL: classifier controls failed. Refusing to produce a census."
    exit 1
  fi

  gh_ok || { log "FATAL: gh is not authenticated. Probe with 'gh api user' by EXIT CODE."; exit 1; }

  TARGET_SHA=$(resolve_target)
  [ -n "$TARGET_SHA" ] || { log "FATAL: could not resolve a target SHA."; exit 1; }
  validate_target "$TARGET_SHA" || exit 1
  # --to may name an older commit that predates the squabbler reusable; a
  # caller pinned there could never start (and with no lock, no relock would
  # catch it). validate_target has fetched the target into this checkout.
  if [ "$ENSURE_SQUABBLER" -eq 1 ] && ! target_has_squabbler "$TARGET_SHA"; then
    log "FATAL: --ensure-squabbler, but ${TARGET_SHA} has no .github/workflows/cicd-squabbler-reusable.yml; refusing to write callers to it."
    exit 1
  fi
  # The relock reads the target's reusables and lock from this checkout; a
  # shallow CI checkout may hold a different commit, so fetch it if needed.
  if [ "$DO_FIX" -eq 1 ] && ! git -C "$STANDARDS_ROOT" cat-file -e "${TARGET_SHA}^{commit}" 2>/dev/null; then
    git -C "$STANDARDS_ROOT" fetch -q --depth=1 origin "$TARGET_SHA" 2>/dev/null \
      || { log "FATAL: ${TARGET_SHA} is not in ${STANDARDS_ROOT} and could not be fetched; the lock relock needs it."; exit 1; }
  fi
  log "== target: ${TARGET_SHA} (reachable from ${STANDARDS_REPO} main; lock self-consistent) =="
  if [ -n "$HOOK_DEFER_DIR" ] && [ -z "$HOOK_RESULT_DIR" ]; then
    # Phase 1: phase 3 must re-derive against the SAME target, so record it. One
    # run per owner shares the directory: a later owner must use the same target.
    if [ -s "$HOOK_DEFER_DIR/target.sha" ] && [ "$(head -c 41 "$HOOK_DEFER_DIR/target.sha" | tr -d '\n')" != "$TARGET_SHA" ]; then
      log "FATAL: ${HOOK_DEFER_DIR}/target.sha names another target; pass --to \$(cat target.sha)."; exit 1
    fi
    printf '%s\n' "$TARGET_SHA" > "$HOOK_DEFER_DIR/target.sha" || { log "FATAL: cannot write ${HOOK_DEFER_DIR}/target.sha"; exit 1; }
  elif [ -n "$HOOK_RESULT_DIR" ]; then
    # Phase 3: the target, the deferrals and the results must all agree before
    # anything is walked. Any fault stops the run with nothing landed.
    if [ "$(head -c 41 "$HOOK_DEFER_DIR/target.sha" 2>/dev/null | tr -d '\n')" != "$TARGET_SHA" ]; then
      log "FATAL: the deferrals were made for another target than ${TARGET_SHA}; pass --to \$(cat target.sha)."; exit 1
    fi
    awp_hook_check || { log "FATAL: the hook results do not pair with the deferrals; nothing landed."; exit 1; }
    log "== MODE: --fix, hook-apply phase (only the deferred repositories) =="
  fi
  if [ "$DO_FIX" -eq 1 ]; then log "== MODE: --fix (will open PRs) =="
  elif [ "$DO_FIX_CONTENT" -eq 1 ]; then log "== MODE: --fix-content (will open content-only PRs; pins untouched) =="
  else log "== MODE: audit (writes nothing) =="; fi

  # Proven content census: the manifest at the pinned commit. Without it the
  # content census DEGRADES LOUDLY: the pin census still runs, the census gets
  # one CONTENT-CENSUS-FAILED row instead of content rows, and the run exits 1
  # at the end. An outage at proven-cicd cannot blind the pin census, and a
  # content census with no manifest never reads as clean.
  local content_failed=""
  if [ -n "$PROVEN_SHA" ]; then
    [[ $PROVEN_SHA =~ ^[0-9a-f]{40}$ ]] \
      || { log "FATAL: --proven-sha must be a 40-hex commit, got '${PROVEN_SHA}'."; exit 1; }
    local mraw; mraw=$(mktemp); PROVEN_MANIFEST=$(mktemp)
    if ! gh api "repos/${PROVEN_REPO}/contents/proven/manifest.json?ref=${PROVEN_SHA}" \
           -H 'Accept: application/vnd.github.raw' > "$mraw" 2>/dev/null; then
      content_failed="proven/manifest.json unreadable at ${PROVEN_REPO}@${PROVEN_SHA}"
    elif ! manifest_tsv "$mraw" > "$PROVEN_MANIFEST"; then
      content_failed="proven/manifest.json at ${PROVEN_REPO}@${PROVEN_SHA} is not a valid proven-cicd/manifest/v1"
    fi
    rm -f "$mraw"
    if [ -n "$content_failed" ]; then
      rm -f "$PROVEN_MANIFEST"; PROVEN_MANIFEST=""
      log "ERROR: ${content_failed}. No content census; the pin census continues and the run will end red."
    else
      log "== proven content: $(wc -l < "$PROVEN_MANIFEST") artifact(s) at ${PROVEN_REPO}@${PROVEN_SHA} $([ "$DO_FIX_CONTENT" -eq 1 ] && echo "(refresh)" || echo "(census only)") =="
    fi
  fi

  local tsv; tsv=$(mktemp)
  printf 'REPO\tWORKFLOW\tSTATUS\tDETAIL\n' > "$tsv"
  [ -n "$content_failed" ] && printf -- '-\t-\tCONTENT-CENSUS-FAILED\t%s\n' "$content_failed" >> "$tsv"

  WORKDIR=$(mktemp -d); trap 'rm -rf "${WORKDIR:-}"' EXIT
  local repos n=0
  if [ -n "$HOOK_RESULT_DIR" ]; then
    # Phase 3 walks only the repositories phase 1 deferred, for the owners given.
    repos=$(awp_deferrals | cut -f2 | sort -u | while IFS= read -r r; do
      ol="${OWNERS,,}"; ro="${r%%/*}"; case ",${ol}," in *",${ro,,},"*) printf '%s\n' "$r" ;; esac
    done)
    if [ -z "$repos" ]; then
      log "== no deferral for ${OWNERS}; nothing to do =="
      if [ -n "$OUT_FILE" ]; then cp "$tsv" "$OUT_FILE"; else cat "$tsv"; fi
      rm -f "$tsv" "${PROVEN_MANIFEST:-}"; return 0
    fi
  elif [ -n "$ONLY_REPO" ]; then
    # An explicit repository must exist and be readable with this credential. Without
    # this, a typo, a rename or an inaccessible repository reaches fetch_workflows,
    # whose GraphQL answer for a null repository is an EMPTY tree (a valid answer for
    # a repo with no workflows): one repository "walked", a header-only census, exit 0.
    if [[ ! "$ONLY_REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
      log "FATAL: --only must be owner/name, got '${ONLY_REPO}'."
      exit 1
    fi
    if ! gh api "repos/${ONLY_REPO}" --jq '.default_branch' >/dev/null 2>&1; then
      log "FATAL: --only ${ONLY_REPO}: repository not found or not accessible with this credential. Refusing to report a clean run that walked nothing."
      exit 1
    fi
    repos="$ONLY_REPO"
  elif ! repos=$(list_repos); then
    log "FATAL: repository enumeration failed for ${OWNERS}. Refusing to report a partial census."
    exit 1
  fi
  [ -n "$repos" ] || { log "FATAL: enumerated zero repositories for ${OWNERS} (rate limit or auth?). Refusing to report an empty census."; exit 1; }

  local repo walked=0
  for repo in $repos; do
    # Audit: n counts repos walked. Fix (either mode): n counts repos a PR is attempted in.
    [ "$LIMIT" -gt 0 ] && [ "$n" -ge "$LIMIT" ] && break
    walked=$((walked+1)); [ "$DO_FIX" -eq 1 ] || [ "$DO_FIX_CONTENT" -eq 1 ] || n=$((n+1))
    local rdir="${WORKDIR}/$(echo "$repo" | tr '/' '_')"
    # Health rows come first and for EVERY repository walked: nothing below (a
    # failed fetch, no workflows, a pin-free repo) can hide them.
    repo_health "$repo" "$tsv"
    if ! fetch_workflows "$repo" "$rdir"; then
      log "  FETCH-FAILED ${repo}: workflows could not be read; NOT classified"
      printf '%s\t-\tFETCH-FAILED\t-\n' "$repo" >> "$tsv"
      continue
    fi
    local found=0 changed=() wf base st detail
    shopt -s nullglob
    for wf in "$rdir"/*.yml "$rdir"/*.yaml; do
      found=1
      base=$(basename "$wf")
      # A stamped proven-cicd copy gets its own row. Only --fix-content rewrites
      # one, and only from a BEHIND-CONTENT state.
      if [ -n "$PROVEN_MANIFEST" ]; then
        local cst
        cst=$(content_state "$wf" "$PROVEN_MANIFEST")
        [ -n "$cst" ] && printf '%s\t%s\t%s\n' "$repo" "$base" "$cst" >> "$tsv"
        if [ "$DO_FIX_CONTENT" -eq 1 ] && [ "${cst%%$'\t'*}" = BEHIND-CONTENT ]; then
          local rst epb epa; epb=$(env_pin_values "$wf" "$TARGET_SHA")
          rst=$(refresh_copy "$rdir" "$wf")
          printf '%s\t%s\t%s\n' "$repo" "$base" "$rst" >> "$tsv"
          if [ "${rst%%$'\t'*}" = CONTENT-REFRESHED ]; then
            changed+=("$base")
            # The refresh replaces the copy with the template, so an env pin it carried can
            # move with it. The census below reads the refreshed copy; say what changed.
            epa=$(env_pin_values "$wf" "$TARGET_SHA")
            [ "$epb" = "$epa" ] || printf '%s\t%s\tENV-PIN-REFRESH-MOVED\tthe content refresh changed the env pins; before [%s] after [%s]; the census never re-points them, review before merging\n' \
              "$repo" "$base" "$(printf '%s\n' "$epb" | env_pin_brief)" "$(printf '%s\n' "$epa" | env_pin_brief)" >> "$tsv"
          fi
        fi
      fi
      # Env-var pins (STANDARDS_PIN, CANON_REF) are counted for every workflow, even
      # one with no `uses:` pin (so before the NONE skip). Census only, every mode.
      local epl
      while IFS= read -r epl; do
        [ -n "$epl" ] && printf '%s\t%s\t%s\n' "$repo" "$base" "$epl" >> "$tsv"
      done < <(env_pin_rows "$wf" "$TARGET_SHA")
      st=$(classify_file "$wf" "$TARGET_SHA" | sort | tr '\n' ',' ); st="${st%,}"
      [ "$st" = "NONE" ] && continue
      detail=""
      case ",$st," in *,BEHIND,*)
        detail=$(refine_behind "$wf" | tr '\n' ' ')
        [ -n "$detail" ] && st="${st},DEAD-REF"
      ;; esac
      printf '%s\t%s\t%s\t%s\n' "$repo" "$base" "$st" "$detail" >> "$tsv"

      # A stamped copy's hashed body is proven-cicd's, not this applier's: a
      # re-pin would make it drift from its own stamp. It is held and named.
      if [ "$DO_FIX" -eq 1 ] && [ "$(stamp_line_of "$wf")" -gt 0 ]; then
        needs_rewrite "$st" && printf '%s\t%s\tSTAMPED-PIN-HELD\t%s\n' "$repo" "$base" \
          "stamped proven-cicd copy; refreshed by --fix-content, never re-pinned" >> "$tsv"
        continue
      fi
      if [ "$DO_FIX" -eq 1 ]; then
        local before; before=$(cat "$wf")
        if needs_rewrite "$st"; then rewrite_pins "$wf" "$TARGET_SHA"; fi
        if [ "$REPAIR_ILLEGAL" -eq 1 ]; then
          case ",$st," in *,ILLEGAL,*) rewrite_illegal "$wf" "$TARGET_SHA" ;; esac
        fi
        [ "$before" != "$(cat "$wf")" ] && changed+=("$base")
      fi
    done
    shopt -u nullglob
    # A standards lock record under the former owner's id is reported, never
    # rewritten here (census only, in every mode).
    if [ -f "$rdir/actions.lock" ]; then
      local ost; ost=$(lock_owner_state "$rdir/actions.lock")
      [ -n "$ost" ] && printf '%s\tactions.lock\t%s\n' "$repo" "$ost" >> "$tsv"
    elif [ -f "$rdir/.actions.lock.unread" ]; then
      printf '%s\tactions.lock\tOWNER-ID-UNREAD\tlisted in the tree but not materialised (blob without text, or undecodable); not judged\n' "$repo" >> "$tsv"
    fi
    # A deed line over the grammar's octet cap is reported, never rewritten (census
    # only, in every mode). An unreadable deed is reported as such, not as clean.
    # Every root `*_chora.deed` is judged under its OWN file name (the stem need not
    # be the repository's name).
    local dfile dbase dst
    for dfile in "$rdir"/.deed-*; do
      [ -e "$dfile" ] || continue
      dbase="${dfile##*/.deed-}"
      case "$dbase" in
        LISTING.unread)
          printf '%s\t(root listing)\tDEED-OVERCAP-UNREAD\tthe repository root could not be listed, so its deeds were not looked for; not judged\n' "$repo" >> "$tsv" ;;
        *.unread)
          printf '%s\t%s\tDEED-OVERCAP-UNREAD\tthe deed could not be read whole (a blob without text, truncated, or too large to read); not judged\n' "$repo" "${dbase%.unread}" >> "$tsv" ;;
        *)
          dst=$(deed_overcap "$dfile")
          [ -n "$dst" ] && printf '%s\t%s\t%s\n' "$repo" "$dbase" "$dst" >> "$tsv" ;;
      esac
    done
    [ "$found" -eq 0 ] && [ "$ENSURE_SQUABBLER" -eq 0 ] && continue

    # The squabbler gate rides with the re-pin (see ENSURE-SQUABBLER above).
    if [ "$ENSURE_SQUABBLER" -eq 1 ]; then
      local sqst; sqst=$(squabbler_state "$rdir" "$TARGET_SHA" "$REPAIR_ILLEGAL")
      # A file of that name that does not run the gate is the repo's own
      # workflow: never overwrite it.
      [ "$sqst" = MISSING ] && [ -e "${rdir}/${SQUABBLER_FILE}" ] && sqst="DEFERRED:NAME-TAKEN"
      if [ "$sqst" = MISSING ]; then
        local isfork
        isfork=$(gh api "repos/${repo}" --jq '.fork' 2>/dev/null || echo unknown)
        case "$isfork" in
          false)
            if [ "$DO_FIX" -eq 1 ]; then
              write_squabbler_caller "${rdir}/${SQUABBLER_FILE}" "$TARGET_SHA"
              changed+=("$SQUABBLER_FILE"); sqst=ADDED
            fi ;;
          true) sqst=FORK ;;
          *) sqst="DEFERRED:FORK-UNKNOWN" ;;
        esac
      fi
      printf '%s\t%s\tSQUABBLER-%s\t-\n' "$repo" "$SQUABBLER_FILE" "$sqst" >> "$tsv"
    fi
    [ "$found" -eq 0 ] && [ "${#changed[@]}" -eq 0 ] && continue

    # The lock must follow the pins. Re-pointing `uses:` alone leaves
    # actions.lock keyed to the old standards commit: check-lock-sync.sh
    # rejects it and GitHub refuses the run at startup (jobs=0). Measured
    # 2026-10-14: 200 of 368 governance callers carry a lock, and this applier
    # used to fetch and commit only *.yml, so every fix-mode PR to one of them
    # would have stopped its reusable-calling workflows. relock is fail-closed;
    # a repo whose lock cannot follow is reported and NOT landed.
    if [ "$DO_FIX" -eq 1 ] && [ "${#changed[@]}" -gt 0 ] && [ -f "$rdir/actions.lock" ]; then
      local lock_before; lock_before=$(cat "$rdir/actions.lock")
      local relog relock_rc=0
      relog=$(bash "$RELOCK" --to "$TARGET_SHA" --standards "$STANDARDS_ROOT" "$rdir" 2>&1) || relock_rc=$?
      log "$relog"
      if [ "$relock_rc" -ne 0 ]; then
        log "  LOCK-REFUSED ${repo}: actions.lock cannot follow the new pins; NOT landed"
        printf '%s\t-\tLOCK-REFUSED\t%s\n' "$repo" "$(printf '%s' "$relog" | grep -m1 -o 'REFUSED ([^)]*)' | tr '\t' ' ')" >> "$tsv"
        continue
      fi
      # Leaves standards cannot repair stay as they were; the census names them,
      # because the workflows that use them still fail at startup until a lock
      # regeneration gives them a tag.
      if printf '%s' "$relog" | grep -q 'SELF-SHA-LEAF left'; then
        printf '%s\tactions.lock\tLEAF-UNREPAIRED\t%s\n' "$repo" \
          "$(printf '%s' "$relog" | sed -n 's/.*SELF-SHA-LEAF left[^:]*://p' | head -1 | sed 's/^ *//')" >> "$tsv"
      fi
      [ "$lock_before" != "$(cat "$rdir/actions.lock")" ] && changed+=("actions.lock")
    fi

    # A repository with a post-pin-bump hook is never landed straight from here.
    if [ "$DO_FIX" -eq 1 ] && [ "${#changed[@]}" -gt 0 ] && awp_has_hook "$repo"; then
      n=$((n+1))
      local hrow
      if [ -z "$HOOK_DEFER_DIR" ]; then
        hrow=$(printf 'HOOK-NOT-DEFERRED\tthe repository has %s; run with --hook-defer (see POST-PIN-BUMP HOOK)' "$HOOK_SCRIPT")
      elif [ -z "$HOOK_RESULT_DIR" ]; then
        hrow=$(awp_defer "$repo" "$rdir" "${changed[@]}")
      else
        awp_hook_land "$repo" "$rdir" "${changed[@]}" > "$WORKDIR/hrow"; hrow=$(cat "$WORKDIR/hrow")
      fi
      log "  ${hrow%%$'\t'*} ${repo}: ${hrow#*$'\t'}"
      printf '%s\t-\t%s\n' "$repo" "$hrow" >> "$tsv"
      continue
    fi
    if { [ "$DO_FIX" -eq 1 ] || [ "$DO_FIX_CONTENT" -eq 1 ]; } && [ "${#changed[@]}" -gt 0 ]; then
      n=$((n+1))
      local url
      if url=$(land_pr "$repo" "$rdir" "${changed[@]}"); then
        log "  OPENED ${repo}: ${url}"
        printf '%s\t-\tPR-OPENED\t%s\n' "$repo" "$url" >> "$tsv"
      else
        printf '%s\t-\tPR-FAILED\t-\n' "$repo" >> "$tsv"
      fi
    fi
  done

  # Phase 3: a deferral whose repository no longer needs a re-point is named.
  if [ -n "$HOOK_RESULT_DIR" ]; then
    local dr
    while IFS= read -r dr; do
      if [ -z "$dr" ] || [ -n "${AWP_SEEN[$dr]:-}" ]; then continue; fi
      printf '%s\t-\tHOOK-DEFERRAL-UNUSED\tthe re-derivation changed nothing; nothing landed\n' "$dr" >> "$tsv"
    done <<< "$repos"
  fi

  log "== walked ${walked} repo(s); ${n} counted against --limit ${LIMIT} =="
  # Counts are reported at LANDED, never at PR-open: 545 merged/week means
  # throughput is fine; 249 PRs open and unmerged is an abandoned campaign.
  log "== summary by status =="
  awk -F'\t' 'NR>1{c[$3]++} END{for(k in c) printf "   %-28s %d\n", k, c[k]}' "$tsv" >&2

  if [ -n "$OUT_FILE" ]; then cp "$tsv" "$OUT_FILE"; log "== census: ${OUT_FILE} =="; else cat "$tsv"; fi
  rm -f "$tsv" "${PROVEN_MANIFEST:-}"
  if [ "$AWP_HOOK_FAILED" -ne 0 ]; then
    log "FAILED: a hook result was refused (see the HOOK-* rows); nothing was landed for it."
    exit 1
  fi
  if [ -n "$content_failed" ]; then
    log "FAILED: the content census did not run (${content_failed}); the pin census above is complete."
    exit 1
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
