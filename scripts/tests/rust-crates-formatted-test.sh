#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# rust-crates-formatted-test.sh: every tracked Rust crate passes `cargo fmt --check` (#933).
#
# Each crate is entered on its own, because there is no manifest at the root.
#
# Run: bash scripts/tests/rust-crates-formatted-test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
# Exit 2 is this repository's "could not run", which is not a pass.
cargo fmt --version >/dev/null 2>&1 || { echo "COULD NOT RUN: cargo fmt is not installed" >&2; exit 2; }

mapfile -t manifests < <(git ls-files -- 'Cargo.toml' '*/Cargo.toml')
[ "${#manifests[@]}" -gt 0 ] || { echo "FAIL: no crate found"; exit 1; }
failed=0
for manifest in "${manifests[@]}"; do
  if cargo fmt --manifest-path "$manifest" --check >/dev/null 2>&1; then echo "PASS: $manifest"
  else echo "FAIL: $manifest is not formatted; run: cargo fmt --manifest-path $manifest"; failed=1; fi
done
exit "$failed"
