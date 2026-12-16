#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# classify-allowlist-census.sh — turn live-allowlist-census.sh output
# (census.jsonl) into counts with denominators, the repos that break Rust CI,
# the repos that block the standards-reusable rename rollout, other drift, and
# one DRY-RUN widen command per drifted repo. Read-only; never emits an apply flag
# (applying is the owner's decision).
#
# USAGE  bash scripts/classify-allowlist-census.sh census.jsonl [--canon canon.json]
#        (markdown on stdout). Pass the same --canon the census used so the emitted
#        widen commands address the drift that was measured.

# EXIT   0 classified   1 usage error   2 unreadable/invalid input
set -euo pipefail
IN="${1:-}"; CANON=""
if [ "${2:-}" = --canon ]; then CANON="${3:?--canon needs a path}"; elif [ -n "${2:-}" ]; then echo "unknown argument: $2" >&2; exit 1; fi
[ -n "$IN" ] && [ -f "$IN" ] || { echo "usage: classify-allowlist-census.sh census.jsonl [--canon canon.json]" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }
jq -e -s 'length > 0 and all(.[]; type=="object" and (.repo|type)=="string"
          and (.status|IN("covered","drift","not_selected","unknown")))' "$IN" >/dev/null 2>&1 ||
  { echo "classify: $IN is empty or not valid census.jsonl" >&2; exit 2; }

jq -r -s --arg canon "$CANON" '
  def lc: ascii_downcase;
  def rust: select(lc | startswith("swatinem/rust-cache@"));
  def stdp: select(. == "metadatastician/standards/.github/workflows/*@*");
  def isrust: any(.missing_canon[]; (lc | startswith("swatinem/rust-cache@")));
  def isstd:  any(.missing_canon[]; . == "metadatastician/standards/.github/workflows/*@*");
  def other:  [.missing_canon[] | select((lc | startswith("swatinem/rust-cache@") | not) and (. != "metadatastician/standards/.github/workflows/*@*"))];
  . as $all
  | ($all | length) as $n
  | ($all | map(select(.status=="drift"))) as $d
  | ($all | map(select(.status=="unknown"))) as $u
  | ($all | map(select(.status=="covered" or .status=="drift"))) as $sel
  | "# Live Actions allowlist census — classification\n",
    "Denominators are repositories in the census (\($n)). No percentages.\n",
    "| group | count | of |",
    "|---|---|---|",
    "| censused | \($n) | \($n) |",
    "| selected posture, read | \($sel|length) | \($n) |",
    "| covered (no canon entry missing) | \($all|map(select(.status=="covered"))|length) | \($sel|length) selected |",
    "| drift (missing >= 1 canon entry) | \($d|length) | \($sel|length) selected |",
    "| not selected (all / local_only / disabled) | \($all|map(select(.status=="not_selected"))|length) | \($n) |",
    "| UNKNOWN (could not be read; NOT counted as covered) | \($u|length) | \($n) |",
    "| sha_pinning_required not true (selected, read) | \($sel|map(select(.sha_pinning_required != true))|length) | \($sel|length) selected |",
    "| github_owned_allowed false (selected, read) | \($sel|map(select(.github_owned_allowed==false))|length) | \($sel|length) selected |",
    "| verified_allowed false (selected, read) | \($sel|map(select(.verified_allowed==false))|length) | \($sel|length) selected |",
    "",
    "## Missing `Swatinem/rust-cache@*` (breaks Rust CI at startup)",
    ( ($d|map(select(isrust))) as $x
      | "\($x|length) of \($d|length) drifted repos.",
        ($x[] | "- \(.repo) — missing: \([.missing_canon[]|rust]|join(", "))") ),
    "",
    "## Missing the standards reusable pattern (blocks the rename rollout)",
    ( ($d|map(select(isstd))) as $x
      | "\($x|length) of \($d|length) drifted repos.",
        ($x[] | "- \(.repo)") ),
    "",
    "## Other missing canon entries",
    ( ($d|map(select((other|length)>0))) as $x
      | "\($x|length) of \($d|length) drifted repos.",
        ($x[] | "- \(.repo) — \(other|join(", "))") ),
    "",
    "## UNKNOWN (unreadable; no command offered)",
    ( "\($u|length) repos.",
      ($u[] | "- \(.repo) — stage \(.failed_stage), HTTP \(.http_status)") ),
    "",
    "## Dry-run widen commands (one per drifted repo; dry runs only; applying is the owner decision)",
    ( ($d | map(.repo) | sort[]) | "scripts/widen-actions-allowlist.sh \(.)" + (if $canon == "" then "" else " " + ($canon|@sh) end) )
' "$IN"
