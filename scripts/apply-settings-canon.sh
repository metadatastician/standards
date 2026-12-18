#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# apply-settings-canon.sh -- bring every repository the caller administers to
# the settings canon, config/settings/repo.json, in one run.
#
# WHAT IT APPLIES (every section of the canon, nothing else)
#   * the flat `repo` block: one PATCH /repos/{o}/{r} carrying only the keys
#     that differ (merge methods, delete_branch_on_merge, allow_auto_merge,
#     allow_update_branch, web_commit_signoff_required, squash commit format);
#   * `repo.security_and_analysis`, one key per PATCH, in canon order, so
#     secret_scanning lands before secret_scanning_push_protection
#     (docs/REPO-SETTINGS.adoc, "Ordering");
#   * `vulnerability_alerts`, then `automated_security_fixes` (the second
#     needs the first);
#   * `actions_workflow_permissions` (PUT .../actions/permissions/workflow);
#   * `actions_permissions`, handed to scripts/set-allowed-actions.sh, which
#     owns the ordering and rollback that keep an allow-list from ever being
#     left empty. The payload is the canon allow-list UNIONED with the
#     repository's live list: config/settings/actions-allowlist.json says
#     "never prune", so a repo-specific pattern is kept, never removed.
#   When the canon says allow_auto_merge=false, open PRs with auto-merge armed
#   are disarmed FIRST, before the setting is switched off. Whether switching
#   the setting off cancels requests already armed is not established, so
#   nothing is left to chance: if a disarm cannot be verified, that
#   repository's allow_auto_merge is left as it is and reported as FAIL.
#
# WHAT IT DOES NOT TOUCH
#   * per_repo_deltas_allowed keys (description, topics, has_wiki, ...);
#   * rulesets and branch protection: they have their own canon and appliers
#     (config/rulesets/, apply-protection-floor.sh, apply-branch-gates.sh,
#     apply-tag-ruleset-canon.sh);
#   * anything under Actions (workflow token permissions and the Actions
#     policy) on a repository whose Actions are switched off: it is reported
#     as HOLD for a person to decide, and nothing under Actions is written.
#
# PRIVATE REPOSITORIES
#   secret_scanning and push protection are unavailable on private repositories
#   of a Free account. As the canon's repo_private_overrides says, they are
#   dropped there and reported as N/A, never as drift (REPO-SETTINGS.adoc).
#
# WHICH OWNERS, WHAT IT SKIPS (same rules as apply-branch-autodelete.sh)
#   Default owners: the logged-in account plus every organisation where the
#   caller is an ACTIVE ADMIN. `--owners a,b` names them instead; `--repo o/r`
#   (repeatable) runs on named repositories only. Forks, archived repositories
#   and the 007 repository under any owner are always skipped.
#
# HOW IT RUNS
#   Pass 1 reads every repository on its own (never from a list endpoint:
#   security_and_analysis is absent from lists) and prints one row per
#   difference. A listing or read that fails stops the run with exit 2 before
#   anything is written, so nothing unexamined is reported as compliant or
#   written on a guess. Comparisons are canon-subset-of-live, key by key, never
#   object equality: GitHub echoes back defaults it was never sent.
#   Pass 2 runs only with --apply. Every write is read back; "a 200 is not
#   proof". A rejected write or a failed read-back is reported as FAIL and the
#   run carries on with the next step and repository.
#
# CREDENTIAL
#   Your own `gh auth login`, with admin on the repositories. No CI credential
#   holds repository administration, and a fine-grained token limited to
#   selected repositories would make a partial walk look complete.
#
# LAYERED MODE (--class-map FILE; docs/settings/BASELINE-REVIEW.adoc section 2)
#   Each repository gets baseline ⊕ class overlay ⊕ area overlays
#   (config/settings/overlays/), minus the keys a deed exception covers.
#   * class: from the map (scripts/sync-class-properties.sh --emit-map), or
#     the live estate_class property; if both exist and differ: HOLD. A repo
#     the map lists with no class is HOLD whatever the property or
#     --default-class says (the registry decides); the property and
#     --default-class only stand in for a repo the map does not list. No
#     class at all: HOLD, nothing applied. third-party and
#     out-of-scope: skipped. A class overlay with "_mode": "report-only"
#     (shared-joshua): reported, nothing written.
#   * overlays may name only keys the baseline models, or the run stops (2).
#   * exceptions: (repo-settings (exception :setting :reason :affirmed
#     :affirmed-by :expires)) in .machine_readable/descriptiles/AGENTIC.deed,
#     read through deed_lint --ast-json. An exception only STOPS a write; it
#     never supplies a value. A deed that fails deed_lint, or an incomplete
#     exception: HOLD for the whole repository. Expired within
#     EXPIRY_GRACE_DAYS (default 1, one nightly cycle): EXPIRED-HELD, still
#     honoured; later: EXPIRED, enforced.
#   KILL SWITCH: config/settings/APPLY-KILL or SETTINGS_APPLY_KILL=1 makes
#   --apply report KILLED and write nothing (exit 0).
#   RATE: the core budget is read before the first write and every 20 writes;
#   under RATE_FLOOR (default 100) or unreadable, writes stop (exit 1).
#   WRITE_PAUSE (default 1 s) spaces writes. RATE_FLOOR=0 turns the check off.
#
# USAGE
#   scripts/apply-settings-canon.sh                     # report only (default)
#   scripts/apply-settings-canon.sh --class-map map.json [--default-class C] [--apply]
#   scripts/apply-settings-canon.sh --apply             # write, then read back
#   scripts/apply-settings-canon.sh --owners a,b [--apply]
#   scripts/apply-settings-canon.sh --repo owner/name [--repo ...] [--apply]
#
# OUTPUT  TSV rows: STATE <TAB> repo <TAB> key <TAB> expected <TAB> actual
#   DRIFT  differs from canon (will be written with --apply)
#   ARMED  open PR with auto-merge armed (will be disarmed)
#   N/A    not applicable (private repository, Free account)
#   HOLD   differs, but is left for a person (see WHAT IT DOES NOT TOUCH)
#   EXEMPT / EXPIRED-HELD / EXPIRED  deed exceptions (layered mode)
#   KILLED / RATE-LIMITED / RATE-UNKNOWN  writes stopped before they began
#   FIXED / FAIL / GOVERNED  results of --apply; GOVERNED means the Actions
#          policy is set at organisation or enterprise level and was not
#          escalated (set it there deliberately: scripts/set-allowed-actions.sh)
#
# EXIT  0 = report printed, or every write applied and read back;
#       1 = a write was rejected, did not read back, or is GOVERNED;
#       2 = usage, canon or `gh` error before any write.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CANON="${CANON:-$HERE/../config/settings/repo.json}"
ACTIONS_CANON="${ACTIONS_CANON:-$HERE/../config/settings/actions-allowlist.json}"
SET_ACTIONS="${SET_ACTIONS:-$HERE/set-allowed-actions.sh}"

