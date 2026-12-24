#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# apply-base-ruleset.sh -- converge each repository's `Base` ruleset
# (config/rulesets/base.json) as owner ruling O8 shapes it. Report-only unless
# --apply.
#
# WHY PER REPOSITORY
#   base.json is not an org ruleset (config/settings/properties/org-rulesets.json,
#   not_org_rulesets): its merge methods and its linear-history rule depend on each
#   repository's history (O8), and it carries bypass actors pending O-10.
#
# O8 (2026-12-15), as docs/settings/BASELINE-REVIEW.adoc section 4.1 states it
#   linear_history_ready = true   Base keeps `required_linear_history`;
#                                 allowed_merge_methods = canon (["squash"]).
#   linear_history_ready = false  Base drops `required_linear_history`;
#                                 allowed_merge_methods = canon + "merge" (D216: the
#                                 default branch already has local merge commits).
#                                 Rulesets aggregate, so leaving the rule in Base
#                                 would undo D216 even where the standalone
#                                 Require-Linear-History excludes the repository.
#   unknown                       HOLD. Nothing is read beyond what decides that,
#                                 and nothing is written.
#
# WHERE linear_history_ready COMES FROM
#   1. --class-map FILE: the map from `scripts/sync-class-properties.sh --emit-map`
#      ({"repos": {"owner/name": {"class", "linear_history_ready"?, ...}}}).
#   2. The live `linear_history_ready` custom property (organisations only; a user
#      account has no custom properties).
#   Both present and different: HOLD (CONFLICT). Neither: HOLD.
#
# WHAT AN UPDATE CHANGES, AND NOTHING ELSE
#   It PUTs the live ruleset minus the removals, never a reconstruction:
#   name, target, enforcement, conditions and bypass_actors go back verbatim, and
#   every rule goes back verbatim except
#     * `required_linear_history`, added or removed per O8;
#     * pull_request.parameters.allowed_merge_methods, set per O8.
#   An exactness guard refuses the write if anything else would change. Other canon
#   rules missing from the live Base (and parameter drift) are REPORTED as
#   `canon-gap`, never written: adding required_signatures, say, is a class
#   decision (collaborators who do not sign), not an O8 one.
#
# CREATE
#   A repository with no repo-level `Base` would get the O8-shaped canon by POST.
#   base.json carries bypass actors and O-10 is pending, so a create is REFUSED
#   (HOLD-BYPASS) unless --allow-canon-bypass is passed. A create is also held for
#   any class other than sole-mpl and palimpsest, because the canon carries
#   required_signatures and only those classes are ruled to sign.
#
# NEVER
#   adds a bypass actor to an existing ruleset, or edits one's bypass list; writes an
#   org-inherited ruleset; re-enables a disabled ruleset; deletes a ruleset (no
#   delete-then-create, ever); reads or writes 007, a fork, a third-party or
#   out-of-scope repository; writes under a report-only class (shared-joshua);
#   applies gate-change-approved; touches licence files.
#
# HOW IT WRITES (--apply)
#   backup the live body -> re-read and refuse if any writable field moved ->
#   ?dry-run=true -> the write -> independent read-back of the O8 aspects and the
#   bypass list. The repository endpoint's handling of dry-run is UNMEASURED: if it
#   ignores the flag, a dry-run PUT writes the same body early (harmless), and a
#   dry-run POST would create -- so after a dry-run POST the list is re-read and an
#   existing Base is verified instead of POSTing a second one.
#
# KILL SWITCH
#   config/settings/APPLY-KILL present, or SETTINGS_APPLY_KILL=1: --apply is refused
#   (a KILLED row, exit 0); the report still runs.
#
# USAGE
#   scripts/apply-base-ruleset.sh --repos FILE [--class-map FILE] [--apply]
#        [--allow-canon-bypass] [--backup-dir DIR] [--canon FILE]
#   FILE: one owner/name per line; # comments allowed.
#
# OUTPUT  TSV: repo <TAB> state <TAB> lhr <TAB> detail
#   CONVERGED  WOULD-UPDATE  WOULD-CREATE  UPDATED  CREATED
#   HOLD (lhr unknown or conflicting; report-only class; create held)
#   HOLD-BYPASS (create refused: canon bypass actors, O-10)
#   SKIP (007, fork, third-party, out-of-scope)  ARCHIVED  DISABLED
#   ORG-INHERITED  AMBIGUOUS  REFUSED  PLAN-EXCLUDED  UNKNOWN
#   FAIL  WROTE-UNVERIFIED  KILLED
#
# EXIT  0 report printed / every write read back; 1 a write or read failed;
#       2 refused (bad arguments or canon).
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GH="${GH:-gh}"
CANON="$REPO_ROOT/config/rulesets/base.json"
ORG_RULESETS="$REPO_ROOT/config/settings/properties/org-rulesets.json"
KILL_FILE="$REPO_ROOT/config/settings/APPLY-KILL"
APPLY=0
ALLOW_BYPASS=0
REPOS_FILE=""
MAP=""
BACKUP_DIR="./ruleset-backups"

