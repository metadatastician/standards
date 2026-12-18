#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# settings-stage-select.sh -- the repositories of one owner that a rollout
# stage of the settings applier reaches.
#
#   scripts/settings-stage-select.sh STAGE OWNER CLASS-MAP [CANARY-FILE]
#
# Prints one owner/name per line on stdout, in sorted order.
#
# The class map (built from chora-registry) is the ONLY list. A repository
# that is not in the map is never selected, at any stage: the applier would
# otherwise fall back to a live estate_class property, which the registry no
# longer vouches for. So the canary roster is intersected with the map, and
# each roster entry the map lacks is reported on stderr as
#   NOT-IN-REGISTRY <TAB> owner/name
# and skipped.
#
# STAGE: dry-run | all  -> every map repository of OWNER
#        canary         -> canary.txt entries of OWNER that are also in the map
#        class:<c>      -> map repositories of OWNER whose class is <c>
# Exit 0 on success (an empty selection is success); 2 on bad input.
set -euo pipefail

die() { echo "settings-stage-select: $*" >&2; exit 2; }
[ "$#" -ge 3 ] || die "usage: STAGE OWNER CLASS-MAP [CANARY-FILE]"
STAGE="$1" OWNER="$2" MAP="$3" CANARY="${4:-config/settings/canary.txt}"
[ -n "$OWNER" ] || die "empty owner"
[ -f "$MAP" ] || die "class map not found: $MAP"
jq -e '.repos | type == "object"' "$MAP" >/dev/null 2>&1 || die "class map has no .repos object: $MAP"

case "$STAGE" in
  canary)
    [ -f "$CANARY" ] || die "canary list not found: $CANARY"
    roster="$(grep -v '^[[:space:]]*\(#\|$\)' "$CANARY" | sed "s/[[:space:]]*\$//" || true)"
    jq -r --arg o "$OWNER/" --arg roster "$roster" '
      ($roster | split("\n") | map(select(length > 0)) | unique) as $want
      | (.repos | keys) as $have
      | ($want[] | select(startswith($o))) as $r
      | if any($have[]; . == $r) then "SEL\t\($r)" else "NOT-IN-REGISTRY\t\($r)" end' "$MAP" |
      while IFS=$'\t' read -r tag r; do
        if [ "$tag" = SEL ]; then printf '%s\n' "$r"; else printf 'NOT-IN-REGISTRY\t%s\n' "$r" >&2; fi
      done
    ;;
  class:*)
    c="${STAGE#class:}"; [ -n "$c" ] || die "empty class in stage $STAGE"
    jq -r --arg o "$OWNER/" --arg c "$c" \
      '.repos | to_entries[] | select((.key | startswith($o)) and .value.class == $c) | .key' "$MAP" | sort
    ;;
  dry-run|all)
    jq -r --arg o "$OWNER/" '.repos | keys[] | select(startswith($o))' "$MAP" | sort
    ;;
  *) die "unknown stage: $STAGE" ;;
esac
