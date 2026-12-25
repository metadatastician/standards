#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Tests for verify-pin-diff.sh. Hermetic: no network, no upstream repositories.
#   Part 1 holds the script to the proved model: every row of
#   3-practice/pin-verify/proofs/pin-accept-cases.tsv is built as a real git
#   change and must get the model's verdict, for the model's reason.
#   Part 2 covers what the model leaves out: parsing, bytes and lock structure.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CASES="$HERE/../3-practice/pin-verify/proofs/pin-accept-cases.tsv"
T="$(mktemp -d)"; trap 'rm -rf -- "${T:?}"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
pass=0 failed=0
W=.github/workflows/ci.yml L=.github/workflows/actions.lock
A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa   # acme/tool v1.0.0
B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb   # acme/tool v1.1.0
N=cccccccccccccccccccccccccccccccccccccccc   # lib/dep  v1.0.0
R="$T/repo"; git init -q -b main "$R"

sha_of() { [ "$1" = v1.0.0 ] && printf %s "$A" || printf %s "$B"; }
ref_of() { [ "$1" = hash ] && sha_of "$2" || printf %s "$2"; } # style version
use() { # use <style> <version> [action]
  if [ "$1" = hash ]; then printf '%s@%s # %s' "${3:-acme/tool}" "$(sha_of "$2")" "$2"; else printf '%s@%s' "${3:-acme/tool}" "$2"; fi
}
wf() { printf 'name: ci\non: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: %s\n      - run: |\n          echo hello\n' "$1"; }
# the same reference as a job-level reusable-workflow call
jwf() { printf 'name: ci\non: push\njobs:\n  a:\n    uses: %s\n  b:\n    runs-on: ubuntu-latest\n    steps:\n      - run: |\n          echo hello\n' "$1"; }
record() { # record <key> <version> <commit> [repo_id]
  printf "    '%s':\n        ref: '%s'\n        commit: 'sha1-%s'\n        owner_id: 1\n        repo_id: %s\n" "$1" "$2" "$3" "${4:-2}"
}
tool() { record "acme/tool@$(ref_of "$1" "$2")" "$2" "$(sha_of "$2")" "${3:-2}"; } # style version [repo_id]
lock() { # lock <style> <version> [repo_id]
  printf "version: 'v0.0.3'\nworkflows:\n    '%s':\n        - 'acme/tool@%s'\ndependencies:\n" "$W" "$(ref_of "$1" "$2")"
  tool "$@"
}
approve() { { echo "dependencies:"; "$@"; } > "$T/approved"; }
none() { echo 'dependencies: {}' > "$T/approved"; }

base() { # base: commits the current tree as BASE
  git -C "$R" add -A; git -C "$R" commit -qm base --allow-empty; BASE="$(git -C "$R" rev-parse HEAD)"
}
reset() { git -C "$R" rm -rqf --ignore-unmatch . >/dev/null; git -C "$R" clean -qfdx; mkdir -p "$R/.github/workflows"; : > "$T/holds"; }
run() { # run -> sets out, rc
  git -C "$R" add -A; git -C "$R" commit -qm head --allow-empty
  out="$(APPROVED_RELEASES="$T/approved" BUMP_HOLDS="$T/holds" bash "$HERE/verify-pin-diff.sh" "$R" "$BASE" HEAD 2>&1)"; rc=$?
}
reason() { # the model's name for the script's verdict
  case "$out" in
    *"PASS:"*) echo pass ;;
    *"without a lock is not immutable"*) echo needs-lock ;;
    *" is held"*) echo held ;;
    *"goes backwards"*) echo backwards ;;
    *"is not an approved release"*) echo not-approved ;;
    *"differs from BASE"*) echo file-differs ;;
    *"FAIL: lock"*) echo lock-wrong ;;
    *) echo "other: $out" ;;
  esac
}

# ── 1. the model's cases ─────────────────────────────────────────────────────
[ -s "$CASES" ] || { echo "verify-pin-diff-test: no case table at $CASES"; exit 1; }
rows=0 bad=0
# every row twice: the call as a step, and as a job-level reusable workflow
for at in step job; do
if [ "$at" = step ]; then mk=wf sub=; else mk=jwf sub=/.github/workflows/r.yml; fi
while IFS=$'\t' read -r style lk ok dir held same other want; do
  rows=$((rows + 1))
  from=v1.0.0 to=v1.1.0; [ "$dir" = up ] || { from=v1.1.0 to=v1.0.0; }
  reset
  $mk "$(use "$style" "$from" "acme/tool$sub")" > "$R/$W"; [ "$lk" = none ] || lock "$style" "$from" > "$R/$L"; base
  if [ "$ok" = y ]; then approve tool "$style" "$to"; else none; fi
  [ "$held" = n ] || echo acme/tool > "$T/holds"
  name=acme/tool; [ "$same" = y ] || name=acme/other
  $mk "$(use "$style" "$to" "$name$sub")" > "$R/$W"
  [ "$other" = n ] || sed -i 's/echo hello/echo bye/' "$R/$W"
  case "$lk" in
    exact) lock "$style" "$to" > "$R/$L" ;;
    forged) lock "$style" "$to" 999 > "$R/$L" ;;
    extra) { lock "$style" "$to"; record "evil/x@v1" v1 "$N"; } > "$R/$L" ;;
  esac
  run; got="$(reason)"
  [ "$got" = "$want" ] || { bad=$((bad + 1)); [ "$bad" -gt 8 ] || echo "  FAIL model $at $style $lk approved=$ok $dir held=$held same=$same other=$other: want $want got $got"; }
