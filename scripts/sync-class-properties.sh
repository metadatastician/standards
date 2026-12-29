#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# sync-class-properties.sh -- carry each repository's settings class from
# chora-registry to the places that act on it.
#
# ONE SOURCE OF TRUTH
#   Class comes only from the registry seed, as placements in the strict,
#   single-membership scheme `settings-class` (docs/settings/BASELINE-REVIEW.adoc
#   section 2, O-13). The rollout ring comes only from config/settings/canary.txt.
#   This script copies; it never decides a class.
#
# WHAT IT PRODUCES
#   --emit-map FILE   the class map the applier reads for every owner:
#                     {"repos": {"owner/name": {"class", "areas", "chora_id", "ring",
#                                                 "linear_history_ready", "linear_history_source"
#                                                 (only where ruled or measured)}}}
#   stdout            TSV rows for the native arm (organisations):
#                     STATE <TAB> repo <TAB> property <TAB> expected <TAB> actual
#                       DRIFT     property differs (written with --apply)
#                       UNCLASSIFIED  no settings-class placement in the registry
#                       SKIP      never touched (007, out-of-scope)
#                       FIXED / FAIL  results of --apply
#   A registry entry with :status gone names no repository. It is left out of
#   the map and the report, and a stderr line names it.
#   The user account (per-repo arm) has no custom properties; its repositories
#   appear only in the map.
#
# FAIL CLOSED
#   * the seed must pass deed_lint --ast-json, or exit 2;
#   * a settings-class scheme that is not strict and single, a category that is
#     not an allowed value of estate_class, or a repository with two
#     settings-class placements: exit 2, nothing written;
#   * an owner whose live owner.type disagrees with config/settings/properties/
#     owners.json: exit 2 before any write;
#   * a property read that fails: exit 2 before any write.
#
# LINEAR HISTORY (O8)
#   linear_history_ready comes from two places. A ruling in
#   config/settings/properties/linear-history-ready.json always wins. Otherwise
#   --linear-history CENSUS (the --out of scripts/census-linear-history.sh,
#   {"owner/name": true|false|null}) supplies the measured value; null, or a
#   repository the census does not name, stays unknown and the applier holds
#   allow_merge_commit. A census entry the registry does not hold is ignored
#   (reported on stderr); a census value that is not true, false or null
#   refuses the run (exit 2). A ruling that differs from the census is kept
#   and reported on stderr.
#
# NEVER
#   reads or writes 007 or an out-of-scope repository; writes a property not in
#   config/settings/properties/schema.json; deletes a property or a value.
#
# KILL SWITCH
#   config/settings/APPLY-KILL present, or SETTINGS_APPLY_KILL=1: --apply is
#   refused (exit 0 with a KILLED row); the report still runs.
#
# USAGE
#   scripts/sync-class-properties.sh --seed PATH [--emit-map FILE] [--owners a,b] [--apply]
#                                     [--linear-history CENSUS]
#   scripts/sync-class-properties.sh --seed PATH --emit-map FILE --map-only   # no GitHub call
#
# EXIT  0 report printed or every write read back; 1 a write failed; 2 refused.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
SCHEMA="${SCHEMA:-$ROOT/config/settings/properties/schema.json}"
OWNERS_CFG="${OWNERS_CFG:-$ROOT/config/settings/properties/owners.json}"
CANARY="${CANARY:-$ROOT/config/settings/canary.txt}"
GCRYPT="${GCRYPT:-$ROOT/config/rulesets/gcrypt-vault-class.txt}"
LHR_CFG="${LHR_CFG:-$ROOT/config/settings/properties/linear-history-ready.json}"
KILL_FILE="${KILL_FILE:-$ROOT/config/settings/APPLY-KILL}"
DEED_LINT="${DEED_LINT:-$ROOT/1-formats/deed/tools/deed_lint.js}"
BUN="${BUN:-bun}"
WRITE_PAUSE="${WRITE_PAUSE:-1}"

die() { echo "sync-class-properties: $*" >&2; exit 2; }

