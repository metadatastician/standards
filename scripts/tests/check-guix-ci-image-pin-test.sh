#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Fixture-driven controls for scripts/check-guix-ci-image-pin.sh. Needs no
# network and no Docker. Each negative control must fail for its own reason.
set -euo pipefail
here=$(cd -- "${BASH_SOURCE[0]%/*}/../.." && pwd)
chk="$here/scripts/check-guix-ci-image-pin.sh"
work=$(mktemp -d); trap 'rm -rf -- "$work"' EXIT
pass=0; failn=0
IMG=ghcr.io/metadatastician/guix-ci
D1=sha256:1111111111111111111111111111111111111111111111111111111111111111
D2=sha256:2222222222222222222222222222222222222222222222222222222222222222

fresh() { # name -> fixture root with the canon files and an empty workflows dir
  r="$work/$1"; mkdir -p "$r/3-practice/provisioning/images/guix-ci" "$r/.github/workflows"
  cp "$here/3-practice/provisioning/provisioning-standard_praxis.deed" "$r/3-practice/provisioning/"
  cp "$here/3-practice/provisioning/images/guix-ci/Containerfile" "$r/3-practice/provisioning/images/guix-ci/"
  printf '%s' "$r"
}
publish() { # root digest expires: flip the fixture deed to published
  sed -i -e 's/^\(    :guix-ci-image-state\) pending/\1 published/' \
         -e "s|^\(    :guix-ci-max-age-days 90\))|    :guix-ci-image-digest \"$2\"\n    :guix-ci-expires \"$3\"\n\1)|" \
    "$1/3-practice/provisioning/provisioning-standard_praxis.deed"
}
use() { # root literal
  printf 'jobs:\n  j:\n    container:\n      image: %s\n' "$2" > "$1/.github/workflows/consumer.yml"
}
expect() { # name want-rc want-text root
  local out rc=0
  out=$(bash "$chk" "$4" 2>&1) || rc=$?
  if [ "$rc" = "$2" ] && { [ -z "$3" ] || [[ "$out" == *"$3"* ]]; }; then pass=$((pass+1)); echo "ok   $1"
  else failn=$((failn+1)); echo "FAIL $1 (rc=$rc, want $2 / '$3'): $out"; fi
}

r=$(fresh canon);                                  expect "canon (pending, unused) passes" 0 "0 workflow literal" "$r"
r=$(fresh pend-used); use "$r" "$IMG@$D1";         expect "pending but a workflow uses the image" 1 "already uses the image" "$r"
r=$(fresh ok); publish "$r" "$D1" 2099-01-01; use "$r" "$IMG@$D1"
                                                   expect "published, literal matches" 0 "1 workflow literal" "$r"
r=$(fresh mism); publish "$r" "$D1" 2099-01-01; use "$r" "$IMG@$D2"
                                                   expect "published, literal differs" 1 "!=" "$r"
r=$(fresh tag); publish "$r" "$D1" 2099-01-01; use "$r" "$IMG:latest"
                                                   expect "published, tag-only reference refused" 1 "!=" "$r"
r=$(fresh quoted); publish "$r" "$D1" 2099-01-01; use "$r" "\"$IMG@$D2\""
                                                   expect "quoted literal is still read" 1 "!=" "$r"
r=$(fresh nodigest); sed -i 's/^\(    :guix-ci-image-state\) pending/\1 published/' "$r/3-practice/provisioning/provisioning-standard_praxis.deed"
                                                   expect "published without a digest" 1 "digest" "$r"
r=$(fresh badhex); publish "$r" "sha256:XYZ" 2099-01-01
                                                   expect "digest not 64 hex" 1 "64 lowercase hex" "$r"
r=$(fresh noexp); publish "$r" "$D1" 2099-01-01; sed -i '/:guix-ci-expires/d' "$r/3-practice/provisioning/provisioning-standard_praxis.deed"
                                                   expect "published without an expiry" 1 "expires" "$r"
r=$(fresh expired); publish "$r" "$D1" 2020-01-01; use "$r" "$IMG@$D1"
                                                   expect "expired pin warns, does not fail" 0 "expired" "$r"
r=$(fresh shadrift); sed -i 's/^ARG GUIX_SHA256=.*/ARG GUIX_SHA256=0000000000000000000000000000000000000000000000000000000000000000/' "$r/3-practice/provisioning/images/guix-ci/Containerfile"
                                                   expect "Containerfile sha256 drift" 1 "GUIX_SHA256" "$r"
r=$(fresh fprdrift); sed -i 's/^ARG GUIX_SIGNING_FPR=.*/ARG GUIX_SIGNING_FPR=0000000000000000000000000000000000000000/' "$r/3-practice/provisioning/images/guix-ci/Containerfile"
                                                   expect "Containerfile fingerprint drift" 1 "GUIX_SIGNING_FPR" "$r"
r=$(fresh basedrift); sed -i 's/^ARG BASE=.*/ARG BASE=docker.io\/library\/debian:trixie-slim/' "$r/3-practice/provisioning/images/guix-ci/Containerfile"
                                                   expect "Containerfile base drift (and not digest-pinned)" 1 "BASE" "$r"
r=$(fresh verdrift); sed -i 's/^ARG GUIX_VERSION=.*/ARG GUIX_VERSION=1.4.0/' "$r/3-practice/provisioning/images/guix-ci/Containerfile"
                                                   expect "Containerfile version drift" 1 "GUIX_VERSION" "$r"
r=$(fresh nodeed); rm "$r/3-practice/provisioning/provisioning-standard_praxis.deed"
                                                   expect "missing deed is 'cannot inspect', not a pass" 2 "cannot inspect" "$r"

echo "check-guix-ci-image-pin: $pass passed, $failn failed"
[ "$failn" = 0 ]