done < "$CASES"
done
if [ "$bad" = 0 ]; then pass=$((pass + 1)); echo "  ok   all $rows model cases match (step and job level)"; else failed=$((failed + 1)); echo "  FAIL $bad of $rows model cases differ"; fi

# ── 2. beyond the model ──────────────────────────────────────────────────────
# t <name> <rc> <text> <mutation>: from a hash-pinned repo with a lock, make the
# honest move, then apply the mutation.
t() {
  reset
  wf "$(use hash v1.0.0)" > "$R/$W"; lock hash v1.0.0 > "$R/$L"; eval "${SETUP:-:}"; base
  approve tool hash v1.1.0
  wf "$(use hash v1.1.0)" > "$R/$W"; lock hash v1.1.0 > "$R/$L"
  (cd "$R" && eval "$4")
  run
  if [ "$rc" = "$2" ] && grep -qF -- "$3" <<<"$out"; then pass=$((pass + 1)); echo "  ok   $1"
  else failed=$((failed + 1)); echo "  FAIL $1: rc=$rc want=$2 out=[$out]"; fi
}
t "honest move passes" 0 PASS ':'
t "another file" 1 "only in-place edits" 'echo x > README'
SETUP='echo x > "$R/README"' t "an existing other file changed" 1 "not a workflow" 'echo y > README'
t "new workflow" 1 "only in-place edits" 'cp $W .github/workflows/extra.yml'
t "mode change" 1 "only in-place edits" 'chmod +x $W; git update-index --add --chmod=+x $W'
t "workflow made a symlink" 1 "only in-place edits" 'ln -sf /etc/passwd $W'
t "line added" 1 "lines added or removed" 'echo "      - run: id" >> $W'
t "permission added" 1 "lines added or removed" 'sed -i "s/^on: push/on: push\npermissions: write-all/" $W'
t "trailing newline removed" 1 "differs from BASE" 'printf %s "$(cat $W)" > x && mv x $W'
t "version comment disagrees with approval" 1 "not an approved release" 'sed -i "s/# v1.1.0/# v9.9.9/" $W'
t "unapproved commit under an approved tag" 1 "not an approved release" 'sed -i "s/@$B/@$N/" $W'
t "branch instead of a commit" 1 "not replaced by a hash pin" 'sed -i "s/@$B/@main/" $W'
t "a pin moved without its lock" 1 "lock" 'lock hash v1.0.0 > $L'
t "lock record edited" 1 "neither unchanged nor approved" 'sed -i "s/owner_id: 1/owner_id: 7/" $L'
t "lock gains a workflow entry" 1 "no approved move explains" 'sed -i "s/^dependencies:/        - \x27evil\/x@v1\x27\ndependencies:/" $L; record evil/x@v1 v1 $N >> $L'
t "duplicate lock record" 1 "duplicate keys" 'tool hash v1.1.0 999 >> $L'
t "lock deleted" 1 "only in-place edits" 'rm $L'
# every real workflow starts with a comment header, which yq's line numbers skip
header='sed -i "1i # SPDX\n# header\n\n---" "$R/$W"'
SETUP="$header" t "comment header before the document" 0 PASS 'sed -i "1i # SPDX\n# header\n\n---" $W'
# with that offset, a look-alike in a script could sit where a real line is counted
SETUP='printf "# 1\n# 2\nname: ci\non: push\njobs:\n  a:\n    steps:\n      - run: |\n          uses: acme/tool@%s # v1.0.0\n\n      - uses: acme/tool@%s # v1.0.0\n" "$A" "$A" > "$R/$W"' \
  t "header offset cannot move a look-alike" 1 "differs from BASE" 'git show HEAD:$W | sed "s/^          uses: .*/          uses: acme\/tool@$B # v1.1.0/" > $W'
