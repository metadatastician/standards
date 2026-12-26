#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
# Run the real "Read publishing declaration" step. Its input is a file in the
# repository being processed, so a value must never reach the shell as code.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

awk '/^      - name: Read publishing declaration$/{step=1}
  step && /^        run: \|$/{run=1; next}
  run && /^      - name:/{exit}
  run {sub(/^          /, ""); print}' \
  "$repo/.github/workflows/readme-derive-reusable.yml" > "$tmp/step.sh"
[ -s "$tmp/step.sh" ] || { echo 'could not extract the declaration step' >&2; exit 1; }

# run_step DIR VALUE: run the step on a declaration whose consumer is VALUE.
run_step() {
  mkdir -p "$1/.machine_readable/descriptiles"
  printf '[publishing.readme]\nderive = true\nconsumer = "%s"\n' "$2" \
    > "$1/.machine_readable/descriptiles/ECOSYSTEM.a2ml"
  : > "$1/README.adoc"
  : > "$1/out"
  (cd "$1" && GITHUB_OUTPUT="$1/out" bash -e "$tmp/step.sh" > "$1/log" 2>&1)
}

fail=0
i=0
# shellcheck disable=SC2016 # the payloads must reach the step unexpanded
for value in 'x;touch pwned' '$(touch pwned)' '`touch pwned`' 'a b=c'; do
  i=$((i + 1))
  dir="$tmp/case$i"
  if run_step "$dir" "$value" && [ ! -e "$dir/pwned" ] &&
    grep -Fxq "consumer=$value" "$dir/out"; then
    echo "ok: value kept as data: $value"
  else
    echo "FAIL: value not kept as data: $value"
    fail=1
  fi
done
exit "$fail"
