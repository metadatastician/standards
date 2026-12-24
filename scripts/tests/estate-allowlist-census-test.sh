#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# estate-allowlist-census-test.sh — fixtures for scripts/estate-allowlist-census.sh.
# Offline: --from-dir for the judging logic, and local git repositories behind
# CENSUS_GIT_BASE for the real clone path (fetched / unreadable).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CENSUS="$ROOT/scripts/estate-allowlist-census.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

expect_rc() { # name expected-rc actual-rc
  if [ "$3" -eq "$2" ]; then ok "$1 (exit $3)"; else bad "$1: expected exit $2, got $3"; fi
}

allow() { # file pattern...
  local f="$1"; shift
  printf '{"github_owned_allowed": true, "patterns_allowed": [' > "$f"
  local first=1 p
  for p in "$@"; do
    [ $first -eq 1 ] || printf ', ' >> "$f"
    printf '"%s"' "$p" >> "$f"; first=0
  done
  printf ']}\n' >> "$f"
}

wf() { # owner/repo file uses...
  local d="$T/estate/$1/.github/workflows" f="$2"; shift 2
  mkdir -p "$d"
  { echo "on: push"; echo "jobs:"; echo "  j:"; echo "    runs-on: ubuntu-latest"; echo "    steps:"
    local u; for u in "$@"; do echo "      - uses: $u"; done; } > "$d/$f"
}

SLSA='slsa-framework/slsa-github-generator/.github/workflows/generator_generic_slsa3.yml@v2.1.0'
GOV='metadatastician/standards/.github/workflows/governance-reusable.yml@0123456789abcdef0123456789abcdef01234567'
wf hp/caller  ci.yml "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1" "$GOV"
wf hp/slsa    rel.yml "$SLSA"
wf hp/plain   ci.yml "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
mkdir -p "$T/estate/hp/noworkflows"   # a repository with no .github/workflows

FULL="$T/full.json"; allow "$FULL" 'metadatastician/standards/.github/workflows/*@*' 'slsa-framework/slsa-github-generator/.github/workflows/*@*'
NOSLSA="$T/noslsa.json"; allow "$NOSLSA" 'metadatastician/standards/.github/workflows/*@*'
GROWN="$T/grown.json"; allow "$GROWN" 'metadatastician/standards/.github/workflows/*@*' 'slsa-framework/slsa-github-generator/.github/workflows/*@*' 'google/clusterfuzzlite/actions/*@*'

run() { # out-dir args... ; sets RC
  local o="$T/$1"; shift
  bash "$CENSUS" --from-dir "$T/estate" --out "$o" "$@" > "$o.log" 2>&1; RC=$?
}

# 1. unchanged list: nothing new
run same --candidate "$FULL" --baseline "$FULL"
expect_rc "unchanged allowlist passes" 0 "$RC"
grep -q 'No repository gains a gap' "$T/same/REPORT.md" && ok "report says no new gap" || bad "report wording (unchanged)"
[ "$(grep -c . "$T/same/repos.tsv")" -eq 4 ] && ok "4 repositories censused" || bad "repo count: $(cat "$T/same/repos.tsv")"

# 2. shrinking the list breaks a repository: the change must fail and name it
run shrink --candidate "$NOSLSA" --baseline "$FULL"
expect_rc "removing a used pattern fails" 1 "$RC"
grep -qxF "hp/slsa"$'\t'"$SLSA"$'\t'"new" "$T/shrink/gaps.tsv" && ok "new gap recorded with repo and ref" || bad "gaps.tsv: $(cat "$T/shrink/gaps.tsv")"
grep -qF "\`$SLSA\` in hp/slsa" "$T/shrink/REPORT.md" && ok "report names the broken ref" || bad "report does not name the ref"
grep -qxF $'hp/caller\tcaller\t0\t0' "$T/shrink/census.tsv" && ok "caller detected and clean" || bad "census.tsv: $(cat "$T/shrink/census.tsv")"
grep -qxF $'hp/plain\tother\t0\t0' "$T/shrink/census.tsv" && ok "non-caller classified other" || bad "plain row"
grep -qxF $'hp/noworkflows\tother\t0\t0' "$T/shrink/census.tsv" && ok "repo without workflows judged clean" || bad "noworkflows row"

# 3. growing the list never breaks a caller
run grow --candidate "$GROWN" --baseline "$FULL"
expect_rc "adding a pattern passes" 0 "$RC"

# 4. a gap present on both sides is reported but is not NEW
run both --candidate "$NOSLSA" --baseline "$NOSLSA"
expect_rc "pre-existing gap does not fail a diff" 0 "$RC"
grep -qxF "hp/slsa"$'\t'"$SLSA"$'\t'"existing" "$T/both/gaps.tsv" && ok "pre-existing gap marked existing" || bad "existing marker"

