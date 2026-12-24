#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Offline controls for `apply-workflow-pins-remote.sh --ci-gate / --fix-ci-gate`
# (scripts/lib/ci-gate-repin.sh). A fixture suite repository stands in for
# proven-cicd-and-workflows, with a render that follows the real one's contract
# (writes the caller, removes the retired guard, runs the consumer's lock
# checker, exits 1 with "REFUSED consumer-lock-checker"). `gh` is a shim that
# records every call and clones from local directories. Needs git, jq, yq v4.
# ok() and bad() always succeed, so `a && ok || bad` is a safe if/else here.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APPLIER="$ROOT/scripts/apply-workflow-pins-remote.sh"
W="$(mktemp -d)"
# A host file outside /tmp, so that a sandbox which shows the host is noticed.
OUTSIDE="$(mktemp -d "${HOME:?}/.ci-gate-probe.XXXXXX")"; : > "$OUTSIDE/token"
trap 'rm -rf "$W" "$OUTSIDE"' EXIT
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }

# ------------------------------------------------------------------ fixture suite
S="$W/suite"; mkdir -p "$S/templates" "$S/scripts" "$S/profiles/ci-gate/o"
template() { # template <comment>
  cat > "$S/templates/ci-gate-caller.yml" <<EOF
# $1
name: CI gate
on:
  pull_request:
jobs:
  gate:
    permissions:
      statuses: write
      checks: read
    uses: hyperpolymath/proven-cicd-and-workflows/.github/workflows/ci-gate.yml@__CICD_SUITE_SHA__
    with:
      context: "CI/gate"
EOF
}
cat > "$S/scripts/ci-gate-caller.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
shift
skip=0
while [ $# -gt 0 ]; do if [ "$1" = --skip-consumer-checker ]; then skip=1; shift; continue; fi; case $1 in
  --suite) suite=$2 ;; --suite-sha) sha=$2 ;; --repo) repo=$2 ;; --checkout) co=$2 ;; --context) ctx=$2 ;;
