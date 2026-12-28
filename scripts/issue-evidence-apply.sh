#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# issue-evidence-apply.sh — the GitHub-facing half of the issue-evidence bot
# (3-practice/ISSUE-EVIDENCE.adoc).
#
# scripts/issue-evidence.sh is a side-effect-free function of (ledger, tree).
# This script holds every read of GitHub's issue state and every close and
# reopen, so that the stateful decisions can be tested with a fake `gh` on
# PATH (scripts/tests/issue-evidence-apply-test.sh) instead of living as
# untestable shell inside .github/workflows/issue-evidence-reusable.yml.
#
# SUBCOMMANDS
#   states --repo OWNER/NAME --evaluated FILE
#       For each issue named by an evaluate record of FILE, one JSON array
#       element {number, state, closed_by_bot, reopened_by_human}: the --open
#       input of `issue-evidence.sh decide`. A pull request is never listed;
#       an issue whose newest close/reopen event disagrees with its state is
#       left out (so nothing is decided for it). Any failed or malformed read
#       prints nothing and exits 1: a lookup that failed is never read as
#       "no marker".
#   removed-rows --repo OWNER/NAME --ledger PATH [--commit REV]
#       Run in the checkout. One JSON line per issue this bot closed whose
#       row is no longer in the ledger at REV (default HEAD): a planned
#       reopen {issue, repo, action, close_reason, reason, hash, body} whose
#       comment says the row was removed (hash: the row hash in the bot's
#       marker). Candidates are the rows of every version of the ledger in
#       the history of REV; a failed or malformed read prints nothing and
#       exits 1.
#   select --decisions FILE [--removed FILE] --max-actions N [--counts FILE]
#       The actions to plan this run: the decided closes and reopens in
#       order, then the removed-row reopens, at most N of them all together
#       (N from 0 to 50). --counts receives "TOTAL PLANNED".
#   plan --repo OWNER/NAME --selected FILE --evaluated FILE --ledger PATH
#        [--commit REV]
#       Run in the checkout. The hand-off to the write job, as one JSON
#       array: per selected action {action, close_reason, failed, hash,
#       issue, reason, unevaluated} and no text from the ledger. Refuses
#       (exit 1, nothing printed) above 32,768 bytes.
#   verify-plan --repo OWNER/NAME --commit SHA --ledger PATH --plan FILE
#               --max-actions N --evaluator FILE
#       Needs no checkout. Fetches the ledger at SHA by API, validates it
#       with the evaluator FILE, and checks EVERY plan entry against it: the
#       closed schema; for a close or regression reopen, one row of the
#       issue whose line hashes to `hash`, a close reason that follows the
#       row's disposition, check indices in range, and a vector that fits
#       the action; for a removed-row reopen, no row for the issue. One
#       mismatch refuses the whole run (exit 1, nothing printed). Then
#       renders each comment itself (render-comment --commit, or the
#       removed-row text) and prints the plan `apply` takes.
#   apply --repo OWNER/NAME --commit SHA --plan FILE --max-actions N
#       First re-reads the live head of the default branch: when it is not
#       SHA (the commit the plan was made at), reports "stale; nothing done"
#       and exits 0 without acting. Otherwise performs the plan (a JSON
#       array of {issue, action, close_reason, body}, optionally with
#       reason and hash: a row-removed reopen is skipped unless the bot's
#       latest marker still names that hash) with `gh issue close` /
#       `gh issue reopen`. Just before each action it re-reads the issue and
#       its timeline and skips the action when a person has closed or
#       reopened the issue since the plan, then re-reads the head again: when
#       the branch has moved, it stops there, keeps what was done, and says
#       so in the summary.
#
# The bot's identity is one value, BOT below: the login the workflow's token
# acts as (github-actions[bot] for GITHUB_TOKEN). --bot LOGIN overrides it.
#
# GITHUB API RELIED ON (exercised here only against a fake `gh`)
#   GET repos/R/issues/N            .state (open|closed), has("pull_request"),
#                                   .closed_by.login (removed-rows only, a
#                                   pre-filter; the timeline decides)
#   GET repos/R/issues/N/timeline   paginated, oldest first; entries with
#       .event "commented" (.user.login or .actor.login, .body), "closed" and
#       "reopened" (.actor.login). `gh api --paginate` prints one JSON array
#       per page; they are read as one history.
#   GET repos/R                     .default_branch
#   GET repos/R/git/ref/heads/B     .object.sha, .object.type == "commit"
#   GET repos/R/contents/PATH?ref=SHA with Accept: application/vnd.github.raw
#                                   the ledger's bytes at SHA (verify-plan)
#   gh issue close N --repo R --reason completed|"not planned" --comment BODY
#   gh issue reopen N --repo R --comment BODY
#
# EXIT
#   0  done
#   1  refused: a GitHub read or write failed, or the plan breaks the cap
#   2  invalid input (usage, malformed file)
set -euo pipefail
export LC_ALL=C

