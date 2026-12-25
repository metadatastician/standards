# SPDX-License-Identifier: MPL-2.0
# classify-required-checks.jq -- PURE classifier: raw API captures in, one record out.
# No I/O, no clock: the same input always gives the same record (testable by fixture).
#
# Input (built by census-required-checks.sh):
#   { repo, default_branch,
#     status: { repo, rules, rulesets, protection },      # HTTP status of each GET, or "ERR"
#     rules:  [ ...rules/branches/<default> ],             # effective rules (active only)
#     rulesets: [ ...ruleset detail objects, id/name/enforcement/target/bypass_actors/rules ],
#     protection: { ... } | null }                          # classic branch protection
#
# FAIL CLOSED: any status that is not 200 for repo/rules/rulesets, or not 200/404 for
# protection, gives class UNKNOWN carrying the status codes. So does a disabled or evaluate
# ruleset whose ref pattern is not decided here (ref-pattern=rs<id>). Never a guessed class.
def gate: ["CI / gate","CI/gate"];
def adminish: (.actor_type=="RepositoryRole" and .actor_id==5) or .actor_type=="OrganizationAdmin";
def canbypass: adminish and (.bypass_mode=="always" or .bypass_mode=="pull_request");
# Does a ruleset ref pattern cover the branch? true, false, or null = NOT DECIDED HERE.
# GitHub's glob semantics are deliberately not re-implemented. Only what is certain is answered:
# the ~ tokens, a pattern with no metacharacter (exact ref), and a glob whose literal prefix
# already misses the ref. Everything else is null, and the classifier fails closed on it.
def refmatch($pat; $br):
  "refs/heads/\($br)" as $ref
  | if $pat=="~ALL" or $pat=="~DEFAULT_BRANCH" then true
    else ([ $pat | indices("*"), indices("?"), indices("["), indices("\\") ] | add | min) as $meta
      | if $meta == null then $pat == $ref
        elif ($ref | startswith($pat[0:$meta]) | not) then false
        else null end
    end;
def any3: if any(.[]; . == true) then true elif any(.[]; . == null) then null else false end;
# A ruleset with no ref_name condition is taken to apply.
def covers($br):
  (.conditions.ref_name // null) as $c
  | if $c == null then true
    else ([ ($c.include // [])[] | refmatch(.; $br) ] | any3) as $inc
      | ([ ($c.exclude // [])[] | refmatch(.; $br) ] | any3) as $exc
      | if $inc == false or $exc == true then false
        elif $inc == true and $exc == false then true
        else null end
    end;
def ctxs($r): [ $r[] | select(.type=="required_status_checks")
                | (.parameters.required_status_checks // [])[] | .context ];

. as $in
| ($in.status // {}) as $s
| ( [ "repo","rules","rulesets" ] | map(select(($s[.] // "ERR")|tostring != "200"))
    + (if (($s.protection // "ERR")|tostring) as $p | ($p=="200" or $p=="404") then [] else ["protection"] end) ) as $bad
| if ($bad|length) > 0 then
    { repo: $in.repo, default_branch: ($in.default_branch // null), class: "UNKNOWN",
      required_contexts: [], ci_gate: null, merge_queue: null, admin_bypass: null,
      error: ($bad | map(. + "=" + (($s[.] // "ERR")|tostring)) | join(",")) }
  else
    ($in.rules // []) as $eff
  | ($in.rulesets // []) as $rs
  | ($in.protection) as $prot
  | (ctxs($eff) + (if $prot then (($prot.required_status_checks.contexts // []) + [ ($prot.required_status_checks.checks // [])[] | .context ]) else [] end)
     | unique) as $contexts
  | ([ $eff[] | select(.type=="merge_queue") ] | length > 0) as $queue
  # rulesets that contribute an in-force required-checks rule
  | ([ $eff[] | select(.type=="required_status_checks") | .ruleset_id ] | unique) as $rcids
  | ([ $rs[] | select(.id as $i | $rcids | index($i)) ]) as $rcrs
  # non-active branch rulesets that require checks, with whether they cover the default branch (true|null)
  | ([ $rs[] | select(.target=="branch" and (.enforcement=="disabled" or .enforcement=="evaluate")
                      and ([ .rules[]? | select(.type=="required_status_checks"
                                                and ((.parameters.required_status_checks // [])|length) > 0) ] | length > 0))
              | {id, name, enforcement, covers: covers($in.default_branch)} ]) as $idle
  | ([ $idle[] | select(.covers == true) ]) as $dormant
  | ([ $idle[] | select(.covers == null) ]) as $undecided
  # GitHub omits bypass_actors for a reader without write access: that is "unknown", never "no bypass".
  | ([ $rcids[] | . as $i | ([ $rs[] | select(.id==$i) ] | first) ]) as $src
  | any($src[]; . == null or .bypass_actors == null) as $blind
  | ( any($src[] | (.bypass_actors? // [])[]; canbypass)
      or ($prot != null and ((($prot.required_status_checks.contexts // []) + ($prot.required_status_checks.checks // [])) | length) > 0 and (($prot.enforce_admins.enabled // false) | not)) ) as $proven
  | (if $proven then true elif $blind then "unknown" else false end) as $bypass
  # It would be NONE-ENFORCED or DISABLED-ONLY depending on a pattern we do not decide: say so.
  | if ($queue | not) and ($contexts|length) == 0 and ($dormant|length) == 0 and ($undecided|length) > 0 then
    { repo: $in.repo, default_branch: $in.default_branch, class: "UNKNOWN",
      required_contexts: [], ci_gate: null, merge_queue: null, admin_bypass: null,
      error: ("ref-pattern=" + ($undecided | map("rs" + (.id|tostring)) | join("+"))) }
  else
  { repo: $in.repo, default_branch: $in.default_branch,
      class: (if $queue then "QUEUE-ON"
              elif ($contexts|length) > 0 then "REQUIRED"
              elif ($dormant|length) > 0 then "DISABLED-ONLY"
              else "NONE-ENFORCED" end),
      required_contexts: $contexts,
      ci_gate: ([ $contexts[] | select(. as $c | gate | index($c)) ] | length > 0),
      merge_queue: $queue,
      admin_bypass: (if ($contexts|length) > 0 then $bypass else null end),
      required_checks_rulesets: [ $rcrs[] | {id,name,enforcement,source_type:(.source_type // null)} ],
      dormant_rulesets: [ $dormant[] | {id,name,enforcement} ],
      classic_protection: ($prot != null),
      error: null }
  end
  end
