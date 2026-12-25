#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# test_secret_scanner_baseline_staging.sh — the estate gitleaks baseline is in
# a caller's workspace exactly when that caller's scan uses it, and the gate
# still fails on a planted secret in every shape of caller. (standards#888)
#
# WHY THIS EXISTS
#
#   The reusable once staged the baseline for every caller. The baseline quotes
#   credential-shaped examples, so a caller with its own .gitleaks.toml that did
#   not extend it went red on a file it never had.
#
# WHAT IT TESTS AGAINST
#
#   Every step from "Fetch estate gitleaks baseline" to "Gitleaks secret scan
#   (gating)" is read from the shipping reusable with yq and run in order, its
#   `if:` honoured. A checkout step is played by copying this repository's own
#   baseline to the path it names. An `if:` this does not know is a failure,
#   not a guess.
#
# Needs git, yq (mikefarah v4) and network, or GITLEAKS_BIN. Only the version
# the reusable pins is accepted: other versions count and suppress differently.
#
# Exit: 0 = all cases behaved, 1 = a case failed, 2 = a prerequisite is missing.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REUSABLE="$ROOT/.github/workflows/secret-scanner-reusable.yml"
BASELINE="$ROOT/config/gitleaks/estate-baseline.toml"
for tool in git yq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "::error::$tool is required" >&2; exit 2; }
done
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export RUNNER_TEMP="$WORK/runner"
mkdir -p "$RUNNER_TEMP"
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }

INSTALL="$(yq -e '[.jobs.gitleaks.steps[] | select(.name == "Install gitleaks (pinned + checksum-verified)")][0].run' "$REUSABLE")" || {
  echo "::error::no gitleaks install step" >&2; exit 2; }
PINNED="$(sed -n 's/^GITLEAKS_VERSION=//p' <<<"$INSTALL")"
if [ -n "${GITLEAKS_BIN:-}" ]; then
  cp "$GITLEAKS_BIN" "$RUNNER_TEMP/gitleaks"
elif ! (cd "$RUNNER_TEMP" && bash -c "$INSTALL") >/dev/null 2>&1; then
  echo "::error::could not install the pinned gitleaks (network?)" >&2; exit 2
fi
have="$("$RUNNER_TEMP/gitleaks" version 2>/dev/null)"
[ "${have#v}" = "$PINNED" ] || { echo "::error::gitleaks $PINNED is pinned, got '$have'" >&2; exit 2; }

# play <reusable> <repo>: runs the steps in <repo>. Sets RC (0, or the status of
# the first step that failed), LAST (the last step that ran), OUT (its log).
play() {
  local wf="$1" repo="$2" n i from="" to="" name cond uses path referenced=""
  OUT="$WORK/log"; : > "$OUT"; RC=0; LAST=""
  n="$(yq '.jobs.gitleaks.steps | length' "$wf")"
  for ((i = 0; i < n; i++)); do
    name="$(yq ".jobs.gitleaks.steps[$i].name // \"\"" "$wf")"
    [ "$name" = "Fetch estate gitleaks baseline" ] && from=$i
    [ "$name" = "Gitleaks secret scan (gating)" ] && to=$i
  done
  if [ -z "$from" ] || [ -z "$to" ]; then RC=98; LAST="<steps not found>"; return; fi
  for ((i = from; i <= to; i++)); do
    name="$(yq ".jobs.gitleaks.steps[$i].name // \"\"" "$wf")"
    [ "$name" = "History scope" ] && continue   # not about the baseline
    cond="$(yq ".jobs.gitleaks.steps[$i].if // \"\"" "$wf")"
    case "$cond" in
      "") ;;
      "hashFiles('.gitleaks.toml') == ''") [ ! -e "$repo/.gitleaks.toml" ] || continue ;;
      "steps.estate_baseline.outputs.referenced == 'true'") [ "$referenced" = true ] || continue ;;
      *) RC=97; LAST="unknown if: $cond"; return ;;
    esac
    LAST="$name"
    uses="$(yq ".jobs.gitleaks.steps[$i].uses // \"\"" "$wf")"
    if [ -n "$uses" ]; then
      path="$(yq ".jobs.gitleaks.steps[$i].with.path" "$wf")"
      mkdir -p "$repo/$path/config/gitleaks"
      cp "$BASELINE" "$repo/$path/config/gitleaks/estate-baseline.toml"
      continue
    fi
    : > "$WORK/gh_output"
    yq ".jobs.gitleaks.steps[$i].run" "$wf" > "$WORK/step.sh"
    ( cd "$repo" && GITHUB_OUTPUT="$WORK/gh_output" REFERENCED="$referenced" \
        bash "$WORK/step.sh" ) >> "$OUT" 2>&1
    RC=$?
    [ "$RC" -eq 0 ] || return
    grep -q '^referenced=' "$WORK/gh_output" && referenced="$(sed -n 's/^referenced=//p' "$WORK/gh_output")"
  done
}

