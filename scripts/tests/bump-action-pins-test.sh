#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# bump-action-pins-test.sh — offline known-answer tests for
# scripts/bump-action-pins.sh. `gh` is a stub answering from fixed tables.
#
# Run: bash scripts/tests/bump-action-pins-test.sh
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET="$SCRIPT_DIR/../bump-action-pins.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0
expect() { if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 — expected '$2', got '$3'"; fail=$((fail+1)); fi; }

cat > "$WORK/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$2" in
  repos/foo/bar/releases/latest)   echo v2.1.0 ;;
  repos/foo/same/releases/latest)  echo v3.0.0 ;;
  repos/foo/old/releases/latest)   echo v9.0.0 ;;
  repos/foo/rc/releases/latest)    echo v5.0.0-rc1 ;;
  repos/foo/ann/releases/latest)   echo v1.0.0 ;;
  repos/foo/shared/releases/latest) echo v2.0.0 ;;
  repos/foo/pre/releases/latest)    echo v2.1.0 ;;
  repos/foo/bar/git/ref/tags/v2.1.0)  echo "commit 4444444444444444444444444444444444444444" ;;
  repos/foo/ann/git/ref/tags/v1.0.0)  echo "tag aaaa" ;;
  repos/foo/ann/git/tags/aaaa)        echo "commit 6666666666666666666666666666666666666666" ;;
  repos/foo/shared/git/ref/tags/v2.0.0) echo "commit 7777777777777777777777777777777777777777" ;;
  repos/foo/pre/git/ref/tags/v2.1.0)   echo "commit 8888888888888888888888888888888888888888" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$WORK/gh"
export GH_BIN="$WORK/gh" GH_LOG="$WORK/gh.log"
echo '# test holds
held/thing*' > "$WORK/holds"
export BUMP_HOLDS="$WORK/holds"

D="$WORK/repo"; mkdir -p "$D/.github/workflows" "$D/.github/actions/x"
A=1111111111111111111111111111111111111111
cat > "$D/.github/workflows/ci.yml" <<YML
jobs:
  a:
    steps:
      - uses: foo/bar@$A # v2.0
      - uses: foo/bar@$A # v2.0 extra words
      - uses: "foo/bar@$A" # v2.0
      - uses: foo/same@3333333333333333333333333333333333333333 # v3.0.0
      - uses: foo/old@2222222222222222222222222222222222222222 # v9.9.9
      - uses: foo/rc@2222222222222222222222222222222222222222 # v4.0.0
      - uses: foo/ann@$A # v0.9.0
      - uses: foo/shared@$A # v1.0.0
      - uses: foo/pre@$A # v2
      - uses: foo/pre@$A # v2.0.0
      - uses: held/thing/sub@$A # v1.0.0
      - uses: hyperpolymath/x/.github/workflows/y.yml@$A # v1
      - uses: foo/nocomment@$A
      - uses: foo/branch@main
      - uses: ./.github/actions/x
      - uses: foo/unversioned@$A # stable
      - uses: foo/missing@$A # v1.0.0
      - uses: foo/b&d|x@$A # v1.0.0
      - uses: foo/bar@$A # v1.0.0\1
YML
cat > "$D/.github/actions/x/action.yml" <<YML
runs:
  using: composite
  steps:
    - uses: foo/bar@$A # v2.0
