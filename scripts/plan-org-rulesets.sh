#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# plan-org-rulesets.sh -- render the org rulesets of
# config/settings/properties/org-rulesets.json into request bodies for
# /orgs/{org}/rulesets. It NEVER calls GitHub: the output is a plan a person
# (or a later, separately authorised run) sends with ?dry-run=true first.
#
# THE BODY
#   The canon file verbatim (name, target, enforcement, rules, bypass_actors),
#   plus conditions.repository_property built from the plan:
#     include  estate_class in the plan's classes (or ~ALL),
#              plus linear_history_ready and the rollout ring where named;
#     exclude  estate_class in always_exclude, and estate_area in exclude_areas.
#
# BYPASS ACTORS ARE NEVER CHANGED HERE
#   With --live DIR (one <ruleset name>.json per live org ruleset, as GET
#   /orgs/{org}/rulesets/{id} returns it), the body keeps the LIVE bypass_actors
#   verbatim and the row says BYPASS-HELD with the count. Adding an actor is
#   forbidden; removing one is an owner decision (scripts/remove-ruleset-bypass.sh).
#   Without --live, the canon's own list is used, and it must be empty.
#
# REFUSALS (exit 2)
#   a canon file with a non-empty bypass_actors and no live object; a plan that
#   does not exclude out-of-scope; an owner that is not on the native arm; a
#   class or area value not in config/settings/properties/schema.json; any
#   rule or name mentioning gate-change-approved.
#
# USAGE
#   scripts/plan-org-rulesets.sh --owner ORG --out DIR [--stage canary|ring-1|all] [--live DIR]
#   Writes DIR/<owner>/<ruleset>.json and prints one TSV row per ruleset.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
PLAN="${PLAN:-$ROOT/config/settings/properties/org-rulesets.json}"
SCHEMA="${SCHEMA:-$ROOT/config/settings/properties/schema.json}"
OWNERS_CFG="${OWNERS_CFG:-$ROOT/config/settings/properties/owners.json}"

die() { echo "plan-org-rulesets: $*" >&2; exit 2; }
OWNER="" OUT="" STAGE=canary LIVE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --owner) OWNER="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --stage) STAGE="${2:-}"; shift 2 ;;
    --live) LIVE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '3,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
[ -n "$OWNER" ] && [ -n "$OUT" ] || die "--owner and --out are required"
case "$STAGE" in canary|ring-1|all) ;; *) die "--stage is canary, ring-1 or all" ;; esac
[ "$(jq -r --arg o "$OWNER" '.owners[$o].arm // "unknown"' "$OWNERS_CFG")" = native ] \
  || die "$OWNER is not on the native arm (owners.json); its repos take the canon per repository"
jq -e '.always_exclude.estate_class | index("out-of-scope")' "$PLAN" >/dev/null \
  || die "plan does not exclude estate_class=out-of-scope"
grep -qi gate-change-approved <<<"$(jq -c .rulesets "$PLAN")" && die "plan rulesets mention gate-change-approved"

classes="$(jq -c '.properties[] | select(.property_name=="estate_class") | .allowed_values' "$SCHEMA")"
areas="$(jq -c '.properties[] | select(.property_name=="estate_area") | .allowed_values' "$SCHEMA")"
mkdir -p "$OUT/$OWNER"
printf 'state\towner\truleset\tdetail\n'

