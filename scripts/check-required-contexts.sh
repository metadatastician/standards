#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# check-required-contexts.sh — is every required status context a name something
# can actually publish?
#
# WHY
# ---
# GitHub matches a required status check by *string equality* against the name it
# publishes for that check run. It never checks that the name is producible. So a
# rule requiring a name nothing publishes is an unsatisfiable requirement: every
# pull request stays BLOCKED, the CI board shows green, and nothing on the CI
# side names the cause. Observed in hyperpolymath/tropical-types#17 (the bare
# `Hypatia Neurosymbolic Analysis` required while the wrapper published
# `scan / Hypatia Neurosymbolic Analysis`; that repository now names the wrapper
# caller `hypatia`, so it publishes the prefixed name, and nothing requires the
# bare one), and catalogued for the wrapper case in
# docs/audits/audit-hypatia-pin-orphan-2026-05-27.adoc.
#
# LIMIT — READ THIS BEFORE ACTING ON A VERDICT
# --------------------------------------------
# A verdict here is derived from the repository's files. GitHub also generates
# workflows server-side (code scanning default setup and friends) and those
# publish check names nothing in the repository mentions. A name this script
# calls unsatisfiable may therefore be reporting on every commit. Confirm any
# such verdict against the check-run history of the default branch, and never
# delete a required context on this script's word alone.
#
# THE RULE IS TWO-DIMENSIONAL
# ---------------------------
# A name must be published, AND it must be published on the event that gates the
# merge (`pull_request` / `pull_request_target`). A name whose only publisher is
# a default-branch push/schedule workflow is producible and absent from every pull
# request: the PR waits forever for a check run that cannot happen. That is the
# PR-UNPRODUCIBLE verdict, and its repair is a trigger or a different required
# name — never a rename.
#
# Measured 2026-10-24 in hyperpolymath/standards: `scan / Hypatia Neurosymbolic
# Analysis` is required, and its only publisher (.github/workflows/hypatia-scan.yml,
# job `scan`) deliberately has no `pull_request` trigger because the PR-time scan
# runs inside fork-governance.yml. Every PR was therefore BLOCKED with all checks
# green; the only way through was the main-gate ruleset admin bypass
# (`RepositoryRole:5`, `bypass_mode: always`), and a bypass applies to the whole
# ruleset — so the other nineteen required checks were discarded with it.
#
# THE RULE THIS ENCODES
# ---------------------
#   * a plain job publishes its `name:` — or `<job id> (<matrix values>)` when it
#     has a matrix and no `name:`, or the job id alone otherwise;
#   * a job that calls a reusable workflow publishes
#         <caller display name or job id> / <inner job display name or job id>
#     and therefore can NEVER publish the reusable's bare inner name;
#   * a context bound to a third-party app integration (CodeQL scanning,
#     CodeRabbit, SonarCloud, …) is that app's to publish, not the repository's;
#   * a bare `*` is NOT a universal wildcard. A job whose display name is
#     `${{ matrix.runtime }}` degrades to `*` after templating, and one such job
#     made every required context look publishable — masking the very names this
#     gate exists to find. Only `<literal> / *` and `<literal> (*)` match.
#
# USAGE
#   scripts/check-required-contexts.sh [REPO_ROOT] [--json FILE] [--print-commands]
#                                      [--no-network] [--merge-queue] [--self-test]
#
# ENV
#   GITHUB_REPOSITORY         owner/repo (default: `gh repo view`)
#   GH_TOKEN / GITHUB_TOKEN   read-only credential; rulesets need no admin
#   REQUIRED_CONTEXTS_JSON    hermetic input: JSON array of
#                             {"context": "...", "app_id": 0, "source": "..."}
#                             (used by the fixture test, and for offline audits)
#   REUSABLE_CACHE_DIR        where fetched reusable files are cached; also the
#                             test seam that makes reusable resolution hermetic
#   REQUIRED_CONTEXTS_MERGE_QUEUE
#                             1 = same as --merge-queue: also require that each
#                             producible context reports on a merge_group run
#                             (verdicts MQ-UNPRODUCIBLE and MQ-SKIPPED; see the
#                             "merge queue" section). Default 0, so callers that
#                             have no queue are unchanged.
#   REQUIRED_CONTEXTS_STRICT  1 = exit 1 on an unsatisfiable required context.
#                             Default 0 = ::warning, per the estate rule that a
#                             check which reds nobody yet is a warning, not a red.
#   APP_NAMED_CONTEXTS        space-separated extra context names published by
#                             GitHub apps rather than by a workflow
#
# EXIT  0 = every required context is satisfiable (or nothing is required);
#       1 = at least one required context cannot be published (strict mode), or
#           the repository could not be inspected at all.
set -uo pipefail

ROOT="."
JSON_OUT=""
PRINT_COMMANDS=0
OFFLINE=0
MERGE_QUEUE="${REQUIRED_CONTEXTS_MERGE_QUEUE:-0}"
SELF_TEST=0
# A while-loop with real shifting: `shift` inside `for a in "$@"` cannot consume
# the *next* argument, which silently mis-binds an option value to the following
# flag. (Caught by the smoke run, not by the happy-path test.)
while [ $# -gt 0 ]; do
  case "$1" in
    --json)           JSON_OUT="${2:-}"; shift 2 ;;
    --print-commands) PRINT_COMMANDS=1; shift ;;
    --no-network)     OFFLINE=1; shift ;;
    --merge-queue)    MERGE_QUEUE=1; shift ;;
    --self-test)      SELF_TEST=1; shift ;;
    -h|--help)        sed -n '2,50p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)               printf 'unknown option: %s\n' "$1" >&2; exit 2 ;;
    *)                ROOT="$1"; shift ;;
  esac
done

STRICT="${REQUIRED_CONTEXTS_STRICT:-0}"
CACHE_DIR="${REUSABLE_CACHE_DIR:-}"
APP_NAMED_DEFAULT="github-advanced-security Dependabot Dependabot Updates Code scanning results"
# shellcheck disable=SC2086  # deliberate word splitting: a space-separated list
APP_NAMED="${APP_NAMED_CONTEXTS:-$APP_NAMED_DEFAULT}"
GH_ACTIONS_APP=15368
RAW="https://raw.githubusercontent.com"
MERGE_BRANCH=""