YML
rows="$(bash "$TARGET" "$D")"; rc=$?
verdict() { printf '%s\n' "$rows" | awk -F'\t' -v a="$1" -v f="${2:-ci.yml}" '$2==a && index($1,f){print $5; exit}'; }
expect "exits 0" 0 "$rc"
expect "an older pin is bumped" bumped "$(verdict foo/bar)"
expect "a pin already at the latest is current" current "$(verdict foo/same)"
expect "a pin newer than the latest release is never downgraded" current "$(verdict foo/old)"
expect "a pre-release latest tag is not compared" unparsed "$(verdict foo/rc)"
expect "an annotated tag is peeled to its commit" bumped "$(verdict foo/ann)"
expect "a held repository is skipped (subpath matches by glob)" held "$(verdict held/thing/sub)"
expect "a first-party ref is left to apply-workflow-pins" first-party "$(verdict hyperpolymath/x/.github/workflows/y.yml)"
expect "a repository with no readable release is reported" no-release "$(verdict foo/missing)"
expect "a non-version pin comment is unparsed" unparsed "$(verdict foo/unversioned)"
W="$D/.github/workflows/ci.yml"
expect "every foo/bar line in the workflow carries the new SHA" 3 "$(grep -c 'foo/bar.*@4444444444444444444444444444444444444444' "$W")"
expect "…and the new tag in the comment" 3 "$(grep 'foo/bar@4444' "$W" | grep -c '# v2.1.0')"
expect "…trailing words on the comment survive" 1 "$(grep -c '# v2.1.0 extra words' "$W")"
expect "…the quoted form keeps its quotes" 1 "$(grep -c '"foo/bar@4444444444444444444444444444444444444444"' "$W")"
expect "…the composite action is bumped too" 1 "$(grep -c '4444444444444444444444444444444444444444 # v2.1.0' "$D/.github/actions/x/action.yml")"
expect "…an annotated tag lands on the commit, not the tag object" 1 "$(grep -c 'foo/ann@6666666666666666666666666666666666666666 # v1.0.0' "$W")"
expect "…a pin at the same SHA for a different action keeps its own SHA" 1 "$(grep -c "foo/shared@7777777777777777777777777777777777777777 # v2.0.0" "$W")"
expect "…a short comment token never rewrites the prefix of a longer one (v2 vs v2.0.0)" 2 "$(grep -c "foo/pre@8888888888888888888888888888888888888888 # v2.1.0$" "$W")"
expect "…so no pin comment is mangled into v2.1.0.0.0" 0 "$(grep -c "v2.1.0\.0" "$W")"
expect "…nothing else moved (held, first-party, no comment, non-version comment, no release, two malformed)" 7 "$(grep -c "$A" "$W" | awk '{print $1}')"
expect "one release lookup per repository, not per line" 1 "$(grep -c 'repos/foo/bar/releases/latest' "$GH_LOG")"
expect "an action or comment outside the strict grammar is unparsed, never interpolated" 4 "$(printf "%s\n" "$rows" | grep -c "unparsed")"
expect "a second run changes nothing" "0" "$(bash "$TARGET" "$D" | grep -c '	bumped$')"
bash "$TARGET" "$WORK/none" >/dev/null 2>&1; expect "a directory with no .github is an error" 2 "$?"

# === first-party reusable workflows ==========================================
B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
C=cccccccccccccccccccccccccccccccccccccccc
cat > "$WORK/gh" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "\$GH_LOG"
case "\$2" in
  repos/hyperpolymath/hyp|repos/hyperpolymath/div|repos/hyperpolymath/gone|repos/hyperpolymath/same|repos/hyperpolymath/heldrepo|repos/hyperpolymath/unanc) echo main ;;
  repos/hyperpolymath/hyp/commits/main|repos/hyperpolymath/div/commits/main|repos/hyperpolymath/gone/commits/main|repos/hyperpolymath/heldrepo/commits/main|repos/hyperpolymath/unanc/commits/main) echo $B ;;
  repos/hyperpolymath/same/commits/main) echo $A ;;
  repos/hyperpolymath/hyp/compare/$A...$B|repos/hyperpolymath/gone/compare/$A...$B|repos/hyperpolymath/unanc/compare/$A...$B) echo ahead ;;
  repos/hyperpolymath/hyp/compare/$C...$B) echo identical ;;
  repos/hyperpolymath/div/compare/$A...$B) echo diverged ;;
  "repos/hyperpolymath/hyp/contents/.github/workflows/check.yml?ref=$B"|"repos/hyperpolymath/hyp/contents/.github/workflows/other.yaml?ref=$B") echo file ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$WORK/gh"; : > "$GH_LOG"
# pin-ancestry.sh asks the compare API over curl: <new>...<branch> must be identical or ahead.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/curl" <<STUB
#!/usr/bin/env bash
echo "curl \$*" >> "\$GH_LOG"
case "\$*" in
  *repos/hyperpolymath/unanc/compare/*) echo '{"status": "diverged"}' ;;
  *repos/hyperpolymath/*/compare/$B...main*) echo '{"status": "identical", "files": [{"status": "modified"}]}' ;;
  *) exit 22 ;;
esac
STUB
chmod +x "$WORK/bin/curl"; export PATH="$WORK/bin:$PATH" GH_TOKEN=test-token
echo 'hyperpolymath/heldrepo' >> "$WORK/holds"
R="$WORK/reuse"; mkdir -p "$R/.github/workflows"
cat > "$R/.github/workflows/a.yml" <<YML
jobs:
  one:
    uses: hyperpolymath/hyp/.github/workflows/check.yml@$A
  two:
    uses: "hyperpolymath/hyp/.github/workflows/check.yml@$A"
  three:
    uses: hyperpolymath/hyp/.github/workflows/other.yaml@$A
  four:
    uses: hyperpolymath/hyp/.github/workflows/check.yml@$C
  div:
    uses: hyperpolymath/div/.github/workflows/check.yml@$A
  gone:
    uses: hyperpolymath/gone/.github/workflows/check.yml@$A
  unanc:
    uses: hyperpolymath/unanc/.github/workflows/check.yml@$A
  same:
    uses: hyperpolymath/same/.github/workflows/check.yml@$A
  std:
    uses: metadatastician/standards/.github/workflows/governance-reusable.yml@$A
  stdold:
    uses: Hyperpolymath/Standards/.github/workflows/governance-reusable.yml@$A
  held:
    uses: hyperpolymath/heldrepo/.github/workflows/check.yml@$A
  third:
    uses: foo/bar/.github/workflows/x.yml@$A
  commented:
    uses: hyperpolymath/hyp/.github/workflows/check.yml@$A # v1
  trailing:
    uses: hyperpolymath/hyp/.github/workflows/check.yml@$A  extra