# the applier also tidies a comment (`# v1` to `# v1.0.0`) without moving the commit
SETUP='wf "acme/tool@$A # v1" > "$R/$W"' t "version comment made precise, same commit" 0 PASS 'wf "acme/tool@$A # v1.0.0" > $W; git show HEAD:$L > $L; { printf "dependencies:\n"; record "acme/tool@$A" v1.0.0 $A; } > "$T/approved"'
# a look-alike inside a script must not count as a pin
SETUP='sed -i "s/echo hello/uses: acme\/tool@$A # v1.0.0/" "$R/$W"' t "uses text inside a run block" 1 "differs from BASE" 'sed -i "s/          uses: .*/          uses: acme\/tool@$B # v1.1.0/" $W'
# quoting and words after the version are kept as they were
quoted() { wf "\"acme/tool@$1\" # $2 keep me"; }
SETUP='quoted "$A" v1.0.0 > "$R/$W"' t "quoted pin with a trailing note" 0 PASS 'quoted $B v1.1.0 > $W'
SETUP='quoted "$A" v1.0.0 > "$R/$W"' t "trailing note changed" 1 "differs from BASE" 'quoted $B v1.1.0 | sed "s/keep me/changed/" > $W'
# nested dependencies come only from approved records
dep() { record "lib/dep@$N" v1.0.0 "$N" 3; }
with_dep() { lock hash v1.1.0 | sed "s/repo_id: 2\$/repo_id: 2\n        uses:\n            - 'lib\/dep@$N'/"; dep; }
approve_dep() { { echo dependencies:; tool hash v1.1.0; printf "        uses:\n            - 'lib/dep@%s'\n" "$N"; dep; } > "$T/approved"; }
t "approved release with its approved nested record" 0 PASS 'approve_dep; with_dep > $L'
t "nested record dropped" 1 "not exactly those" 'approve_dep; with_dep | head -n -5 > $L'
t "nested record not approved" 1 "neither unchanged nor approved" 'approve_dep; with_dep | sed "s/repo_id: 3\$/repo_id: 9/" > $L'
t "nested call dropped from the parent" 1 "neither unchanged nor approved" 'approve_dep'
# a local composite action, and export-ignore attributes
comp() { printf 'name: c\nruns:\n  using: composite\n  steps:\n    - uses: %s\n' "$1"; }
SETUP='mkdir -p "$R/.github/actions/c"; comp "$(use hash v1.0.0)" > "$R/.github/actions/c/action.yml"; wf ./.github/actions/c > "$R/$W"' \
  t "pin inside a local composite action" 0 PASS 'comp "$(use hash v1.1.0)" > .github/actions/c/action.yml; wf ./.github/actions/c > $W'
SETUP='echo ".github export-ignore" > "$R/.gitattributes"' t "export-ignore hides nothing" 0 PASS ':'
# A job-level call needs no lock record to pass check-lock-sync, so a moved tag
# there must be shown to be locked, not just to sit beside a lock file.
export R1=acme/tool/.github/workflows/r.yml
bare() { printf "version: 'v0.0.3'\nworkflows:\n    '%s': []\ndependencies: {}\n" "$W"; }
SETUP='jwf "$R1@v1.0.0" > "$R/$W"; bare > "$R/$L"' t "job-level tag moved with no lock record" 1 "not locked at the approved commit" 'approve tool tag v1.1.0; jwf $R1@v1.1.0 > $W; bare > $L'
# a held action must not move through the lock alone, with no YAML change
SETUP='wf acme/tool@v1.0.0 > "$R/$W"; lock tag v1.0.0 > "$R/$L"; echo acme/tool > "$T/holds"' t "held tag re-pointed by a lock-only change" 1 "is held" 'approve record acme/tool@v1.0.0 v1.0.0 $N; wf acme/tool@v1.0.0 > $W; lock tag v1.0.0 | sed "s/sha1-$A/sha1-$N/" > $L'
SETUP='wf acme/tool@v1.0.0 > "$R/$W"; lock tag v1.0.0 > "$R/$L"' t "unheld tag re-pointed to the approved commit" 0 PASS 'approve record acme/tool@v1.0.0 v1.0.0 $N; wf acme/tool@v1.0.0 > $W; lock tag v1.0.0 | sed "s/sha1-$A/sha1-$N/" > $L'
printf 'dependencies: {}\n' > "$T/empty"
if [ "$(yq -r '.dependencies | length' "$HERE/../config/settings/approved-releases.yml")" -ge 0 ]; then pass=$((pass + 1)); echo "  ok   the shipped approved list parses"; else failed=$((failed + 1)); echo "  FAIL shipped approved list"; fi

echo
[ "$failed" = 0 ] || { echo "verify-pin-diff-test: $failed failure(s), $pass passed"; exit 1; }
echo "verify-pin-diff-test: all $pass check(s) passed"
