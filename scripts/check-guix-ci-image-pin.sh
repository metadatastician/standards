#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# check-guix-ci-image-pin.sh — the estate Guix CI image has ONE record, the
# `:guix-ci-*` keys of 3-practice/provisioning/provisioning-standard_praxis.deed.
# A `container: image:` cannot read a file (it is evaluated before checkout),
# so each consuming workflow carries the digest as a literal. This check fails
# when a literal disagrees with the record, and when the image's Containerfile
# disagrees with it on the Guix release, tarball sha256, signer fingerprint or
# base image.
#
#   state pending    -> a workflow may carry only the placeholder
#                       image@sha256:__GUIX_CI_DIGEST__, never a real digest
#   state published  -> :guix-ci-image-digest is sha256:<64 hex>; every
#                       `image: <image>@...` literal equals it; a tag-only
#                       reference fails; past :guix-ci-expires only warns
#
# Usage: scripts/check-guix-ci-image-pin.sh [REPO_ROOT]
# Exit: 0 consistent, 1 inconsistent, 2 cannot inspect (never a pass).
set -euo pipefail

root=${1:-.}
deed="$root/3-practice/provisioning/provisioning-standard_praxis.deed"
cf="$root/3-practice/provisioning/images/guix-ci/Containerfile"
wfdir="$root/.github/workflows"
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }

[ -f "$deed" ] || { echo "cannot inspect: $deed is missing" >&2; exit 2; }
[ -f "$cf" ]   || { echo "cannot inspect: $cf is missing" >&2; exit 2; }
[ -d "$wfdir" ] || { echo "cannot inspect: $wfdir is missing" >&2; exit 2; }

# Value of a deed key, comments removed: a "string" without quotes, or a symbol.
dv() {
  sed -E 's/;.*$//' "$deed" \
    | sed -nE "s/^[[:space:]]*:$1[[:space:]]+\"?([^\"[:space:])]*)\"?.*$/\1/p" \
    | head -n 1
}
# The same, for a string that holds spaces (the fingerprint).
dvs() {
  sed -E 's/;.*$//' "$deed" | sed -nE "s/^[[:space:]]*:$1[[:space:]]+\"([^\"]*)\".*$/\1/p" | head -n 1
}
# ARG default in the Containerfile.
cfarg() { sed -nE "s/^ARG $1=(.*)$/\1/p" "$cf" | head -n 1; }

image=$(dv guix-ci-image); state=$(dv guix-ci-image-state)
version=$(dv guix-ci-guix-version); sha=$(dv guix-ci-tarball-sha256)
fpr=$(dvs guix-ci-signing-fpr | tr -d ' '); base=$(dv guix-ci-base)
for k in image state version sha fpr base; do
  [ -n "${!k}" ] || { echo "cannot inspect: deed lacks the :guix-ci-* value for $k" >&2; exit 2; }
done
case "$state" in pending|published) ;; *) bad "state is '$state', expected pending or published" ;; esac

[ "$(cfarg GUIX_VERSION)" = "$version" ] || bad "Containerfile GUIX_VERSION '$(cfarg GUIX_VERSION)' != deed '$version'"
[ "$(cfarg GUIX_SHA256)" = "$sha" ]      || bad "Containerfile GUIX_SHA256 differs from the deed"
[ "$(cfarg GUIX_SIGNING_FPR)" = "$fpr" ] || bad "Containerfile GUIX_SIGNING_FPR differs from the deed"
[ "$(cfarg BASE)" = "$base" ]            || bad "Containerfile BASE differs from the deed"
case "$sha" in *[!0-9a-f]*|"") bad "tarball sha256 is not lowercase hex" ;; esac
[ "${#sha}" = 64 ] || bad "tarball sha256 is not 64 hex digits"
case "$base" in *@sha256:*) ;; *) bad "base image is not pinned by digest" ;; esac

# Literals in workflows: every `image:` value naming this image.
shopt -s nullglob
wfs=("$wfdir"/*.yml)
lits=""
if [ "${#wfs[@]}" -gt 0 ]; then
  lits=$(sed -nE "s#^[[:space:]]*(-[[:space:]]*)?image:[[:space:]]*['\"]?(${image//./\\.}[^'\" ]*).*\$#\2#p" "${wfs[@]}")
fi

PLACEHOLDER='__GUIX_CI_DIGEST__'
if [ "$state" = pending ]; then
  # Pending: a workflow may carry only the placeholder, never a real digest.
  while IFS= read -r lit; do
    [ -n "$lit" ] || continue
    [ "$lit" = "$image@sha256:$PLACEHOLDER" ] || bad "state is pending, but a workflow already pins '$lit' (expected the placeholder $image@sha256:$PLACEHOLDER)"
  done <<< "$lits"
else
  digest=$(dv guix-ci-image-digest)
  case "$digest" in
    sha256:*) hex=${digest#sha256:}; [ "${#hex}" = 64 ] && case "$hex" in *[!0-9a-f]*) false ;; esac \
                || bad "digest '$digest' is not sha256:<64 lowercase hex>" ;;
    *) bad "state is published but :guix-ci-image-digest is '$digest'" ;;
  esac
  while IFS= read -r lit; do
    [ -n "$lit" ] || continue
    [ "$lit" = "$image@$digest" ] || bad "workflow literal '$lit' != $image@$digest (a leftover __GUIX_CI_DIGEST__ placeholder means the pin was not applied)"
  done <<< "$lits"
  exp=$(dv guix-ci-expires)
  if [ -z "$exp" ]; then bad "published but :guix-ci-expires is missing"
  elif [ "$exp" \< "$(date -u +%Y-%m-%d)" ]; then
    echo "::warning::guix-ci image pin expired on $exp: re-verify and re-publish (advisory, not a failure)" >&2
  fi
fi

if [ "$fail" = 0 ]; then
  echo "guix-ci image pin: consistent (state $state, $(printf '%s' "$lits" | awk 'NF{n++} END{print n+0}') workflow literal(s))"
fi
exit "$fail"