say()  { printf '%s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
note() { printf '::notice::%s\n' "$*"; }
warn() { printf '::warning::%s\n' "$*"; }
err()  { printf '::error::%s\n' "$*"; }

# --------------------------------------------------------------- derivation ---
# Emit "jobId<TAB>nameOrDash<TAB>usesOrDash<TAB>isMatrix" for one workflow file.
# Empty fields are written as "-": `read` with IFS=<tab> collapses runs of IFS
# whitespace, so an empty field would silently shift every later field.
jobs_of() {
  awk '
    /^jobs:[[:space:]]*$/ { injobs=1; next }
    /^[^[:space:]#]/      { injobs=0 }
    injobs && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ {
      if (job != "") printf "%s\t%s\t%s\t%s\n", job, (name==""?"-":name), (uses==""?"-":uses), (mat?"yes":"no")
      job=$1; sub(/:$/,"",job); name=""; uses=""; mat=0; next
    }
    injobs && /^    name:[[:space:]]*/ {
      v=$0; sub(/^[[:space:]]*name:[[:space:]]*/,"",v); gsub(/^"|"[[:space:]]*$/,"",v); name=v
    }
    injobs && /^    uses:[[:space:]]*/ {
      v=$0; sub(/^[[:space:]]*uses:[[:space:]]*/,"",v); sub(/[[:space:]]*#.*$/,"",v); uses=v
    }
    injobs && /^[[:space:]]+matrix:[[:space:]]*$/ { mat=1 }
    END { if (job != "") printf "%s\t%s\t%s\t%s\n", job, (name==""?"-":name), (uses==""?"-":uses), (mat?"yes":"no") }
  ' "$1"
}

fetch_reusable() { # owner/repo/workflow@ref -> path on stdout, or empty
  local spec="$1" path orr file ref url cache
  path="${spec%@*}"; ref="${spec##*@}"
  orr="${path%%/.github/workflows/*}"
  file=".github/workflows/${path##*/}"
  url="$RAW/$orr/$ref/$file"
  if [ -n "$CACHE_DIR" ]; then
    cache="$CACHE_DIR/$(printf '%s' "$spec" | tr -c 'A-Za-z0-9.' '_')"
    if [ -s "$cache" ]; then printf '%s\n' "$cache"; return 0; fi
  else
    cache="$(mktemp)"; TMP_FILES="${TMP_FILES:-} $cache"
  fi
  [ "$OFFLINE" = 1 ] && return 1
  if curl -fsSL --proto '=https' "$url" -o "$cache" 2>/dev/null; then
    printf '%s\n' "$cache"
  else
    rm -f "$cache"; return 1
  fi
}

# Which events a workflow runs on. A required context is matched per check run,
# so "can anything publish this name" is the wrong question on its own: a merge
# requirement is satisfiable only if something publishes the name on
# `pull_request` or an unrestricted push to a PR head. A name published solely
# by a default-branch push/schedule workflow is
# producible and permanently absent from every pull request — the PR sits
# "Expected — waiting for status to be reported" until someone bypasses, and a
# bypass on a ruleset applies to the whole ruleset, not to the one check.
#
# Measured 2026-10-24 in hyperpolymath/standards: `scan / Hypatia Neurosymbolic
# Analysis` is required, and its publisher (.github/workflows/hypatia-scan.yml)
# deliberately has no pull_request trigger — its header explains why (the
# PR-time scan runs inside fork-governance.yml, and running both uploads the
# same findings twice). Every PR was therefore BLOCKED with every check green,
# and the only way through was the ruleset's `always` admin bypass, which
# discards the other nineteen required checks in the same action.
#
# Emit one event name per line from workflow file $1. Recognises scalar and
# inline-list on: values, and block event keys indented by two spaces.
# No recognised events produces no output; unreadable files return awk's error
# status.
events_of() {
  awk '
    /^"?on"?[[:space:]]*:[[:space:]]*\[/ {
      v=$0; sub(/^[^[]*\[/,"",v); sub(/\].*$/,"",v)
      n=split(v,a,","); for(i=1;i<=n;i++){gsub(/[[:space:]"\047]/,"",a[i]); if(a[i]!="") print a[i]}
      inon=0; next
    }
    /^"?on"?[[:space:]]*:/ {
      v=$0; sub(/^[^:]*:/,"",v); sub(/#.*$/,"",v); gsub(/[[:space:]"\047]/,"",v)
      if (v == "") { inon=1 } else { print v; inon=0 }
      next
    }
    /^[^[:space:]#]/ { inon=0 }
    # Event keys sit at exactly two spaces. Anything deeper (branches:, cron:,
    # inputs:, description:) is configuration FOR that event, and emitting it
    # turns the event list into noise. The first version of this function
    # listed `description type required default` from the input schema of
    # every reusable, and could not answer "does this run on a PR?" at all.
    inon && /^  [A-Za-z_][A-Za-z0-9_-]*:/ {
      v=$0; sub(/^  /,"",v); sub(/:.*$/,"",v); print v
    }
  ' "$1"
}

# PR activity and path restrictions are checked without a PR diff; filtered
# pull_request publishers are conservatively unavailable as merge gates.
# pull_request_target retains its previous handling. Job conditions and PR
# branch filters are not evaluated.
pull_request_fires_while_open() { # FILE
  awk '
    function activities(v, n,a,i) {
      gsub(/[\[\]{},"\047]/," ",v)
      n=split(v,a,/[[:space:]]+/)
      for(i=1;i<=n;i++) if(a[i]!="" && a[i]!="closed") before_merge=1
    }
    {
      sub(/[[:space:]]*#.*$/,"")
      if ($0 ~ /^"?on"?[[:space:]]*:[[:space:]]*$/) { inon=1; next }
      if ($0 ~ /^[^[:space:]#]/) inon=0
      if (!inon) next
      if ($0 ~ /^  pull_request[[:space:]]*:/) {
        inpr=1; v=$0; sub(/^[^:]*:[[:space:]]*/,"",v)
      } else if (inpr && $0 ~ /^[[:space:]]*$/) next
      else if (inpr && $0 ~ /^    /) v=$0
      else { inpr=0; next }

      if (v ~ /(^|[,{[:space:]])paths(-ignore)?[[:space:]]*:/) filtered=1
      if (v ~ /(^|[,{[:space:]])types[[:space:]]*:/) {
        has_types=1; intypes=1
        sub(/^.*types[[:space:]]*:[[:space:]]*/,"",v)
        sub(/\].*$/,"]",v); activities(v)
      } else if (intypes && v ~ /^[[:space:]]*-/) {
        sub(/^[[:space:]]*-[[:space:]]*/,"",v); activities(v)
      } else intypes=0
    }
    END { exit(filtered || (has_types && !before_merge) ? 1 : 0) }
  ' "$1"
}

push_reaches_a_pr_head() { # FILE -> 0 for an unrestricted push publisher
  # Pushes on feature branches publish checks on a same-repository PR head.
  # Branch or path filters can exclude that head, so they are not unrestricted.
  awk '
    {
      sub(/[[:space:]]*#.*$/, "")
      if ($0 ~ /^"?on"?[[:space:]]*:[[:space:]]*$/) { inon=1; next }
      if ($0 ~ /^[^[:space:]#]/) inon=0
      if (!inon) next
      if ($0 ~ /^  push[[:space:]]*:/) {
        inpush=1; v=$0; sub(/^[^:]*:[[:space:]]*/, "", v)
      } else if (inpush && $0 ~ /^[[:space:]]*$/) next
      else if (inpush && $0 ~ /^    /) v=$0
      else { inpush=0; next }
      if (v ~ /(^|[,{[:space:]])(branches|paths)(-ignore)?[[:space:]]*:/) filtered=1
    }
    END { exit(filtered ? 1 : 0) }
  ' "$1"
}

runs_on_pr() { # FILE -> 0 if an available publisher can run before merge
  # Capture events before matching, avoiding SIGPIPE under pipefail.
  local ev
  ev="$(events_of "$1")" || return 1
  grep -qx 'pull_request_target' <<<"$ev" && return 0
  if grep -qx 'pull_request' <<<"$ev" && pull_request_fires_while_open "$1"; then
    return 0
  fi
  if grep -qx 'push' <<<"$ev" && push_reaches_a_pr_head "$1"; then
    return 0
  fi
  return 1
}

# ----------------------------------------------------------- merge queue -----
# A THIRD dimension, opt-in (--merge-queue). A required context must be
# published on the event that gates a merge. With a merge queue that event is
# `merge_group`: GitHub builds a temporary gh-readonly-queue/... commit, runs
# workflows triggered by `merge_group` on it, and merges only if every required
# context reports success on THAT commit.
#
# Two ways a required context fails there, and they fail differently:
#   * MQ-UNPRODUCIBLE: its workflow has no `merge_group` trigger, so nothing ever
#     reports. The queue entry waits and is dropped. A STALL: loud, but slow.
#   * MQ-SKIPPED: the workflow has the trigger, but the job that publishes the
#     context has an `if:` that is false on merge_group. A job skipped by `if:`
#     reports as a PASS, and a required check accepts a pass. FAIL-OPEN: the
#     queue merges a commit on which the check never ran. This is the one that
#     matters most, and it is invisible in the checks list.
#
# WHAT IS AND IS NOT EVALUATED
#   * Job-level `if:` only, on the job that publishes the context and on the
#     inner job of a reusable it calls (local or fetched). Step-level `if:` and
#     `needs:` chains are not followed: a job that `needs:` a skipped job is
#     skipped too, and this does not see that.
#   * An `if:` is evaluated for event_name == 'merge_group' (if_expr_skips_merge_group,
#     below). Values are true, false or unknown, and only a definite false is a
#     skip. The pull request payload, github.event.number, github.head_ref,
#     github.base_ref and the literal null are null-like: a comparison, truth
#     test or negation over one is false (deliberately stricter than GitHub's
#     loose equality, so the guard can only err towards flagging). Inputs, needs,
#     matrix, vars and function calls are unknown. An expression the evaluator
#     cannot read is a skip: the repair is to write it in a form it can show
#     runs, ideally with an explicit merge_group alternative.
#     scripts/tests/mg-if-eval-property-test.sh holds the evaluator to an
#     independent reference over seeded random expressions.
#   * `merge_group: types:` must include checks_requested (the default).
#   * A context bound to a third-party app is the app's to publish and is not
#     checked here (it keeps the verdict app-owned).
#
# merge_group_fires FILE -> 0 when the workflow runs on the merge_group event
# with the checks_requested activity (GitHub's default when `types` is absent).
merge_group_fires() {
  local ev
  ev="$(events_of "$1")" || return 1
  grep -qx 'merge_group' <<<"$ev" || return 1
  awk '
    function activities(v, n,a,i) {
      gsub(/[\[\]{},"\047]/," ",v)
      n=split(v,a,/[[:space:]]+/)
      for(i=1;i<=n;i++) if(a[i]=="checks_requested") has_cr=1
    }
    {
      sub(/[[:space:]]*#.*$/,"")
      if ($0 ~ /^"?on"?[[:space:]]*:[[:space:]]*$/) { inon=1; next }
      if ($0 ~ /^[^[:space:]#]/) inon=0
      if (!inon) next
      if ($0 ~ /^  merge_group[[:space:]]*:/) {
        inmg=1; v=$0; sub(/^[^:]*:[[:space:]]*/,"",v)
      } else if (inmg && $0 ~ /^[[:space:]]*$/) next
      else if (inmg && $0 ~ /^    /) v=$0
      else { inmg=0; next }

      if (v ~ /(^|[,{[:space:]])types[[:space:]]*:/) {
        has_types=1; intypes=1
        sub(/^.*types[[:space:]]*:[[:space:]]*/,"",v)
        sub(/\].*$/,"]",v); activities(v)
      } else if (intypes && v ~ /^[[:space:]]*-/) {
        sub(/^[[:space:]]*-[[:space:]]*/,"",v); activities(v)
      } else intypes=0
    }
    END { exit(has_types && !has_cr ? 1 : 0) }
  ' "$1"
}

# job_ifs_of FILE -> "job id <TAB> expression" for each job-level `if:`. The
# expression is joined onto one line; block scalars (| >) and plain multi-line
# values are followed while they stay indented deeper than the key.
job_ifs_of() {
  awk '
    # Collapse runs of whitespace to one space, but only OUTSIDE single-quoted
    # expression string literals: `\047a  b\047 == \047a b\047` must stay false.
    function squash(s,   i, c, out, q, sp) {
      out = ""; q = 0; sp = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\047") { q = !q; sp = 0; out = out c }
        else if (!q && c ~ /[[:space:]]/) { if (!sp) out = out " "; sp = 1 }
        else { sp = 0; out = out c }
      }
      return out
    }
    # The first line of a plain or quoted YAML scalar. A plain scalar ends at a
    # whitespace-then-hash comment. In a quoted scalar a hash is content, and only
    # what follows the closing quote can be a comment. A quote that is still open at
    # the end of the line runs on, and the lines after it keep their hashes (nostrip).
    function firstline(v,   q, i, c, n) {
      q = substr(v, 1, 1)
      if (q == "\047" || q == "\"") {
        n = length(v)
        for (i = 2; i <= n; i++) {
          c = substr(v, i, 1)
          if (q == "\047" && c == "\047") { if (substr(v, i + 1, 1) == "\047") { i++; continue } return substr(v, 1, i) }
          if (q == "\"" && c == "\\") { i++; continue }
          if (q == "\"" && c == "\"") return substr(v, 1, i)
        }
        nostrip = 1
        return v
      }
      sub(/[[:space:]]+#.*$/, "", v)
      return v
    }
    # A double-quoted YAML scalar, decoded left to right. Only \" \\ and \/ are
    # modelled; any other escape (a, \n, \x41 ...) could change the expression,
    # so it is returned with a leading @ that no expression can parse: the evaluator
    # cannot show the condition runs on the queue, and fails closed.
    function dqdecode(s,   i, c, n, out) {
      out = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c != "\\") { out = out c; continue }
        i++; c = substr(s, i, 1)
        if (c == "\"" || c == "\\" || c == "/") out = out c
        else return "@ unsupported YAML escape in: " s
      }
      return out
    }
    function flush() {
      if (job != "" && have) {
        sub(/^[[:space:]]+/, "", expr); sub(/[[:space:]]+$/, "", expr)
        # A quoted YAML scalar is decoded first: the evaluator must see the
        # expression, not one string literal (`if: \047a == \047\047b\047\047\047`).
        # A block scalar (| >) is not quoted, whatever its first and last characters.
        if (blk) { }
        else if (expr ~ /^\047.*\047$/ && length(expr) >= 2) { expr = substr(expr, 2, length(expr) - 2); gsub(/\047\047/, "\047", expr) }
        else if (expr ~ /^".*"$/ && length(expr) >= 2) expr = dqdecode(substr(expr, 2, length(expr) - 2))
        expr = squash(expr); sub(/^ /, "", expr); sub(/ $/, "", expr)
        printf "%s\t%s\n", job, expr
      }
      have = 0; expr = ""; blk = 0; nostrip = 0
    }
    /^jobs:[[:space:]]*$/ { injobs=1; next }
    /^[^[:space:]#]/      { if (injobs) flush(); injobs=0; inif=0; next }
    !injobs { next }
    /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { flush(); inif=0; job=$1; sub(/:$/,"",job); next }
    /^    if:[[:space:]]*/ {
      flush(); inif=1; have=1
      v=$0; sub(/^    if:[[:space:]]*/,"",v)
      # A block scalar: its header may carry a comment, its lines never do (a hash is content).
      if (v ~ /^[|>][-+0-9]*[[:space:]]*(#.*)?$/) { v=""; blk=1; nostrip=1 }
      else v=firstline(v)
      expr=v; next
    }
    inif && /^[[:space:]]*$/ { next }
    inif && /^     / { v=$0; if (!nostrip) sub(/[[:space:]]+#.*$/,"",v); expr=expr " " v; next }
    /^    [^[:space:]]/ || /^  [^[:space:]]/ { inif=0; next }
    END { flush() }
  ' "$1"
}

# if_expr_skips_merge_group EXPR -> 0 when the expression can be false on a
# merge_group run (see the classification rules above), 1 when it cannot.
# The expression is EVALUATED for event_name == merge_group by the awk below: a
# substring rule cannot tell `event_name != merge_group` (a skip) from an
# alternative that keeps the job running. Values are true, false or unknown, and
# unknown survives negation (`!cancelled()` is not a skip). An expression the
# evaluator cannot parse is a skip: the guard cannot show it runs on the queue, and
# the earlier textual fallback was provably fail-open (a merge_group mention
# anywhere counted as an alternative). The differential property test
# scripts/tests/mg-if-eval-property-test.sh holds this function to an independent
# reference.
# MG_EVAL_VERDICT records the evaluator's answer (SKIP | RUN | ERR) for that test.
MG_EVAL_VERDICT=""
MG_EVAL_AWK=$(cat <<'AWK_EOF'
# Evaluates a job-level `if:` on a merge_group run. Output: RUN | SKIP | ERR.
# github.event_name is 'merge_group'. Values are true, false or unknown, and unknown
# survives !, && and ||: only a definite false is a skip. PR-only references
# (github.event.pull_request*, github.event.number, github.head_ref, github.base_ref)
# and the literal null are null-like here: a comparison or truth test on one is
# FALSE, and so is a negation over one (deliberately stricter than the GitHub
# coercion rules, so the guard can only err towards flagging). Everything else
# (inputs, matrix, needs, vars, functions) is unknown. ERR means the expression is
# outside what is modelled; the caller treats that as a skip.
function lex(s,   i, c, j, t, d) {
  n = 0
  i = 1
  while (i <= length(s)) {
    c = substr(s, i, 1)
    if (c ~ /[ \t]/) { i++; continue }
    if (c == "'") {
      j = i + 1; t = ""
      while (j <= length(s)) {
        if (substr(s, j, 1) == "'") { if (substr(s, j + 1, 1) == "'") { t = t "'"; j += 2; continue } break }
        t = t substr(s, j, 1); j++
      }
      if (j > length(s)) return 0
      tk[++n] = "S:" tolower(t); i = j + 1; continue
    }
    d = substr(s, i, 2)
    if (d == "&&" || d == "||" || d == "==" || d == "!=" || d == "<=" || d == ">=") {
      tk[++n] = d; i += 2; continue
    }
    if (c == "(" || c == ")" || c == "!" || c == "," || c == "<" || c == ">") { tk[++n] = c; i++; continue }
    if (c ~ /[A-Za-z_0-9]/) {
      j = i
      while (j <= length(s) && substr(s, j, 1) ~ /[A-Za-z0-9_.*-]/) j++
      tk[++n] = "I:" tolower(substr(s, i, j - i)); i = j; continue
    }
    return 0
  }
  tk[n + 1] = "EOF"
  return 1
}
function operand(   t, p, depth) {
  t = tk[pos]
  if (t ~ /^S:/) { pos++; ot = "S"; ov = substr(t, 3); return 1 }
  if (t ~ /^I:/) {
    p = substr(t, 3); pos++
    if (tk[pos] == "(") {                       # function call: skip balanced parens
      depth = 0
      while (tk[pos] != "EOF") {
        if (tk[pos] == "(") depth++
        else if (tk[pos] == ")") { depth--; if (depth == 0) { pos++; break } }
        pos++
      }
      if (depth != 0) return 0
      ot = "U"; ov = ""; return 1
    }
    if (p == "true" || p == "false") { ot = "B"; ov = p; return 1 }
    if (p == "null") { prc++; ot = "N"; ov = ""; return 1 }
    if (p == "github.event_name") { ot = "S"; ov = "merge_group"; return 1 }
    if (p ~ /^github\.event\.pull_request/ || p ~ /^github\.event\.number/ || p ~ /^github\.head_ref/ || p ~ /^github\.base_ref/) {
      prc++; ot = "N"; ov = ""; return 1
    }
    if (p ~ /^[0-9]+(\.[0-9]+)?$/) { ot = "D"; ov = p + 0; return 1 }
    ot = "U"; ov = ""; return 1
  }
  return 0
}
function truth(t, v) {
  if (t == "N") return 0
  if (t == "U") return 2
  if (t == "B") return (v == "true") ? 1 : 0
  if (t == "D") return (v + 0 == 0) ? 0 : 1
  return (v != "") ? 1 : 0
}
function iscmp(t) { return t == "==" || t == "!=" || t == "<" || t == ">" || t == "<=" || t == ">=" }
# unary: a group, a negation or a bare operand. No comparison is read here, because
# `!` binds tighter than `==` (`!a == b` is `(!a) == b`), so a comparison after a
# group or a negation is outside the model.
function unary(   v, c0) {
  if (bad) return 0
  if (tk[pos] == "(") {
    pos++; v = orx()
    if (tk[pos] != ")") { bad = 1; return 0 }
    pos++; return v
  }
  if (tk[pos] == "!") {
    pos++; c0 = prc; v = unary()
    if (prc > c0) return 0
    return (v == 2) ? 2 : (v ? 0 : 1)
  }
  if (!operand()) { bad = 1; return 0 }
  return truth(ot, ov)
}
function numof(t, v,   s) {
  if (t == "B") return (v == "true") ? 1 : 0
  if (t == "D") return v + 0
  s = v; gsub(/^[ \t]+|[ \t]+$/, "", s)
  if (s == "") return 0
  if (s ~ /^[+-]?[0-9]+(\.[0-9]+)?$/) return s + 0
  return "NaN"
}
function primary(   v, op, lt, lv, ok, na, nb) {
  if (bad) return 0
  if (tk[pos] == "(" || tk[pos] == "!") {
    v = unary()
    if (iscmp(tk[pos])) { bad = 1; return 0 }
    return v
  }
  if (!operand()) { bad = 1; return 0 }
  lt = ot; lv = ov
  if (tk[pos] == "<" || tk[pos] == ">" || tk[pos] == "<=" || tk[pos] == ">=") {
    # Relational: modelled only against an unknown (a run number, a count). Two
    # known operands, or a comparison chained after it, are outside the model.
    pos++
    if (!operand()) { bad = 1; return 0 }
    if (tk[pos] == "==" || tk[pos] == "!=") { bad = 1; return 0 }
    if (lt == "N" || ot == "N") return 0
    if (lt == "U" || ot == "U") return 2
    bad = 1; return 0
  }
  if (tk[pos] == "==" || tk[pos] == "!=") {
    op = tk[pos]; pos++
    if (!operand()) { bad = 1; return 0 }
    # OWNER RULING 2026-12-16 (standards#1833): STRICT until verified live. A null-like
    # operand is a definite false here, although GitHub loose equality coerces null
    # and false to 0 (so `github.event.pull_request.draft == false` is true on a queue
    # run). Do not loosen this on the documentation alone: the first live merge-queue
    # check (Task B, a probe job with that if:) decides, and only if the probe job ran
    # on the queue commit does the evaluator switch to the exact reading (the reference
    # in scripts/tests/mg-if-eval-ref.awk already has it; P3 then becomes equality).
    # Authors repair a flagged job with `|| github.event_name == 'merge_group'`.
    if (lt == "N" || ot == "N") return 0
    if (lt == "U" || ot == "U") return 2
    # Two known values: GitHub loose equality. Two strings compare as text (case
    # blind); anything else is coerced to a number, where a non-numeric string is
    # NaN and equals nothing, and an empty string, false and 0 are all 0.
    if (lt == "S" && ot == "S") ok = (lv == ov)
    else { na = numof(lt, lv); nb = numof(ot, ov); ok = (na != "NaN" && nb != "NaN" && na + 0 == nb + 0) }
    return (op == "==") ? (ok ? 1 : 0) : (ok ? 0 : 1)
  }
  return truth(lt, lv)
}
function andx(   v, w) { v = primary(); while (!bad && tk[pos] == "&&") { pos++; w = primary(); v = (v == 0 || w == 0) ? 0 : ((v == 2 || w == 2) ? 2 : 1) } return v }
function orx(   v, w)  { v = andx();    while (!bad && tk[pos] == "||") { pos++; w = andx();    v = (v == 1 || w == 1) ? 1 : ((v == 2 || w == 2) ? 2 : 0) } return v }
BEGIN {
  e = ENVIRON["MGEXPR"]    # from the environment: awk -v would process backslash escapes
  sub(/^[ \t]*\$\{\{/, "", e); sub(/\}\}[ \t]*$/, "", e)
  if (!lex(e)) { print "ERR"; exit }
  pos = 1; prc = 0; bad = 0
  r = orx()
  if (bad || tk[pos] != "EOF") { print "ERR"; exit }
  print (r == 0 ? "SKIP" : "RUN")
}
AWK_EOF
)
if_expr_skips_merge_group() {
  local e="$1"
  MG_EVAL_VERDICT=""
  [ -n "$e" ] || return 1
  MG_EVAL_VERDICT="$(MGEXPR="$e" awk "$MG_EVAL_AWK" 2>/dev/null)" || MG_EVAL_VERDICT=ERR
  case "$MG_EVAL_VERDICT" in
    RUN)  return 1 ;;
    *)    return 0 ;;   # SKIP, and ERR (cannot be shown to run) fails closed
  esac
}

# mq_classify CONTEXT -> sets MQ_VERDICT (ok | MQ-UNPRODUCIBLE | MQ-SKIPPED) and
# MQ_WHY (one line, names the workflow and job). A context is queue-ready when at
# least ONE pull-request publisher has the trigger and no event-gated `if:` on its
# path; otherwise the verdict is the most specific failure found.
MQ_VERDICT=""; MQ_WHY=""
mq_classify() {
  local ctx="$1" wf rows jobid ifile ijob e why="" any_ok=0 any_skip=0 clean found=0 b
  MQ_VERDICT=""; MQ_WHY=""
  for wf in "$ROOT"/.github/workflows/*.yml "$ROOT"/.github/workflows/*.yaml; do
    [ -f "$wf" ] || continue
    # No runs_on_pr gate: a queue publisher may be its own workflow that never runs on
    # a pull request. PR publishability is already established by run_audit.
    if ! runs_on_pr "$wf" && ! merge_group_fires "$wf"; then continue; fi
    rows="$(publisher_detail_from "$wf" 2>/dev/null | awk -F'\t' -v c="$ctx" '
      { if ($1 == c) { print; next }
        n=$1; gsub(/\*/,".*",n)
        if (n ~ /\*/ && n != ".*" && c ~ ("^" n "$")) print }')"
    [ -n "$rows" ] || continue
    found=1; b="$(basename "$wf")"
    if ! merge_group_fires "$wf"; then
      why="${why}${b} does not run on merge_group; "
      continue
    fi
    while IFS=$'\t' read -r _n jobid ifile ijob; do
      [ -n "$jobid" ] || continue
      clean=1
      e="$(job_ifs_of "$wf" | awk -F'\t' -v j="$jobid" '$1 == j { print $2; exit }')"
      if if_expr_skips_merge_group "$e"; then
        clean=0; why="${why}${b} job '${jobid}' has if: ${e} (skipped on merge_group, which reports as a pass); "
      fi
      if [ "$ifile" != "-" ] && [ -f "$ifile" ]; then
        e="$(job_ifs_of "$ifile" | awk -F'\t' -v j="$ijob" '$1 == j { print $2; exit }')"
        if if_expr_skips_merge_group "$e"; then
          clean=0; why="${why}$(basename "$ifile") job '${ijob}' has if: ${e} (skipped on merge_group, which reports as a pass); "
        fi
      fi
      if [ "$clean" = 1 ]; then any_ok=1; else any_skip=1; fi
    done <<<"$rows"
  done
  MQ_WHY="${why%; }"
  if [ "$any_ok" = 1 ]; then MQ_VERDICT=ok
  elif [ "$any_skip" = 1 ]; then MQ_VERDICT=MQ-SKIPPED
  elif [ "$found" = 1 ]; then MQ_VERDICT=MQ-UNPRODUCIBLE
  else MQ_VERDICT=ok   # no pull-request publisher: PR-UNPRODUCIBLE/UNSATISFIABLE already say so
  fi
}

# Names ONE workflow file can publish. Split out of publishable_names so the
# PR-UNPRODUCIBLE report can ask the same question about a specific file ("which
# workflow publishes this name, and on what events?") without a second, subtly
# different traversal of the YAML.
# Local reusable paths are relative to ROOT. Remote reusables may be fetched
# and cached unless OFFLINE=1; missing or unfetchable reusables emit caller / *
# candidates. Matrix jobs also emit wildcard candidates. Returns 0 even when
# no names are derived; derivation errors are not propagated.
#
# publisher_detail_from is the ONE traversal. It emits, per publishable name,
#     name <TAB> caller job id <TAB> inner workflow file or "-" <TAB> inner job id or "-"
# so the merge-queue check can ask "which job publishes this name, and in which
# file?" without a second, subtly different walk of the YAML (the failure the
# paragraph above warns about). publishable_names_from is its first column and
# nothing else, so the two can never disagree about a name.
publisher_detail_from() { # FILE -> name TAB caller-job TAB inner-file TAB inner-job
  local f="$1" id name uses mat stub iid iname local_path
  while IFS=$'\t' read -r id name uses mat; do
    [ -n "$id" ] || continue
    [ "$name" = "-" ] && name=""
    [ "$uses" = "-" ] && uses=""
    case "$uses" in
      ./.github/workflows/*|.github/workflows/*|'$/'*)
        local_path="${uses#\$/}"
        local_path="$ROOT/${local_path#./}"
        if [ -f "$local_path" ]; then
          while IFS=$'\t' read -r iid iname _u _m; do
            [ -n "$iid" ] || continue
            [ "$iname" = "-" ] && iname=""
            printf '%s / %s\t%s\t%s\t%s\n' "$id" "${iname:-$iid}" "$id" "$local_path" "$iid"
            [ -n "$name" ] && printf '%s / %s\t%s\t%s\t%s\n' "$name" "${iname:-$iid}" "$id" "$local_path" "$iid"
          done < <(jobs_of "$local_path")
        else
          printf '%s / *\t%s\t-\t-\n' "$id" "$id"
          [ -n "$name" ] && printf '%s / *\t%s\t-\t-\n' "$name" "$id"
        fi ;;
      *".github/workflows/"*"@"*)
        if stub="$(fetch_reusable "$uses")" && [ -s "$stub" ]; then
          while IFS=$'\t' read -r iid iname _u _m; do
            [ -n "$iid" ] || continue
            [ "$iname" = "-" ] && iname=""
            printf '%s / %s\t%s\t%s\t%s\n' "$id" "${iname:-$iid}" "$id" "$stub" "$iid"
            [ -n "$name" ] && printf '%s / %s\t%s\t%s\t%s\n' "$name" "${iname:-$iid}" "$id" "$stub" "$iid"
          done < <(jobs_of "$stub")
        else
          printf '%s / *\t%s\t-\t-\n' "$id" "$id"
          [ -n "$name" ] && printf '%s / *\t%s\t-\t-\n' "$name" "$id"
        fi ;;
      *)
        printf '%s\t%s\t-\t-\n' "${name:-$id}" "$id"
        if [ "$mat" = yes ]; then
          printf '%s (*)\t%s\t-\t-\n' "$id" "$id"
          [ -n "$name" ] && printf '%s\t%s\t-\t-\n' "$(printf '%s' "$name" | sed 's/\${{ *[^}]* *}}/*/g')" "$id"
        fi ;;
    esac
  done < <(jobs_of "$f")
  return 0   # see above: never let a false last-command status hide the output
}

publishable_names_from() { # FILE -> one name per line
  publisher_detail_from "$1" | cut -f1
  return 0
}

publishable_names() { # [pr] -> one name per line; `pr` restricts to PR-capable workflows
  local f
  for f in "$ROOT"/.github/workflows/*.yml "$ROOT"/.github/workflows/*.yaml; do
    [ -f "$f" ] || continue
    if [ "${1:-}" = pr ] && ! runs_on_pr "$f"; then continue; fi
    publishable_names_from "$f"
  done
  return 0
}

# ------------------------------------------------------------ required set ----
# Emit required checks from non-disabled branch rulesets and default-branch
# legacy protection, or from REQUIRED_CONTEXTS_JSON when set.
# Live inspection resolves GITHUB_REPOSITORY when unset and sets MERGE_BRANCH.
# Returns 1 for an unusable fixture, missing tools/repository, an unreadable
# ruleset list or an unresolved default branch. Individual ruleset read/parse
# failures and unavailable legacy protection do not fail the call.
required_json() { # emit {"context":..,"app_id":..,"source":..} objects
  if [ -n "${REQUIRED_CONTEXTS_JSON:-}" ]; then
    [ -f "$REQUIRED_CONTEXTS_JSON" ] || { err "REQUIRED_CONTEXTS_JSON not found: $REQUIRED_CONTEXTS_JSON"; return 1; }
    jq -c '.[] | {context: .context, app_id: (.app_id // 0), source: (.source // "file")}' "$REQUIRED_CONTEXTS_JSON" \
      || { err "REQUIRED_CONTEXTS_JSON is not a JSON array of {\"context\": ...} objects"; return 1; }
    return 0
  fi
  command -v gh >/dev/null 2>&1 || { note "gh not installed — cannot read branch rules"; return 1; }
  command -v jq >/dev/null 2>&1 || { note "jq not installed — cannot read branch rules"; return 1; }
  [ -n "${GITHUB_REPOSITORY:-}" ] || GITHUB_REPOSITORY="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)"
  [ -n "${GITHUB_REPOSITORY:-}" ] || { note "no GITHUB_REPOSITORY and gh cannot resolve the current repo"; return 1; }

  local repo="$GITHUB_REPOSITORY" br id list body
  # An API failure returns an object ({"message": ...}), not an array. Without
  # this check a rate-limited or unauthorised run would emit no contexts and
  # read as "nothing is required" — a false clean bill of health on exactly the
  # gate that exists to catch unsatisfiable requirements.
  list="$(gh api "repos/$repo/rulesets" 2>/dev/null || true)"
  if ! printf '%s' "$list" | jq -e 'type == "array"' >/dev/null 2>&1; then
    note "could not read branch rulesets for $repo (API error, rate limit, or missing permission) — nothing inspected" >&2
    return 1
  fi
  # MERGE_BRANCH decides which rulesets are considered to apply, so it must be
  # the real default branch or the audit must stop. Defaulting to "main" when
  # the lookup fails is not a harmless fallback: on a repository whose default
  # branch is `master`, `main` matches no ref filter, every rule is filtered
  # out, and the audit reports a clean gate that was never examined. That is the
  # same false-clean this check exists to catch, so an unreadable or malformed
  # repository response is an inspection failure instead.
  local details
  details="$(gh api "repos/$repo" 2>/dev/null || true)"
  br="$(printf '%s' "$details" | jq -r '
    if type == "object" and (.default_branch | type) == "string" and (.default_branch | length) > 0
    then .default_branch else empty end' 2>/dev/null)"
  if [ -z "$br" ]; then
    note "could not resolve the default branch of $repo — cannot tell which rules apply, nothing inspected" >&2
    return 1
  fi
  MERGE_BRANCH="$br"
  for id in $(printf '%s' "$list" | jq -r '.[]? | select(.target=="branch") | .id'); do
    body="$(gh api "repos/$repo/rulesets/$id" 2>/dev/null || true)"
    printf '%s' "$body" | jq -c '
      if type == "object" and .enforcement != "disabled" then
        .rules[]? | select(.type=="required_status_checks") | .parameters.required_status_checks[]?
        | {context: (.context|tostring), app_id: (.integration_id // 0), source: "ruleset"}
      else empty end' 2>/dev/null
  done
  body="$(gh api "repos/$repo/branches/$br/protection/required_status_checks" 2>/dev/null || true)"
  if printf '%s' "$body" | jq -e 'type == "object" and has("contexts")' >/dev/null 2>&1; then
    note "legacy branch protection readable: enforcement_level=$(printf '%s' "$body" | jq -r '.enforcement_level // "unknown"')" >&2
    printf '%s' "$body" | jq -c '.contexts[]? | {context: ., app_id: 0, source: "branch-protection"}' 2>/dev/null
    printf '%s' "$body" | jq -c '.checks[]? | {context: (.context|tostring), app_id: (.app_id // 0), source: "branch-protection"}' 2>/dev/null
  else
    note "legacy branch protection unreadable with this credential (needs Administration: read) — rulesets only" >&2
  fi
  return 0
}

# Rule types whose satisfaction depends on DATA being uploaded by something,
# rather than on a workflow existing. GitHub evaluates these itself, so they
# never appear as a status context and the producibility check above cannot see
# them — which is exactly how they go unnoticed while blocking every pull
# request. Measured 2026-10-24: `code_coverage` (minimum_coverage 80) and
# `code_quality` (severity all) appeared on the main gate of a repository whose
# only coverage job reports SKIPPED and which uploads no code-quality results.
# Neither rule is in the repository's own config/rulesets/*.json; they arrived
# through a UI edit.
#
# The repair differs per type and is not a rename: either upload the data, or
# remove the rule. Keeping the rule and hoping is what makes every PR
# undecidable, and an undecidable gate is a gate people bypass.
DATA_RULES='code_coverage code_quality'
# For rule type $1 = code_coverage, print the first .yml/.yaml workflow beneath
# ROOT/.github/workflows mentioning actions/upload-code-coverage, relative to
# ROOT. File presence alone does not prove an upload. No match (including an
# unreadable workflow directory) or an unsupported type returns 0 without output.
# `code_quality` deliberately has no producer here: GitHub runs that analysis
# itself once the feature is enabled, so no file can supply it.
data_rule_producer() {
  local match
  case "${1:-}" in
    code_coverage)
      match="$(grep -rl --include='*.yml' --include='*.yaml' \
        'actions/upload-code-coverage' "$ROOT/.github/workflows" 2>/dev/null | head -1)"
      [ -n "$match" ] || return 0
      # Strip the scan root by expansion, not by regex: ROOT is usually a temp
      # path, and its dots and slashes would be live regex metacharacters.
      printf '%s\n' "${match#"$ROOT"/}"
      ;;
    *) return 0 ;;
  esac
}

# Print the repository's full workflow catalogue as one JSON array of pages
# (the --slurp shape), validated complete; return 1 when it cannot be read
# or does not validate. `--slurp` needs gh >= 2.32; older gh exits before
# any request is made, which callers would otherwise report as "could not
# inspect" on a machine whose only defect is its gh version (measured
# 2026-10-25: gh 2.23 turned a fully readable repository into
# inspected:false). The fallback reproduces --slurp exactly — the same
# pages, jq -s grouped — and the validation is identical either way, so a
# truncated fallback is rejected just like a truncated --slurp.
workflows_catalogue() {
  local repo="${1:-}" body errf
  [ -n "$repo" ] || return 1
  errf="$(mktemp)"
  if ! body="$(gh api "repos/$repo/actions/workflows?per_page=100" --paginate --slurp 2>"$errf")"; then
    if grep -qi 'unknown flag.*slurp' "$errf"; then
      body="$(gh api "repos/$repo/actions/workflows?per_page=100" --paginate 2>"$errf" | jq -s '.')" || { rm -f "$errf"; return 1; }
    else
      rm -f "$errf"
      return 1
    fi
  fi
  rm -f "$errf"
  [ -n "$body" ] || return 1
  printf '%s' "$body" | jq -es '
    length == 1 and (.[0] | type == "array" and length > 0 and
      all(.[]; type == "object" and (.total_count | type == "number") and
        (.workflows | type == "array")) and
      (.[0].total_count as $total |
        all(.[]; .total_count == $total) and
        ([.[].workflows[]] | length == $total)))
  ' >/dev/null 2>&1 || return 1
  printf '%s\n' "$body"
}

# Check $1, a catalogue from workflows_catalogue, for the GitHub-generated
# Code Quality workflow path. Return 0 when present, 2 for a missing/empty
# catalogue, or 1 when absent or jq cannot inspect the supplied catalogue.
code_quality_enabled_in() {
  local catalogue="${1:-}"
  [ -n "$catalogue" ] || return 2
  if printf '%s' "$catalogue" | jq -e \
      '[.[].workflows[]? | select(.path == "dynamic/github-code-quality/codeql")] | length > 0' \
      >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

# Print audit evidence for rule type $1 in GITHUB_REPOSITORY. Coverage requires
# a local uploader, registered Code Quality workflow and a matching repository
# run among the producer's 30 most recent successful runs. When the generated
# workflow has a registration time, the run must be at or after it. Quality
# evidence is the registered GitHub-generated workflow itself.
# Return 0 without output for unsupported types or absent evidence, including
# a producer-runs HTTP 404. Missing GITHUB_REPOSITORY, catalogue lookup/validation
# failures and other runs-request failures return 1. Invalid runs responses or
# errors extracting evidence return nonzero.
data_rule_evidence() {
  local type="${1:-}" repo="${GITHUB_REPOSITORY:-}" producer body errf catalogue registered_at
  [ -n "$repo" ] || return 1
  errf="$(mktemp)"
  case "$type" in
    code_coverage)
      producer="$(data_rule_producer code_coverage)"
      [ -n "$producer" ] || { rm -f "$errf"; return 0; }
      # Uploads land in the same Code Quality feature, and its ingestion
      # endpoint rejects them while the feature is off (measured: HTTP
      # 404, then 403 "Code quality is not enabled"). A successful producer
      # run is therefore upload evidence ONLY when the feature is on: with
      # it off, the run may have measured and annotated beautifully while
      # uploading nothing — code-coverage.yml now does exactly that behind
      # a probe, and counting those runs would resurrect, one level up,
      # the "green run = uploaded data" conflation this function exists to
      # prevent. Feature off => evidence definitively absent (finding
      # stands); catalogue unreadable => inspection failure.
      catalogue="$(workflows_catalogue "$repo")" || { rm -f "$errf"; return 1; }
      code_quality_enabled_in "$catalogue" || { rm -f "$errf"; return 0; }
      registered_at="$(printf '%s' "$catalogue" | jq -r '
        [.[].workflows[]? | select(.path == "dynamic/github-code-quality/codeql")
          | .created_at // empty][0] // ""')" || { rm -f "$errf"; return 1; }
      # Address the workflow by file name; inspect several successful runs so a
      # recent fork run cannot hide an earlier run from this repository.
      #
      # A 404 from this endpoint has one specific meaning — GitHub has no
      # workflow registered under that file name — and it is the NORMAL state
      # of the pull request that introduces the producer: a workflow is not
      # registered until it reaches the default branch, yet the audit runs on
      # the very PR carrying it. Evidence is then definitively absent, which
      # is a finding (the rule stands unsatisfied), not an inability to
      # inspect. Mapping it to "not inspected" failed #1338's gate on a
      # workflow that could not possibly have run yet, and said so nowhere.
      # Every other failure (403, 5xx, network) still returns 1 below: the
      # audit could not look, so it must not reach a verdict either way.
      if ! body="$(gh api "repos/$repo/actions/workflows/${producer##*/}/runs?status=success&per_page=30" 2>"$errf")"; then
        if grep -q 'HTTP 404' "$errf"; then
          rm -f "$errf"
          return 0
        fi
        rm -f "$errf"
        return 1
      fi
      rm -f "$errf"
      [ -n "$body" ] || return 1
      printf '%s' "$body" | jq -es '
        length == 1 and (.[0] | type == "object" and
          (.workflow_runs | type == "array"))
      ' >/dev/null 2>&1 || return 1
      # Runs before enablement may only have measured and annotated; they
      # cannot prove an upload. Older catalogues without a registration time
      # retain the previous repository-run selection.
      printf '%s' "$body" | jq -r --arg repo "$repo" --arg registered_at "$registered_at" '
        def instant:
          capture("^(?<time>[0-9-]+T[0-9:]+)(?<fraction>\\.[0-9]+)?(?<zone>Z|[+-][0-9]{2}:[0-9]{2})$")
          | ((.time + "Z" | fromdateiso8601) + ((.fraction // "0") | tonumber))
            - (if .zone == "Z" then 0 else
                (((.zone[1:3] | tonumber) * 60 + (.zone[4:6] | tonumber)) * 60)
                * (if .zone[0:1] == "+" then 1 else -1 end)
              end);
        [.workflow_runs[] | select((.head_repository.full_name // "") == $repo)
          | select($registered_at == "" or ((.created_at // "" | instant) >= ($registered_at | instant)))][0] // empty
        | "a successful \(.path // "coverage") run on \(.head_branch // "?") (\((.head_sha // "")[0:12]))"' \
        2>/dev/null
      ;;
    code_quality)
      # GitHub runs this analysis itself once the feature is enabled, so there is
      # no uploader in the tree to inspect; the workflow it registers is the
      # signal that the feature exists for this repository.
      rm -f "$errf"
      catalogue="$(workflows_catalogue "$repo")" || return 1
      printf '%s' "$catalogue" | jq -r '
        [.[].workflows[]? | select(.path == "dynamic/github-code-quality/codeql")]
        | .[0] // empty
        | "the GitHub-generated workflow \(.path) (\(.name))"' 2>/dev/null
      ;;
    *) rm -f "$errf"; return 0 ;;
  esac
}

# Emit tab-separated rule name, app id 0 and verdict for each
# DATA_RULES match in an active branch ruleset whose ref filters match MERGE_BRANCH.
# Evidence from data_rule_evidence yields VERIFIED-RULE plus an evidence field;
# otherwise the verdict is UNSATISFIED-RULE. Evidence is fetched once per type.
# Uses GITHUB_REPOSITORY, resolving and setting it with gh when unset.
# Reuses MERGE_BRANCH resolved by required_json. Returns 0 with no findings for
# file fixtures; missing prerequisites/branch, ruleset read/parse failures or
# failed evidence inspection return 1.
# Output may be partial on failure; run_audit discards those partial findings.
data_rules_json() {
  [ -f "${REQUIRED_CONTEXTS_JSON:-}" ] && return 0   # offline fixtures: none
  command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 1
  # Resolve the repo the same way required_json does. Returning early on an
  # unset GITHUB_REPOSITORY made this check silently report nothing in exactly
  # the local, hand-run case where someone is trying to find out why a green PR
  # will not merge.
  [ -n "${GITHUB_REPOSITORY:-}" ] || GITHUB_REPOSITORY="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)"
  [ -n "${GITHUB_REPOSITORY:-}" ] || return 1
  local repo="$GITHUB_REPOSITORY" id body
  local list
  [ -n "$MERGE_BRANCH" ] || return 1
  # Evidence is fetched lazily, per rule type, the first time an applicable rule
  # of that type is seen — never up front. Fetching it unconditionally made an
  # unrelated Actions API failure abort the whole audit on repositories with no
  # data-dependent rules at all: protection could be read perfectly well, but
  # the run reported `inspected: false` because of an endpoint it did not need.
  local ev_cov="" ev_qual="" got_cov=0 got_qual=0 applicable
  # Defined once, used twice: the applicability probe and the emission below must
  # never disagree about which rulesets apply to the merge branch.
  local ref_match_jq='      # GitHub ref filters use pathname globs: * and ? do not cross /.
      def matches_ref:
        if . == "~ALL" or . == "~DEFAULT_BRANCH" then true
        else
          ([scan("\\*\\*/|\\*\\*|\\*|\\?|\\[[^]]+\\]|.") |
            if . == "**/" then "(.*/)?"
            elif . == "**" then ".*"
            elif . == "*" then "[^/]*"
            elif . == "?" then "[^/]"
            elif startswith("[") then sub("^\\[!"; "[^")
            else gsub("(?<c>[.()+^$|{}\\\\])"; "\\\(.c)") end] | join("")) as $pattern
          | ("refs/heads/" + $branch) | test("^" + $pattern + "$")
        end;
'
  list="$(gh api "repos/$repo/rulesets" 2>/dev/null)" || return 1
  printf '%s' "$list" | jq -es '
    length == 1 and (.[0] | type == "array" and all(.[]; type == "object" and
      (.target | type == "string") and (.id | type == "number")))
  ' >/dev/null 2>&1 || return 1
  for id in $(printf '%s' "$list" | jq -r '.[]? | select(.target=="branch") | .id'); do
    body="$(gh api "repos/$repo/rulesets/$id" 2>/dev/null)" || return 1
    printf '%s' "$body" | jq -es '
      length == 1 and (.[0] | type == "object" and
      (.enforcement | IN("active", "evaluate", "disabled")) and
      (.rules | type == "array" and all(.[]; type == "object" and (.type | type == "string"))) and
      (.conditions.ref_name | type == "object" and
        (.include | type == "array" and all(.[]; type == "string")) and
        (.exclude | type == "array" and all(.[]; type == "string"))))
    ' >/dev/null 2>&1 || return 1
    applicable="$(printf '%s' "$body" | jq -r --arg types "$DATA_RULES" --arg branch "$MERGE_BRANCH" \
      "$ref_match_jq"'
      if .enforcement == "active" then
        select(any(.conditions.ref_name.include[]; matches_ref))
        | select(all(.conditions.ref_name.exclude[]; matches_ref | not))
        | .rules[]? | select(.type as $t | ($types | split(" ") | index($t))) | .type
      else empty end')" || return 1
    case "$applicable" in
      *code_coverage*) [ "$got_cov" = 1 ] || { ev_cov="$(data_rule_evidence code_coverage)" || return 1; got_cov=1; } ;;
    esac
    case "$applicable" in
      *code_quality*) [ "$got_qual" = 1 ] || { ev_qual="$(data_rule_evidence code_quality)" || return 1; got_qual=1; } ;;
    esac
    printf '%s' "$body" | jq -r --arg types "$DATA_RULES" --arg id "$id" --arg branch "$MERGE_BRANCH" \
      --arg ev_cov "$ev_cov" --arg ev_qual "$ev_qual" "$ref_match_jq"'
      if .enforcement == "active" then
        select(any(.conditions.ref_name.include[]; matches_ref))
        | select(all(.conditions.ref_name.exclude[]; matches_ref | not))
        | .rules[]? | select(.type as $t | ($types | split(" ") | index($t)))
        # A rule with evidence of real data keeps its row, because a reader of
        # the report deserves to see what the audit found and accepted. It is
        # just no longer a finding: the verdict carries the claim, not the
        # absence of a row.
        | (if .type == "code_coverage" then $ev_cov
           elif .type == "code_quality" then $ev_qual
           else "" end) as $ev
        | "rule:\(.type) in ruleset \($id)\t0\t" +
          (if $ev != "" then "VERIFIED-RULE\t\($ev)" else "UNSATISFIED-RULE" end)
      else empty end' 2>/dev/null || return 1
  done
  return 0
}

# ------------------------------------------------------------------ audit -----
# Print the required-context audit using workflows beneath ROOT; if JSON_OUT is
# set, replace any existing report and attempt to write its JSON summary.
# Returns 1 for UNSATISFIABLE, PR-UNPRODUCIBLE or UNSATISFIED-RULE findings
# when STRICT=1, otherwise 0. A required_json or data_rules_json failure returns
# 1 regardless of STRICT and marks the JSON report inspected:false.
# JSON write failures do not affect the return status. Data-rule findings appear
# in both results and the JSON unsatisfiable count.
run_audit() {
  local pubb pubb_pr required ROWS unsatisfiable=0 line ctx app verdict inspected=1
  pubb="$(mktemp)"; pubb_pr="$(mktemp)"; required="$(mktemp)"; ROWS="$(mktemp)"
  publishable_names | sort -u >"$pubb"
  publishable_names pr | sort -u >"$pubb_pr"
  # Never let a failed inspection leave a stale or empty successful report.
  [ -z "$JSON_OUT" ] || rm -f "$JSON_OUT"
  # Data-dependent rules are findings in their own right; they are appended to
  # ROWS before the context loop so they appear in the same report, the same
  # JSON and the same allow-list reconciliation. A context name that cannot be
  # produced and a rule whose data is never uploaded fail the same way: every
  # pull request becomes undecidable.
  if ! required_json >"$required"; then
    err "required contexts not inspected — could not read branch rules"
    inspected=0
    : >"$required"  # discard any partial results from the failed inspection
  elif ! data_rules_json >>"$ROWS"; then
    err "data-dependent rules not inspected — could not read branch rules"
    inspected=0
    : >"$ROWS"  # discard any partial findings from the failed inspection
  fi

  say ""
  say "== publishable context names ($(wc -l <"$pubb" | tr -d ' '); $(wc -l <"$pubb_pr" | tr -d ' ') on pull_request)"
  sed 's/^/  /' "$pubb"
  say ""
  say "== required contexts vs publishable names"
  if [ ! -s "$required" ]; then
    if [ "$inspected" = 1 ]; then info "no required status contexts found"; fi
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    ctx="$(printf '%s' "$line" | jq -r '.context')"
    app="$(printf '%s' "$line" | jq -r '.app_id')"
    local src; src="$(printf '%s' "$line" | jq -r '.source')"
    local msg=""
    if [ "$app" != 0 ] && [ "$app" != "$GH_ACTIONS_APP" ]; then
      verdict=app-owned
    elif awk -v c="$ctx" '
           { if ($0 == c) { ok=1; exit }        # exact name
             n=$0; gsub(/\*/,".*",n)             # matrix/wrapper wildcard form
             if (n ~ /\*/ && n != ".*" && c ~ ("^" n "$")) ok=1 }
           END { exit(ok?0:1) }' "$pubb_pr"; then
      # Publishable AND publishable on the event that gates a merge.
      verdict=producible
    elif awk -v c="$ctx" '
           { if ($0 == c) { ok=1; exit }
             n=$0; gsub(/\*/,".*",n)
             if (n ~ /\*/ && n != ".*" && c ~ ("^" n "$")) ok=1 }
           END { exit(ok?0:1) }' "$pubb"; then
      # The name exists, but no publisher is reliably available before merge.
      # This is a distinct verdict and a distinct repair: the name is not wrong,
      # the TRIGGER is. Rolling it in with UNSATISFIABLE sends someone to rename
      # a job that was never the problem.
      verdict=PR-UNPRODUCIBLE
    else
      verdict=UNSATISFIABLE
    fi
    # Third dimension, opt-in: a context that a pull request can satisfy must also
    # be satisfiable on the merge queue's temporary commit (see "merge queue").
    if [ "$MERGE_QUEUE" = 1 ] && [ "$verdict" = producible ]; then
      mq_classify "$ctx"
      case "$MQ_VERDICT" in MQ-UNPRODUCIBLE|MQ-SKIPPED) verdict="$MQ_VERDICT" ;; esac
    fi
    printf '%s\t%s\t%s\n' "$ctx" "$app" "$verdict" >>"$ROWS"
    case "$verdict" in
      MQ-UNPRODUCIBLE|MQ-SKIPPED)
        unsatisfiable=$((unsatisfiable+1))
        if [ "$verdict" = MQ-UNPRODUCIBLE ]; then
          msg="required context '$ctx' ($src) is published on pull_request but its workflow does not run on merge_group (${MQ_WHY:-no publisher found}) — in a merge queue the check never reports and the entry stalls"
        else
          msg="required context '$ctx' ($src) is published on merge_group by a job that can be SKIPPED there (${MQ_WHY}) — a skipped job reports as a pass, so the queue would merge a commit on which this check never ran"
        fi
        if [ "$STRICT" = 1 ]; then err "$msg"; else warn "$msg"; fi
        if [ "$PRINT_COMMANDS" = 1 ]; then
          cat <<EOS
    # Remediation — pick ONE:
    #   a) add \`merge_group:\` to the publishing workflow's \`on:\` (types default to
    #      checks_requested), and give every event-gated job-level \`if:\` on the path an
    #      explicit merge_group alternative, e.g.
    #        if: github.event_name == 'pull_request' || github.event_name == 'merge_group'
    #   b) stop requiring the context (a ruleset change), or
    #   c) do not enable a merge queue on this branch until (a) is done.
    # The queue tests a gh-readonly-queue/... commit, not the PR head: a check that
    # only reports on pull_request can never report there.
EOS
        fi ;;
      UNSATISFIABLE)
        unsatisfiable=$((unsatisfiable+1))
        if [ "$STRICT" = 1 ]; then
          err "required context '$ctx' ($src) is not producible by any workflow here, is not bound to an app integration, and no job publishes a matching name (candidate only: GitHub-generated workflows publish checks no file mentions — confirm against the check-run history before changing the rule)"
        else
          warn "required context '$ctx' ($src) is not producible by any workflow here and is not bound to an app integration — unsatisfiable as written (candidate only: GitHub-generated workflows publish checks no file mentions — confirm against the check-run history before changing the rule)"
        fi
        if [ "$PRINT_COMMANDS" = 1 ]; then
          cat <<EOS
    # Remediation — require a name this repository publishes, or publish this one:
    #   a) replace the requirement with a producible name (list above), or
    #   b) implement the check in-repo and publish '$ctx' from a plain job
    #      (a reusable-wrapper caller cannot: it publishes '<caller> / <inner job>').
    # FIRST, though: confirm the name never reports. Read the check-run history of
    # the default branch — GitHub-generated workflows publish checks that no file
    # in this repository mentions, and five such candidates were refuted this way
    # on 2026-09-20 (docs/audits/audit-ci-context-producibility-2026-09-20.adoc).
EOS
        fi ;;
      PR-UNPRODUCIBLE)
        unsatisfiable=$((unsatisfiable+1))
        local owners wf
        owners=""
        for wf in "$ROOT"/.github/workflows/*.yml "$ROOT"/.github/workflows/*.yaml; do
          [ -f "$wf" ] || continue
          runs_on_pr "$wf" && continue
          publishable_names_from "$wf" 2>/dev/null | awk -v c="$ctx" '
            { if ($0 == c) f=1
              n=$0; gsub(/\*/,".*",n)
              if (n ~ /\*/ && n != ".*" && c ~ ("^" n "$")) f=1 }
            END { exit(f?0:1) }' || continue
          owners="${owners}$(basename "$wf") [$(events_of "$wf" | paste -sd, -)] "
        done
        owners="${owners% }"   # the loop separates with a trailing space
        if [ "$STRICT" = 1 ]; then
          err "required context '$ctx' ($src) has no publisher reliably available before merge (${owners:-see the publishable list}) — a pull request can wait indefinitely, and a ruleset bypass discards every other required check too"
        else
          warn "required context '$ctx' ($src) has no publisher reliably available before merge (${owners:-see the publishable list}) — unsatisfiable for a merge rule; pull requests can wait indefinitely"
        fi
        if [ "$PRINT_COMMANDS" = 1 ]; then
          cat <<EOS
    # Remediation — pick ONE:
    #   a) give the publisher an unfiltered pre-merge pull_request trigger, if running it on
    #      PRs is wanted (check first that it does not duplicate an existing
    #      PR-time run: on 2026-10-24 hypatia-scan.yml omits pull_request
    #      precisely because fork-governance.yml already scans on PRs), or
    #   b) require the context the PR-time publisher actually emits
    #      (see the 'on pull_request' list above), or
    #   c) drop the requirement if the check only makes sense post-merge.
EOS
        fi ;;
      app-owned)   info "app-owned ($src): $ctx" ;;
      *)           info "$verdict ($src): $ctx" ;;
    esac
  done <"$required"

  # Count rule findings before serializing the total into the JSON report.
  local n_rule n_verified
  n_rule="$(awk -F'\t' '$3=="UNSATISFIED-RULE"' "$ROWS" 2>/dev/null | wc -l | tr -d ' ')"
  case "$n_rule" in ''|*[!0-9]*) n_rule=0 ;; esac
  # A rule that is demonstrably fed is reported, not hidden. Silence would make
  # the audit unable to answer "was this rule considered at all?" — the same
  # question that goes unanswered when a check quietly never runs.
  n_verified="$(awk -F'\t' '$3=="VERIFIED-RULE"' "$ROWS" 2>/dev/null | wc -l | tr -d ' ')"
  case "$n_verified" in ''|*[!0-9]*) n_verified=0 ;; esac
  unsatisfiable=$((unsatisfiable + n_rule))
  if [ -n "$JSON_OUT" ]; then
    jq -Rs --arg repo "${GITHUB_REPOSITORY:-$ROOT}" --argjson n "$unsatisfiable" \
       --argjson inspected "$inspected" --rawfile _ /dev/null '
      {repository: $repo, inspected: ($inspected == 1), unsatisfiable: $n,
       results: (split("\n") | map(select(length > 0) | split("\t")
                 | {context: .[0], app_id: (.[1]|tonumber), verdict: .[2]}))}' "$ROWS" >"$JSON_OUT" 2>/dev/null || true
    info "json report written to $JSON_OUT"
  fi
  # Data-rule findings are appended to ROWS directly, so they never pass through
  # the per-context case above. Without counting them here, a strict run whose
  # ONLY finding was a data-dependent rule returned 0 — the gate would print the
  # reason a pull request cannot merge and then declare success, which is the
  # defect this script exists to catch, committed by the script itself.
  if [ "$n_verified" -gt 0 ]; then
    while IFS=$'\t' read -r r _ _ ev; do
      [ -n "$r" ] || continue
      info "satisfied $r — $ev"
    done <<EOF
$(awk -F'\t' '$3=="VERIFIED-RULE"' "$ROWS" 2>/dev/null)
EOF
  fi
  if [ "$n_rule" -gt 0 ]; then
    while IFS= read -r r; do
      [ -n "$r" ] || continue
      # `$r` is "rule:<type> in ruleset <id>"; the repair depends on the type,
      # and so does the sentence. All three branches are findings.
      local rtype producer msg
      rtype="$(printf '%s' "$r" | sed 's/^rule:\([^ ]*\) .*/\1/')"
      producer="$(data_rule_producer "$rtype")"
      if [ "$rtype" = code_quality ]; then
        msg="required $r needs Code Quality enabled for this repository — a repository setting, and no file in the tree can supply it; every pull request waits for a result that cannot exist"
      elif [ -n "$producer" ]; then
        msg="required $r has an uploader in the tree ($producer), but no successful upload run by this repository was found — Code Quality may be disabled, the workflow may not yet be registered on the default branch, or no run has succeeded recently; every pull request waits for data that has not arrived"
      else
        msg="required $r needs data this repository never uploads — every pull request waits for a result that cannot exist; upload the data, or remove the rule"
      fi
      if [ "$STRICT" = 1 ]; then
        err "$msg"
      else
        warn "$msg"
      fi
    done <<EOF
$(awk -F'\t' '$3=="UNSATISFIED-RULE" {print $1}' "$ROWS" 2>/dev/null)
EOF
  fi

  rm -f "$pubb" "$pubb_pr" "$required" "$ROWS"
  [ "$inspected" = 1 ] || return 1
  [ "$unsatisfiable" -gt 0 ] && [ "$STRICT" = 1 ] && return 1
  return 0
}

self_test() {
  local work pass=0 fail=0
  work="$(mktemp -d)"
  mkdir -p "$work/repo/.github/workflows" "$work/cache"
  cat >"$work/repo/.github/workflows/hypatia-scan.yml" <<'YML'
name: Hypatia Security Scan
on: [pull_request]
jobs:
  hypatia:
    uses: metadatastician/standards/.github/workflows/hypatia-scan-reusable.yml@cafebabe
    secrets: inherit
YML
  cat >"$work/repo/.github/workflows/other.yml" <<'YML'
name: Other
on: [pull_request]
jobs:
  lake-build:
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  analyze:
    strategy:
      matrix:
        language: [actions, python]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  cat >"$work/cache/metadatastician_standards_.github_workflows_hypatia-scan-reusable.yml_cafebabe" <<'YML'
name: Hypatia Reusable Scan
on: [workflow_call]
jobs:
  scan:
    name: Hypatia Neurosymbolic Analysis
    runs-on: ubuntu-latest
YML
  check_says() { # label contexts-json expected-text — exit code alone cannot
                 # tell PR-UNPRODUCIBLE from UNSATISFIABLE: both exit 0 advisory
                 # and both exit 1 strict, so a classification regression would
                 # pass every other case in this file.
    local label="$1" file="$2" want="$3" out
    out="$(REUSABLE_CACHE_DIR="$work/cache" REQUIRED_CONTEXTS_JSON="$file" \
             REQUIRED_CONTEXTS_STRICT=0 GITHUB_REPOSITORY=example/repo \
             bash "$0" "$work/repo" --no-network 2>&1)"
    if printf '%s' "$out" | grep -qF "$want"; then pass=$((pass+1)); say "PASS $label"
    else fail=$((fail+1)); say "FAIL $label — output does not mention: $want"; say "$out" | tail -4; fi
  }

  check() { # label expected-exit contexts-json strict [expected-verdict]
    local label="$1" want="$2" file="$3" strict="${4:-0}" verdict="${5:-}" out status
    out="$(REUSABLE_CACHE_DIR="$work/cache" REQUIRED_CONTEXTS_JSON="$file" \
             REQUIRED_CONTEXTS_STRICT="$strict" GITHUB_REPOSITORY=example/repo \
             bash "$0" "$work/repo" --no-network --json "$work/report.json" 2>&1)"; status=$?
    if [ "$status" != "$want" ]; then
      fail=$((fail+1)); say "FAIL $label — expected exit $want, got $status"; say "$out" | head -6
    elif ! jq -e '.inspected == true' "$work/report.json" >/dev/null 2>&1; then
      fail=$((fail+1)); say "FAIL $label — expected inspected:true"
    elif [ -n "$verdict" ] && ! jq -e --arg verdict "$verdict" \
      '(.results | length) > 0 and all(.results[]; .verdict == $verdict)' "$work/report.json" >/dev/null 2>&1; then
      fail=$((fail+1)); say "FAIL $label — expected verdict $verdict"; cat "$work/report.json"
    else pass=$((pass+1)); say "PASS $label"; fi
  }
  printf '[{"context":"hypatia / Hypatia Neurosymbolic Analysis","app_id":15368,"source":"ruleset"},{"context":"lake-build","app_id":15368,"source":"ruleset"},{"context":"analyze (actions, python)","app_id":15368,"source":"ruleset"},{"context":"CodeRabbit","app_id":9999,"source":"ruleset"}]' >"$work/ok.json"
  printf '[{"context":"Hypatia Neurosymbolic Analysis","app_id":15368,"source":"ruleset"}]' >"$work/bare.json"
  printf '[{"context":"Retired Check","app_id":0,"source":"ruleset"}]' >"$work/phantom.json"
  printf '[{"context":"lake","app_id":15368,"source":"ruleset"}]' >"$work/substring.json"
  check "publishes-what-is-required" 0 "$work/ok.json"
  check "bare-reusable-name-is-unsatisfiable-advisory" 0 "$work/bare.json" 0
  check "bare-reusable-name-is-unsatisfiable-strict" 1 "$work/bare.json" 1
  check "unknown-check-is-unsatisfiable-strict" 1 "$work/phantom.json" 1
  check "prefix-of-a-real-name-is-not-a-match" 1 "$work/substring.json" 1
  printf '[]' >"$work/empty.json"
  check "inspected-empty-required-set-is-a-pass" 0 "$work/empty.json" 1

  # --- the name exists, but nothing that publishes it runs on a pull request --
  #
  # This is the 2026-10-24 shape in hyperpolymath/standards: a required context
  # whose only publisher is a push/schedule workflow. It is NOT the same defect
  # as an unproducible name and must not share its verdict or its repair — the
  # name is right, the trigger is missing.
  cat >"$work/repo/.github/workflows/nightly.yml" <<'YML'
name: Nightly
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
  workflow_dispatch:
jobs:
  audit:
    name: Nightly Audit
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  printf '[{"context":"Nightly Audit","app_id":15368,"source":"ruleset"}]' >"$work/nightly.json"
  check "publishable-only-off-pull_request-advisory" 0 "$work/nightly.json" 0 PR-UNPRODUCIBLE
  check "publishable-only-off-pull_request-strict" 1 "$work/nightly.json" 1 PR-UNPRODUCIBLE

  check_says "classified PR-UNPRODUCIBLE, not UNSATISFIABLE" "$work/nightly.json" \
    "has no publisher reliably available before merge"

  pr_trigger_check() { # label expected-verdict trigger-yaml
    local want=0
    [ "$2" = producible ] || want=1
    printf '%s\n' "$3" >"$work/repo/.github/workflows/pr-audit.yml"
    cat >>"$work/repo/.github/workflows/pr-audit.yml" <<'YML'
jobs:
  audit:
    name: Nightly Audit
    runs-on: ubuntu-latest
YML
    check "$1" "$want" "$work/nightly.json" 1 "$2"
  }
  pr_trigger_check closed-only-inline PR-UNPRODUCIBLE 'on:
  pull_request:
    types: [closed]'
  pr_trigger_check closed-only-block PR-UNPRODUCIBLE 'on:
  pull_request:
    types:
      - closed'
  pr_trigger_check closed-only-flow-config PR-UNPRODUCIBLE 'on:
  pull_request: {types: [closed]}'
  pr_trigger_check pre-merge-inline producible 'on:
  pull_request:
    types: [opened, synchronize, closed]'
  pr_trigger_check pre-merge-block producible 'on:
  pull_request:
    types:
      - closed
      - opened'
  pr_trigger_check paths-filtered PR-UNPRODUCIBLE 'on:
  pull_request:
    paths: ["src/**"]'
  pr_trigger_check paths-ignore-filtered PR-UNPRODUCIBLE 'on:
  pull_request:
    paths-ignore:
      - "docs/**"'
  pr_trigger_check paths-flow-config PR-UNPRODUCIBLE 'on:
  pull_request: {paths: ["src/**"], types: [opened]}'
  pr_trigger_check push-filter-does-not-restrict-pr producible 'on:
  push:
    paths: ["src/**"]
  pull_request:'
  pr_trigger_check pr-filter-does-not-restrict-target producible 'on:
  pull_request:
    types: [closed]
    paths: ["src/**"]
  pull_request_target:'
  pr_trigger_check commented-on-header producible 'on: # event configuration follows
  pull_request:'
  pr_trigger_check commented-closed-trigger PR-UNPRODUCIBLE 'on: # event configuration follows
  pull_request:
    types: [closed]'
  pr_trigger_check unrestricted-push-scalar producible 'on: push'
  pr_trigger_check unrestricted-push-quoted-scalar producible 'on: "push"'
  pr_trigger_check unrestricted-push-list producible 'on: [push, workflow_dispatch]'
  pr_trigger_check unrestricted-push-block producible 'on:
  push:'
  pr_trigger_check unrestricted-push-fallback producible 'on:
  pull_request:
    types: [closed]
  push:'
  pr_trigger_check restricted-push-inline PR-UNPRODUCIBLE 'on:
  push:
    branches: [main]'
  pr_trigger_check restricted-push-block PR-UNPRODUCIBLE 'on:
  push:
    branches:
      - main'
  pr_trigger_check restricted-push-flow PR-UNPRODUCIBLE 'on:
  push: {branches: [main]}'
  pr_trigger_check restricted-push-ignore PR-UNPRODUCIBLE 'on:
  push:
    branches-ignore: ["feature/**"]'
  pr_trigger_check filtered-push PR-UNPRODUCIBLE 'on:
  push:
    paths: ["src/**"]'

  # The same name, once something publishes it on pull_request — including the
  # inline `on: [...]` spelling and pull_request_target, so a parser that only
  # understands one form cannot pass this by accident.
  cat >"$work/repo/.github/workflows/pr-audit.yml" <<'YML'
name: PR Audit
on: [pull_request_target]
jobs:
  audit:
    name: Nightly Audit
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  check "same-name-on-a-pr-workflow-is-producible" 0 "$work/nightly.json" 1 producible

  # `types: [closed]` fires AFTER the merge, so it cannot gate one — the event
  # alone is not enough, which is easy to regress.
  cat >"$work/repo/.github/workflows/after-merge.yml" <<'YML'
name: After merge
on:
  pull_request:
    types: [closed]
jobs:
  audit:
    name: Post Merge Audit
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  printf '[{"context":"Post Merge Audit","app_id":15368,"source":"ruleset"}]' >"$work/postmerge.json"
  check "pull_request types:[closed] does not gate a merge" 1 "$work/postmerge.json" 1

  # Resolve all supported local forms and preserve both caller names. The
  # missing inner name must remain unsatisfiable, rather than caller / *.
  cat >"$work/repo/.github/workflows/local-reusable.yml" <<'YML'
on: workflow_call
jobs:
  inner:
    name: Local Inner
    runs-on: ubuntu-latest
YML
  printf '[{"context":"local / Local Inner"},{"context":"Local Caller / Local Inner"}]' >"$work/local.json"
  printf '[{"context":"local / Missing Inner"}]' >"$work/missing-inner.json"
  local ref
  for ref in './.github/workflows/local-reusable.yml' '.github/workflows/local-reusable.yml' '$/.github/workflows/local-reusable.yml'; do
    cat >"$work/repo/.github/workflows/local-caller.yml" <<YML
on: pull_request
jobs:
  local:
    name: Local Caller
    uses: $ref
YML
    check "local-reference-$ref" 0 "$work/local.json" 1 producible
    check "local-reference-no-wildcard-$ref" 1 "$work/missing-inner.json" 1 UNSATISFIABLE
  done

  # --- merge queue (--merge-queue / REQUIRED_CONTEXTS_MERGE_QUEUE=1) ----------
  #
  # A context a pull request can satisfy must also report on merge_group, and its
  # job must not be skippable there. Each fixture holds ONE variable, and every
  # negative has a positive twin so a check that never looks cannot pass both.
  mq_wf() { # file name on-yaml job-extra-yaml
    printf 'name: %s\non: %s\njobs:\n  j:\n    name: %s\n%s    runs-on: ubuntu-latest\n    steps: [{run: "true"}]\n' \
      "$1" "$3" "$2" "${4:-}" >"$work/repo/.github/workflows/$1.yml"
    printf '[{"context":"%s","app_id":15368,"source":"ruleset"}]' "$2" >"$work/$1.json"
  }
  mq() { # label expected-exit workflow-basename expected-verdict
    REQUIRED_CONTEXTS_MERGE_QUEUE=1 check "$1" "$2" "$work/$3.json" 1 "$4"
  }
  mq_wf mq-ok          'MQ OK'      '[pull_request, merge_group]'
  mq_wf mq-none        'MQ None'    '[pull_request]'
  mq_wf mq-skip        'MQ Skip'    '[pull_request, merge_group]' "    if: github.event_name == 'pull_request'
"
  mq_wf mq-alt         'MQ Alt'     '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || github.event_name == 'merge_group'
"
  mq_wf mq-neq         'MQ Neq'     '[pull_request, merge_group]' "    if: github.event_name != 'schedule'
"
  mq_wf mq-hash        'MQ Hash'    '[pull_request, merge_group]' "    if: hashFiles('Cargo.toml') != ''
"
  mq_wf mq-draft       'MQ Draft'   '[pull_request, merge_group]' "    if: github.event.pull_request.draft == false
"
  mq_wf mq-block       'MQ Block'   '[pull_request, merge_group]' "    if: >-
      github.event_name ==
      'pull_request'
"
  mq_wf mq-destroyed   'MQ Destroyed' '
  pull_request:
  merge_group:
    types: [destroyed]'
  mq_wf mq-checks      'MQ Checks'  '
  pull_request:
  merge_group:
    types: [checks_requested]'
  mq_wf mq-types-block 'MQ Block Types' '
  pull_request:
  merge_group:
    types:
      - destroyed
      - checks_requested'
  mq_wf mq-scalar-none 'MQ Scalar'  'pull_request'

  mq "a PR workflow that runs on merge_group is queue-ready"                   0 mq-ok          producible
  mq "NEGATIVE: no merge_group trigger stalls the queue"                       1 mq-none        MQ-UNPRODUCIBLE
  mq "NEGATIVE: scalar on: pull_request has no merge_group either"             1 mq-scalar-none MQ-UNPRODUCIBLE
  mq "NEGATIVE: if: event_name == pull_request is skipped on merge_group"      1 mq-skip        MQ-SKIPPED
  mq "positive twin: the same if with a merge_group alternative passes"        0 mq-alt         producible
  mq "positive twin: event_name != <other> is true on merge_group"             0 mq-neq         producible
  mq "positive twin: an if that never mentions the event passes"               0 mq-hash        producible
  mq "NEGATIVE: if: event.pull_request.draft == false is null on merge_group"  1 mq-draft       MQ-SKIPPED
  mq "NEGATIVE: a block-scalar if: is read across its lines"                   1 mq-block       MQ-SKIPPED
  mq "NEGATIVE: merge_group types without checks_requested never fires"        1 mq-destroyed   MQ-UNPRODUCIBLE
  mq "positive twin: merge_group types including checks_requested fires"       0 mq-checks      producible
  mq "positive twin: block-list types including checks_requested fires"        0 mq-types-block producible

  # Opt-in: without the flag the verdict and exit code are exactly what they were.
  check "merge-queue check is OFF by default (no merge_group still producible)" 0 "$work/mq-none.json" 1 producible
  check "merge-queue check is OFF by default (skipping if still producible)"    0 "$work/mq-skip.json" 1 producible

  # The if: can sit in the reusable, not in the caller. Local reusable, one job
  # that skips and one that does not.
  cat >"$work/repo/.github/workflows/mq-inner.yml" <<'YML'
on: workflow_call
jobs:
  skipped:
    name: Inner Skipped
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-latest
  clean:
    name: Inner Clean
    runs-on: ubuntu-latest
YML
  cat >"$work/repo/.github/workflows/mq-caller.yml" <<'YML'
on: [pull_request, merge_group]
jobs:
  callee:
    uses: ./.github/workflows/mq-inner.yml
YML
  printf '[{"context":"callee / Inner Skipped","app_id":15368,"source":"ruleset"}]' >"$work/mq-inner-skip.json"
  printf '[{"context":"callee / Inner Clean","app_id":15368,"source":"ruleset"}]'   >"$work/mq-inner-clean.json"
  mq "NEGATIVE: the skipping if: is in the called reusable"                    1 mq-inner-skip  MQ-SKIPPED
  mq "positive twin: a clean job in the same reusable passes"                  0 mq-inner-clean producible

  # Two publishers of one name: the context is queue-ready if ANY pull-request
  # publisher is. One that stalls must not condemn a name another one reports.
  mq_wf mq-dup-a 'MQ Dup' '[pull_request, merge_group]'
  mq_wf mq-dup-b 'MQ Dup' '[pull_request]'
  mq "a name with one queue-ready publisher and one that is not passes"        0 mq-dup-a       producible
  rm -f "$work/repo/.github/workflows/mq-dup-a.yml"
  mq "NEGATIVE: with the queue-ready publisher gone the same name fails"       1 mq-dup-b       MQ-UNPRODUCIBLE

  # Codex review of #1833: an `if:` that EXCLUDES merge_group mentions the word but
  # is the skip itself, and a queue publisher may be its own workflow.
  mq_wf mq-negmg    'MQ NegMG'    '[pull_request, merge_group]' "    if: github.event_name != 'merge_group'
"
  mq_wf mq-negparen 'MQ NegParen' '[pull_request, merge_group]' "    if: \${{ !(github.event_name == 'merge_group') }}
"
  mq "NEGATIVE: if: event_name != 'merge_group' is skipped on the queue"       1 mq-negmg       MQ-SKIPPED
  mq "NEGATIVE: if: !(event_name == 'merge_group') is skipped on the queue"    1 mq-negparen    MQ-SKIPPED
  mq_wf mq-split-pr 'MQ Split' '[pull_request]'
  mq_wf mq-split-mg 'MQ Split' '[merge_group]'
  mq "a queue publisher in its own workflow satisfies a PR-only publisher"     0 mq-split-pr    producible
  rm -f "$work/repo/.github/workflows/mq-split-mg.yml"
  mq "NEGATIVE: with the separate queue publisher gone the same name fails"    1 mq-split-pr    MQ-UNPRODUCIBLE

  # Codex review (round 2): the exclusion rule was applied anywhere in the expression,
  # so a job that an affirmative merge_group alternative keeps running was flagged.
  # The if: is now evaluated for event_name == merge_group.
  mq_wf mq-mixed 'MQ Mixed' '[pull_request, merge_group]' "    if: (github.event_name != 'merge_group' && !github.event.pull_request.draft) || github.event_name == 'merge_group'
"
  mq_wf mq-mixed-skip 'MQ Mixed Skip' '[pull_request, merge_group]' "    if: (github.event_name != 'merge_group' && !github.event.pull_request.draft) || github.event_name == 'pull_request'
"
  mq_wf mq-unparsed-skip 'MQ Unparsed Skip' '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' && github.run_number >= 3
"
  mq_wf mq-unparsed-alt 'MQ Unparsed Alt' '[pull_request, merge_group]' "    if: github.run_number >= 3 || github.event_name == 'merge_group'
"
  mq "positive twin: an exclusion beside an affirmative merge_group alternative runs"  0 mq-mixed         producible
  mq "NEGATIVE: the same exclusion with no merge_group alternative is skipped"         1 mq-mixed-skip    MQ-SKIPPED
  mq "NEGATIVE: a relational if: with an event gate and no alternative is skipped"    1 mq-unparsed-skip MQ-SKIPPED
  mq "positive twin: a relational if: with a merge_group alternative runs"            0 mq-unparsed-alt  producible

  # Codex review (round 3): unknown values (functions, inputs, needs) stay unknown
  # through negation. `!cancelled()` is not a skip; only a definite false is.
  mq_wf mq-notcancelled 'MQ NotCancelled' '[pull_request, merge_group]' "    if: \${{ !cancelled() }}
"
  mq_wf mq-notcancelled-skip 'MQ NotCancelled Skip' '[pull_request, merge_group]' "    if: \${{ !cancelled() && github.event_name == 'pull_request' }}
"
  mq_wf mq-unk-or 'MQ Unknown Or' '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || !cancelled()
"
  mq "positive twin: if: !cancelled() is unknown, not a skip"                          0 mq-notcancelled      producible
  mq "NEGATIVE: !cancelled() AND a definite pull_request gate is skipped"              1 mq-notcancelled-skip MQ-SKIPPED
  mq "positive twin: a pull_request gate OR an unknown stays possibly true"            0 mq-unk-or            producible

  # Found by the differential property test (scripts/tests/mg-if-eval-property-test.sh)
  # against the evaluator as committed in 7b31ac6; each was a fail-open there.
  mq_wf mq-nullneg   'MQ NullNeg'   '[pull_request, merge_group]' "    if: !(github.event_name != null)
"
  mq_wf mq-nullfalse 'MQ NullFalse' '[pull_request, merge_group]' "    if: null && github.run_number <= 10
"
  mq_wf mq-relhead   'MQ RelHead'   '[pull_request, merge_group]' "    if: github.event_name == 'merge_group' && github.head_ref && github.run_number > 10
"
  mq_wf mq-stray     'MQ Stray'     '[pull_request, merge_group]' "    if: github.event_name == 'merge_group' @
"
  mq_wf mq-notbind   'MQ NotBind'   '[pull_request, merge_group]' "    if: !github.event_name == 'x'
"
  mq "NEGATIVE: a negated comparison with the literal null is a skip"                  1 mq-nullneg   MQ-SKIPPED
  mq "NEGATIVE: the literal null is false, so null && x is a skip"                     1 mq-nullfalse MQ-SKIPPED
  mq "NEGATIVE: a null-like head_ref beside a relational is a skip, not a fall-through" 1 mq-relhead  MQ-SKIPPED
  mq "NEGATIVE: an expression with an unreadable token cannot be shown to run"         1 mq-stray     MQ-SKIPPED
  mq "NEGATIVE: ! binds tighter than ==, so !a == b is outside the model and a skip"   1 mq-notbind   MQ-SKIPPED

  # Codex review (round 4): a quoted YAML scalar must be decoded before it is
  # evaluated, and a numeric literal has a truth value (0 is false).
  mq_wf mq-yaml-sq     'MQ YamlSq'    '[pull_request, merge_group]' "    if: 'github.event_name == ''pull_request'''
"
  mq_wf mq-yaml-sq-alt 'MQ YamlSqAlt' '[pull_request, merge_group]' "    if: 'github.event_name == ''pull_request'' || github.event_name == ''merge_group'''
"
  mq_wf mq-yaml-dq     'MQ YamlDq'    '[pull_request, merge_group]' "    if: \"github.event_name == 'pull_request'\"
"
  mq_wf mq-num0        'MQ Num0'      '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || 0
"
  mq_wf mq-num1        'MQ Num1'      '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || 1
"
  mq "NEGATIVE: a single-quoted YAML if: is decoded, then skipped"                    1 mq-yaml-sq     MQ-SKIPPED
  mq "positive twin: the same quoted if: with a merge_group alternative runs"         0 mq-yaml-sq-alt producible
  mq "NEGATIVE: a double-quoted YAML if: is decoded, then skipped"                    1 mq-yaml-dq     MQ-SKIPPED
  mq "NEGATIVE: event_name gate OR a falsy 0 is a skip"                               1 mq-num0        MQ-SKIPPED
  mq "positive twin: event_name gate OR a truthy 1 runs"                              0 mq-num1        producible

  # Codex review (round 5): whitespace inside a string literal is preserved, and two
  # known values of different types compare by GitHub's coercion, not as text.
  mq_wf mq-spaces     'MQ Spaces'     '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || 'a  b' == 'a b'
"
  mq_wf mq-spaces-eq  'MQ SpacesEq'   '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || 'a  b' == 'a  b'
"
  mq_wf mq-fneq       'MQ FalseNeq'   '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || false != ''
"
  mq_wf mq-feq        'MQ FalseEq'    '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' || false == ''
"
  mq "NEGATIVE: whitespace inside a literal is kept, so 'a  b' == 'a b' is false"      1 mq-spaces    MQ-SKIPPED
  mq "positive twin: the same literal compared with itself is true"                    0 mq-spaces-eq producible
  mq "NEGATIVE: false != '' is false (both coerce to 0), so the job is skipped"        1 mq-fneq      MQ-SKIPPED
  mq "positive twin: false == '' is true (both coerce to 0)"                           0 mq-feq       producible

  # Codex review (round 6): a hash is content inside a block scalar and inside a
  # quoted scalar; only a plain scalar, or what follows a closing quote, has comments.
  mq_wf mq-blk-hash   'MQ BlkHash'    '[pull_request, merge_group]' "    if: >-
      github.event_name == 'merge_group' || contains(github.ref, ' # ')
"
  mq_wf mq-blk-quote  'MQ BlkQuote'   '[pull_request, merge_group]' "    if: >-
      'a' == 'b'
"
  mq_wf mq-q-hash     'MQ QuotedHash' '[pull_request, merge_group]' "    if: 'github.event_name == ''merge_group'' || contains(github.ref, '' # '')'
"
  mq_wf mq-q-comment  'MQ QuotedNote' '[pull_request, merge_group]' "    if: 'github.event_name == ''pull_request''' # a trailing YAML comment
"
  mq_wf mq-plain-note 'MQ PlainNote'  '[pull_request, merge_group]' "    if: github.event_name == 'pull_request' #note without a space after the hash
"
  mq "positive: a hash inside a block scalar is content, so the merge_group alternative is seen" 0 mq-blk-hash producible
  mq "NEGATIVE: a block scalar that merely looks quoted is not decoded as a YAML scalar"          1 mq-blk-quote  MQ-SKIPPED
  mq "positive: a hash inside a quoted scalar is content"                                       0 mq-q-hash     producible
  mq "NEGATIVE: a comment after a closing quote is dropped, the condition is still evaluated"   1 mq-q-comment  MQ-SKIPPED
  mq "NEGATIVE: a plain-scalar comment needs no space after the hash"                            1 mq-plain-note MQ-SKIPPED

  # Codex review (round 7): a double-quoted YAML scalar is decoded left to right, and
  # an escape that is not modelled (a unicode escape, a newline escape ...) cannot be
  # shown to leave the condition unchanged, so it fails closed. The backslash is built
  # at run time so that no layer between here and the fixture file can rewrite it.
  local bs; bs="$(printf '\\')"
  mq_wf mq-dq-uni     'MQ DqUnicode'  '[pull_request, merge_group]' "    if: \"github.event_name == 'pull_request' || '${bs}u0061' != 'a'\"
"
  mq_wf mq-dq-uni-alt 'MQ DqUniAlt'   '[pull_request, merge_group]' "    if: \"github.event_name == 'merge_group' || '${bs}u0061' != 'a'\"
"
  mq_wf mq-dq-bs      'MQ DqBackslash' '[pull_request, merge_group]' "    if: \"github.event_name == 'merge_group' || 'a${bs}${bs}b' != 'x'\"
"
  mq_wf mq-dq-bs-skip 'MQ DqBsSkip'   '[pull_request, merge_group]' "    if: \"github.event_name == 'pull_request' || 'a${bs}${bs}b' == 'a${bs}${bs}b' && false\"
"
  mq "NEGATIVE: a double-quoted if: with a unicode escape cannot be shown to run"      1 mq-dq-uni      MQ-SKIPPED
  mq "NEGATIVE: the same, even with a merge_group alternative (not modelled, fails closed)" 1 mq-dq-uni-alt MQ-SKIPPED
  mq "positive: an escaped backslash inside a double-quoted scalar is decoded"         0 mq-dq-bs       producible
  mq "NEGATIVE: ... and a decoded condition that is false is still a skip"             1 mq-dq-bs-skip  MQ-SKIPPED

  # An app-owned context is the app's to publish; the queue check leaves it alone.
  printf '[{"context":"SonarCloud Code Analysis","app_id":12345,"source":"ruleset"}]' >"$work/mq-app.json"
  mq "an app-owned context is not judged by workflow triggers"                 0 mq-app         app-owned

  # Fail closed: if the rules cannot be read there is nothing to judge, and
  # "nothing found" must never read as "queue-ready". The flag must not weaken
  # the existing inspection-failure handling.
  mkdir -p "$work/bin-mq"
  printf '#!/usr/bin/env bash\nprintf %s\\\\n "{\\"message\\":\\"fixture inspection failure\\"}"\nexit 1\n' "'%s'" >"$work/bin-mq/gh"
  chmod +x "$work/bin-mq/gh"
  local mq_out mq_status
  mq_out="$(unset REQUIRED_CONTEXTS_JSON
    PATH="$work/bin-mq:$PATH" GITHUB_REPOSITORY=example/repo REQUIRED_CONTEXTS_STRICT=0 \
      bash "$0" "$work/repo" --no-network --merge-queue --json "$work/report-mq.json" 2>&1)"; mq_status=$?
  if [ "$mq_status" = 1 ] && jq -e '.inspected == false and .results == []' "$work/report-mq.json" >/dev/null 2>&1 && \
    grep -q 'not inspected' <<<"$mq_out"; then
    pass=$((pass+1)); say "PASS merge-queue: unreadable rules fail closed, not clean"
  else
    fail=$((fail+1)); say "FAIL merge-queue: unreadable rules fail closed, not clean"; say "$mq_out" | tail -3
  fi

  # An unavailable rules API must not turn into an empty successful report,
  # even when a report from an earlier run exists at the requested path.
  mkdir -p "$work/bin"
  cat >"$work/bin/gh" <<'SH'
#!/usr/bin/env bash
printf '{"message":"fixture inspection failure"}\n'
exit 1
SH
  chmod +x "$work/bin/gh"
  local inspection_status inspection_out
  inspection_out="$(unset REQUIRED_CONTEXTS_JSON
    PATH="$work/bin:$PATH" GITHUB_REPOSITORY=example/repo \
      bash "$0" "$work/repo" --no-network --json "$work/report.json" 2>&1)"; inspection_status=$?
  if [ "$inspection_status" = 1 ] && jq -e '.inspected == false and .results == []' "$work/report.json" >/dev/null && \
    grep -q 'not inspected' <<<"$inspection_out"; then
    pass=$((pass+1)); say "PASS inspection-failure-is-not-a-clean-report"
  else
    fail=$((fail+1)); say "FAIL inspection-failure-is-not-a-clean-report"
  fi
  rm -rf "$work"
  say ""
  say "self-test: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "$SELF_TEST" = 1 ]; then self_test; exit $?; fi
run_audit
