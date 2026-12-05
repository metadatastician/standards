#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# fix-mise-cargo-tasks-test.sh — fixture suite for scripts/fix-mise-cargo-tasks.sh.
# Offline. Each fixture is a tiny repository; the planted negatives are the
# cases the script must leave alone (a root Cargo.toml, a task with `dir`, a
# non-cargo task) and the cases it must refuse to guess (no toolchain marker,
# two nested crates, an array run).
#
# Run: bash scripts/tests/fix-mise-cargo-tasks-test.sh
# TARGET=<path> runs the suite against another copy (used for mutant checks).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET="${TARGET:-$SCRIPT_DIR/../fix-mise-cargo-tasks.sh}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

# ok: record and print a passing assertion.
ok()  { echo "PASS: $1"; pass=$((pass + 1)); }
# bad: record and print a failing assertion.
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }

# repo NAME: make a fixture repo whose mise.toml has the template cargo tasks.
repo() {
  mkdir -p "$WORK/$1"
  cat > "$WORK/$1/mise.toml" <<'EOF'
[tools]
bun = "latest"

[tasks.build]
run = "cargo build --release"

[tasks.test]
run = "cargo test"

[tasks.lint]
run = "cargo clippy"
EOF
}

# run_of NAME TASK: print the run value of TASK in NAME's mise.toml.
run_of() {
  awk -v sec="[tasks.$2]" '/^\[/{c=$0} c==sec && /^run =/{sub(/^run = "/,""); sub(/"$/,""); print; exit}' "$WORK/$1/mise.toml"
}

# expect NAME TASK WANT: assert the run value after --write.
expect() {
  local got; got="$(run_of "$1" "$2")"
  if [ "$got" = "$3" ]; then ok "$1 $2 -> $3"; else bad "$1 $2: got [$got] want [$3]"; fi
}

repo julia;   touch "$WORK/julia/Project.toml"
repo mix;     touch "$WORK/mix/mix.exs"
repo gleam;   touch "$WORK/gleam/gleam.toml"
repo just;    printf 'build:\n    zig build\n\n# run tests\ntest *ARGS:\n    ./tests/run.sh\n' > "$WORK/just/Justfile"
repo justpart; printf 'build:\n    zig build\n' > "$WORK/justpart/Justfile"; touch "$WORK/justpart/build.zig"
repo zig;     touch "$WORK/zig/build.zig"
repo nested;  mkdir -p "$WORK/nested/server"; touch "$WORK/nested/server/Cargo.toml"
repo rootcargo; touch "$WORK/rootcargo/Cargo.toml"
repo twocrates; mkdir -p "$WORK/twocrates/a" "$WORK/twocrates/b"; touch "$WORK/twocrates/a/Cargo.toml" "$WORK/twocrates/b/Cargo.toml"
repo vendored; mkdir -p "$WORK/vendored/vendor/x" "$WORK/vendored/target/y"; touch "$WORK/vendored/vendor/x/Cargo.toml" "$WORK/vendored/target/y/Cargo.toml"
repo nothing
repo withdir; printf '[tasks.build]\ndir = "backend"\nrun = "cargo build --release"\n' > "$WORK/withdir/mise.toml"
repo arrayrun; printf '[tasks.build]\nrun = ["cargo build", "echo"]\n' > "$WORK/arrayrun/mise.toml"
repo notcargo; printf '[tasks.build]\nrun = "just build"\n[tasks.test]\nrun = "cargo-nextest run"\n' > "$WORK/notcargo/mise.toml"
repo both;    touch "$WORK/both/Project.toml"; printf 'build:\n    echo\ntest:\n    echo\n' > "$WORK/both/Justfile"

cp "$WORK/julia/mise.toml" "$WORK/julia.before"

# Report mode writes nothing.
out="$(bash "$TARGET" "$WORK/julia")"; rc=$?
if cmp -s "$WORK/julia/mise.toml" "$WORK/julia.before"; then ok "report mode leaves the file alone"; else bad "report mode wrote the file"; fi
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q $'\tbuild\tFIX\tjulia\t'; then ok "report mode prints FIX, exit 0"; else bad "report mode output/exit ($rc): $out"; fi

for r in julia mix gleam just justpart zig nested rootcargo vendored withdir notcargo both; do
  bash "$TARGET" --write "$WORK/$r" > "$WORK/$r.out"; echo $? > "$WORK/$r.rc"
done

expect julia build "julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.build()'"
expect julia test  "julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()'"
expect julia lint  "cargo clippy"
expect mix build "mix compile"
expect mix test  "mix test"
expect gleam build "gleam build"
expect gleam test  "gleam test"
expect just build "just build"
expect just test  "just test"
expect justpart build "just build"
expect justpart test  "zig build test"
expect zig build "zig build"
expect zig test  "zig build test"
expect nested build "cargo build --release --manifest-path server/Cargo.toml"
expect nested test  "cargo test --manifest-path server/Cargo.toml"
expect rootcargo build "cargo build --release"
expect withdir build "cargo build --release"
expect notcargo build "just build"
expect notcargo test "cargo-nextest run"
expect both build "julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.build()'"

if grep -q 'bun = "latest"' "$WORK/julia/mise.toml" && grep -q '^\[tasks.lint\]' "$WORK/julia/mise.toml"; then ok "other content kept"; else bad "other content lost"; fi
if [ "$(cat "$WORK/rootcargo.rc")" = 0 ] && grep -q $'\tOK\t' "$WORK/rootcargo.out"; then ok "root Cargo.toml is OK"; else bad "root Cargo.toml not OK"; fi

# Refusals: MANUAL, exit 1, file untouched.
for r in nothing twocrates arrayrun vendored; do
  cp "$WORK/$r/mise.toml" "$WORK/$r.before"
  bash "$TARGET" --write "$WORK/$r" > "$WORK/$r.out"; rc=$?
  if [ "$rc" = 1 ] && grep -q $'\tMANUAL\t' "$WORK/$r.out" && cmp -s "$WORK/$r/mise.toml" "$WORK/$r.before"; then
    ok "$r is MANUAL and untouched"
  else
    bad "$r: rc=$rc $(cat "$WORK/$r.out")"
  fi
done

# Idempotent: a second --write changes nothing.
cp "$WORK/julia/mise.toml" "$WORK/julia.after"
bash "$TARGET" --write "$WORK/julia" > /dev/null
if cmp -s "$WORK/julia/mise.toml" "$WORK/julia.after"; then ok "second run is a no-op"; else bad "second run changed the file"; fi

bash "$TARGET" >/dev/null 2>&1; [ $? = 2 ] && ok "no args is a usage error" || bad "no args exit"

echo "fix-mise-cargo-tasks: $pass passed, $fail failed"
[ "$fail" = 0 ]