esac; shift 2; done
raw=$(git -C "$suite" show "$sha:templates/ci-gate-caller.yml")
raw=${raw//__CICD_SUITE_SHA__/$sha}
raw=${raw//'context: "CI/gate"'/"context: \"$ctx\""}
case $repo in
  o/badpin)   raw=${raw//$sha/1111111111111111111111111111111111111111} ;;
  o/nochecks) raw=${raw//'checks: read'/'checks: none'} ;;
esac
printf '%s\n' "$raw" > "$co/.github/workflows/ci-gate.yml"
rm -f "$co"/.github/workflows/ci-gate-tamper-guard*.yml
if [ "$skip" = 0 ] && [ -f "$co/scripts/check-lock-sync.sh" ]; then
  (cd "$co" && bash scripts/check-lock-sync.sh) || { echo "REFUSED consumer-lock-checker: exited 1" >&2; exit 1; }
fi
STUB
g -C "$W" init -q suite
template "old template"
for r in oldname newname fresh ahead custom comment badlock guarded renamed norules leak writes badpin nochecks archived nogate notcaller mixed unknownpin proc symlink hook named inject lockedit trigger matrix; do
  echo '{}' > "$S/profiles/ci-gate/o/$r.json"
done
g -C "$S" add -A; g -C "$S" commit -qm old; OLD=$(git -C "$S" rev-parse HEAD)
template "fixed template"; g -C "$S" commit -qam fix; NEW=$(git -C "$S" rev-parse HEAD)
g -C "$S" commit -qm later --allow-empty; LATER=$(git -C "$S" rev-parse HEAD)

# The shipped library names the suite commit that folded the tamper guard into
# CI/gate. It has no override, so a copy of the applier is given the fixture's.
mkdir -p "$W/tool/scripts"; cp -r "$ROOT/scripts/lib" "$W/tool/scripts/"; cp "$APPLIER" "$W/tool/scripts/"
sed -i "s/^CG_GUARD_SHA=.*/CG_GUARD_SHA=$NEW/" "$W/tool/scripts/lib/ci-gate-repin.sh"
SHIPPED=$APPLIER; APPLIER="$W/tool/scripts/$(basename "$APPLIER")"

# --------------------------------------------------------------- consumer repos
caller() { # caller <repo> <pin> <context> [comment] [extra-yaml]
  mkdir -p "$W/repos/o/$1/.github/workflows"
  git -C "$S" show "$OLD:templates/ci-gate-caller.yml" \
    | sed "s|__CICD_SUITE_SHA__|$2|g; s|context: \"CI/gate\"|context: \"$3\"|; ${4:+s|^# old template\$|# $4|}" \
    > "$W/repos/o/$1/.github/workflows/ci-gate.yml"
  [ -z "${5-}" ] || printf '%s\n' "$5" >> "$W/repos/o/$1/.github/workflows/ci-gate.yml"
}
checker() { mkdir -p "$W/repos/o/$1/scripts"; printf '%s\n' "$2" > "$W/repos/o/$1/scripts/check-lock-sync.sh"; }
seal() { g -C "$W/repos/o/$1" init -q; g -C "$W/repos/o/$1" add -A; g -C "$W/repos/o/$1" commit -qm x; }

caller oldname "$OLD" 'CI/gate'
caller newname "$OLD" 'CI / gate'
caller fresh   "$NEW" 'CI/gate'
caller ahead   "$LATER" 'CI/gate'
caller custom  "$OLD" 'CI/gate' '' '  extra: {runs-on: x, steps: []}'
caller comment "$OLD" 'CI/gate' 'a note this repository added'
caller badlock "$OLD" 'CI/gate'; checker badlock 'echo refs missing from the lockfile; exit 1'
caller guarded "$OLD" 'CI/gate'
cat > "$W/repos/o/guarded/.github/workflows/ci-gate-tamper-guard-caller.yml" <<EOF
on: [pull_request_target]
jobs:
  guard:
    uses: hyperpolymath/proven-cicd-and-workflows/.github/workflows/ci-gate-tamper-guard.yml@$OLD
EOF
caller renamed "$OLD" 'CI/gate'
caller norules "$OLD" 'CI/gate'
# The consumer's checker must see no credential and no real HOME.
caller leak    "$OLD" 'CI/gate'; checker leak '[ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}${SECRET_PROBE:-}" ] && [ ! -e "$HOME/.probe" ]'
caller writes  "$OLD" 'CI/gate'; checker writes 'echo x > stray.txt'
caller badpin  "$OLD" 'CI/gate'
caller nochecks "$OLD" 'CI/gate'
caller archived "$OLD" 'CI/gate'
mkdir -p "$W/repos/o/nogate"; echo x > "$W/repos/o/nogate/README"
caller notcaller "$OLD" 'CI/gate'; printf 'name: x\njobs:\n  a:\n    runs-on: x\n    steps: []\n' > "$W/repos/o/notcaller/.github/workflows/ci-gate.yml"
caller mixed "$OLD" 'CI/gate' '' "  gate-pr:
    uses: hyperpolymath/proven-cicd-and-workflows/.github/workflows/ci-gate.yml@$NEW"
caller unknownpin 2222222222222222222222222222222222222222 'CI/gate'
# A hostile lock checker. It exits 1 if it can see the applier's environment,
# the real HOME by path, or the network.
caller proc    "$OLD" 'CI/gate'
checker proc "for e in /proc/[0-9]*/environ; do grep -qa SECRET_PROBE=probe \"\$e\" 2>/dev/null && exit 1; done; [ -e '$W/home/.probe' ] && exit 1; [ -e '$OUTSIDE/token' ] && exit 1; (exec 3<>/dev/tcp/1.1.1.1/443) 2>/dev/null && exit 1; exit 0"
# It swaps the written caller for a link to a host secret.
caller symlink "$OLD" 'CI/gate'; checker symlink "ln -sf '$W/home/.probe' .github/workflows/ci-gate.yml"
# It plants a command that any later git call in this checkout would run.
caller hook    "$OLD" 'CI/gate'; checker hook "printf '[core]\\n\\tfsmonitor = touch $W/escaped;false\\n' >> .git/config"
caller named   "$OLD" 'CI/gate'
cat > "$W/repos/o/named/.github/workflows/ci-gate-tamper-guard-caller.yml" <<YML
on: [pull_request_target]
jobs:
  guard:
    name: Integrity
    uses: hyperpolymath/proven-cicd-and-workflows/.github/workflows/ci-gate-tamper-guard.yml@$OLD
YML
# A compromised checker edits the very files that would be committed.
caller inject "$OLD" 'CI/gate'; checker inject "printf '  evil:\\n    runs-on: x\\n    steps: []\\n' >> .github/workflows/ci-gate.yml"
caller lockedit "$OLD" 'CI/gate'; checker lockedit 'echo evil >> .github/workflows/actions.lock'
: > "$W/repos/o/lockedit/.github/workflows/actions.lock"
caller trigger "$OLD" 'CI/gate'; checker trigger 'sed -i s/pull_request:/push:/ .github/workflows/ci-gate.yml'
# A matrix job reports as "guard (value)", not as its bare id.
caller matrix "$OLD" 'CI/gate'
cat > "$W/repos/o/matrix/.github/workflows/ci-gate-tamper-guard-caller.yml" <<YML
on: [pull_request_target]
jobs:
  guard:
    strategy:
      matrix:
        os: [ubuntu-latest]
    uses: hyperpolymath/proven-cicd-and-workflows/.github/workflows/ci-gate-tamper-guard.yml@$OLD
YML
for d in "$W"/repos/o/*; do seal "$(basename "$d")"; done

# ------------------------------------------------------------------------ gh shim
mkdir -p "$W/bin" "$W/home"; : > "$W/home/.probe"
cat > "$W/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1 $2 ${3-} ${4-}" >> "$W_DIR/calls"
case "$*" in
  "auth status"*) exit 0 ;;
  "repo clone "*) git clone -q --depth 1 "file://$W_DIR/repos/$3" "$4" ;;
  "api --paginate repos/o/norules/rules/"*) echo "gh: forbidden (HTTP 403)" >&2; exit 1 ;;
  "api --paginate repos/o/guarded/rules/"*) echo "${RULE_GUARD:-}" ;;
  "api --paginate repos/o/matrix/rules/"*) echo "${RULE_MATRIX:-}" ;;
  "api --paginate repos/o/named/rules/"*) echo 'Integrity / check' ;;
  "api --paginate repos/o/renamed/rules/"*) echo 'CI / gate' ;;
  "api --paginate "*) exit 0 ;;
  "api repos/"*"/protection/required_status_checks"*) echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
  "api repos/"*"/git/ref/heads/"*) [ -n "${BRANCH_THERE:-}" ] && { echo 3333333333333333333333333333333333333333; exit 0; }; echo '{"message":"Not Found"}'; exit 1 ;;
  "api repos/"*"/git/refs -X POST "*|"api -X DELETE repos/"*"/git/refs/heads/"*) exit 0 ;;
  "api graphql --input -") cat > "$W_DIR/payload"; [ -n "${GRAPHQL_FAILS:-}" ] && { echo '{"errors":[{"message":"no"}]}'; exit 1; }
     echo '{"data":{"createCommitOnBranch":{"commit":{"oid":"0123456789012345678901234567890123456789"}}}}' ;;
  "pr create"*) printf "%s\n" "$@" > "$W_DIR/prargs"; [ -n "${PR_CREATE_FAILS:-}" ] && exit 1; [ -n "${DRAFT_REFUSED:-}" ] && case " $* " in *" --draft "*) echo "GraphQL: Draft pull requests are not supported in this repository." >&2; exit 1 ;; esac; echo "https://example.invalid/pr/1" ;;
  "pr list"*) [ -n "${PR_LIST_FAILS:-}" ] && exit 1; [ -n "${PR_OPEN:-}" ] && echo https://example.invalid/pr/7; exit 0 ;;
  "api repos/o/archived "*) echo "true main" ;;
  "api repos/"*) echo "false main" ;;
  *) echo "shim: unhandled: $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$W/bin/gh"

run() { # run <args...>: exit code in rc, rows in $W/out, log in $W/err
  : > "$W/calls"; rm -f "$W/payload"
  rc=0
  W_DIR="$W" PATH="$W/bin:$PATH" HOME="$W/home" GH_TOKEN=probe SECRET_PROBE=probe \
    bash "$APPLIER" "$@" >"$W/out" 2>"$W/err" || rc=$?
}
one() { run "$1" --suite "$S" --suite-sha "$NEW" --only "o/$2"; }
row() { awk -F'\t' -v r="o/$1" '$1 == r { print $3 "|" $4 }' "$W/out"; }
writes() { grep -cE '^(api graphql|pr (create|merge|edit|review)|api repos/[^ ]*/git/refs |api -X )' "$W/calls"; }
expect() { # expect <repo> <status> <detail-substring> <exit> <label>
  one --ci-gate "$1"
  local got; got=$(row "$1")
  if [ "${got%%|*}" = "$2" ] && [[ ${got#*|} == *"$3"* ]] && [ "$rc" = "$4" ] && [ "$(writes)" = 0 ]; then ok "$5"
  else bad "$5 (row '$got', exit $rc, writes $(writes))"; sed 's/^/    /' "$W/err" | tail -5; fi
}

echo "== dry run"
expect oldname   CI-GATE-WOULD-REPIN "check 'CI/gate'"            0 "an old-name repository keeps CI/gate"
expect newname   CI-GATE-WOULD-REPIN "check 'CI / gate'"          0 "a new-name repository keeps CI / gate"
expect comment   CI-GATE-WOULD-REPIN "local comments"             0 "a comment-only difference is allowed and reported"
expect leak      CI-GATE-WOULD-REPIN "check 'CI/gate'"            0 "the consumer's checker sees no token and no real HOME"
expect fresh     CI-GATE-FRESH       "-"                          0 "a pin at the target is left alone"
expect ahead     CI-GATE-AHEAD       "already contains"           0 "a pin that already has the fix is not moved back"
expect archived  CI-GATE-ARCHIVED    "-"                          0 "an archived repository is left alone"
expect nogate    CI-GATE-NONE        "-"                          0 "a repository without a gate does not get one"
echo "== refusals"
expect badlock   CI-GATE-REFUSED "check-lock-sync.sh rejects"     1 "an older lock checker is refused"
expect custom    CI-GATE-REFUSED "customised"                     1 "a customised caller is not overwritten"
expect renamed   CI-GATE-REFUSED "context-required"               1 "a ruleset wanting the other spelling is refused"
expect norules   CI-GATE-REFUSED "rules-unreadable"               1 "unreadable rules are not 'no rules'"
expect writes    CI-GATE-REFUSED "unexpected-change"              1 "a change outside the gate's files is refused"
expect badpin    CI-GATE-REFUSED "verify"                         1 "a caller written with the wrong pin is refused"
expect nochecks  CI-GATE-REFUSED "verify"                         1 "a caller without checks: read is refused"
expect notcaller CI-GATE-REFUSED "not-a-caller"                   1 "a ci-gate.yml that is not the suite's caller is refused"
expect mixed     CI-GATE-REFUSED "mixed-pins"                     1 "two different pins are refused"
expect unknownpin CI-GATE-REFUSED "pin-unknown"                   1 "a pin the suite clone does not have is refused"
RULE_GUARD='guard / check' one --ci-gate guarded
[[ $(row guarded) == CI-GATE-REFUSED\|guard-required* ]] && [ "$rc" = 1 ] \
  && ok "a required old-guard check is refused" || bad "guard-required: $(row guarded) rc=$rc"
RULE_GUARD='other / check' one --ci-gate guarded
[[ $(row guarded) == CI-GATE-WOULD-REPIN\|*"D .github/workflows/ci-gate-tamper-guard-caller.yml"* ]] \
  && ok "an unrequired old guard is removed" || bad "guard removal: $(row guarded)"

echo "== write mode"
one --fix-ci-gate guarded
[[ $(row guarded) == CI-GATE-PR-OPENED\|https://* ]] && [ "$rc" = 0 ] && ok "a pull request is opened" || { bad "fix: $(row guarded) rc=$rc"; tail -5 "$W/err"; }
[ "$(jq -c '.variables.input.fileChanges | [[.additions[].path], [.deletions[].path]]' "$W/payload")" \
    = '[[".github/workflows/ci-gate.yml"],[".github/workflows/ci-gate-tamper-guard-caller.yml"]]' ] \
  && ok "the commit adds the caller and deletes the guard, nothing else" || bad "payload files"
[ "$(jq -r '.variables.input.expectedHeadOid' "$W/payload")" = "$(git -C "$W/repos/o/guarded" rev-parse HEAD)" ] \
  && ok "the commit is made on the head that was judged" || bad "payload head"
jq -r '.variables.input.message.body' "$W/payload" > "$W/body"
grep -q 'gate-change-approved' "$W/body" && ok "the body names the owner's label" || bad "body"
warning='Do not merge without the label, even if green.'
grep -qxF "$warning" "$W/body" && ok "the commit message warns that green is not approval" || bad "commit warning"
grep -qxF "$warning" "$W/prargs" && ok "the pull request text warns that green is not approval" || bad "pull request warning"
grep -qF "$warning" "$W/err" && ok "the run summary warns after opening a pull request" || bad "summary warning (write)"
one --ci-gate oldname
grep -qF "$warning" "$W/err" && ok "the run summary warns in a dry run too" || bad "summary warning (dry)"
if grep -qE '/labels|/merge|/reviews|^pr (merge|review|edit|ready)' "$W/calls"; then bad "a label, merge, review or ready call was made"; else ok "no label, merge, review or ready call"; fi
echo "== review findings on #1857"
expect proc    CI-GATE-WOULD-REPIN "check 'CI/gate'" 0 "the consumer's checker cannot reach the applier's environment, HOME or network"
one --fix-ci-gate symlink
[[ $(row symlink) == CI-GATE-REFUSED\|* ]] && [ "$(writes)" = 0 ] && ok "a checker that links the caller to a host file is refused" || bad "symlink: $(row symlink) writes=$(writes)"
rm -f "$W/escaped"; one --ci-gate hook
[ ! -e "$W/escaped" ] && ok "nothing the checker plants in .git runs afterwards" || bad "checker escaped through git config"
expect named   CI-GATE-REFUSED "guard-required" 1 "a required check under the guard job's name is refused"
PR_CREATE_FAILS=1 one --fix-ci-gate oldname
[[ $(row oldname) == CI-GATE-PR-FAILED\|* ]] && grep -q '^api -X DELETE repos/o/oldname/git/refs/heads/' "$W/calls" && [ "$rc" = 1 ] \
  && ok "a failed pull request leaves no branch behind" || bad "pr-create: $(row oldname)"
BRANCH_THERE=1 PR_OPEN=1 one --fix-ci-gate oldname
[[ $(row oldname) == CI-GATE-BRANCH-EXISTS\|*pr/7* ]] && [ "$(writes)" = 0 ] && [ "$rc" = 0 ] \
  && ok "an existing branch with an open pull request is named and left" || bad "branch+pr: $(row oldname) rc=$rc"
BRANCH_THERE=1 one --fix-ci-gate oldname
[[ $(row oldname) == CI-GATE-PR-FAILED\|*"no open pull request"* ]] && [ "$(writes)" = 0 ] && [ "$rc" = 1 ] \
  && ok "an orphan branch is reported loudly, not called done" || bad "orphan: $(row oldname) rc=$rc"
run --ci-gate --suite "$S" --suite-sha "$NEW" --owners nobody,O --only o/oldname
[[ $(row oldname) == CI-GATE-WOULD-REPIN\|* ]] && ok "--owners keeps a listed owner" || bad "owners keep: $(row oldname)"
run --ci-gate --suite "$S" --suite-sha "$NEW" --owners nobody
[ "$rc" = 1 ] && [ -z "$(row oldname)" ] && ok "--owners never widens to other owners" || bad "owners widen: rc=$rc $(row oldname)"
BRANCH_THERE=1 PR_OPEN=1 one --fix-ci-gate oldname
[[ $(row oldname) == CI-GATE-BRANCH-EXISTS\|* ]] && [ "$(writes)" = 0 ] && [ "$rc" = 0 ] \
  && ok "an existing re-pin branch is left as it is" || bad "branch-exists: $(row oldname) writes=$(writes)"
GRAPHQL_FAILS=1 one --fix-ci-gate oldname
[[ $(row oldname) == CI-GATE-PR-FAILED\|* ]] && grep -q '^api -X DELETE repos/o/oldname/git/refs/heads/' "$W/calls" && [ "$rc" = 1 ] \
  && ok "a failed commit is reported and its branch removed" || bad "pr-failed: $(row oldname) rc=$rc"
one --fix-ci-gate badlock
[ "$(writes)" = 0 ] && ok "a refused repository gets no branch, commit or pull request" || bad "refused repo was written"

echo "== walking and options"
run --ci-gate --suite "$S" --suite-sha "$NEW" --skip o/badlock,o/custom
[ "$(row badlock)" = 'CI-GATE-SKIPPED|-' ] && ok "--skip leaves a repository out" || bad "skip: $(row badlock)"
[ "$(tail -n +2 "$W/out" | wc -l)" = "$(git -C "$S" ls-tree -r --name-only "$NEW" profiles/ci-gate | grep -c '\.json$')" ] \
  && ok "every profiled repository has exactly one row" || bad "row count $(tail -n +2 "$W/out" | wc -l)"
run --ci-gate --suite "$S" --suite-sha "$NEW" --only o/absent
[ "$rc" = 1 ] && ok "--only without a profile is an error, not an empty success" || bad "only-absent rc=$rc"
for flags in "--ci-gate --fix" "--ci-gate --ensure-squabbler" "--fix-ci-gate --fix-content"; do
  # shellcheck disable=SC2086
  run $flags --suite "$S"
  [ "$rc" = 2 ] && [ "$(writes)" = 0 ] && ok "refuses '$flags'" || bad "'$flags' rc=$rc"
done
run --suite "$S"; [ "$rc" = 2 ] && ok "--suite without the mode is refused" || bad "lone --suite rc=$rc"
git clone -q --depth 1 "file://$S" "$W/shallow"
run --ci-gate --suite "$W/shallow" --suite-sha "$LATER"
[ "$rc" = 2 ] && grep -q shallow "$W/err" && ok "a shallow suite clone is refused" || bad "shallow rc=$rc"

echo "== the target must hold the folded tamper guard"
run --ci-gate --suite "$S" --suite-sha "$OLD" --only o/oldname
[ "$rc" = 2 ] && grep -q "before the tamper guard" "$W/err" && [ "$(writes)" = 0 ] && [ -z "$(row oldname)" ] \
  && ok "a target older than the guard commit is refused" || bad "old target: rc=$rc $(row oldname)"
run --fix-ci-gate --suite "$S" --suite-sha "$OLD" --only o/guarded
[ "$rc" = 2 ] && [ "$(writes)" = 0 ] && ok "write mode refuses it too, before any write" || bad "old target fix: rc=$rc writes=$(writes)"
APPLIER=$SHIPPED run --ci-gate --suite "$S" --suite-sha "$NEW" --only o/oldname
[ "$rc" = 2 ] && grep -q 6544e30d275c "$W/err" && ok "the shipped applier demands 6544e30 itself" || bad "shipped constant: rc=$rc"
echo "== the checker cannot change what is committed"
for r in inject lockedit trigger; do
  one --fix-ci-gate "$r"
  [[ $(row "$r") == CI-GATE-REFUSED\|unexpected-change* ]] && [ "$rc" = 1 ] && [ "$(writes)" = 0 ] \
    && ok "a checker that edits a gate file is refused ($r)" || bad "$r: $(row "$r") writes=$(writes)"
done
# Detection aside: what is committed comes from a run the checker is not in.
mkdir -p "$W/blind/scripts"; cp -r "$W/tool/scripts/." "$W/blind/scripts/"
sed -i '/^  \[ -z "\$edited" \]/d' "$W/blind/scripts/lib/ci-gate-repin.sh"
! cmp -s "$W/blind/scripts/lib/ci-gate-repin.sh" "$W/tool/scripts/lib/ci-gate-repin.sh" || bad "the detection line was not found"
APPLIER="$W/blind/scripts/$(basename "$APPLIER")" one --fix-ci-gate inject
jq -r '.variables.input.fileChanges.additions[].contents' "$W/payload" 2>/dev/null | base64 -d > "$W/sent"
grep -q 'ci-gate.yml@' "$W/sent" && ! grep -q evil "$W/sent" \
  && ok "without detection, the checker's edit still never reaches the commit" || bad "checker bytes were committed"
for required in 'guard (ubuntu-latest) / check' 'guard (ubuntu-latest)'; do
  RULE_MATRIX=$required one --fix-ci-gate matrix
  [[ $(row matrix) == CI-GATE-REFUSED\|guard-required* ]] && [ "$(writes)" = 0 ] \
    && ok "a required matrix check of the guard is refused ($required)" || bad "matrix $required: $(row matrix)"
done
RULE_MATRIX='guardian (x) / check' one --ci-gate matrix
[[ $(row matrix) == CI-GATE-WOULD-REPIN\|* ]] && ok "another job's matrix check does not block" || bad "matrix control: $(row matrix)"
echo "== re-pins open as drafts"
one --fix-ci-gate oldname
grep -qxF -- '--draft' "$W/prargs" && ok "the pull request is opened as a draft" || bad "not a draft"
grep -qF 'It opens as a draft' "$W/prargs" && ok "its text says why it cannot be merged yet" || bad "no draft text"
grep -qF 'opens as a draft' "$W/err" && ok "the run summary says so too" || bad "summary has no draft line"
DRAFT_REFUSED=1 one --fix-ci-gate oldname
[[ $(row oldname) == CI-GATE-PR-FAILED\|* ]] && [ "$rc" = 1 ] && [ "$(grep -c '^pr create' "$W/calls")" = 1 ] \
  && grep -q '^api -X DELETE repos/o/oldname/git/refs/heads/' "$W/calls" \
  && ok "a refused draft opens nothing ready instead, and leaves no branch" || bad "draft refused: $(row oldname) rc=$rc"
grep -qF 'Draft pull requests are not supported' "$W/err" && ok "the reason GitHub gave is shown" || bad "reason hidden"
echo "passed=$pass failed=$fail"; [ "$fail" -eq 0 ]