YML
cp "$R/.github/workflows/a.yml" "$WORK/a.orig"
rows="$(bash "$TARGET" "$R")"; rc=$?
W="$R/.github/workflows/a.yml"
rv() { printf '%s\n' "$rows" | awk -F'\t' -v a="$1" -v o="$2" '$2==a && $3==o{print $5}' | sort -u | paste -sd, -; }
expect "reusable: exits 0" 0 "$rc"
expect "reusable: a fast-forward pin is bumped to the default-branch head" "bumped,first-party" "$(rv hyperpolymath/hyp/.github/workflows/check.yml "${A:0:12}")"
expect "…both callers (bare and quoted) carry the head" 2 "$(grep -c "hyperpolymath/hyp/.github/workflows/check.yml@$B\"\?\$" "$W")"
expect "…the quoted form keeps its quotes" 1 "$(grep -c "\"hyperpolymath/hyp/.github/workflows/check.yml@$B\"" "$W")"
expect "…another file of the same repository moves too (.yaml)" 1 "$(grep -c "other.yaml@$B" "$W")"
expect "a pin whose compare is identical is current" current "$(rv hyperpolymath/hyp/.github/workflows/check.yml "${C:0:12}")"
expect "…and is left alone" 1 "$(grep -c "check.yml@$C" "$W")"
expect "a pin that is not behind the head is diverged, never moved" diverged "$(rv hyperpolymath/div/.github/workflows/check.yml "${A:0:12}")"
expect "a file gone at the head is path-missing, never moved" path-missing "$(rv hyperpolymath/gone/.github/workflows/check.yml "${A:0:12}")"
expect "a pin already at the head is current" current "$(rv hyperpolymath/same/.github/workflows/check.yml "${A:0:12}")"
expect "a head the ancestry assertion (D5c) cannot prove is unresolved, never moved" unresolved "$(rv hyperpolymath/unanc/.github/workflows/check.yml "${A:0:12}")"
expect "…each of the three written pins was proven by the shared assertion" 3 "$(grep -c '^curl .*repos/hyperpolymath/hyp/compare/'"$B"'\.\.\.main' "$GH_LOG")"
expect "a held repository is held" held "$(rv hyperpolymath/heldrepo/.github/workflows/check.yml "${A:0:12}")"
expect "standards pins (either owner, any case) get no row from this pass" 0 "$(printf '%s\n' "$rows" | grep -ci 'standards')"
expect "a third-party reusable ref without a comment gets no row" 0 "$(printf '%s\n' "$rows" | grep -c 'foo/bar')"
expect "a commented first-party pin is still reported first-party, not moved" first-party "$(rv hyperpolymath/hyp/.github/workflows/check.yml "${A:0:12}" | tr ',' '\n' | grep -x first-party)"
expect "…its line keeps the old pin" 1 "$(grep -c "check.yml@$A # v1" "$W")"
expect "a line with anything after the ref is not moved" 1 "$(grep -c "check.yml@$A  extra" "$W")"
expect "exactly three lines changed" 3 "$(diff "$WORK/a.orig" "$W" | grep -c '^>')"
expect "one head lookup per repository" 1 "$(grep -c '^api repos/hyperpolymath/hyp/commits/main' "$GH_LOG")"
expect "the standards repository is never looked up" 0 "$(grep -ci 'standards' "$GH_LOG")"
expect "a second run moves nothing" 0 "$(bash "$TARGET" "$R" | grep -c '	bumped$')"
cp "$WORK/a.orig" "$W"
expect "BUMP_FIRST_PARTY_REUSABLE=0 turns the pass off" 0 "$(BUMP_FIRST_PARTY_REUSABLE=0 bash "$TARGET" "$R" | grep -c "	bumped\$")"
expect "…and changes nothing" "" "$(diff "$WORK/a.orig" "$W")"
printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/gh"
expect "an unreadable head is unresolved and moves nothing" unresolved "$(bash "$TARGET" "$R" | awk -F'\t' '$2=="hyperpolymath/hyp/.github/workflows/other.yaml"{print $5}')"
expect "…the file is unchanged" "" "$(diff "$WORK/a.orig" "$W")"

echo; echo "Total: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
