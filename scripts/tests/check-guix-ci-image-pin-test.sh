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
  # The canonical deed may be published; every case starts from the pending shape
  # and adds publication itself (publish), so reset the state and drop its metadata.
  sed -i -e 's/^\(    :guix-ci-image-state\) published/\1 pending/' \
         -e '/^    :guix-ci-image-digest /d; /^    :guix-ci-built /d; /^    :guix-ci-expires /d' \
    "$r/3-practice/provisioning/provisioning-standard_praxis.deed"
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

r=$(fresh canon);                                  expect "canon (pending, no workflow) passes" 0 "0 workflow literal" "$r"
r=$(fresh ph); use "$r" "$IMG@sha256:__GUIX_CI_DIGEST__"; expect "pending with the placeholder passes" 0 "1 workflow literal" "$r"
r=$(fresh phpub); publish "$r" "$D1" 2099-01-01; use "$r" "$IMG@sha256:__GUIX_CI_DIGEST__"; expect "published but the placeholder is left" 1 "placeholder" "$r"
r=$(fresh pend-used); use "$r" "$IMG@$D1";         expect "pending but a workflow pins a real digest" 1 "already pins" "$r"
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


# apply-guix-ci-image-pin.sh: flips the deed and the placeholder together.
apply="$here/scripts/apply-guix-ci-image-pin.sh"
D3=sha256:3333333333333333333333333333333333333333333333333333333333333333
aexpect() { # name want-rc want-text args...
  local out rc=0 name=$1 want=$2 text=$3; shift 3
  out=$(bash "$apply" "$@" 2>&1) || rc=$?
  if [ "$rc" = "$want" ] && { [ -z "$text" ] || [[ "$out" == *"$text"* ]]; }; then pass=$((pass+1)); echo "ok   $name"
  else failn=$((failn+1)); echo "FAIL $name (rc=$rc, want $want / '$text'): $out"; fi
}
r=$(fresh ap); use "$r" "$IMG@sha256:__GUIX_CI_DIGEST__"
aexpect "apply: pending + placeholder -> published" 0 "expires 2027-03-02" --root "$r" "$D3" 2026-12-02
grep -q "guix-ci-image-state published" "$r/3-practice/provisioning/provisioning-standard_praxis.deed" || { failn=$((failn+1)); echo "FAIL apply: deed not flipped"; }
grep -qF "$IMG@$D3" "$r/.github/workflows/consumer.yml" || { failn=$((failn+1)); echo "FAIL apply: workflow not rewritten"; }
expect "apply: the result passes the check" 0 "published" "$r"
aexpect "apply: a second run is refused" 1 "not 'pending'" --root "$r" "$D3" 2026-12-02
r=$(fresh apbad); use "$r" "$IMG@sha256:__GUIX_CI_DIGEST__"
aexpect "apply: a malformed digest is refused" 1 "sha256:<64" --root "$r" "sha256:XYZ" 2026-12-02
aexpect "apply: a malformed date is refused" 1 "YYYY-MM-DD" --root "$r" "$D3" 02-12-2026
r=$(fresh apnone)
aexpect "apply: no placeholder anywhere is refused" 1 "no workflow carries" --root "$r" "$D3" 2026-12-02
r=$(fresh aprb); use "$r" "$IMG@sha256:__GUIX_CI_DIGEST__"
printf 'jobs:\n  k:\n    container:\n      image: %s\n' "$IMG@$D1" > "$r/.github/workflows/stray.yml"
cp "$r/3-practice/provisioning/provisioning-standard_praxis.deed" "$work/aprb.deed"
cp "$r/.github/workflows/consumer.yml" "$work/aprb.wf"
aexpect "apply: a failing check rolls everything back" 1 "put back" --root "$r" "$D3" 2026-12-02
cmp -s "$work/aprb.deed" "$r/3-practice/provisioning/provisioning-standard_praxis.deed" || { failn=$((failn+1)); echo "FAIL apply: deed not restored"; }
cmp -s "$work/aprb.wf" "$r/.github/workflows/consumer.yml" || { failn=$((failn+1)); echo "FAIL apply: workflow not restored"; }

echo "check-guix-ci-image-pin: $pass passed, $failn failed"
[ "$failn" = 0 ]