die() { echo "apply-settings-canon: $*" >&2; exit 2; }

APPLY=0
OWNERS=""
REPOS=()
CLASS_MAP=""
DEFAULT_CLASS=""
OVERLAYS="${OVERLAYS:-$HERE/../config/settings/overlays}"
PROP_SCHEMA="${PROP_SCHEMA:-$HERE/../config/settings/properties/schema.json}"
KILL_FILE="${KILL_FILE:-$HERE/../config/settings/APPLY-KILL}"
DEED_LINT="${DEED_LINT:-$HERE/../1-formats/deed/tools/deed_lint.js}"
DEED_PATH="${DEED_PATH:-.machine_readable/descriptiles/AGENTIC.deed}"
BUN="${BUN:-bun}"
TODAY="${TODAY:-$(date -u +%F)}"
EXPIRY_GRACE_DAYS="${EXPIRY_GRACE_DAYS:-1}"
RATE_FLOOR="${RATE_FLOOR:-100}"
WRITE_PAUSE="${WRITE_PAUSE:-1}"
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1; shift ;;
    --class-map)
      case "${2:-}" in ''|-*) die "--class-map needs a file (scripts/sync-class-properties.sh --emit-map)" ;; esac
      CLASS_MAP="$2"; shift 2 ;;
    --default-class)
      case "${2:-}" in ''|-*) die "--default-class needs a class" ;; esac
      DEFAULT_CLASS="$2"; shift 2 ;;
    --owners)
      case "${2:-}" in ''|-*) die "--owners needs a comma-separated list" ;; esac
      OWNERS="$2"; shift 2 ;;
    --repo)
      case "${2:-}" in */*) REPOS+=("$2") ;; *) die "--repo needs owner/name" ;; esac
      shift 2 ;;
    -h|--help) sed -n '3,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
command -v gh >/dev/null || die "gh not found"
command -v jq >/dev/null || die "jq not found"
[ -f "$CANON" ] || die "canon not found: $CANON"
[ -f "$ACTIONS_CANON" ] || die "actions canon not found: $ACTIONS_CANON"
[ -x "$SET_ACTIONS" ] || [ -f "$SET_ACTIONS" ] || die "not found: $SET_ACTIONS"
jq -e . "$CANON" >/dev/null 2>&1 || die "canon is not valid JSON: $CANON"
jq -e .patterns_allowed "$ACTIONS_CANON" >/dev/null 2>&1 || die "actions canon has no patterns_allowed"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# ── Canon ─────────────────────────────────────────────────────────────────
# load_canon FILE sets every canon global from FILE. Without --class-map it
# runs once, on the baseline, exactly as before. With --class-map it runs per
# repository on baseline ⊕ class overlay ⊕ area overlays (LAYERS below).
load_canon() {
  local c="$1"
  DELTAS="$(jq -c '.per_repo_deltas_allowed // []' "$c")"
  REPO_FLAT="$(jq -c --argjson d "$DELTAS" \
    '.repo | with_entries(select((.value|type) != "object" and ((.key) as $k | $d | index($k) | not)))' "$c")"
  SA_PUBLIC="$(jq -c '[.repo.security_and_analysis // {} | to_entries[] | {k: .key, v: .value.status}]' "$c")"
  SA_PRIVATE="$(jq -c '[.repo_private_overrides.security_and_analysis // {} | to_entries[] | {k: .key, v: .value.status}]' "$c")"
  WF_CANON="$(jq -c '.actions_workflow_permissions | {default_workflow_permissions, can_approve_pull_request_reviews}' "$c")"
  AP_ALLOWED="$(jq -r '.actions_permissions.allowed_actions' "$c")"
  AP_SHA="$(jq -r '.actions_permissions.sha_pinning_required | tostring' "$c")"
  AP_ENABLED="$(jq -r '.actions_permissions.enabled | tostring' "$c")"
  VA_CANON="$(jq -r '.vulnerability_alerts.enabled | tostring' "$c")"
  ASF_CANON="$(jq -r '.automated_security_fixes.enabled | tostring' "$c")"
  AUTO_MERGE_OFF="$(jq -r '.repo.allow_auto_merge == false' "$c")"
}
load_canon "$CANON"
ALLOW_FIELDS="$(jq -c '{github_owned_allowed, verified_allowed, patterns_allowed}' "$ACTIONS_CANON")"

row() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-}" "${5:-}"; }

PLAN="$WORK/plan.tsv"     # repo <TAB> step <TAB> argument, in apply order
: > "$PLAN"
REPORT_ONLY_REPO=0
plan() { [ "$REPORT_ONLY_REPO" -eq 1 ] && return 0; printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$PLAN"; }

# ── Layers (only with --class-map) ────────────────────────────────────────
# The overlays may name only keys the baseline models, inside the sections the
# applier writes. A key outside that set would be a key nothing else checks,
# so it is refused before anything is read (exit 2).
LAYER_SECTIONS='["repo","repo_private_overrides","actions_permissions","actions_workflow_permissions","vulnerability_alerts","automated_security_fixes"]'
if [ -n "$CLASS_MAP" ]; then
  [ -f "$CLASS_MAP" ] || die "class map not found: $CLASS_MAP"
  jq -e '.repos | type == "object"' "$CLASS_MAP" >/dev/null 2>&1 || die "class map has no .repos object: $CLASS_MAP"
  [ -f "$PROP_SCHEMA" ] || die "property schema not found: $PROP_SCHEMA"
  KNOWN_CLASSES="$(jq -c '.properties[] | select(.property_name=="estate_class") | .allowed_values' "$PROP_SCHEMA")"
  if [ -n "$DEFAULT_CLASS" ]; then
    jq -e --arg c "$DEFAULT_CLASS" 'index($c)' <<<"$KNOWN_CLASSES" >/dev/null || die "--default-class $DEFAULT_CLASS is not an estate_class value"
  fi
  command -v "$BUN" >/dev/null || die "$BUN not found (needed to read deed exceptions with deed_lint)"
  [ -f "$DEED_LINT" ] || die "deed_lint not found: $DEED_LINT"
  shopt -s nullglob
  for ov in "$OVERLAYS"/class/*.json "$OVERLAYS"/area/*.json; do
    jq -e . "$ov" >/dev/null 2>&1 || die "overlay is not valid JSON: $ov"
    stray="$(jq -r --argjson s "$LAYER_SECTIONS" --slurpfile b "$CANON" '
      [paths(type != "object")] | map(select(.[0] | startswith("_") | not))
      | map(select(. as $p | ($p[0] as $t | $s | index($t)) == null or ($b[0] | getpath($p)) == null))
      | map(map(tostring) | join(".")) | .[]' "$ov")"
    [ -z "$stray" ] || die "overlay $ov names keys the baseline does not model: $(tr '\n' ' ' <<<"$stray")"
    # Modelled, but not writable through the apply path: set-allowed-actions.sh
    # always writes sha_pinning_required=true, and switching Actions on or off
    # is held for a person. An overlay value here would report FIXED forever.
    unwritable="$(jq -r '[(.actions_permissions // {}) | keys[] | select(. == "enabled" or . == "sha_pinning_required")] | .[]' "$ov")"
    [ -z "$unwritable" ] || die "overlay $ov sets actions_permissions.$(head -1 <<<"$unwritable"), which the apply path cannot write"
    # Vulnerability alerts and automated security fixes are only ever switched
    # ON; turning either off is not modelled, so an overlay may not ask for it.
    for k in vulnerability_alerts automated_security_fixes; do
      [ "$(jq -r --arg k "$k" '(.[$k] // {}) | if type == "object" and has("enabled") then (.enabled | tostring) else "unset" end' "$ov")" != false ] \
        || die "overlay $ov sets $k.enabled=false, which the apply path cannot write (it only enables)"
    done
  done
  shopt -u nullglob
fi

# effective_canon CLASS AREAS-JSON -> path of baseline ⊕ class ⊕ areas.
effective_canon() {
  local cls="$1" areas="$2" out="$WORK/canon-effective.json" files=("$CANON") a
  [ -f "$OVERLAYS/class/$cls.json" ] && files+=("$OVERLAYS/class/$cls.json")
  while read -r a; do
    [ -n "$a" ] && [ -f "$OVERLAYS/area/$a.json" ] && files+=("$OVERLAYS/area/$a.json")
  done < <(jq -r '.[]' <<<"$areas")
  jq -s 'reduce .[] as $x ({}; . * ($x | with_entries(select(.key | startswith("_") | not))))' "${files[@]}" > "$out"
  printf '%s\n' "$out"
}
overlay_mode() { # report-only when the class overlay says so
  local f="$OVERLAYS/class/$1.json"
  [ -f "$f" ] && jq -r '._mode // "apply"' "$f" || echo apply
}

# ── Deed exceptions ───────────────────────────────────────────────────────
# (repo-settings (exception :setting "<key>" :reason "…" :affirmed "…"
#   :affirmed-by <who> :expires "YYYY-MM-DD")) in the repository's AGENTIC.deed.
# An exception ONLY stops a write; it never supplies a value. So no deed edit
# can cause a write anywhere. <key> is the key column of this script's report;
# a prefix on a dot boundary covers its children ("actions" covers actions.*).
# EXEMPT_KEYS holds the honoured keys for the current repository.
EXEMPT_KEYS='[]'
days_between() { echo $(( ( $(date -u -d "$2" +%s) - $(date -u -d "$1" +%s) ) / 86400 )); }
# calendar_date D -> 0 when D is a real YYYY-MM-DD date (2026-02-31 is not).
calendar_date() { local d; d="$(date -u -d "$1" +%F 2>/dev/null)" && [ "$d" = "$1" ]; }
# read_exceptions REPO -> 0 ok (EXEMPT_KEYS set, rows printed), 1 deed invalid.
read_exceptions() {
  local r="$1" code ast ex n i k reason exp age
  EXEMPT_KEYS='[]'
  code="$(http_status "repos/$r/contents/$DEED_PATH")"
  case "$code" in
    404) return 0 ;;
    200) ;;
    *) die "could not read $DEED_PATH of $r (HTTP $code)" ;;
  esac
  mkdir -p "$WORK/deed"
  jq -r '.content' "$WORK/body" | base64 -d > "$WORK/deed/AGENTIC.deed" 2>/dev/null \
    || { row HOLD "$r" "$DEED_PATH" "valid deed" "could not decode"; return 1; }
  ast="$("$BUN" "$DEED_LINT" --ast-json "$WORK/deed/AGENTIC.deed" 2>"$WORK/deed/err")" \
    || { row HOLD "$r" "$DEED_PATH" "valid deed" "fails deed_lint: $(head -1 "$WORK/deed/err")"; return 1; }
  ex="$(jq -c '
    def fields: map(select(.[0]=="field") | {(.[1]): .[2][1]}) | add // {};
    [.items[] | select(.[0]=="clause" and .[1]=="repo-settings") | .[2][]
     | select(.[0]=="clause" and .[1]=="exception") | .[2] | fields]' <<<"$ast")" \
    || { row HOLD "$r" "$DEED_PATH" "valid deed" "unreadable repo-settings clause"; return 1; }
  n="$(jq 'length' <<<"$ex")"
  for ((i = 0; i < n; i++)); do
    if ! jq -e ".[$i] | (.setting|type)==\"string\" and (.setting|length)>0
                 and (.reason|type)==\"string\" and (.reason|length)>0
                 and (.expires|type)==\"string\" and (.expires|test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}$\"))
                 and (.affirmed|type)==\"string\" and (.[\"affirmed-by\"]|type)==\"string\"" <<<"$ex" >/dev/null; then
      row HOLD "$r" "$DEED_PATH" "exception with :setting :reason :affirmed :affirmed-by :expires" "exception $((i + 1)) incomplete"
      return 1
    fi
    k="$(jq -r ".[$i].setting" <<<"$ex")"; reason="$(jq -r ".[$i].reason" <<<"$ex")"; exp="$(jq -r ".[$i].expires" <<<"$ex")"
    # A date-shaped string that is not a date would make the age unreadable;
    # that holds the repository, never enforces the excepted key.
    calendar_date "$exp" || { row HOLD "$r" "$DEED_PATH" "a calendar date in :expires" "exception $((i + 1)) expires $exp"; return 1; }
    if [[ "$TODAY" > "$exp" ]]; then
      age="$(days_between "$exp" "$TODAY" 2>/dev/null)" || age=""
      [[ "$age" =~ ^[0-9]+$ ]] || { row HOLD "$r" "$DEED_PATH" "a readable expiry" "could not age exception $((i + 1)) ($exp to $TODAY)"; return 1; }
      if [ "$age" -le "$EXPIRY_GRACE_DAYS" ]; then
        row EXPIRED-HELD "$r" "$k" "exception expired $exp" "still honoured for this cycle; enforced from the next: $reason"
        EXEMPT_KEYS="$(jq -c --arg k "$k" '. + [$k]' <<<"$EXEMPT_KEYS")"
      else
        row EXPIRED "$r" "$k" "exception expired $exp" "no longer honoured: $reason"
      fi
    else
      EXEMPT_KEYS="$(jq -c --arg k "$k" '. + [$k]' <<<"$EXEMPT_KEYS")"
    fi
  done
  return 0
}
# exempt KEY -> 0 when an honoured exception covers KEY.
exempt() { jq -e --arg k "$1" 'any(.[]; . as $e | ($e == $k) or ($k | startswith($e + ".")))' <<<"$EXEMPT_KEYS" >/dev/null; }
exempt_row() { row EXEMPT "$1" "$2" "${3:-}" "${4:-} (deed exception)"; }

# HTTP status of a GET that answers with a status code rather than a body.
http_status() {
  local out code
  out="$(gh api -i "$1" 2>&1)"
  code="$(grep -oE '^HTTP/[0-9.]+ [0-9]{3}' <<<"$out" | head -1 | grep -oE '[0-9]{3}$')"
  [ -n "$code" ] || code="$(grep -oE '\(HTTP [0-9]{3}\)' <<<"$out" | head -1 | grep -oE '[0-9]{3}')"
  printf '%s\n' "${code:-000}"
  sed '1,/^\r*$/d' <<<"$out" > "$WORK/body"
}

# vulnerability-alerts: 204 = enabled, 404 = disabled.
va_state() {
  case "$(http_status "repos/$1/vulnerability-alerts")" in
    204) echo true ;; 404) echo false ;; *) return 1 ;;
  esac
}
# automated-security-fixes: 200 + {"enabled":...}; 404 when alerts are off.
asf_state() {
  case "$(http_status "repos/$1/automated-security-fixes")" in
    200) jq -r '.enabled | tostring' "$WORK/body" ;; 404) echo false ;; *) return 1 ;;
  esac
}

# ── Which repositories ────────────────────────────────────────────────────
if [ "${#REPOS[@]}" -eq 0 ]; then
  me="$(gh api user --jq .login)" || die "gh is not logged in"
  if [ -z "$OWNERS" ]; then
    orgs="$(gh api --paginate user/memberships/orgs \
      --jq '.[] | select(.state == "active" and .role == "admin") | .organization.login')" \
      || die "could not list organisation memberships"
    OWNERS="$me${orgs:+,$(paste -sd, - <<<"$orgs")}"
  fi
  walked=0
  IFS=',' read -r -a owner_list <<<"$OWNERS"
  for o in "${owner_list[@]}"; do
    [ -n "$o" ] || continue
    walked=$((walked + 1))
    if [ "$o" = "$me" ]; then ep="user/repos?affiliation=owner&per_page=100"
    else ep="orgs/$o/repos?type=all&per_page=100"; fi
    listing="$(gh api --paginate "$ep" --jq '.[] | select((.fork or .archived) | not) | .full_name')" \
      || die "could not list repositories for $o"
    while read -r r; do [ -n "$r" ] && REPOS+=("$r"); done <<<"$listing"
  done
  [ "$walked" -gt 0 ] || die "--owners names no owner"
  echo "Owners: $OWNERS" >&2
fi

# ── Pass 1: read and compare ──────────────────────────────────────────────
printf 'state\trepo\tkey\texpected\tactual\n'
n_repos=0 n_rows=0 n_hold=0
for r in "${REPOS[@]}"; do
  [ "${r#*/}" = "007" ] && continue
  live="$(gh api "repos/$r")" || die "could not read $r"
  if [ "$(jq -r '(.fork or .archived)' <<<"$live")" = true ]; then continue; fi
  n_repos=$((n_repos + 1))
  private="$(jq -r '.private' <<<"$live")"

  # Layered mode: class, overlays and deed exceptions for this repository.
  REPORT_ONLY_REPO=0; EXEMPT_KEYS='[]'; HOLD_KEYS='[]'
  if [ -n "$CLASS_MAP" ]; then
    map_cls="$(jq -r --arg r "$r" '.repos[$r].class // empty' "$CLASS_MAP")"
    prop_cls="$(jq -r '.custom_properties.estate_class // empty' <<<"$live")"
    if [ -n "$map_cls" ] && [ -n "$prop_cls" ] && [ "$map_cls" != "$prop_cls" ]; then
      row HOLD "$r" estate_class "$map_cls (registry)" "$prop_cls (property): disagree; run sync-class-properties.sh"
      n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1)); continue
    fi
    # A repository the registry lists with no class is UNCLASSIFIED, whatever
    # an older property or --default-class says: the registry is the source of
    # truth, so the property is only a fallback for a repository it does not
    # list at all.
    if [ "$(jq -r --arg r "$r" '.repos | has($r)' "$CLASS_MAP")" = true ] && [ -z "$map_cls" ]; then
      row HOLD "$r" estate_class "a settings-class placement in chora-registry" \
        "UNCLASSIFIED in the registry${prop_cls:+ (stale property $prop_cls ignored)}: nothing applied"
      n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1)); continue
    fi
    cls="${map_cls:-${prop_cls:-$DEFAULT_CLASS}}"
    if [ -z "$cls" ]; then
      row HOLD "$r" estate_class "a settings-class placement in chora-registry" "UNCLASSIFIED: nothing applied"
      n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1)); continue
    fi
    if ! jq -e --arg c "$cls" 'index($c)' <<<"$KNOWN_CLASSES" >/dev/null; then
      row HOLD "$r" estate_class "an estate_class value" "$cls is not one: nothing applied"
      n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1)); continue
    fi
    case "$cls" in third-party|out-of-scope) n_repos=$((n_repos - 1)); continue ;; esac
    areas="$(jq -c --arg r "$r" --argjson l "$live" '
      ((.repos[$r].areas // [])
       + (if $l.is_template then ["template-source"] else [] end)
       + (if ($l.name // "") == ".github" then ["org-meta"] else [] end)
       + (if ($l.custom_properties.deploys_to_production // "") == "true" then ["product"] else [] end))
      | unique' "$CLASS_MAP")"
    # O8 (owner ruling 2026-12-15): squash-only plus linear history, with merge
    # commits kept per D216 where the default branch already has local merge
    # commits. linear_history_ready says which: the class map's value first,
    # then the live property. false adds the merge-history area (merge
    # commits stay on); true leaves squash-only; unknown holds the key.
    lhr="$(jq -r --arg r "$r" --argjson l "$live" '
      (.repos[$r].linear_history_ready) as $m
      | if $m == true or $m == false then ($m | tostring)
        else ($l.custom_properties.linear_history_ready // "unknown") end' "$CLASS_MAP")"
    HOLD_KEYS='[]'
    case "$lhr" in
      false) areas="$(jq -c '. + ["merge-history"] | unique' <<<"$areas")" ;;
      true) ;;
      *) HOLD_KEYS='["allow_merge_commit"]' ;;
    esac
    load_canon "$(effective_canon "$cls" "$areas")"
    if [ "$(overlay_mode "$cls")" = report-only ]; then
      REPORT_ONLY_REPO=1
      row HOLD "$r" estate_class "$cls" "class overlay is report-only: rows below are not written"
      n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1))
    fi
    if ! read_exceptions "$r"; then
      n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1)); continue
    fi
  fi

  # Auto-merge requests already armed: disarmed before the setting goes off.
  if [ "$AUTO_MERGE_OFF" = true ] && exempt allow_auto_merge; then
    exempt_row "$r" allow_auto_merge "false" "auto-merge left as it is; armed PRs not disarmed"
  elif [ "$AUTO_MERGE_OFF" = true ]; then
    # Paginated REST listing, so the census is complete whatever the number of
    # open pull requests (a fixed --limit would silently cap it).
    armed="$(gh api --paginate "repos/$r/pulls?state=open&per_page=100" \
      --jq '.[] | select(.auto_merge != null) | .number')" \
      || die "could not list pull requests for $r"
    for n in $armed; do
      row ARMED "$r" "pr#$n" "auto-merge off" "armed"; n_rows=$((n_rows + 1))
      plan "$r" DISARM "$n"
    done
  fi

  # Flat repo block: only the keys that differ go in the PATCH body.
  diff="$(jq -c --argjson c "$REPO_FLAT" '. as $l | $c
           | with_entries(select(($l[.key] | tostring) != (.value | tostring)))' <<<"$live")"
  for k in $(jq -r 'keys[]' <<<"$diff"); do
    if exempt "$k"; then
      exempt_row "$r" "$k" "$(jq -r --arg k "$k" '.[$k] | tostring' <<<"$diff")" "$(jq -r --arg k "$k" '.[$k] | tostring' <<<"$live")"
      diff="$(jq -c --arg k "$k" 'del(.[$k])' <<<"$diff")"
    elif jq -e --arg k "$k" 'index($k)' <<<"$HOLD_KEYS" >/dev/null; then
      row HOLD "$r" "$k" "$(jq -r --arg k "$k" '.[$k] | tostring' <<<"$diff")" \
        "$(jq -r --arg k "$k" '.[$k] | tostring' <<<"$live") (linear_history_ready unknown: O8 needs it; not written)"
      n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1))
      diff="$(jq -c --arg k "$k" 'del(.[$k])' <<<"$diff")"
    fi
  done
  while IFS=$'\t' read -r k exp act; do
    [ -n "$k" ] || continue
    row DRIFT "$r" "$k" "$exp" "$act"; n_rows=$((n_rows + 1))
  done < <(jq -r --argjson l "$live" 'to_entries[]
             | [.key, (.value|tostring), ($l[.key] | if . == null then "ABSENT" else tostring end)] | @tsv' <<<"$diff")
  [ "$diff" = "{}" ] || plan "$r" PATCH "$diff"

  # security_and_analysis, in canon order; private repos get the override.
  if [ "$private" = true ]; then
    sa="$SA_PRIVATE"
    while read -r k; do
      [ -n "$k" ] || continue
      row "N/A" "$r" "security_and_analysis.$k" "enabled" "unavailable on a private repository (Free account)"
    done < <(jq -r --argjson p "$SA_PRIVATE" '.[] | select(.k as $k | $p | map(.k) | index($k) | not) | .k' <<<"$SA_PUBLIC")
  else
    sa="$SA_PUBLIC"
  fi
  while IFS=$'\t' read -r k v; do
    [ -n "$k" ] || continue
    act="$(jq -r --arg k "$k" '.security_and_analysis[$k].status // "ABSENT"' <<<"$live")"
    if [ "$act" != "$v" ] && exempt "security_and_analysis.$k"; then
      exempt_row "$r" "security_and_analysis.$k" "$v" "$act"
    elif [ "$act" != "$v" ]; then
      row DRIFT "$r" "security_and_analysis.$k" "$v" "$act"; n_rows=$((n_rows + 1))
      plan "$r" SA "$k=$v"
    fi
  done < <(jq -r '.[] | [.k, .v] | @tsv' <<<"$sa")

  # Vulnerability alerts, then automated security fixes (which need them).
  va="$(va_state "$r")" || die "could not read vulnerability-alerts for $r"
  if [ "$VA_CANON" = true ] && [ "$va" != true ] && exempt vulnerability_alerts; then
    exempt_row "$r" vulnerability_alerts true "$va"
  elif [ "$VA_CANON" = true ] && [ "$va" != true ]; then
    row DRIFT "$r" vulnerability_alerts true "$va"; n_rows=$((n_rows + 1)); plan "$r" VA true
  fi
  asf="$(asf_state "$r")" || die "could not read automated-security-fixes for $r"
  if [ "$ASF_CANON" = true ] && [ "$asf" != true ] && exempt automated_security_fixes; then
    exempt_row "$r" automated_security_fixes true "$asf"
  elif [ "$ASF_CANON" = true ] && [ "$asf" != true ]; then
    row DRIFT "$r" automated_security_fixes true "$asf"; n_rows=$((n_rows + 1)); plan "$r" ASF true
  fi

  # Everything below sits under Actions. A repository with Actions off is
  # reported and left alone: the settings are moot there, and no write under
  # Actions (workflow permissions or policy) can then switch them on.
  perms="$(gh api "repos/$r/actions/permissions")" || die "could not read Actions permissions for $r"
  enabled="$(jq -r 'if .enabled == null then true else .enabled end | tostring' <<<"$perms")"
  if [ "$enabled" != "$AP_ENABLED" ]; then
    row HOLD "$r" actions.enabled "$AP_ENABLED" "$enabled (left for a person: switching Actions on is a decision; nothing under Actions applied)"
    n_rows=$((n_rows + 1)); n_hold=$((n_hold + 1))
    continue
  fi

  # Workflow token permissions.
  wf="$(gh api "repos/$r/actions/permissions/workflow")" || die "could not read workflow permissions for $r"
  wfdiff="$(jq -c --argjson c "$WF_CANON" '. as $l | $c
             | with_entries(select(($l[.key] | tostring) != (.value | tostring)))' <<<"$wf")"
  # An exempt key is dropped from the comparison and carried at its LIVE value
  # in the PUT body, so writing the other key cannot change it.
  wfpay="$WF_CANON"
  for k in $(jq -r 'keys[]' <<<"$wfdiff"); do
    if exempt "actions_workflow.$k"; then
      exempt_row "$r" "actions_workflow.$k" "$(jq -r --arg k "$k" '.[$k] | tostring' <<<"$wfdiff")" "$(jq -r --arg k "$k" '.[$k] | tostring' <<<"$wf")"
      wfdiff="$(jq -c --arg k "$k" 'del(.[$k])' <<<"$wfdiff")"
      wfpay="$(jq -c --arg k "$k" --argjson l "$wf" '.[$k] = $l[$k]' <<<"$wfpay")"
    fi
  done
  while IFS=$'\t' read -r k exp act; do
    [ -n "$k" ] || continue
    row DRIFT "$r" "actions_workflow.$k" "$exp" "$act"; n_rows=$((n_rows + 1))
  done < <(jq -r --argjson l "$wf" 'to_entries[]
             | [.key, (.value|tostring), ($l[.key] | if . == null then "ABSENT" else tostring end)] | @tsv' <<<"$wfdiff")
  [ "$wfdiff" = "{}" ] || plan "$r" WF "$wfpay"

  # Actions policy. Union payload: canon patterns plus every live pattern.
  allowed="$(jq -r '.allowed_actions // "ABSENT"' <<<"$perms")"
  sha="$(jq -r '.sha_pinning_required // false | tostring' <<<"$perms")"
  need=0
  [ "$allowed" = "$AP_ALLOWED" ] || { row DRIFT "$r" actions.allowed_actions "$AP_ALLOWED" "$allowed"; need=1; }
  [ "$sha" = "$AP_SHA" ] || { row DRIFT "$r" actions.sha_pinning_required "$AP_SHA" "$sha"; need=1; }
  live_sel='{}'
  if [ "$allowed" = selected ]; then
    live_sel="$(gh api "repos/$r/actions/permissions/selected-actions")" \
      || die "could not read selected actions for $r"
    missing="$(jq -c --argjson c "$ALLOW_FIELDS" \
      '[$c.patterns_allowed[] as $p | select(((.patterns_allowed // []) | index($p)) == null) | $p]' <<<"$live_sel")"
    if [ "$missing" != "[]" ]; then
      row DRIFT "$r" actions.patterns_allowed "includes canon" "missing $(jq 'length' <<<"$missing"): $(jq -r '.[:5] | join(", ")' <<<"$missing")"
      need=1
    fi
    for k in github_owned_allowed verified_allowed; do
      exp="$(jq -r --arg k "$k" '.[$k] | tostring' <<<"$ALLOW_FIELDS")"
      act="$(jq -r --arg k "$k" '.[$k] | if . == null then "ABSENT" else tostring end' <<<"$live_sel")"
      [ "$act" = "$exp" ] || { row DRIFT "$r" "actions.$k" "$exp" "$act"; need=1; }
    done
  fi
  # set-allowed-actions.sh writes the whole policy at once, so an exception on
  # ANY actions.* key holds the whole step (it suppresses more, never less).
  if [ "$need" -eq 1 ] && jq -e 'any(.[]; . == "actions" or startswith("actions."))' <<<"$EXEMPT_KEYS" >/dev/null; then
    exempt_row "$r" actions "canon policy" "whole Actions policy step held"
  elif [ "$need" -eq 1 ]; then
    n_rows=$((n_rows + 1))
    # The payload is built at apply time from a fresh read (see ACTIONS below).
    plan "$r" ACTIONS "$AP_ALLOWED"
  fi
done

steps="$(wc -l < "$PLAN" | tr -d ' ')"
echo "Repositories examined: $n_repos; rows: $n_rows; writes planned: $steps; held for a person: $n_hold" >&2
if [ "$APPLY" -eq 0 ]; then
  [ "$steps" -eq 0 ] || echo "Report only. Re-run with --apply to write, then read back." >&2
  exit 0
fi

# ── Kill switch: checked after the report, before the first write ─────────
if [ -e "$KILL_FILE" ] || [ "${SETTINGS_APPLY_KILL:-0}" = 1 ]; then
  row KILLED "-" "-" "" "kill switch set ($KILL_FILE or SETTINGS_APPLY_KILL=1): nothing written"
  exit 0
fi

# ── Rate limit: stop before the core budget falls under RATE_FLOOR ────────
# RATE_FLOOR=0 turns the check off. An unreadable budget stops the writes: a
# guess is not a budget.
rate_ok() {
  [ "$RATE_FLOOR" -gt 0 ] || return 0
  local left
  left="$(gh api rate_limit --jq '.resources.core.remaining' 2>/dev/null)" \
    || { row RATE-UNKNOWN "-" "-" "$RATE_FLOOR" "rate_limit unreadable: writes stopped"; return 1; }
  [[ "$left" =~ ^[0-9]+$ ]] || { row RATE-UNKNOWN "-" "-" "$RATE_FLOOR" "rate_limit said '$left': writes stopped"; return 1; }
  [ "$left" -ge "$RATE_FLOOR" ] || { row RATE-LIMITED "-" "-" "$RATE_FLOOR" "$left left: writes stopped; the next run resumes"; return 1; }
}

# ── Pass 2: write, then read back ─────────────────────────────────────────
failed=0
ok()   { row FIXED "$1" "$2"; }
fail() { row FAIL "$1" "$2" "" "$3"; failed=1; }
# Repositories where an armed pull request could not be verified as disarmed.
declare -A UNDISARMED=()

apply_step() {
  local r="$1" step="$2" arg="$3" k v got live rc
  case "$step" in
    DISARM)
      gh pr merge "$arg" -R "$r" --disable-auto >/dev/null 2>"$WORK/err" \
        || { UNDISARMED[$r]=1; fail "$r" "pr#$arg" "disarm rejected: $(tr '\n' ' ' < "$WORK/err")"; return; }
      got="$(gh pr view "$arg" -R "$r" --json autoMergeRequest --jq '.autoMergeRequest == null')" \
        || { UNDISARMED[$r]=1; fail "$r" "pr#$arg" "could not read back"; return; }
      if [ "$got" = true ]; then ok "$r" "pr#$arg auto-merge disarmed"
      else UNDISARMED[$r]=1; fail "$r" "pr#$arg" "still armed after disarm"; fi
      ;;
    PATCH)
      # The setting is switched off only after every armed pull request in the
      # repository is verified as disarmed. The other keys still go through.
      if [ -n "${UNDISARMED[$r]:-}" ] && [ "$(jq 'has("allow_auto_merge")' <<<"$arg")" = true ]; then
        fail "$r" allow_auto_merge "not written: an armed pull request could not be disarmed"
        arg="$(jq -c 'del(.allow_auto_merge)' <<<"$arg")"
        [ "$arg" = "{}" ] && return
      fi
      gh api -X PATCH "repos/$r" --input - <<<"$arg" >/dev/null 2>"$WORK/err" \
        || { fail "$r" "repo settings" "PATCH rejected: $(tr '\n' ' ' < "$WORK/err")"; return; }
      live="$(gh api "repos/$r")" || { fail "$r" "repo settings" "could not read back"; return; }
      while IFS=$'\t' read -r k v got; do
        [ -n "$k" ] || continue
        [ "$v" = "$got" ] && ok "$r" "$k=$v" || fail "$r" "$k" "read back $got, not $v"
      done < <(jq -r --argjson l "$live" 'to_entries[]
                 | [.key, (.value|tostring), ($l[.key] | if . == null then "ABSENT" else tostring end)] | @tsv' <<<"$arg")
      ;;
    SA)
      k="${arg%%=*}"; v="${arg#*=}"
      jq -n --arg k "$k" --arg v "$v" '{security_and_analysis: {($k): {status: $v}}}' \
        | gh api -X PATCH "repos/$r" --input - >/dev/null 2>"$WORK/err" \
        || { fail "$r" "security_and_analysis.$k" "PATCH rejected: $(tr '\n' ' ' < "$WORK/err")"; return; }
      got="$(gh api "repos/$r" --jq ".security_and_analysis.$k.status // \"ABSENT\"")" \
        || { fail "$r" "security_and_analysis.$k" "could not read back"; return; }
      [ "$got" = "$v" ] && ok "$r" "security_and_analysis.$k=$v" \
        || fail "$r" "security_and_analysis.$k" "read back $got, not $v"
      ;;
    VA)
      gh api -X PUT "repos/$r/vulnerability-alerts" >/dev/null 2>"$WORK/err" \
        || { fail "$r" vulnerability_alerts "PUT rejected: $(tr '\n' ' ' < "$WORK/err")"; return; }
      got="$(va_state "$r")" || { fail "$r" vulnerability_alerts "could not read back"; return; }
      [ "$got" = true ] && ok "$r" "vulnerability_alerts=true" || fail "$r" vulnerability_alerts "read back $got"
      ;;
    ASF)
      gh api -X PUT "repos/$r/automated-security-fixes" >/dev/null 2>"$WORK/err" \
        || { fail "$r" automated_security_fixes "PUT rejected: $(tr '\n' ' ' < "$WORK/err")"; return; }
      got="$(asf_state "$r")" || { fail "$r" automated_security_fixes "could not read back"; return; }
      [ "$got" = true ] && ok "$r" "automated_security_fixes=true" || fail "$r" automated_security_fixes "read back $got"
      ;;
    WF)
      gh api -X PUT "repos/$r/actions/permissions/workflow" --input - <<<"$arg" >/dev/null 2>"$WORK/err" \
        || { fail "$r" actions_workflow "PUT rejected: $(tr '\n' ' ' < "$WORK/err")"; return; }
      live="$(gh api "repos/$r/actions/permissions/workflow")" \
        || { fail "$r" actions_workflow "could not read back"; return; }
      while IFS=$'\t' read -r k v got; do
        [ -n "$k" ] || continue
        [ "$v" = "$got" ] && ok "$r" "actions_workflow.$k=$v" || fail "$r" "actions_workflow.$k" "read back $got, not $v"
      done < <(jq -r --argjson l "$live" 'to_entries[]
                 | [.key, (.value|tostring), ($l[.key] | if . == null then "ABSENT" else tostring end)] | @tsv' <<<"$arg")
      ;;
    ACTIONS)
      # set-allowed-actions.sh reads back itself and refuses success on an
      # empty or short allow-list. ACTIONS_NO_ESCALATE keeps a per-repository
      # payload from being written to a whole organisation.
      # The union is built from a read made immediately before the write, so
      # a pattern added to the repository since pass 1 is not dropped.
      # The plan carries this repository's EFFECTIVE posture (baseline ⊕
      # overlays), so an overlay's allowed_actions is what gets written and
      # read back, not the helper's default.
      local posture="$arg"
      case "$posture" in all|selected) ;; *) fail "$r" actions "plan carries posture '$posture', not all or selected"; return ;; esac
      live="$(gh api "repos/$r/actions/permissions")" \
        || { fail "$r" actions "could not re-read Actions permissions"; return; }
      got='{}'
      if [ "$(jq -r '.allowed_actions // "ABSENT"' <<<"$live")" = selected ]; then
        got="$(gh api "repos/$r/actions/permissions/selected-actions")" \
          || { fail "$r" actions "could not re-read the allow-list"; return; }
      fi
      arg="$WORK/actions-payload.json"
      jq -n --argjson c "$ALLOW_FIELDS" --argjson l "$got" '
        {github_owned_allowed: $c.github_owned_allowed,
         verified_allowed: $c.verified_allowed,
         patterns_allowed: (reduce (($c.patterns_allowed // []) + ($l.patterns_allowed // []))[] as $p
                              ([]; if index($p) then . else . + [$p] end))}' > "$arg"
      ACTIONS_POSTURE="$posture" ACTIONS_NO_ESCALATE=1 bash "$SET_ACTIONS" "$r" "$arg" >"$WORK/act" 2>&1
      rc=$?
      case "$rc" in
        0) ok "$r" "actions policy allowed_actions=$posture (canon allow-list unioned with live)" ;;
        3) row GOVERNED "$r" actions "" "policy set at organisation or enterprise level; not escalated"; failed=1 ;;
        *) fail "$r" actions "set-allowed-actions.sh exit $rc: $(tail -3 "$WORK/act" | tr '\n' ' ')" ;;
      esac
      ;;
  esac
}

n_step=0
while IFS=$'\t' read -r r step arg; do
  # The budget is read before the first write and every 20 writes after it.
  if [ $((n_step % 20)) -eq 0 ] && ! rate_ok; then failed=1; break; fi
  apply_step "$r" "$step" "$arg"
  n_step=$((n_step + 1))
  [ "$WRITE_PAUSE" = 0 ] || sleep "$WRITE_PAUSE"
done < "$PLAN"
exit "$failed"
