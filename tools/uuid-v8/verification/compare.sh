#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

mkdir -p "$tmp/ada" "$tmp/rust"
gnatmake -q -gnat2022 -gnata -I"$here" -D "$tmp/ada" -o "$tmp/vectors" "$here/tests/vectors.adb"
"$tmp/vectors" > "$tmp/ada.out"

cp "$here/../Cargo.toml" "$here/../Cargo.lock" "$tmp/rust/"
cp -R "$here/../src" "$tmp/rust/src"
mkdir -p "$tmp/rust/examples"
cp "$here/tests/vectors.rs" "$tmp/rust/examples/vectors.rs"
cargo run --quiet --locked --manifest-path "$tmp/rust/Cargo.toml" --example vectors > "$tmp/rust.out"
cmp "$tmp/ada.out" "$tmp/rust.out"
echo "$(wc -l < "$tmp/rust.out") Rust and Ada results agree."
