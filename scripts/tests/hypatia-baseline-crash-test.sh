#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
# Run the real "Baseline validation" step against a scanner that crashes. The
# gate must fail and name the crash, even if the JSON it left behind parses.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

awk '/^      - name: Run Hypatia scan \(Baseline validation\)$/{step=1}
  step && /^        run: \|$/{run=1; next}
  run && /^      - name:/{exit}
  run {sub(/^          /, ""); gsub(/\$\{\{ github.repository \}\}/, "fixture/repo"); print}' \
  "$repo/.github/workflows/governance-reusable.yml" > "$tmp/step.sh"
[ -s "$tmp/step.sh" ] || { echo 'could not extract the baseline scan step' >&2; exit 1; }

mkdir -p "$tmp/home/hypatia"
cat > "$tmp/home/hypatia/hypatia-cli.sh" <<'CLI'
#!/usr/bin/env bash
printf '%s' "$FAKE_OUTPUT"
if [ "$FAKE_END" = segv ]; then kill -SEGV $$; fi
exit "$FAKE_END"
CLI
chmod +x "$tmp/home/hypatia/hypatia-cli.sh"

# check NAME EXPECTED-STATUS SCANNER-END SCANNER-OUTPUT LOG-PATTERN
check() {
  local name=$1 expected=$2 actual=0
  rm -rf "$tmp/work"
  mkdir -p "$tmp/work/scripts" "$tmp/runner"
  cp "$repo/scripts/apply-baseline.sh" "$tmp/work/scripts/"
  printf '[]' > "$tmp/work/.hypatia-baseline.json"
  (cd "$tmp/work" && HOME="$tmp/home" RUNNER_TEMP="$tmp/runner" BLOCKING_THRESHOLD=info \
    BASELINE_SCOPE_EXCLUDES='' GITHUB_REPOSITORY=fixture/repo FAKE_END="$3" FAKE_OUTPUT="$4" \
    bash -e "$tmp/step.sh") > "$tmp/log" 2>&1 || actual=$?
  if [ "$actual" -ne "$expected" ] || ! grep -q -- "$5" "$tmp/log"; then
    printf 'FAIL: %s: expected status %s and "%s", got %s\n' "$name" "$expected" "$5" "$actual"
    cat "$tmp/log"
    exit 1
  fi
  printf 'PASS: %s\n' "$name"
}

check 'clean scan passes' 0 0 '[]' 'Scanning repository'
check 'segfault before any output fails and is named' 1 segv '' 'CRASHED (exit status 139, SIGSEGV)'
check 'segfault after a valid empty array still fails' 1 segv '[]' 'CRASHED (exit status 139, SIGSEGV)'
check 'usage error (exit 2) after a valid array fails' 1 2 '[]' 'CRASHED (exit status 2)'
check 'exit 0 with truncated output fails' 1 0 '[{' 'did not produce a valid JSON findings array'
check 'findings exit (1) is graded, not called a crash' 1 1 \
  '[{"severity":"high","rule_module":"m","type":"t","file":"f"}]' 'f'