die() { printf 'FATAL: %s\n' "$*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --apply)              APPLY=1 ;;
    --allow-canon-bypass) ALLOW_BYPASS=1 ;;
    --repos)              REPOS_FILE="${2:-}"; shift ;;
    --class-map)          MAP="${2:-}"; shift ;;
    --backup-dir)         BACKUP_DIR="${2:-}"; shift ;;
    --canon)              CANON="${2:-}"; shift ;;
    -h|--help)            sed -n '2,85p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)                    die "unknown argument: $1" ;;
  esac
  shift
done

command -v jq >/dev/null || die "jq is required"
[ -r "$CANON" ] || die "canon missing: $CANON"
jq -e '.name and (.rules | type == "array") and any(.rules[]; .type == "pull_request")' "$CANON" >/dev/null \
  || die "canon $CANON has no name or no pull_request rule"
BASE_NAME="$(jq -r .name "$CANON")"
[ -n "$REPOS_FILE" ] || die "--repos FILE is required"
[ -r "$REPOS_FILE" ] || die "repo list not readable: $REPOS_FILE"
if [ -n "$MAP" ]; then
  [ -r "$MAP" ] || die "class map not readable: $MAP"
  jq -e '.repos | type == "object"' "$MAP" >/dev/null 2>&1 || die "class map has no .repos object: $MAP"
fi
mapfile -t REPOS < <(grep -vE '^[[:space:]]*(#|$)' "$REPOS_FILE" | tr -d ' \t' | sort -u)
[ "${#REPOS[@]}" -gt 0 ] || die "no repositories in $REPOS_FILE"

# Report-only classes: from org-rulesets.json where present, else the value it carries.
REPORT_ONLY='["shared-joshua"]'
if [ -r "$ORG_RULESETS" ]; then
  REPORT_ONLY="$(jq -c '.report_only_classes // ["shared-joshua"]' "$ORG_RULESETS")"
fi
SIGNING_CLASSES='["sole-mpl","palimpsest"]'

KILLED=0
if [ "$APPLY" -eq 1 ] && { [ -e "$KILL_FILE" ] || [ "${SETTINGS_APPLY_KILL:-0}" = 1 ]; }; then
  KILLED=1; APPLY=0
fi

WORK="$(mktemp -d -t base-ruleset.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
STATUS=0

emit() { # repo state lhr detail
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "${3:--}" "${4:-}"
  case "$2" in FAIL|UNKNOWN|WROTE-UNVERIFIED|REFUSED|AMBIGUOUS) STATUS=1 ;; esac
}

