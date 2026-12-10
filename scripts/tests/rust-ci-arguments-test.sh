#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail

wf=$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows/rust-ci-reusable.yml
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cat > "$tmp/cargo" <<'STUB'
#!/usr/bin/env bash
printf '<%s>\n' "$@"
exit "${CARGO_RESULT:-0}"
STUB
chmod +x "$tmp/cargo"
export PATH="$tmp:$PATH"
for command in check clippy test; do
  # Run the workflow line so an argument-handling regression breaks this test.
  script=$(grep -F "'$command --locked'" "$wf" | grep -F '| xargs -x cargo')
  EXTRA_ARGS='--features "feature one" -- --nocapture' bash -eu -c "$script" > "$tmp/actual"
  printf '<%s>\n' "$command" --locked --features 'feature one' -- --nocapture > "$tmp/expected"
  cmp "$tmp/expected" "$tmp/actual"
  EXTRA_ARGS='' bash -eu -c "$script" > "$tmp/actual"
  printf '<%s>\n' "$command" --locked > "$tmp/expected"
  cmp "$tmp/expected" "$tmp/actual"
  if EXTRA_ARGS='--features "incomplete' bash -eu -c "$script" > /dev/null 2>&1; then
    echo "Malformed argument quoting was accepted" >&2
    exit 1
  fi
  if CARGO_RESULT=7 EXTRA_ARGS='' bash -eu -c "$script" > /dev/null; then
    echo "Cargo failure was lost" >&2
    exit 1
  fi
done
echo "Cargo check, clippy and test preserve argument grouping and failures."