SEED="" MAP="" OWNERS="" APPLY=0 MAP_ONLY=0 CENSUS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --seed) SEED="${2:-}"; shift 2 ;;
    --emit-map) MAP="${2:-}"; shift 2 ;;
    --owners) OWNERS="${2:-}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --map-only) MAP_ONLY=1; shift ;;
    --linear-history) CENSUS="${2:-}"; shift 2 ;;
    -h|--help) sed -n '3,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
[ -n "$SEED" ] && [ -f "$SEED" ] || die "--seed needs the registry seed (verisim/seed/chora-registry_praxis.deed)"
command -v jq >/dev/null || die "jq not found"
for f in "$SCHEMA" "$OWNERS_CFG" "$CANARY" "$GCRYPT" "$LHR_CFG"; do [ -f "$f" ] || die "missing: $f"; done

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

"$BUN" "$DEED_LINT" --ast-json "$SEED" > "$WORK/seed.json" 2>"$WORK/lint.err" \
  || die "seed fails deed_lint: $(head -3 "$WORK/lint.err" | tr '\n' ' ')"

ALLOWED_CLASSES="$(jq -c '.properties[] | select(.property_name=="estate_class") | .allowed_values' "$SCHEMA")"
canary_list="$(grep -v '^[[:space:]]*\(#\|$\)' "$CANARY" | jq -R . | jq -sc .)"
gcrypt_list="$(grep -v '^[[:space:]]*\(#\|$\)' "$GCRYPT" | jq -R . | jq -sc .)"
# linear_history_ready (O8): each entry a boolean with the ruling that set it.
jq -e '(.repos | type == "object")
       and all(.repos[]; (.value | type) == "boolean"
                         and ((.ruling // "") | type == "string" and length > 0))' "$LHR_CFG" >/dev/null 2>&1 \
  || die "$LHR_CFG: every repos entry needs a boolean value and a ruling"
lhr_map="$(jq -c '.repos | map_values(.value)' "$LHR_CFG")" || die "could not read $LHR_CFG"
# The measured census (scripts/census-linear-history.sh): true, false or null each.
census_map='{}'
if [ -n "$CENSUS" ]; then
  [ -f "$CENSUS" ] || die "--linear-history: not found: $CENSUS"
  jq -e 'type == "object" and all(.[]; . == true or . == false or . == null)' "$CENSUS" >/dev/null 2>&1 \
    || die "$CENSUS: must be {\"owner/name\": true|false|null}"
  census_map="$(jq -c . "$CENSUS")" || die "could not read $CENSUS"
fi

# ── Read the seed into a flat list ────────────────────────────────────────
# AST: ["clause", name, [members…]]; a field is ["field", name, [type, value]].
jq -c --argjson canary "$canary_list" --argjson gcrypt "$gcrypt_list" --argjson lhr "$lhr_map" --argjson census "$census_map" '
  def fields: map(select(.[0]=="field") | {(.[1]): .[2][1]}) | add // {};
  def clauses($n): map(select(.[0]=="clause" and .[1]==$n) | .[2]);
  (.items | clauses("scheme") | map(fields) | map(select(.id=="settings-class"))) as $sc
  | {scheme: ($sc[0] // null),
     categories: (.items | clauses("scheme") | map(select(fields.id=="settings-class")) | .[0] // []
                  | clauses("category") | map(fields.id)),
     # :status gone (chora-registry): no repository exists at that path. The
     # registry keeps the entry so its id is never reused; nothing here is
     # read, mapped or written for it.
     gone: [ .items | clauses("repo")[] | fields | select(.status == "gone") | .owner + "/" + .name ],
     repos: [ .items | clauses("repo")[] as $r
              | ($r | fields) as $f
              | select($f.status != "gone")
              | ($r | clauses("placement") | map(fields)) as $p
              | ($f.owner + "/" + $f.name) as $full
              | {repo: $full, chora_id: $f.uuid,
                 classes: [$p[] | select(.scheme=="settings-class") | .category],
                 areas: ([ (if any($p[]; .scheme=="clade-12" and .category=="fv") then "proof" else empty end),
                           (if ($gcrypt | index($full)) then "gcrypt-vault" else empty end) ]),
                 ring: (if ($canary | index($full)) then "canary" else "all" end),
                 # A ruling wins; then a measured (non-null) census value; else unknown.
                 lhr: (if ($lhr | has($full)) then $lhr[$full]
                       elif ($census[$full] | type) == "boolean" then $census[$full]
                       else null end),
                 lhr_source: (if ($lhr | has($full)) then "ruling"
                              elif ($census[$full] | type) == "boolean" then "census"
                              else null end)} ] }
' "$WORK/seed.json" > "$WORK/flat.json" || die "could not read the seed AST"
gone="$(jq -r '.gone | join(" ")' "$WORK/flat.json")" || die "could not read the gone entries"
[ -z "$gone" ] || echo "sync-class-properties: skipped, :status gone in the registry: $gone" >&2

# ── Validate the scheme (strict, single, known categories) ────────────────
if [ "$(jq '.scheme != null' "$WORK/flat.json")" = true ]; then
  [ "$(jq -r '.scheme.kind' "$WORK/flat.json")" = strict ] || die "scheme settings-class must be :kind strict"
  [ "$(jq -r '.scheme.membership' "$WORK/flat.json")" = single ] || die "scheme settings-class must be :membership single"
  # Bind each value before switching jq input; a jq failure is a refusal, never "nothing found".
  bad="$(jq -r --argjson a "$ALLOWED_CLASSES" '.categories[] as $c | select(($a | index($c)) == null) | $c' "$WORK/flat.json")" \
    || die "could not check settings-class categories"
  [ -z "$bad" ] || die "settings-class category not an allowed estate_class value: $bad"
fi
dup="$(jq -r '[.repos[].repo] | group_by(.) | map(select(length > 1) | .[0]) | .[]' "$WORK/flat.json")" || die "could not check for duplicate records"
[ -z "$dup" ] || die "repository recorded more than once in the seed: $(tr '\n' ' ' <<<"$dup")"
multi="$(jq -r '.repos[] | select((.classes | length) > 1) | .repo' "$WORK/flat.json")" || die "could not check placements"
[ -z "$multi" ] || die "repository with more than one settings-class placement (strict single): $(tr '\n' ' ' <<<"$multi")"
undeclared="$(jq -r '. as $d | .repos[] | select((.classes | length) == 1) | .classes[0] as $c | select(($d.categories | index($c)) == null) | .repo' "$WORK/flat.json")" \
  || die "could not check settings-class placements"
[ -z "$undeclared" ] || die "placement in a settings-class category the scheme does not declare: $(tr '\n' ' ' <<<"$undeclared")"
stray_lhr="$(jq -r --argjson l "$lhr_map" '[.repos[].repo] as $have | $l | keys[] | . as $k | select(any($have[]; . == $k) | not)' "$WORK/flat.json")" \
  || die "could not check $LHR_CFG against the registry"
[ -z "$stray_lhr" ] || die "linear_history_ready names a repository the registry does not hold: $(tr '\n' ' ' <<<"$stray_lhr")"
if [ -n "$CENSUS" ]; then
  # A census run on an older map can name a repository the registry has since
  # dropped. It can never reach the map, so it is reported, not refused.
  stray_census="$(jq -r --argjson c "$census_map" '[.repos[].repo] as $have | $c | keys[] | . as $k | select(any($have[]; . == $k) | not)' "$WORK/flat.json")" \
    || die "could not check $CENSUS against the registry"
  [ -z "$stray_census" ] || echo "sync-class-properties: census entries not in the registry, ignored: $(tr '\n' ' ' <<<"$stray_census")" >&2
  overruled="$(jq -r --argjson c "$census_map" --argjson l "$lhr_map" '
    $l | to_entries[] | select(($c[.key] | type) == "boolean" and $c[.key] != .value)
    | "\(.key) (ruled \(.value), census \($c[.key]))"' <<<'null')" || die "could not compare rulings with $CENSUS"
  [ -z "$overruled" ] || echo "sync-class-properties: ruling kept over the census: $(tr '\n' ' ' <<<"$overruled")" >&2
fi

# ── The class map (every owner) ───────────────────────────────────────────
if [ -n "$MAP" ]; then
  census_sha=""; [ -z "$CENSUS" ] || census_sha="$(sha256sum "$CENSUS" | cut -d' ' -f1)"
  jq --arg seed "$SEED" --arg sha "$(sha256sum "$SEED" | cut -d' ' -f1)" --arg census "$CENSUS" --arg csha "$census_sha" '
    {version: 1, generated_from: ({seed: $seed, sha256: $sha}
                                  + (if $census == "" then {} else {linear_history_census: {path: $census, sha256: $csha}} end)),
     repos: (.repos | map(select((.repo | split("/")[1]) != "007"))
             | map({key: .repo, value: ({class: (.classes[0] // null), areas, chora_id, ring}
                                         + (if .lhr == null then {}
                                            else {linear_history_ready: .lhr, linear_history_source: .lhr_source} end))})
             | from_entries)}
  ' "$WORK/flat.json" > "$MAP" || die "could not write $MAP"
fi

# ── Native arm: compare (and with --apply write) org properties ───────────
# --map-only stops here: the class map, and no GitHub call at all.
if [ "$MAP_ONLY" -eq 1 ]; then
  [ "$APPLY" -eq 0 ] || die "--map-only and --apply exclude each other"
  [ -n "$MAP" ] || die "--map-only needs --emit-map"
  exit 0
fi
row() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-}" "${5:-}"; }
printf 'state\trepo\tproperty\texpected\tactual\n'
[ -n "$OWNERS" ] || OWNERS="$(jq -r '.owners | to_entries[] | select(.value.arm=="native") | .key' "$OWNERS_CFG" | paste -sd, -)"
PLAN="$WORK/plan.jsonl"; : > "$PLAN"
IFS=',' read -r -a owner_list <<<"$OWNERS"
for o in "${owner_list[@]}"; do
  [ -n "$o" ] || continue
  arm="$(jq -r --arg o "$o" '.owners[$o].arm // "unknown"' "$OWNERS_CFG")"
  [ "$arm" = native ] || { echo "Owner $o is $arm: class map only" >&2; continue; }
  want_type="$(jq -r --arg o "$o" '.owners[$o].type' "$OWNERS_CFG")"
  checked_type=0
  while IFS= read -r rec; do
    r="$(jq -r .repo <<<"$rec")"
    name="${r#*/}"
    [ "$name" = 007 ] && { row SKIP "$r" "-" "" "never touched (007)"; continue; }
    cls="$(jq -r '.classes[0] // empty' <<<"$rec")"
    if [ "$cls" = out-of-scope ]; then
      # Never written: out-of-scope means "never touch, surface only". The org
      # rulesets exclude by this property, so until a person sets it the
      # repository stays under them. Surfaced so that is never silent.
      row PROPERTY-NEEDED "$r" estate_class out-of-scope "set by a person (never written by this script); until then org rulesets still apply"
      continue
    fi
    live="$(gh api "repos/$r")" || die "could not read $r"
    if [ "$checked_type" -eq 0 ]; then
      t="$(jq -r .owner.type <<<"$live")"
      [ "$t" = "$want_type" ] || die "owner $o is $t live, $want_type in owners.json"
      checked_type=1
    fi
    vals="$(gh api "repos/$r/properties/values")" || die "could not read properties of $r"
    cur() { jq -r --arg p "$1" '(map(select(.property_name==$p))[0].value) // "UNSET" | if type=="array" then (sort|join(",")) else tostring end' <<<"$vals"; }
    if [ -z "$cls" ]; then
      row UNCLASSIFIED "$r" estate_class "" "$(cur estate_class)"
    elif [ "$(cur estate_class)" != "$cls" ]; then
      row DRIFT "$r" estate_class "$cls" "$(cur estate_class)"
      jq -nc --arg o "$o" --arg r "$name" --arg v "$cls" '{owner:$o, repo:$r, property:"estate_class", value:$v}' >> "$PLAN"
    fi
    # This script owns only the registry-derived areas (proof, gcrypt-vault).
    # Every other live value (product, template-source, org-meta, mirror) is
    # sourced elsewhere and is carried over untouched.
    live_areas="$(jq -c '(map(select(.property_name=="estate_area"))[0].value) // [] | if type=="array" then . else [.] end' <<<"$vals")"
    want_areas="$(jq -c --argjson l "$live_areas" '([$l[] | select(. != "proof" and . != "gcrypt-vault")] + .areas) | unique' <<<"$rec")"
    areas="$(jq -r 'join(",")' <<<"$want_areas")"
    if [ "$(jq -c 'sort' <<<"$live_areas")" != "$want_areas" ]; then
      row DRIFT "$r" estate_area "$areas" "$(cur estate_area)"
      # An empty set is cleared with null, never sent as [].
      jq -nc --arg o "$o" --arg r "$name" --argjson v "$want_areas" \
        '{owner:$o, repo:$r, property:"estate_area", value:(if $v == [] then null else $v end)}' >> "$PLAN"
    fi
    for p in ring chora_id; do
      prop="$p"; [ "$p" = ring ] && prop=settings_ring
      v="$(jq -r --arg p "$p" '.[$p]' <<<"$rec")"
      if [ "$(cur "$prop")" != "$v" ]; then
        row DRIFT "$r" "$prop" "$v" "$(cur "$prop")"
        jq -nc --arg o "$o" --arg r "$name" --arg p "$prop" --arg v "$v" '{owner:$o, repo:$r, property:$p, value:$v}' >> "$PLAN"
      fi
    done
    # linear_history_ready: only where config/settings/properties/
    # linear-history-ready.json rules it; an unruled repository is left as is.
    v="$(jq -r '.lhr | if . == null then "" else tostring end' <<<"$rec")"
    if [ -n "$v" ] && [ "$(cur linear_history_ready)" != "$v" ]; then
      row DRIFT "$r" linear_history_ready "$v" "$(cur linear_history_ready)"
      jq -nc --arg o "$o" --arg r "$name" --arg v "$v" '{owner:$o, repo:$r, property:"linear_history_ready", value:$v}' >> "$PLAN"
    fi
  done < <(jq -c --arg o "$o" '.repos[] | select(.repo | startswith($o + "/"))' "$WORK/flat.json")
done

n="$(wc -l < "$PLAN" | tr -d ' ')"
echo "Property writes planned: $n" >&2
[ "$APPLY" -eq 1 ] || exit 0
if [ -e "$KILL_FILE" ] || [ "${SETTINGS_APPLY_KILL:-0}" = 1 ]; then
  row KILLED "-" "-" "" "kill switch set: no property written"; exit 0
fi

# Every planned property must be one the schema defines.
known="$(jq -c '[.properties[].property_name]' "$SCHEMA")"
jq -e --argjson k "$known" -s 'all(.[]; .property as $p | $k | index($p))' "$PLAN" >/dev/null \
  || die "plan names a property the schema does not define"

failed=0
while IFS= read -r w; do
  o="$(jq -r .owner <<<"$w")"; name="$(jq -r .repo <<<"$w")"; p="$(jq -r .property <<<"$w")"
  jq -c '{repository_names: [.repo], properties: [{property_name: .property, value: .value}]}' <<<"$w" \
    | gh api -X PATCH "orgs/$o/properties/values" --input - >/dev/null 2>"$WORK/err" \
    || { row FAIL "$o/$name" "$p" "" "PATCH rejected: $(tr '\n' ' ' < "$WORK/err")"; failed=1; continue; }
  sleep "$WRITE_PAUSE"
  got="$(gh api "repos/$o/$name/properties/values" --jq "map(select(.property_name==\"$p\"))[0].value | if type==\"array\" then (sort|join(\",\")) else tostring end")" \
    || { row FAIL "$o/$name" "$p" "" "could not read back"; failed=1; continue; }
  exp="$(jq -r '.value | if type=="array" then (sort|join(",")) else tostring end' <<<"$w")"
  if [ "$got" = "$exp" ]; then row FIXED "$o/$name" "$p" "$exp" "$got"
  else row FAIL "$o/$name" "$p" "$exp" "read back $got"; failed=1; fi
done < "$PLAN"
exit "$failed"