PROG="issue-evidence-apply.sh"
BOT="github-actions[bot]"
MARKER='<!-- issue-evidence-bot: row-sha3-512='
# Comments written before the move to SHA3-512 carry this one. They are still
# read, and nothing writes it except a reopen that quotes an old marker.
OLD_MARKER='<!-- issue-evidence-bot: row-sha256='

fail_input() {
  printf '%s: %s\n' "$PROG" "$*" >&2
  exit 2
}
refuse() {
  printf '%s: refusing to act: %s\n' "$PROG" "$*" >&2
  exit 1
}

REPO="" EVAL_FILE="" DECISIONS="" MAX_ACTIONS="" COUNTS="" PLAN_FILE="" COMMIT="" REMOVED="" LEDGER=""
SELECTED="" EVALUATOR=""
parse_opts() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) [ "$#" -ge 2 ] || fail_input "--repo needs a value"; REPO="$2"; shift 2 ;;
      --bot) [ "$#" -ge 2 ] || fail_input "--bot needs a value"; BOT="$2"; shift 2 ;;
      --evaluated) [ "$#" -ge 2 ] || fail_input "--evaluated needs a value"; EVAL_FILE="$2"; shift 2 ;;
      --decisions) [ "$#" -ge 2 ] || fail_input "--decisions needs a value"; DECISIONS="$2"; shift 2 ;;
      --max-actions) [ "$#" -ge 2 ] || fail_input "--max-actions needs a value"; MAX_ACTIONS="$2"; shift 2 ;;
      --counts) [ "$#" -ge 2 ] || fail_input "--counts needs a value"; COUNTS="$2"; shift 2 ;;
      --plan) [ "$#" -ge 2 ] || fail_input "--plan needs a value"; PLAN_FILE="$2"; shift 2 ;;
      --removed) [ "$#" -ge 2 ] || fail_input "--removed needs a value"; REMOVED="$2"; shift 2 ;;
      --ledger) [ "$#" -ge 2 ] || fail_input "--ledger needs a value"; LEDGER="$2"; shift 2 ;;
      --commit) [ "$#" -ge 2 ] || fail_input "--commit needs a value"; COMMIT="$2"; shift 2 ;;
      --selected) [ "$#" -ge 2 ] || fail_input "--selected needs a value"; SELECTED="$2"; shift 2 ;;
      --evaluator) [ "$#" -ge 2 ] || fail_input "--evaluator needs a value"; EVALUATOR="$2"; shift 2 ;;
      *) fail_input "unknown argument: $1" ;;
    esac
  done
  if [ -n "$REPO" ] && ! [[ "$REPO" =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]]; then
    fail_input "--repo must be OWNER/NAME"
  fi
}
need_repo_opt() { [ -n "$REPO" ] || fail_input "$1 needs --repo OWNER/NAME"; }
need_max_actions() {
  if ! [[ "$MAX_ACTIONS" =~ ^[0-9]+$ ]] || [ "$MAX_ACTIONS" -gt 50 ]; then
    fail_input "max_actions must be an integer from 0 to 50 (got '$MAX_ACTIONS')"
  fi
}