n="$(jq '.rulesets | length' "$PLAN")"
for i in $(seq 0 $((n - 1))); do
  entry="$(jq -c ".rulesets[$i]" "$PLAN")"
  canon="$ROOT/$(jq -r .canon <<<"$entry")"
  [ -f "$canon" ] || die "canon missing: $canon"
  grep -qi 'gate-change-approved' "$canon" && die "$canon mentions gate-change-approved"
  body="$(jq -c 'del(.id, .source, .source_type, .created_at, .updated_at, ._links, .node_id, .current_user_can_bypass)' "$canon")"
  name="$(jq -r .name <<<"$body")"

  # Every class and area named must be a schema value.
  jq -e --argjson c "$classes" --argjson a "$areas" '
    ((.include_classes | if . == "~ALL" then [] else . end) | all(. as $x | $c | index($x)))
    and ((.exclude_areas // []) | all(. as $x | $a | index($x)))' <<<"$entry" >/dev/null \
    || die "$name: a class or area not in the schema"

  state=PLANNED detail=""
  # An EXISTING org ruleset is rendered only from its live object: without it
  # the body would carry the canon's bypass list and so drop the live actors.
  if [ "$(jq -r '.existing_org_ruleset // empty' <<<"$entry")" != "" ] && { [ -z "$LIVE" ] || [ ! -f "$LIVE/$name.json" ]; }; then
    printf '%s\t%s\t%s\t%s\n' NEEDS-LIVE "$OWNER" "$name" "existing org ruleset: pass --live with $name.json (GET /orgs/$OWNER/rulesets/{id}); no body rendered"
    rm -f "$OUT/$OWNER/$name.json"
    continue
  fi
  if [ -n "$LIVE" ] && [ -f "$LIVE/$name.json" ]; then
    live_bp="$(jq -c '.bypass_actors // []' "$LIVE/$name.json")"
    body="$(jq -c --argjson bp "$live_bp" '.bypass_actors = $bp' <<<"$body")"
    cnt="$(jq 'length' <<<"$live_bp")"
    [ "$cnt" -eq 0 ] || { state=BYPASS-HELD; detail="live bypass_actors kept verbatim ($cnt); removal is an owner decision"; }
  else
    [ "$(jq '.bypass_actors | length' <<<"$body")" -eq 0 ] \
      || die "$name: canon carries bypass actors and no live object was given; refusing to create a bypassable org ruleset"
  fi

  include="$(jq -c --arg stage "$STAGE" '
      [ (if .include_classes == "~ALL" then empty
         else {name: "estate_class", property_values: .include_classes, source: "custom"} end),
        ((.require_property // {}) | to_entries[] | {name: .key, property_values: [.value], source: "custom"}),
        # The ring only gates a NEW ruleset. An existing one already covers
        # every repository; a ring condition on it would NARROW protection
        # from the whole organisation to the canary.
        (if $stage == "all" or (.existing_org_ruleset // null) != null then empty
         else {name: "settings_ring", property_values: (if $stage == "canary" then ["canary"] else ["canary", "ring-1"] end), source: "custom"} end) ]' <<<"$entry")"
  if [ "$(jq -r '.existing_org_ruleset // empty' <<<"$entry")" != "" ] && [ "$STAGE" != all ] && [ "$state" = PLANNED ]; then
    state=UPDATE-NO-NARROW
    detail="existing org ruleset: no ring condition (never narrows); stage=$STAGE"
  fi
  # Report-only classes (shared-joshua: his scheme) must not have rules
  # change under them. A NEW ruleset therefore excludes them, so it never
  # starts applying to them; an EXISTING one keeps its live coverage of them,
  # because adding the exclusion would remove protection they already have.
  exclude="$(jq -c --argjson plan "$(cat "$PLAN")" '
      ((.existing_org_ruleset // null) == null) as $new
      | [ {name: "estate_class",
           property_values: ($plan.always_exclude.estate_class
                             + (if $new then ($plan.report_only_classes // []) else [] end) | unique),
           source: "custom"},
        (if (.exclude_areas // []) | length > 0 then {name: "estate_area", property_values: .exclude_areas, source: "custom"} else empty end) ]' <<<"$entry")"
  # An EXISTING ruleset keeps its live coverage of report-only classes. Read
  # that coverage from the live conditions per class: yes, no, or unknown
  # (selected by repository name or id, or by another property). Unknown is
  # held, never guessed. A covered class is added to a class-list include; an
  # include on another property (linear_history_ready) cannot keep it, since
  # include conditions are ANDed, so that ruleset is held for the owner.
  if [ "$(jq -r '.existing_org_ruleset // empty' <<<"$entry")" != "" ]; then
    cov="$(jq -c --argjson ro "$(jq -c '.report_only_classes // []' "$PLAN")" --argjson exc "$exclude" '
      .conditions as $k
      | def cov($c):
          if $k.repository_id then "unknown"
          elif $k.repository_name then
            (if ($k.repository_name.include == ["~ALL"]) and (($k.repository_name.exclude // []) | length == 0)
             then "yes" else "unknown" end)
          elif $k.repository_property then
            ($k.repository_property.include // []) as $i | ($k.repository_property.exclude // []) as $e
            | if any($e[]; .name == "estate_class" and any(.property_values[]; . == $c)) then "no"
              # A live exclusion on another property (an area) makes coverage vary
              # within the class; unless the render keeps it, the update would
              # newly enforce on those repositories.
              elif any($e[]; .name != "estate_class" and (. as $x | any($exc[]; .name == $x.name and (($x.property_values - .property_values) | length == 0)) | not)) then "unknown"
              elif any($i[]; .name != "estate_class") then "unknown"
              elif any($i[]; .name == "estate_class") then
                (if any($i[]; .name == "estate_class" and any(.property_values[]; . == $c)) then "yes" else "no" end)
              else "yes" end
          else "yes" end;
        [$ro[] | {class: ., cov: cov(.)}]' "$LIVE/$name.json")" || die "$name: could not read live coverage"
    unknown="$(jq -r '[.[] | select(.cov == "unknown") | .class] | join(",")' <<<"$cov")"
    kept="$(jq -c '[.[] | select(.cov == "yes") | .class]' <<<"$cov")"
    # Exclusions on another property that the render adds and the live ruleset
    # lacks. A jq failure is a refusal, never "nothing added".
    added_exc="$(jq -r --slurpfile l "$LIVE/$name.json" '
      (($l[0].conditions.repository_property.exclude) // []) as $le
      | [.[] | select(.name != "estate_class") | . as $x
         | ($x.property_values - ([$le[] | select(.name == $x.name) | .property_values[]])) as $new
         | select($new | length > 0) | "\($x.name)=\($new | join(","))"] | join(" ")' <<<"$exclude")" \
      || die "$name: could not compare exclusions with the live ruleset"
    # What the rule does over the repositories it covers: its ref selector,
    # enforcement and rules. Report-only classes have nothing change under
    # them, so any difference from the live ruleset is listed (and held below
    # when such a class is covered).
    changed="$(jq -r --slurpfile l "$LIVE/$name.json" '
      def norm: {include: ((.include // []) | sort), exclude: ((.exclude // []) | sort)};
      def rules: (.rules // []) | sort_by(.type);
      $l[0] as $live
      | (.conditions.ref_name // {include: ["~ALL"], exclude: []}) as $mine
      | [ (if (.target // "") != ($live.target // "")
           then "target \($live.target // "unset") -> \(.target // "unset")" else empty end),
          (if ($mine | norm) != ($live.conditions.ref_name // {} | norm)
           then "ref \($live.conditions.ref_name.include // [] | join(",")) -> \($mine.include // [] | join(","))" else empty end),
          (if (.enforcement // "") != ($live.enforcement // "")
           then "enforcement \($live.enforcement // "unset") -> \(.enforcement // "unset")" else empty end),
          (if rules != ($live | rules)
           then "rules [\($live | rules | map(.type) | join(","))] -> [\(rules | map(.type) | join(","))]" else empty end) ]
      | join("; ")' <<<"$body")" \
      || die "$name: could not compare the ruleset with the live one"
    held=""
    if [ -n "$unknown" ]; then
      held="live coverage of report-only class(es) $unknown cannot be read by class (repository names, ids or another property); no body rendered"
    elif [ "$(jq 'length' <<<"$kept")" -gt 0 ] && jq -e 'any(.[]; .name != "estate_class")' <<<"$include" >/dev/null; then
      held="live ruleset covers report-only $(jq -r 'join(",")' <<<"$kept"); the added $(jq -r '[.[] | select(.name != "estate_class") | .name] | join(",")' <<<"$include") condition would drop them (owner decision); no body rendered"
    elif [ "$(jq 'length' <<<"$kept")" -gt 0 ] && [ -n "$changed" ]; then
      held="live ruleset covers report-only $(jq -r 'join(",")' <<<"$kept"); the update would change $changed (owner decision); no body rendered"
    elif [ "$(jq 'length' <<<"$kept")" -gt 0 ] && [ -n "$added_exc" ]; then
      # An exclusion the live ruleset lacks would take the floor from the
      # report-only repositories that carry it.
      held="live ruleset covers report-only $(jq -r 'join(",")' <<<"$kept"); the added exclusion $added_exc would remove it from those repositories (owner decision); no body rendered"
    else
      include="$(jq -c --argjson k "$kept" 'map(if .name == "estate_class" then .property_values = (.property_values + $k | unique) else . end)' <<<"$include")"
      # A class the live ruleset leaves out stays out: excluded, and never in a
      # class-list include, so the update never starts covering it.
      gone="$(jq -c '[.[] | select(.cov == "no") | .class]' <<<"$cov")"
      include="$(jq -c --argjson g "$gone" 'map(if .name == "estate_class" then .property_values -= $g else . end)' <<<"$include")"
      exclude="$(jq -c --argjson g "$gone" 'map(if .name == "estate_class" then .property_values = (.property_values + $g | unique) else . end)' <<<"$exclude")"
    fi
    if [ -n "$held" ]; then
      printf '%s\t%s\t%s\t%s\n' HELD-COVERAGE "$OWNER" "$name" "$held"
      rm -f "$OUT/$OWNER/$name.json"
      continue
    fi
  fi
  body="$(jq -c --argjson inc "$include" --argjson exc "$exclude" '
      .conditions = {ref_name: (.conditions.ref_name // {include: ["~ALL"], exclude: []}),
                     repository_property: {include: $inc, exclude: $exc}}' <<<"$body")"

  # Final guard on the rendered body, whatever happened above.
  grep -qi 'gate-change-approved' <<<"$body" && die "$name: rendered body mentions gate-change-approved"
  jq . <<<"$body" > "$OUT/$OWNER/$name.json"
  printf '%s\t%s\t%s\t%s\n' "$state" "$OWNER" "$name" "${detail:-stage=$STAGE; existing=$(jq -r '.existing_org_ruleset // "none"' <<<"$entry")}"
done