# caller <name> <own|extends|none>: a clean committed repository of that shape.
caller() {
  local r="$WORK/$1"
  mkdir -p "$r/src"; git -C "$r" init -q -b main
  echo "readme" > "$r/README.txt"
  case "$2" in
    own)     printf '[extend]\nuseDefault = true\n' > "$r/.gitleaks.toml" ;;
    extends) printf '[extend]\npath = ".gitleaks-estate.toml"\n' > "$r/.gitleaks.toml" ;;
  esac
  git -C "$r" add -A
  git -C "$r" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm base
  printf '%s' "$r"
}

# Secrets are put together at run time, so this file never holds one.
PAT="ghp_$(printf 'A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8')"
plant() {
  case "$1" in
    aws) printf 'aws_access_key_id = "AKIA%s"\naws_secret_access_key = "%s%s"\n' \
           Q4ZT7XKM2WPLR6NV 'q7Vt2mXc9LrB4nZsK8wP' 'd3HfY6jGa5TuE1oRiMx0' ;;
    pat) printf 'token = "%s"\n' "$PAT" ;;
    ssh) printf -- '-----BEGIN %s PRIVATE KEY-----\n' OPENSSH
         printf 'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACB7qXv2LkP9wTzR4mNcY8sHdJ6fGa3bUeW1oKiVxQ5tMg\n'
         printf -- '-----END %s PRIVATE KEY-----\n' OPENSSH ;;
  esac
}

for shape in own extends none; do
  echo "=== caller: $shape ==="
  r="$(caller "$shape" "$shape")"
  play "$REUSABLE" "$r"
  if [ "$RC" -eq 0 ] && [ "$LAST" = "Gitleaks secret scan (gating)" ]; then
    ok "$shape: a clean tree passes"
  else
    bad "$shape: a clean tree: rc=$RC at '$LAST'"; tail -15 "$OUT"
  fi
  if [ "$shape" = own ]; then want=absent; else want=present; fi
  got=absent; [ -e "$r/.gitleaks-estate.toml" ] && got=present
  if [ "$got" = "$want" ]; then ok "$shape: the baseline is $want when the scan runs"
  else bad "$shape: the baseline is $got when the scan runs, want $want"; fi

  # Non-vacuity: the pass above means nothing unless each of these is caught.
  for kind in aws:aws-access-token pat:github-pat ssh:private-key; do
    r="$(caller "$shape-${kind%%:*}" "$shape")"
    plant "${kind%%:*}" > "$r/src/settings.txt"
    play "$REUSABLE" "$r"
    if [ "$RC" -ne 0 ] && [ "$LAST" = "Gitleaks secret scan (gating)" ] &&
       grep -q "RuleID: *${kind#*:}$" "$OUT" && grep -q 'File: *src/settings.txt$' "$OUT"; then
      ok "$shape: a planted ${kind#*:} fails the gate"
    else
      bad "$shape: a planted ${kind#*:}: rc=$RC at '$LAST'"; tail -5 "$OUT"
    fi
  done

  # The baseline excuses itself at the root and nowhere else.
  r="$(caller "$shape-nested" "$shape")"
  plant pat > "$r/src/.gitleaks-estate.toml"
  play "$REUSABLE" "$r"
  if [ "$RC" -ne 0 ] && grep -q 'File: *src/.gitleaks-estate.toml$' "$OUT"; then
    ok "$shape: a secret in src/.gitleaks-estate.toml is not excused"
  else
    bad "$shape: a secret in src/.gitleaks-estate.toml: rc=$RC at '$LAST'"
  fi
done

echo "=== a copy the caller committed itself ==="
r="$(caller committed own)"
echo "# ours" > "$r/.gitleaks-estate.toml"; git -C "$r" add -A
play "$REUSABLE" "$r"
if [ "$RC" -eq 0 ] && grep -q '::notice::.gitleaks-estate.toml is committed' "$OUT"; then
  ok "the caller's own file is reported and left alone"
else
  bad "the caller's own file: rc=$RC at '$LAST'"; tail -5 "$OUT"
fi

echo "=== mutants of the reusable: refused by the new step, before the scan ==="
CHECK="Estate baseline — present only when it is used"
# mutant <label> <yq edit> <shape> <text>
mutant() {
  yq "$2" "$REUSABLE" > "$WORK/mutant.yml"
  if cmp -s <(yq . "$REUSABLE") <(yq . "$WORK/mutant.yml"); then bad "$1: the edit changed nothing"; return; fi
  local r; r="$(caller "mutant-$((pass + fail))" "$3")"
  play "$WORK/mutant.yml" "$r"
  if [ "$RC" -ne 0 ] && [ "$LAST" = "$CHECK" ] && grep -qF "$4" "$OUT"; then ok "$1"
  else bad "$1: rc=$RC at '$LAST'"; tail -5 "$OUT"; fi
}
mutant "the original fault: staging ungated" \
  'del(.jobs.gitleaks.steps[] | select(.name == "*tage estate gitleaks baseline" or .name == "Fetch estate gitleaks baseline") | .if)' \
  own "was staged for a repository whose .gitleaks.toml does not extend it"
mutant "staging lost for callers with no config" \
  'del(.jobs.gitleaks.steps[] | select(.name == "Stage estate gitleaks baseline"))' \
  none "it was not staged"
mutant "staging lost for callers that extend it" \
  'del(.jobs.gitleaks.steps[] | select(.name == "Estate baseline — install"))' \
  extends "it was not staged"

echo
echo "baseline-staging: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
