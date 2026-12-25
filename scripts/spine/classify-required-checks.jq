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
# protection, gives class UNKNOWN carrying the status codes. Never a guessed class.
def gate: ["CI / gate","CI/gate"];
def adminish: (.actor_type=="RepositoryRole" and .actor_id==5) or .actor_type=="OrganizationAdmin";
def canbypass: adminish and (.bypass_mode=="always" or .bypass_mode=="pull_request");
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
  | ([ $rs[] | select(.target=="branch" and (.enforcement=="disabled" or .enforcement=="evaluate")
                      and ([ .rules[]? | select(.type=="required_status_checks"
                                                and ((.parameters.required_status_checks // [])|length) > 0) ] | length > 0)) ]) as $dormant
  | ( ([ $rcrs[] | select([ .bypass_actors[]? | select(canbypass) ] | length > 0) ] | length > 0)
      or ($prot != null and ((($prot.required_status_checks.contexts // []) + ($prot.required_status_checks.checks // [])) | length) > 0 and (($prot.enforce_admins.enabled // false) | not)) ) as $bypass
  | { repo: $in.repo, default_branch: $in.default_branch,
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