# FACTS_JQ: what the bot needs to know about one issue, from the issue object
# ($issue) and its whole timeline ($pages: the pages `gh api --paginate`
# returned, oldest first). Anything of the wrong shape is an error, never a
# default. Fields:
#   state             open | closed
#   pr                the number names a pull request
#   last_event/_actor the newest closed/reopened event and who performed it
#   markers           comments by BOT carrying MARKER or OLD_MARKER
#   closed_by_bot     closed; the newest close was by BOT; and a marker
#                     comment by BOT follows the newest reopen (so a close by
#                     the same account for another reason does not count)
#   reopened_by_human open; BOT has marked it; the newest event is a reopen
#                     by someone other than BOT
#   consistent        the newest event agrees with the state
#   hash              the row hash of the newest marker (128 hex digits, or 64
#                     for an OLD_MARKER), or null
# shellcheck disable=SC2016  # jq program text, not shell
FACTS_JQ='
def login: (.user.login // .actor.login // "");
if ($issue | type) != "object" or (($issue.state != "open") and ($issue.state != "closed"))
  then error("the issue is not an issue object with state open or closed") else . end
| if ($pages | map(type == "array") | all | not) or ($pages | length) == 0
  then error("the timeline is not a list of events") else . end
| [ $pages[][] | if type != "object" then error("a timeline entry is not an object") else . end
    | select(.event == "commented" or .event == "closed" or .event == "reopened") ] as $ev
| ($ev | map(select(.event == "closed" or .event == "reopened")) | last) as $last
| ([$ev | to_entries[] | select(.value.event == "reopened") | .key] | max // -1) as $lastreopen
| [$ev | to_entries[] | select(.value.event == "commented" and (.value | login) == $bot
                              and ((.value.body // "") | type) == "string"
                              and ((.value.body // "") | (contains($marker) or contains($oldmarker))))] as $marks
| ($issue.state) as $state
| ($last.event // null) as $le
| ($last | if . == null then null else login end) as $la
| { number: $n, state: $state, pr: ($issue | has("pull_request")),
    last_event: $le, last_actor: $la, markers: ($marks | length),
    closed_by_bot: ($state == "closed" and $le == "closed" and $la == $bot
                    and any($marks[]; .key > $lastreopen)),
    reopened_by_human: ($state == "open" and ($marks | length) > 0 and $le == "reopened" and $la != $bot),
    consistent: (if $le == null then $state == "open"
                 elif $le == "closed" then $state == "closed" else $state == "open" end),
    hash: ($marks | last | if . == null then null
           else (.value.body | [scan("issue-evidence-bot: row-(?:sha256=[0-9a-f]{64}|sha3-512=[0-9a-f]{128})")] | last
                | if . == null then null else split("=")[1] end) end) }
'

# read_issue N: sets FACTS (see FACTS_JQ) from a fresh read of issue N. A
# failed or malformed read is a refusal: the script exits 1, never guesses.
FACTS=""
read_issue() {
  local n="$1"
  gh api "repos/$REPO/issues/$n" >"$TMPD/issue.json" 2>"$TMPD/gh.err" ||
    refuse "could not read issue #$n: $(head -c 300 "$TMPD/gh.err")"
  # A pull request has no issue history to read; it is never acted on.
  if jq -e 'type == "object" and has("pull_request")' "$TMPD/issue.json" >/dev/null 2>&1; then
    FACTS='{"pr":true}'
    return 0
  fi
  gh api --paginate "repos/$REPO/issues/$n/timeline?per_page=100" >"$TMPD/timeline.json" 2>"$TMPD/gh.err" ||
    refuse "could not read the timeline of #$n: $(head -c 300 "$TMPD/gh.err")"
  FACTS="$(jq -c -n --argjson n "$n" --arg bot "$BOT" --arg marker "$MARKER" --arg oldmarker "$OLD_MARKER" \
    --slurpfile issue "$TMPD/issue.json" --slurpfile pages "$TMPD/timeline.json" \
    '($issue[0]) as $issue | '"$FACTS_JQ" 2>"$TMPD/jq.err")" ||
    refuse "unreadable state for #$n: $(head -c 300 "$TMPD/jq.err")"
}
fact() { jq -r --arg k "$1" '.[$k]' <<<"$FACTS"; }

cmd_states() {
  local n
  parse_opts "$@"
  need_repo_opt states
  { [ -n "$EVAL_FILE" ] && [ -f "$EVAL_FILE" ]; } || fail_input "states needs --evaluated FILE (an existing file)"
  jq -r '.issue' "$EVAL_FILE" >"$TMPD/numbers" || fail_input "--evaluated: not JSON Lines"
  : >"$TMPD/states.jsonl"
  # Nothing is printed until every issue has been read: a failed read exits
  # (refuse) with no partial table, so `decide` never sees a guess.
  sort -n -u "$TMPD/numbers" >"$TMPD/numbers.sorted"
  while IFS= read -r n; do
    [[ "$n" =~ ^[1-9][0-9]*$ ]] || fail_input "--evaluated: issue '$n' is not a positive integer"
    read_issue "$n"
    if [ "$(fact pr)" = true ]; then
      echo "::warning::ledger row #$n names a pull request, not an issue; it is never acted on." >&2
      continue
    fi
    if [ "$(fact consistent)" != true ]; then
      echo "::warning::#$n is $(fact state) but its newest close/reopen event is '$(fact last_event)': the history disagrees with the state, so nothing is decided for it this run." >&2
      continue
    fi
    jq -c '{number, state, closed_by_bot, reopened_by_human}' <<<"$FACTS" >>"$TMPD/states.jsonl"
  done <"$TMPD/numbers.sorted"
  jq -c -s . "$TMPD/states.jsonl"
}

cmd_select() {
  local total planned
  parse_opts "$@"
  need_max_actions
  { [ -n "$DECISIONS" ] && [ -f "$DECISIONS" ]; } || fail_input "select needs --decisions FILE (an existing file)"
  jq -c 'select(.action != "none")' "$DECISIONS" >"$TMPD/actions.jsonl" || fail_input "--decisions: not JSON Lines"
  if [ -n "$REMOVED" ]; then
    [ -f "$REMOVED" ] || fail_input "--removed file not found: $REMOVED"
    jq -c 'select(.action == "reopen" and (.body | type) == "string")' "$REMOVED" >>"$TMPD/actions.jsonl" ||
      fail_input "--removed: not JSON Lines"
  fi
  total="$(grep -c . "$TMPD/actions.jsonl" || true)"
  head -n "$MAX_ACTIONS" "$TMPD/actions.jsonl"
  planned=$((total < MAX_ACTIONS ? total : MAX_ACTIONS))
  if [ -n "$COUNTS" ]; then echo "$total $planned" >"$COUNTS"; fi
}

# --- the hand-off from the plan-building job to the write job --------------------
#
# The job that builds the plan holds no write permission; the job that writes
# trusts nothing it is handed beyond what it can check. So the plan carries no
# free text: per action only
#   {action, close_reason, failed, hash, issue, reason, unevaluated}
# (hash: the SHA3-512 of the row's ledger line, or for a removed-row reopen the
# row hash in the bot's marker; failed/unevaluated: the check indices of the
# evaluation). `verify-plan` checks every entry against the ledger it fetches
# at the evaluated commit and renders each comment itself.

# Cap on the plan, in bytes. Fifty actions of rows at the check bound take
# about 15,000.
PLAN_MAX_BYTES=32768

# ledger_rows LEDGER-FILE: one JSON line per row, {key, hash, disposition,
# nchecks, repo}; key is "lower-case repo#issue", hash the SHA3-512 of the line.
ledger_rows() {
  local line h
  while IFS= read -r line; do
    h="$(printf '%s' "$line" | openssl dgst -sha3-512 -r | cut -d' ' -f1)"
    jq -c --arg h "$h" '{key: "\(.repo | ascii_downcase)#\(.issue)", hash: $h, disposition,
      nchecks: (.checks | length), repo}' <<<"$line" 2>/dev/null || return 1
  done <"$1"
}

# shellcheck disable=SC2016  # jq program text, not shell
PLAN_JQ='
($rows | map({key, value: .}) | from_entries) as $row
| ($ev | map({key: "\(.repo | ascii_downcase)#\(.issue)", value: .}) | from_entries) as $evm
| [ $sel[]
    | "\(.repo | ascii_downcase)#\(.issue)" as $k
    | if .reason == "row-removed" then
        if (.hash | type) == "string" and (.hash | test("^([0-9a-f]{64}|[0-9a-f]{128})$")) then
          {action: "reopen", close_reason: "not planned", failed: [], hash, issue, reason, unevaluated: []}
        else error("removed-row reopen of #\(.issue) carries no row hash") end
      else
        ($row[$k] // error("no ledger row for #\(.issue)")) as $r
        | ($evm[$k] // error("no evaluate record for #\(.issue)")) as $e
        | {action, close_reason: (if $r.disposition == "landed" then "completed" else "not planned" end),
           failed: $e.failed, hash: $r.hash, issue, reason, unevaluated: $e.unevaluated}
      end ]
'

# plan --selected FILE --evaluated FILE --ledger PATH --repo R [--commit REV]
cmd_plan() {
  local sha bytes
  parse_opts "$@"
  need_repo_opt plan
  { [ -n "$SELECTED" ] && [ -f "$SELECTED" ]; } || fail_input "plan needs --selected FILE (an existing file)"
  { [ -n "$EVAL_FILE" ] && [ -f "$EVAL_FILE" ]; } || fail_input "plan needs --evaluated FILE (an existing file)"
  [ -n "$LEDGER" ] || fail_input "plan needs --ledger PATH"
  sha="$(git rev-parse --verify --quiet "${COMMIT:-HEAD}^{commit}")" ||
    fail_input "--commit does not name a commit in this repository"
  git show "$sha:$LEDGER" >"$TMPD/ledger" 2>/dev/null || refuse "$LEDGER is not in commit $sha"
  ledger_rows "$TMPD/ledger" >"$TMPD/rows.jsonl" || refuse "$LEDGER at $sha has a line that is not a row"
  jq -c -n --slurpfile sel "$SELECTED" --slurpfile ev "$EVAL_FILE" --slurpfile rows "$TMPD/rows.jsonl" \
    "$PLAN_JQ" >"$TMPD/plan.json" 2>"$TMPD/jq.err" || refuse "cannot build the plan: $(head -c 300 "$TMPD/jq.err")"
  bytes="$(($(wc -c <"$TMPD/plan.json") - 1))"
  if [ "$bytes" -gt "$PLAN_MAX_BYTES" ]; then
    refuse "the plan is $bytes bytes, over the $PLAN_MAX_BYTES-byte cap of the hand-off between jobs; lower max_actions"
  fi
  cat "$TMPD/plan.json"
}

# shellcheck disable=SC2016  # jq program text, not shell
VERIFY_JQ='
def nat: type == "number" and (tojson | test("^(0|[1-9][0-9]*)$"));
def indices: type == "array" and all(.[]; nat) and . == unique;
($rows | map({key, value: .}) | from_entries) as $row
| ($plan[0]) as $p
| if ($p | type) != "array" then error("the plan is not a JSON array") else . end
| if ($p | length) > $max then error("the plan holds \($p | length) actions, more than max_actions (\($max))") else . end
| [ $p | to_entries[] | .key as $i | .value as $e
    | "plan entry \($i)" as $at
    | if ($e | type) != "object" or ($e | keys) != ["action", "close_reason", "failed", "hash", "issue", "reason", "unevaluated"]
        then error("\($at): the fields must be exactly action, close_reason, failed, hash, issue, reason, unevaluated")
      elif ($e.issue | nat | not) or $e.issue == 0 then error("\($at): issue is not a positive integer")
      elif ($e.hash | type) != "string" or ($e.hash | test("^([0-9a-f]{64}|[0-9a-f]{128})$") | not) then error("\($at): hash is not 64 or 128 hex digits")
      elif ($e.failed | indices | not) or ($e.unevaluated | indices | not)
        then error("\($at): failed and unevaluated must be sorted lists of distinct check indices")
      elif any($e.failed[]; IN($e.unevaluated[])) then error("\($at): a check is both failed and unevaluated")
      elif ([$e.action, $e.reason] | IN(["close", "evidence-holds"], ["reopen", "regression"], ["reopen", "row-removed"]) | not)
        then error("\($at): action \($e.action | tojson) with reason \($e.reason | tojson) is not a planned action")
      else ($row["\($repo | ascii_downcase)#\($e.issue)"]) as $r
        | if $e.reason == "row-removed" then
            if $r != null then error("\($at): #\($e.issue) has a row in the ledger at the commit, so it is no removed row")
            elif $e.failed != [] or $e.unevaluated != [] then error("\($at): a removed-row reopen has no check results")
            elif $e.close_reason != "not planned" then error("\($at): close_reason must be \"not planned\"")
            else $e end
          elif $r == null then error("\($at): #\($e.issue) has no row in the ledger at the commit")
          elif $r.hash != $e.hash then error("\($at): the hash is not that of the row of #\($e.issue) at the commit")
          elif $e.close_reason != (if $r.disposition == "landed" then "completed" else "not planned" end)
            then error("\($at): close_reason does not follow the row disposition")
          elif any(($e.failed + $e.unevaluated)[]; . >= $r.nchecks) then error("\($at): a check index is out of range")
          elif $e.reason == "evidence-holds" and ($e.failed != [] or $e.unevaluated != [])
            then error("\($at): a close needs every check to hold")
          elif $e.reason == "regression" and $e.failed == [] then error("\($at): a regression reopen needs a failed check")
          else $e + {repo: $r.repo, disposition: $r.disposition} end
      end ]
| if (map(.issue) | unique | length) != length then error("an issue appears twice in the plan") else .[] end
'

# verify-plan --repo R --commit SHA --ledger PATH --plan FILE --max-actions N
#             --evaluator FILE
cmd_verify_plan() {
  local at item n action reason hash body
  parse_opts "$@"
  need_repo_opt verify-plan
  need_max_actions
  [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail_input "verify-plan needs --commit SHA (the 40-hex evaluated commit)"
  { [ -n "$PLAN_FILE" ] && [ -f "$PLAN_FILE" ]; } || fail_input "verify-plan needs --plan FILE (an existing file)"
  { [ -n "$EVALUATOR" ] && [ -f "$EVALUATOR" ]; } || fail_input "verify-plan needs --evaluator FILE (scripts/issue-evidence.sh)"
  if ! [[ "$LEDGER" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ ]] || [[ "/$LEDGER/" =~ /\.\.?/ ]]; then
    fail_input "verify-plan needs --ledger PATH (repository-relative, no . or .. component)"
  fi
  [ "$(wc -c <"$PLAN_FILE")" -le "$PLAN_MAX_BYTES" ] ||
    refuse "the plan is larger than the $PLAN_MAX_BYTES-byte cap"
  # The ledger as data, at the evaluated commit (immutable), by API: nothing
  # is checked out and no file of the repository is run.
  at="$TMPD/at-commit"
  mkdir -p "$at/$(dirname "$LEDGER")"
  gh api -H 'Accept: application/vnd.github.raw' "repos/$REPO/contents/$LEDGER?ref=$COMMIT" \
    >"$at/$LEDGER" 2>"$TMPD/gh.err" || refuse "could not read $LEDGER at $COMMIT: $(head -c 300 "$TMPD/gh.err")"
  (cd "$at" && bash "$EVALUATOR" validate "$LEDGER") 2>"$TMPD/validate.err" ||
    refuse "the ledger at $COMMIT does not validate: $(head -c 300 "$TMPD/validate.err")"
  ledger_rows "$at/$LEDGER" >"$TMPD/rows.jsonl" || refuse "the ledger at $COMMIT has a line that is not a row"
  jq -c -n --slurpfile plan "$PLAN_FILE" --slurpfile rows "$TMPD/rows.jsonl" --arg repo "$REPO" \
    --argjson max "$MAX_ACTIONS" "$VERIFY_JQ" >"$TMPD/verified.jsonl" 2>"$TMPD/jq.err" ||
    refuse "the plan does not match the ledger at $COMMIT: $(head -c 300 "$TMPD/jq.err")"
  : >"$TMPD/full.jsonl"
  while IFS= read -r item; do
    n="$(jq -r .issue <<<"$item")"
    action="$(jq -r .action <<<"$item")"
    reason="$(jq -r .reason <<<"$item")"
    hash="$(jq -r .hash <<<"$item")"
    if [ "$reason" = row-removed ]; then
      body="$(jq -r -n --arg ledger "$LEDGER" --arg sha "$COMMIT" --arg hash "$hash" "$REMOVED_BODY_JQ"' removed_body')"
    else
      # The evaluate record render-comment reads, made from the checked
      # vector and the fetched row: nothing of it comes from the plan's text.
      jq -c '{disposition, failed, holds: (.action == "close"), issue, repo, unevaluated}' <<<"$item" >"$TMPD/one.evaluated"
      body="$(cd "$at" && bash "$EVALUATOR" render-comment --issue "$n" --action "$action" --repo "$REPO" \
        --commit "$COMMIT" --evaluated "$TMPD/one.evaluated" "$LEDGER" 2>"$TMPD/render.err")" ||
        refuse "could not render the comment for #$n: $(head -c 300 "$TMPD/render.err")"
    fi
    jq -c --arg body "$body" '{action, body: $body, close_reason, hash, issue, reason}' <<<"$item" >>"$TMPD/full.jsonl"
  done <"$TMPD/verified.jsonl"
  jq -c -s . "$TMPD/full.jsonl"
}

# The comment of a removed-row reopen, as a jq function of $ledger (the
# ledger's path), $sha (the evaluated commit) and $hash (the row hash in the
# bot's marker). removed-rows and verify-plan both render it from here.
# shellcheck disable=SC2016  # jq program text, not shell
REMOVED_BODY_JQ='
def removed_body:
  [ "**issue-evidence:** reopening this issue. The issue-evidence bot closed it on a row of `\($ledger)`, and at commit \($sha) the ledger has no row for it: the row was removed, so the closure no longer has evidence behind it.",
    "",
    "Removing a row is how a closure is disputed. To close the issue again, add a row whose checks hold in a reviewed pull request, or close it by hand: the bot does not reopen an issue a person closed.",
    "",
    "<!-- issue-evidence-bot: row-\(if ($hash | length) == 64 then "sha256" else "sha3-512" end)=\($hash) -->" ] | join("\n");
'

# removed-rows: the issues this bot closed whose ledger row is gone. Removing a
# row is the documented way to dispute a closure, and such an issue no longer
# appears in the evaluation, so it is found here instead: from every version
# of the ledger in the history of COMMIT (the bot only ever closes an issue
# on a row of the default branch, so every issue it closed had a row in that
# history), minus the rows at COMMIT. Each candidate costs one issue read;
# only one this bot closed (by `closed_by`) costs a timeline read, and only
# one whose newest close is the bot's marked close is listed.
cmd_removed_rows() {
  local sha c n hash
  parse_opts "$@"
  need_repo_opt removed-rows
  [ -n "$LEDGER" ] || fail_input "removed-rows needs --ledger PATH"
  command -v git >/dev/null 2>&1 || refuse "git not found on PATH"
  sha="$(git rev-parse --verify --quiet "${COMMIT:-HEAD}^{commit}")" ||
    fail_input "--commit does not name a commit in this repository"
  # rows FILE: the issue numbers of this repository's rows in a ledger text.
  rows() {
    jq -R -r --arg r "$REPO" 'fromjson? | select(type == "object" and (.issue | type) == "number"
      and (.repo | type) == "string" and (.repo | ascii_downcase) == ($r | ascii_downcase)) | .issue' "$1" |
      sort -u
  }
  : >"$TMPD/current"
  if git cat-file -e "$sha:$LEDGER" 2>/dev/null; then git show "$sha:$LEDGER" >"$TMPD/current"; fi
  git log --full-history --format=%H "$sha" -- "$LEDGER" >"$TMPD/commits" ||
    refuse "could not read the history of $LEDGER"
  : >"$TMPD/history"
  while IFS= read -r c; do
    if git cat-file -e "$c:$LEDGER" 2>/dev/null; then git show "$c:$LEDGER" >>"$TMPD/history"; fi
  done <"$TMPD/commits"
  rows "$TMPD/current" >"$TMPD/current.n"
  rows "$TMPD/history" >"$TMPD/history.n"
  comm -23 "$TMPD/history.n" "$TMPD/current.n" | sort -n >"$TMPD/removed.n"
  : >"$TMPD/removed.jsonl"
  # Nothing is printed until every candidate has been read (as in states).
  while IFS= read -r n; do
    [[ "$n" =~ ^[1-9][0-9]*$ ]] || continue
    gh api "repos/$REPO/issues/$n" >"$TMPD/peek.json" 2>"$TMPD/gh.err" ||
      refuse "could not read issue #$n: $(head -c 300 "$TMPD/gh.err")"
    # A 200 whose body is not an issue (an error object, not JSON) is a
    # refusal, as in read_issue: it must not read as "not closed by the bot".
    jq -e 'type == "object" and (.state == "open" or .state == "closed")' "$TMPD/peek.json" >/dev/null 2>&1 ||
      refuse "issue #$n: the read is not an issue object with state open or closed"
    jq -e --arg bot "$BOT" '.state == "closed" and (.closed_by.login // "") == $bot
      and (has("pull_request") | not)' "$TMPD/peek.json" >/dev/null || continue
    read_issue "$n"
    [ "$(fact closed_by_bot)" = true ] || continue
    hash="$(fact hash)"
    if ! [[ "$hash" =~ ^([0-9a-f]{64}|[0-9a-f]{128})$ ]]; then
      echo "::warning::#$n: the bot's marker carries no row hash; not reopening it." >&2
      continue
    fi
    jq -c -n --argjson n "$n" --arg repo "$REPO" --arg ledger "$LEDGER" --arg sha "$sha" --arg hash "$hash" \
      "$REMOVED_BODY_JQ"'
      {issue: $n, repo: $repo, action: "reopen", close_reason: "not planned", reason: "row-removed",
       hash: $hash, body: removed_body}' >>"$TMPD/removed.jsonl"
  done <"$TMPD/removed.n"
  cat "$TMPD/removed.jsonl"
}

# summary LINE...: to the job summary when there is one, else to stdout.
summary() { printf '%s\n' "$@" >>"${GITHUB_STEP_SUMMARY:-/dev/stdout}"; }

# head_is_current: 0 when the live head of the default branch is COMMIT, 1
# when it has moved. A failed or malformed read is a refusal.
head_is_current() {
  local repo_json ref_json branch head
  repo_json="$(gh api "repos/$REPO" 2>"$TMPD/gh.err")" ||
    refuse "could not read the repository: $(head -c 300 "$TMPD/gh.err")"
  branch="$(jq -r 'if type == "object" and (.default_branch | type) == "string" and .default_branch != ""
                   then .default_branch else error("no default_branch") end' <<<"$repo_json" 2>/dev/null)" ||
    refuse "the repository read has no default branch"
  ref_json="$(gh api "repos/$REPO/git/ref/heads/$branch" 2>"$TMPD/gh.err")" ||
    refuse "could not read the head of $branch: $(head -c 300 "$TMPD/gh.err")"
  head="$(jq -r 'if type == "object" and .object.type == "commit" and (.object.sha | type) == "string"
                 then .object.sha else error("not a branch ref") end' <<<"$ref_json" 2>/dev/null)" ||
    refuse "the head of $branch is not a commit"
  [[ "$head" =~ ^[0-9a-f]{40}$ ]] || refuse "the head of $branch is not a 40-hex commit"
  LIVE_BRANCH="$branch" LIVE_HEAD="$head"
  [ "$head" = "$COMMIT" ]
}

LIVE_BRANCH="" LIVE_HEAD=""
cmd_apply() {
  local count i item n action reason body now done_n=0 stopped="" why marked
  parse_opts "$@"
  need_repo_opt apply
  need_max_actions
  { [ -n "$PLAN_FILE" ] && [ -f "$PLAN_FILE" ]; } || fail_input "apply needs --plan FILE (an existing file)"
  [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail_input "apply needs --commit SHA (the 40-hex commit the plan was made at)"
  count="$(jq 'if type == "array" then length else error("not an array") end' "$PLAN_FILE")" ||
    fail_input "--plan: not a JSON array"
  if [ "$count" -gt "$MAX_ACTIONS" ]; then
    refuse "the plan holds $count actions, more than max_actions ($MAX_ACTIONS)"
  fi
  # The plan was made from the tree at COMMIT. Runs queue and the branch can
  # move while one evaluates; act only while COMMIT is still the head. A later
  # run on the new head decides again.
  if ! head_is_current; then
    summary "## Issue evidence: applied" "" \
      "stale; nothing done. The plan was made at $COMMIT, but $LIVE_BRANCH is now at $LIVE_HEAD. A later run on the new head decides again."
    echo "stale: $LIVE_BRANCH moved from $COMMIT to $LIVE_HEAD; nothing done."
    return 0
  fi
  : >"$TMPD/applied.md"
  for ((i = 0; i < count; i++)); do
    item="$(jq -c --argjson i "$i" '.[$i]' "$PLAN_FILE")"
    n="$(jq -r .issue <<<"$item")"
    action="$(jq -r .action <<<"$item")"
    reason="$(jq -r .close_reason <<<"$item")"
    body="$(jq -r 'if (.body | type) == "string" and .body != "" then .body else error("no comment") end' <<<"$item")" ||
      fail_input "plan entry $i has no comment body"
    why="$(jq -r '.reason // ""' <<<"$item")"
    marked="$(jq -r '.hash // ""' <<<"$item")"
    [[ "$n" =~ ^[1-9][0-9]*$ ]] || fail_input "bad issue number in plan"
    # Re-read the issue and who closed or reopened it last, right before
    # acting: the plan was made from an earlier read, a person may have acted
    # since, and two runs can be queued. A person's close or reopen is never
    # undone.
    read_issue "$n"
    if [ "$(fact pr)" != false ]; then echo "#$n is a pull request; not acting."; continue; fi
    now="$(fact state)/$(fact last_event)/$(fact last_actor)"
    case "$action" in
      close)
        if [ "$(fact consistent)" != true ] || [ "$(fact state)" != open ]; then
          echo "#$n is now $now; not closing."
          continue
        fi
        if [ "$(fact reopened_by_human)" = true ]; then
          echo "#$n was reopened by $(fact last_actor) after the bot closed it; not closing."
          continue
        fi
        ;;
      reopen)
        if [ "$(fact closed_by_bot)" != true ]; then
          echo "#$n is now $now, not a close by this bot; not reopening."
          continue
        fi
        # A removed-row reopen undoes the bot's close on THAT row: its marker
        # must still name the row hash the plan names.
        if [ "$why" = row-removed ] && [ "$(fact hash)" != "$marked" ]; then
          echo "#$n: the bot's latest marker names another row than the plan; not reopening."
          continue
        fi
        ;;
      *) fail_input "unknown action in plan: $action" ;;
    esac
    # The head was current when the loop started, but the branch can move
    # while it runs; the plan is then stale for every later action. Re-read
    # it right before each write and stop, keeping what was already done.
    if ! head_is_current; then
      stopped="stopped: $LIVE_BRANCH moved from $COMMIT to $LIVE_HEAD after $done_n of $count planned action(s); the rest were not performed. A later run on the new head decides again."
      echo "$stopped"
      break
    fi
    case "$action" in
      close)
        gh issue close "$n" --repo "$REPO" --reason "$reason" --comment "$body" ||
          refuse "closing #$n failed; $done_n of $count planned action(s) were performed"
        ;;
      reopen)
        gh issue reopen "$n" --repo "$REPO" --comment "$body" ||
          refuse "reopening #$n failed; $done_n of $count planned action(s) were performed"
        ;;
    esac
    done_n=$((done_n + 1))
    echo "| #$n | $action |" >>"$TMPD/applied.md"
  done
  {
    echo "## Issue evidence: applied"
    echo
    echo "$done_n of $count planned action(s) performed."
    if [ -n "$stopped" ]; then
      echo
      echo "$stopped"
    fi
    if [ -s "$TMPD/applied.md" ]; then
      echo
      echo "| Issue | Action |"
      echo "|---|---|"
      cat "$TMPD/applied.md"
    fi
  } >>"${GITHUB_STEP_SUMMARY:-/dev/stdout}"
}

for t in gh jq openssl; do
  command -v "$t" >/dev/null 2>&1 || { printf '%s: %s not found on PATH\n' "$PROG" "$t" >&2; exit 1; }
done
TMPD="$(mktemp -d)"
trap 'rm -rf -- "$TMPD"' EXIT

[ "$#" -ge 1 ] || fail_input "usage: $PROG states|removed-rows|select|plan|verify-plan|apply [OPTIONS]"
sub="$1"
shift
case "$sub" in
  states) cmd_states "$@" ;;
  removed-rows) cmd_removed_rows "$@" ;;
  select) cmd_select "$@" ;;
  plan) cmd_plan "$@" ;;
  verify-plan) cmd_verify_plan "$@" ;;
  apply) cmd_apply "$@" ;;
  *) fail_input "unknown subcommand: $sub" ;;
esac