# ── Pure body functions (jq) ──────────────────────────────────────────────
# The O8-shaped canon for one value of linear_history_ready.
desired_canon() { # lhr
  jq -c --argjson l "$1" '
    if $l then .
    else .rules |= map(select(.type != "required_linear_history"))
         | (.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods)
             |= ((. // []) + ["merge"] | unique)
    end' "$CANON"
}
# The live ruleset, minus read-only fields, with only the O8 aspects changed.
plan_update() { # live-file lhr desired-json
  jq -c --argjson l "$2" --argjson d "$3" '
    ($d.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods) as $mm
    | (first($d.rules[] | select(.type == "required_linear_history")) // null) as $rlh
    | {name, target, enforcement, conditions, bypass_actors, rules}
    | .rules |= map(select(.type != "required_linear_history"))
    | .rules |= map(if .type == "pull_request" then .parameters.allowed_merge_methods = $mm else . end)
    | if $l then .rules += [$rlh] else . end' "$1"
}
# Everything a PUT writes, with the O8 aspects masked out: must be equal live vs plan.
masked() {
  jq -S '{name, target, enforcement, conditions, bypass_actors,
          rules: [.rules[] | select(.type != "required_linear_history")
                  | if .type == "pull_request" then del(.parameters.allowed_merge_methods) else . end]
                 | sort_by(.type)}' "$1"
}
# The O8 aspects of a ruleset body: {linear, methods}.
o8_aspects() {
  jq -cS '{linear: any(.rules[]; .type == "required_linear_history"),
           methods: ([.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods // [] | .[]] | unique)}' "$1"
}
writable() { jq -S '{name, target, enforcement, conditions, bypass_actors, rules}' "$1"; }

# ── linear_history_ready ──────────────────────────────────────────────────
# Prints true|false|unknown|conflict:<map>/<live>. Returns 1 when the live read failed.
read_lhr() { # repo owner-type
  local repo=$1 otype=$2 m="" l=""
  if [ -n "$MAP" ]; then
    m="$(jq -r --arg r "$repo" '.repos[$r].linear_history_ready | if . == null then "" else tostring end' "$MAP")"
  fi
  if [ "$otype" = Organization ]; then
    if ! "$GH" api "repos/$repo/properties/values" > "$WORK/props" 2>"$WORK/err"; then
      return 1
    fi
    l="$(jq -r '[.[]? | select(.property_name == "linear_history_ready") | .value][0]
                | if . == null then "" else tostring end' "$WORK/props")"
  fi
  if [ -n "$m" ] && [ -n "$l" ] && [ "$m" != "$l" ]; then echo "conflict:map=$m/property=$l"
  elif [ -n "$m" ]; then echo "$m"
  elif [ -n "$l" ]; then echo "$l"
  else echo unknown
  fi
}

# Rulesets other than Base that still put required_linear_history in force (O8 not met
# by Base alone). Reported, not written.
linear_elsewhere() { # repo branch base-id
  "$GH" api "repos/$1/rules/branches/$2" 2>/dev/null \
    | jq -r --arg id "$3" '[.[]? | select(.type == "required_linear_history" and ((.ruleset_id|tostring) != $id))
                           | .ruleset_id | tostring] | unique | join(",")' 2>/dev/null
}

list_rulesets() { # repo -> $WORK/list
  "$GH" api "repos/$1/rulesets?includes_parents=true&per_page=100" --paginate > "$WORK/pages" 2>"$WORK/err" \
    && jq -s 'add // []' "$WORK/pages" > "$WORK/list" 2>/dev/null \
    && jq -e 'type == "array"' "$WORK/list" >/dev/null 2>&1
}

printf 'repo\tstate\tlhr\tdetail\n'
[ "$KILLED" -eq 1 ] && emit "-" KILLED - "kill switch set: --apply refused, report only"
mkdir -p "$BACKUP_DIR" 2>/dev/null || true

for repo in "${REPOS[@]}"; do
  name=${repo#*/}
  rm -f "$WORK/props"
  # 1. Never-touched names and classes, before any read.
  if [ "$name" = 007 ]; then emit "$repo" SKIP - "007: never read or written"; continue; fi
  cls=""
  [ -n "$MAP" ] && cls="$(jq -r --arg r "$repo" '.repos[$r].class // ""' "$MAP")"
  case "$cls" in third-party|out-of-scope) emit "$repo" SKIP - "class $cls"; continue ;; esac

  if ! "$GH" api "repos/$repo" > "$WORK/meta" 2>"$WORK/err"; then
    emit "$repo" UNKNOWN - "repos/$repo read failed: $(head -c 160 "$WORK/err" | tr '\n\t' '  ')"; continue
  fi
  if [ "$(jq -r .fork "$WORK/meta")" = true ]; then emit "$repo" SKIP - "fork: never touched"; continue; fi
  if [ "$(jq -r .archived "$WORK/meta")" = true ]; then emit "$repo" ARCHIVED - "archived; ruleset writes 403"; continue; fi
  otype="$(jq -r '.owner.type // ""' "$WORK/meta")"
  branch="$(jq -r '.default_branch // ""' "$WORK/meta")"

  # 2. O8 input.
  if ! lhr="$(read_lhr "$repo" "$otype")"; then
    emit "$repo" UNKNOWN - "custom property read failed: $(head -c 160 "$WORK/err" | tr '\n\t' '  ')"; continue
  fi
  # The class from the map and the live estate_class must agree: a stale map must
  # never lift a live restriction (report-only, out-of-scope). Disagreement holds.
  lcls=""
  [ "$otype" != Organization ] || \
    lcls="$(jq -r '[.[]? | select(.property_name == "estate_class") | .value][0] // ""' "$WORK/props" 2>/dev/null || true)"
  case "$lcls" in third-party|out-of-scope) emit "$repo" SKIP - "live class $lcls"; continue ;; esac
  if [ -n "$cls" ] && [ -n "$lcls" ] && [ "$cls" != "$lcls" ]; then
    emit "$repo" HOLD "$lhr" "class conflict: map=$cls, live estate_class=$lcls; nothing written"; continue
  fi
  [ -n "$cls" ] || cls="$lcls"
  case "$cls" in third-party|out-of-scope) emit "$repo" SKIP - "class $cls"; continue ;; esac
  case "$lhr" in
    true|false) ;;
    conflict:*) emit "$repo" HOLD "$lhr" "class map and live property disagree; nothing read further, nothing written"; continue ;;
    *)          emit "$repo" HOLD unknown "linear_history_ready unknown: O8 holds the repository"; continue ;;
  esac
  report_only=0
  jq -e --arg c "$cls" 'index($c) != null' <<<"$REPORT_ONLY" >/dev/null && report_only=1
  desired="$(desired_canon "$lhr")"
  printf '%s' "$desired" > "$WORK/desired"
  want="$(o8_aspects "$WORK/desired")"

  # 3. Find the repo-level Base.
  if ! list_rulesets "$repo"; then
    err="$(head -c 160 "$WORK/err" | tr '\n\t' '  ')"
    case "$err" in
      *"rate limit"*|*"abuse"*|*429*) emit "$repo" UNKNOWN "$lhr" "rulesets list throttled: $err" ;;
      *403*|*422*|*upgrade*)          emit "$repo" PLAN-EXCLUDED "$lhr" "rulesets endpoint refused: $err" ;;
      *)                              emit "$repo" UNKNOWN "$lhr" "rulesets list unreadable: $err" ;;
    esac
    continue
  fi
  if jq -e 'any(.[]; has("source_type") | not)' "$WORK/list" >/dev/null; then
    emit "$repo" REFUSED "$lhr" "a ruleset carries no source_type; failing closed"; continue
  fi
  mapfile -t ids < <(jq -r --arg n "$BASE_NAME" '.[] | select(.name == $n and .source_type == "Repository" and .target == "branch") | .id' "$WORK/list")
  org_named="$(jq -r --arg n "$BASE_NAME" '[.[] | select(.name == $n and .source_type != "Repository") | .id] | join(",")' "$WORK/list")"

  if [ "${#ids[@]}" -gt 1 ]; then
    emit "$repo" AMBIGUOUS "$lhr" "more than one repo-level '$BASE_NAME' ruleset: ${ids[*]}"; continue
  fi

  # 4a. No Base: create path.
  if [ "${#ids[@]}" -eq 0 ]; then
    if [ -n "$org_named" ]; then
      emit "$repo" ORG-INHERITED "$lhr" "only an org-level '$BASE_NAME' ($org_named); cure at the org, never per repo"; continue
    fi
    nbyp="$(jq '.bypass_actors | length' "$WORK/desired")"
    if [ "$nbyp" -gt 0 ] && [ "$ALLOW_BYPASS" -eq 0 ]; then
      emit "$repo" HOLD-BYPASS "$lhr" "no '$BASE_NAME'; canon carries $nbyp bypass actor(s) and O-10 is pending: create refused (--allow-canon-bypass)"; continue
    fi
    if [ "$report_only" -eq 1 ]; then emit "$repo" HOLD "$lhr" "no '$BASE_NAME'; class $cls is report-only"; continue; fi
    if ! jq -e --arg c "$cls" 'index($c) != null' <<<"$SIGNING_CLASSES" >/dev/null; then
      emit "$repo" HOLD "$lhr" "no '$BASE_NAME'; class '${cls:-unset}' is not ruled to sign, and the canon carries required_signatures"; continue
    fi
    if [ "$APPLY" -eq 0 ]; then emit "$repo" WOULD-CREATE "$lhr" "no '$BASE_NAME'; would POST canon shaped $want"; continue; fi
    if ! "$GH" api -X POST "repos/$repo/rulesets?dry-run=true" --input "$WORK/desired" > /dev/null 2>"$WORK/err"; then
      emit "$repo" FAIL "$lhr" "dry-run POST rejected: $(head -c 200 "$WORK/err" | tr '\n\t' '  ')"; continue
    fi
    # If the endpoint ignored dry-run, the ruleset now exists: verify it, never POST twice.
    list_rulesets "$repo" || { emit "$repo" UNKNOWN "$lhr" "re-list after dry-run failed; not POSTing"; continue; }
    new_id="$(jq -r --arg n "$BASE_NAME" '[.[] | select(.name == $n and .source_type == "Repository")][0].id // empty' "$WORK/list")"
    how="created"
    if [ -n "$new_id" ]; then
      how="created by the dry-run call (endpoint ignored dry-run)"
    elif ! "$GH" api -X POST "repos/$repo/rulesets" --input "$WORK/desired" > "$WORK/created" 2>"$WORK/err"; then
      emit "$repo" FAIL "$lhr" "POST failed: $(head -c 200 "$WORK/err" | tr '\n\t' '  ')"; continue
    else
      new_id="$(jq -r '.id // empty' "$WORK/created")"
    fi
    if [ -n "$new_id" ] && "$GH" api "repos/$repo/rulesets/$new_id" > "$WORK/after" 2>/dev/null \
       && [ "$(o8_aspects "$WORK/after")" = "$want" ] \
       && [ "$(jq -cS .bypass_actors "$WORK/after")" = "$(jq -cS .bypass_actors "$WORK/desired")" ]; then
      emit "$repo" CREATED "$lhr" "id=$new_id $how; read back $want"
    else
      emit "$repo" WROTE-UNVERIFIED "$lhr" "POSTed (id=${new_id:-?}); read-back did not show $want"
    fi
    continue
  fi

  # 4b. Base exists: update path.
  id=${ids[0]}
  if ! "$GH" api "repos/$repo/rulesets/$id" > "$WORK/live" 2>"$WORK/err" || ! jq -e '.rules' "$WORK/live" >/dev/null 2>&1; then
    emit "$repo" UNKNOWN "$lhr" "ruleset $id unreadable"; continue
  fi
  if ! jq -e 'has("bypass_actors")' "$WORK/live" >/dev/null; then
    emit "$repo" REFUSED "$lhr" "ruleset $id: bypass_actors not returned; a PUT would erase them"; continue
  fi
  have="$(o8_aspects "$WORK/live")"
  gap="$(jq -r --slurpfile d "$WORK/desired" '
      ([.rules[].type]) as $t
      | [$d[0].rules[] | select(.type != "required_linear_history") | .type | select(. as $x | $t | index($x) | not)]
      | join(",")' "$WORK/live")"
  note=""
  [ -n "$gap" ] && note="; canon-gap (reported, not written): $gap"
  nlb="$(jq '.bypass_actors | length' "$WORK/live")"
  note="$note; bypass_actors=$nlb kept verbatim"
  if [ "$lhr" = false ] && [ -n "$branch" ]; then
    else_ids="$(linear_elsewhere "$repo" "$branch" "$id")"
    [ -n "$else_ids" ] && note="$note; required_linear_history still in force from ruleset(s) $else_ids (not written here)"
  fi

  if [ "$(jq -r .enforcement "$WORK/live")" != active ]; then
    emit "$repo" DISABLED "$lhr" "ruleset $id is $(jq -r .enforcement "$WORK/live"); disabled is a decision, not drift$note"; continue
  fi
  if [ "$have" = "$want" ]; then emit "$repo" CONVERGED "$lhr" "ruleset $id $have$note"; continue; fi
  plan_update "$WORK/live" "$lhr" "$desired" > "$WORK/plan"
  if [ "$(masked "$WORK/live")" != "$(masked "$WORK/plan")" ] || [ "$(o8_aspects "$WORK/plan")" != "$want" ]; then
    emit "$repo" REFUSED "$lhr" "ruleset $id: exactness guard"; continue
  fi
  if [ "$report_only" -eq 1 ]; then emit "$repo" HOLD "$lhr" "ruleset $id $have -> $want; class $cls is report-only$note"; continue; fi
  if [ "$APPLY" -eq 0 ]; then emit "$repo" WOULD-UPDATE "$lhr" "ruleset $id $have -> $want$note"; continue; fi

  backup="$BACKUP_DIR/${repo//\//__}.$id.json"
  if ! cp "$WORK/live" "$backup" 2>/dev/null || ! cmp -s "$WORK/live" "$backup"; then
    emit "$repo" REFUSED "$lhr" "backup to $backup failed; nothing written"; continue
  fi
  if ! "$GH" api "repos/$repo/rulesets/$id" > "$WORK/fresh" 2>/dev/null \
     || [ "$(writable "$WORK/fresh")" != "$(writable "$WORK/live")" ]; then
    emit "$repo" REFUSED "$lhr" "ruleset $id changed or unreadable since it was read; nothing written, rerun"; continue
  fi
  if ! "$GH" api -X PUT "repos/$repo/rulesets/$id?dry-run=true" --input "$WORK/plan" > /dev/null 2>"$WORK/err"; then
    emit "$repo" FAIL "$lhr" "dry-run PUT rejected: $(head -c 200 "$WORK/err" | tr '\n\t' '  ')"; continue
  fi
  if ! "$GH" api -X PUT "repos/$repo/rulesets/$id" --input "$WORK/plan" > /dev/null 2>"$WORK/err"; then
    emit "$repo" FAIL "$lhr" "PUT failed: $(head -c 200 "$WORK/err" | tr '\n\t' '  ')"; continue
  fi
  if "$GH" api "repos/$repo/rulesets/$id" > "$WORK/after" 2>/dev/null \
     && [ "$(o8_aspects "$WORK/after")" = "$want" ] \
     && [ "$(jq -cS .bypass_actors "$WORK/after")" = "$(jq -cS .bypass_actors "$WORK/live")" ]; then
    emit "$repo" UPDATED "$lhr" "ruleset $id $have -> $want; backup $backup$note"
  else
    emit "$repo" WROTE-UNVERIFIED "$lhr" "ruleset $id: read-back did not show $want with the live bypass list"
  fi
done

exit "$STATUS"