# 5. report-only mode, and --strict
run report --candidate "$NOSLSA"
expect_rc "no baseline: report only" 0 "$RC"
run strict --candidate "$NOSLSA" --strict
expect_rc "--strict fails on any gap" 1 "$RC"
run strictclean --candidate "$FULL" --strict
expect_rc "--strict passes when clean" 0 "$RC"

# 6. a broken allowlist is an environment error, never a pass
printf 'not json' > "$T/broken.json"
run broken --candidate "$T/broken.json" --baseline "$FULL"
expect_rc "unparseable allowlist is exit 2" 2 "$RC"
run brokenbase --candidate "$FULL" --baseline "$T/broken.json"
expect_rc "unparseable baseline is exit 2" 2 "$RC"
printf '{"patterns_allowed": "x/*@*"}' > "$T/wrongtype.json"
run wrongtype --candidate "$T/wrongtype.json"
expect_rc "patterns_allowed that is not a list is exit 2" 2 "$RC"
# The checker exits 1 for gaps AND when it crashes; a crash without its
# summary line must be refused, not read as a clean repository.
mkdir -p "$T/shim"
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/shim/crash.sh"
cp "$CENSUS" "$T/shim/estate-allowlist-census.sh"
cp "$T/shim/crash.sh" "$T/shim/check-allowed-actions.sh"
bash "$T/shim/estate-allowlist-census.sh" --candidate "$FULL" --from-dir "$T/estate" --out "$T/crash" > /dev/null 2>&1
expect_rc "checker crash (rc 1, no summary) is exit 2" 2 $?
bash "$CENSUS" --candidate "$T/missing.json" --from-dir "$T/estate" --out "$T/missing" > /dev/null 2>&1
expect_rc "missing allowlist is exit 2" 2 $?
bash "$CENSUS" --bogus > /dev/null 2>&1
expect_rc "unknown argument is exit 2" 2 $?
# An empty census (wrong owner, token that sees nothing) is not a clean estate.
printf '# nothing\n' > "$T/empty.txt"
bash "$CENSUS" --candidate "$FULL" --repos-file "$T/empty.txt" --out "$T/empty" > /dev/null 2>&1
expect_rc "empty census is exit 2" 2 $?

# 7. real clone path against local repositories; an unfetchable one makes the
#    census INCOMPLETE (exit 2), never clean
mkdir -p "$T/git/hp"
for r in caller slsa; do
  g="$T/git/hp/$r"; mkdir -p "$g"; cp -r "$T/estate/hp/$r/.github" "$g/"
  echo "readme" > "$g/README"
  git -C "$g" init -q && git -C "$g" add -A &&
    git -C "$g" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m init
done
printf 'hp/caller\nhp/slsa\n' > "$T/repos-ok.txt"
CENSUS_GIT_BASE="file://$T/git" bash "$CENSUS" --repos-file "$T/repos-ok.txt" \
  --candidate "$NOSLSA" --baseline "$FULL" --out "$T/clone" --jobs 2 > "$T/clone.log" 2>&1
expect_rc "cloned census finds the new gap" 1 $?
grep -qxF $'hp/caller\tfetched' "$T/clone/repos.tsv" && ok "clone path fetched a repository" || bad "clone repos.tsv: $(cat "$T/clone/repos.tsv")"
grep -qxF "hp/slsa"$'\t'"$SLSA"$'\t'"new" "$T/clone/gaps.tsv" && ok "clone path judged the fetched workflows" || bad "clone gaps.tsv: $(cat "$T/clone/gaps.tsv")"
git init --quiet --bare "$T/git/hp/empty"
printf 'hp/empty\n' > "$T/repos-empty.txt"
CENSUS_GIT_BASE="file://$T/git" bash "$CENSUS" --repos-file "$T/repos-empty.txt" \
  --candidate "$FULL" --baseline "$FULL" --out "$T/empty-remote" > "$T/empty-remote.log" 2>&1
expect_rc "confirmed empty remote has no workflows" 0 $?
grep -qxF $'hp/empty\tempty' "$T/empty-remote/repos.tsv" &&
  ok "report distinguishes empty from unreadable" || bad "expected an empty remote"
printf 'hp/caller\nhp/does-not-exist\n' > "$T/repos-bad.txt"
CENSUS_GIT_BASE="file://$T/git" bash "$CENSUS" --repos-file "$T/repos-bad.txt" \
  --candidate "$FULL" --baseline "$FULL" --out "$T/bad" --jobs 2 > "$T/bad.log" 2>&1
expect_rc "unreadable repository makes the census INCOMPLETE" 2 $?
grep -q 'INCOMPLETE' "$T/bad/REPORT.md" && grep -q 'hp/does-not-exist' "$T/bad/REPORT.md" &&
  ok "report names the unreadable repository" || bad "INCOMPLETE report"

echo "estate-allowlist-census: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
