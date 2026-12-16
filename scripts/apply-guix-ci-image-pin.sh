#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# apply-guix-ci-image-pin.sh sha256:<64 hex> [BUILT_DATE]
#
# Record the published Guix CI image digest in ONE step, atomically:
#   1. the canon deed: :guix-ci-image-state pending -> published, plus
#      :guix-ci-image-digest, :guix-ci-built and :guix-ci-expires
#      (built + :guix-ci-max-age-days);
#   2. every workflow: the `__GUIX_CI_DIGEST__` placeholder -> the digest.
# Then scripts/check-guix-ci-image-pin.sh must pass, or every file is put back.
# Refuses unless the deed is `pending` and a placeholder exists to replace.
#
# BUILT_DATE defaults to today (UTC), format YYYY-MM-DD.
# Usage: scripts/apply-guix-ci-image-pin.sh [--root DIR] sha256:<hex> [YYYY-MM-DD]
set -euo pipefail

root=.
if [ "${1:-}" = "--root" ]; then root=${2:?--root needs a directory}; shift 2; fi
digest=${1:?usage: apply-guix-ci-image-pin.sh [--root DIR] sha256:<64 hex> [YYYY-MM-DD]}
built=${2:-$(date -u +%Y-%m-%d)}
here=$(cd -- "${BASH_SOURCE[0]%/*}" && pwd)
deed="$root/3-practice/provisioning/provisioning-standard_praxis.deed"
wfdir="$root/.github/workflows"
placeholder='__GUIX_CI_DIGEST__'

die() { printf 'apply-guix-ci-image-pin: %s\n' "$*" >&2; exit 1; }

case "$digest" in sha256:*) hex=${digest#sha256:} ;; *) die "digest must be sha256:<64 lowercase hex>, got '$digest'" ;; esac
[ "${#hex}" = 64 ] && case "$hex" in *[!0-9a-f]*) false ;; esac || die "digest must be sha256:<64 lowercase hex>, got '$digest'"
case "$built" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) die "built date must be YYYY-MM-DD, got '$built'" ;; esac
[ -f "$deed" ] || die "missing $deed"
grep -qE '^[[:space:]]*:guix-ci-image-state[[:space:]]+pending[[:space:]]*$' "$deed" || die "the deed state is not 'pending' (already published?)"
max=$(sed -E 's/;.*$//' "$deed" | sed -nE 's/^[[:space:]]*:guix-ci-max-age-days[[:space:]]+([0-9]+).*$/\1/p' | head -n 1)
[ -n "$max" ] || die "no :guix-ci-max-age-days in the deed"
expires=$(date -u -d "$built + $max days" +%Y-%m-%d) || die "cannot compute the expiry date"

shopt -s nullglob
wfs=("$wfdir"/*.yml)
targets=()
for w in "${wfs[@]}"; do
  if grep -qF "$placeholder" "$w"; then targets+=("$w"); fi
done
[ "${#targets[@]}" -gt 0 ] || die "no workflow carries the $placeholder placeholder"

back=$(mktemp -d); trap 'rm -rf -- "$back"' EXIT
cp "$deed" "$back/deed"
for i in "${!targets[@]}"; do cp "${targets[$i]}" "$back/wf$i"; done
restore() {
  cp "$back/deed" "$deed"
  for i in "${!targets[@]}"; do cp "$back/wf$i" "${targets[$i]}"; done
}

sed -i -e 's/^\([[:space:]]*:guix-ci-image-state\)[[:space:]]\{1,\}pending[[:space:]]*$/\1 published/' \
       -e "s|^\([[:space:]]*\):guix-ci-max-age-days \([0-9]\{1,\}\))\$|\1:guix-ci-image-digest \"$digest\"\n\1:guix-ci-built \"$built\"\n\1:guix-ci-expires \"$expires\"\n\1:guix-ci-max-age-days \2)|" "$deed"
for w in "${targets[@]}"; do sed -i "s|$placeholder|$hex|g" "$w"; done

if ! bash "$here/check-guix-ci-image-pin.sh" "$root"; then
  restore
  die "the pin check failed after the edit; everything was put back"
fi
echo "applied $digest (built $built, expires $expires) to the deed and ${#targets[@]} workflow(s)"
