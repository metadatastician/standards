#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Proves check-ijson-jcs.sh CAN FAIL, and classifies each file for the right
# reason: canonical, not canonical and invalid, for both .json and .jsonl, with
# the JSONC carve-out skipped. Report-only mode must exit 0 whatever it finds;
# --enforce must exit 1 on any finding; a missing tool or path must exit 2.
#
# Needs the ijson-jcs binary on PATH or in $IJSON_JCS (resolved to an absolute
# path below, because some tests wrap it).
set -euo pipefail
SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/check-ijson-jcs.sh"
IJSON_JCS="$(command -v "${IJSON_JCS:-ijson-jcs}")"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
# Run the checker (with any extra flags) over $WORK/t and compare its exit code.
expect() { # expect <wanted-exit> <label> [checker flags...]
  local want="$1" label="$2" got=0; shift 2
  (cd "$WORK" && "$SCRIPT" "$@" t) >"$WORK/out" 2>&1 || got=$?
  if [ "$got" = "$want" ]; then pass=$((pass+1)); echo "  ok    $label"
  else fail=$((fail+1)); echo "  FAIL  $label (wanted exit $want, got $got)"; sed 's/^/        /' "$WORK/out"; fi
}
# Empty the scratch tree.
fresh() { rm -rf "$WORK/t"; mkdir -p "$WORK/t"; }
# Assert the last checker output contains a fixed string.
names() { # names <fixed-string> <label>
  if grep -qF -- "$1" "$WORK/out"; then pass=$((pass+1)); echo "  ok    $2"
  else fail=$((fail+1)); echo "  FAIL  $2"; sed 's/^/        /' "$WORK/out"; fi
}

echo ".json"
fresh; printf '{"a":1,"b":[true,null]}\n' > "$WORK/t/a.json"
expect 0 "a canonical .json passes --enforce" --enforce
names "1 canonical, 0 not canonical, 0 invalid" "it is counted canonical"
fresh; printf '{"b":1,"a":2}\n' > "$WORK/t/a.json"
expect 0 "an unsorted .json is reported, exit 0 (report-only)"
names "NOT CANONICAL t/a.json" "the report names the unsorted file"
expect 1 "an unsorted .json fails --enforce" --enforce
fresh; printf '{\n  "a": 1\n}\n' > "$WORK/t/a.json"
expect 1 "a pretty-printed .json fails --enforce" --enforce
fresh; printf '{"a":1}' > "$WORK/t/a.json"
expect 1 "a .json without a final newline fails --enforce" --enforce
names "NOT CANONICAL t/a.json" "the missing newline is classed non-canonical"
fresh; printf '{"a":1}\n\n' > "$WORK/t/a.json"
expect 1 "a .json with two final newlines fails --enforce" --enforce
fresh; printf '{"a":1,"a":2}\n' > "$WORK/t/a.json"
expect 1 "a duplicate-key .json fails --enforce" --enforce
names "INVALID t/a.json" "the duplicate key is classed invalid, not merely non-canonical"
fresh; printf '{"a":' > "$WORK/t/a.json"
expect 0 "a truncated .json is reported, exit 0 (report-only)"
names "INVALID t/a.json" "the truncated file is classed invalid"

echo ".jsonl"
fresh; printf '{"a":1}\n{"b":[1,2]}\n' > "$WORK/t/a.jsonl"
expect 0 "a canonical .jsonl passes --enforce" --enforce
names "1 canonical" "it is counted canonical"
fresh; printf '{"a":1}\n{"z":1,"b":2}\n' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl whose SECOND line is unsorted fails --enforce" --enforce
names "NOT CANONICAL t/a.jsonl" "the report names the .jsonl"
fresh; printf '{"a":1}\n{"b": 2}\n' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl line with insignificant whitespace fails --enforce" --enforce
fresh; printf '{"a":1}\n{"b":2}' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl without a final newline fails --enforce" --enforce
fresh; printf '{"a":1}\n\n{"b":2}\n' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl with a blank line fails --enforce" --enforce
names "INVALID t/a.jsonl" "the blank line is classed invalid"
fresh; printf '{"a":1}\n{"b":\n' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl with an unparseable line fails --enforce" --enforce
names "INVALID t/a.jsonl" "the unparseable line is classed invalid"
fresh; : > "$WORK/t/a.jsonl"
expect 0 "an empty .jsonl passes --enforce" --enforce
names "1 canonical, 0 not canonical, 0 invalid" "the empty .jsonl is counted canonical"
fresh; printf '{"a":1}\n{"b":2}\n{"c":3}\n{"b":\n{"d":4}\n{"e":5}\n' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl with an unparseable record in the MIDDLE fails --enforce" --enforce
names "INVALID t/a.jsonl" "the mid-file unparseable record classes the file invalid"
names "0 canonical, 0 not canonical, 1 invalid" "and it is counted once, as invalid"
fresh; printf '{"a":1}\n{"z":1,"b":2}\n{"c":3}\n\n{"e":5}\n' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl with a not-canonical record then a blank line fails --enforce" --enforce
names "INVALID t/a.jsonl" "invalid outranks not-canonical, wherever the records sit"
fresh; printf '{"a":1}\n{"b":2}\0\n' > "$WORK/t/a.jsonl"
expect 1 "a .jsonl record holding a NUL byte fails --enforce" --enforce
names "INVALID t/a.jsonl" "the NUL record is invalid (bash used to drop it silently)"
fresh; for i in $(seq 1 300); do printf '{"n":%s}\n' "$i"; done > "$WORK/t/a.jsonl"
expect 0 "a 300-record canonical .jsonl passes --enforce" --enforce
# 2^53+1 does not survive binary64: ijson-jcs classed it INVALID before
# ijson-jcs#60 and NOT CANONICAL after, and it must never pass. JSON-POLICY J-1
# also rules out integers beyond the range that binary64 holds exactly (2^53),
# but the pinned gate passes those; that waits on ijson-jcs#83, and this test
# will check it once that lands.
fresh; printf '{"n":9007199254740993}\n' > "$WORK/t/a.json"; printf '{"n":9007199254740993}\n' > "$WORK/t/a.jsonl"
expect 1 "2^53+1, which binary64 rounds, fails --enforce in .json and .jsonl" --enforce
names "0 canonical" "neither file is counted canonical"

echo "one process, fail closed"
# The whole scan is one ijson-jcs process, however many files and records.
fresh; mkdir -p "$WORK/t/sub"
for i in 1 2 3; do printf '{"a":%s}\n' "$i" > "$WORK/t/f$i.json"; done
for i in $(seq 1 50); do printf '{"n":%s}\n' "$i"; done > "$WORK/t/sub/a.jsonl"
cp "$WORK/t/sub/a.jsonl" "$WORK/t/sub/b.jsonl"
printf '#!/usr/bin/env bash\necho x >>"$COUNT_FILE"\nexec "$REAL_IJSON_JCS" "$@"\n' > "$WORK/counting-ijson-jcs"
chmod +x "$WORK/counting-ijson-jcs"
: > "$WORK/count"
got=0; (cd "$WORK" && COUNT_FILE="$WORK/count" REAL_IJSON_JCS="$IJSON_JCS" IJSON_JCS="$WORK/counting-ijson-jcs" "$SCRIPT" --enforce t) >"$WORK/out" 2>&1 || got=$?
if [ "$got" = 0 ] && [ "$(wc -l <"$WORK/count" | tr -d ' ')" = 1 ] && grep -qF "5 file(s) checked, 5 canonical" "$WORK/out"; then
  pass=$((pass+1)); echo "  ok    a 5-file tree with 100 records costs exactly one ijson-jcs process"
else fail=$((fail+1)); echo "  FAIL  a 5-file tree with 100 records costs exactly one ijson-jcs process (exit $got, $(wc -l <"$WORK/count") calls)"; sed 's/^/        /' "$WORK/out"; fi
# A crashing ijson-jcs must never read as a pass, nor as a mere finding.
printf '#!/usr/bin/env bash\nkill -SEGV $$\n' > "$WORK/crashing-ijson-jcs"
# An ijson-jcs from before `gate` (as standards pinned until this script used it).
printf '#!/usr/bin/env bash\necho "ijson-jcs: unknown command" >&2\nexit 2\n' > "$WORK/old-ijson-jcs"
chmod +x "$WORK/crashing-ijson-jcs" "$WORK/old-ijson-jcs"
fresh; printf '{"a":1}\n' > "$WORK/t/a.json"; printf '{"a":1}\n' > "$WORK/t/a.jsonl"
for stub in crashing old; do
  for mode in --enforce report-only; do
    got=0
    if [ "$mode" = --enforce ]; then (cd "$WORK" && IJSON_JCS="$WORK/$stub-ijson-jcs" "$SCRIPT" --enforce t) >"$WORK/out" 2>&1 || got=$?
    else (cd "$WORK" && IJSON_JCS="$WORK/$stub-ijson-jcs" "$SCRIPT" t) >"$WORK/out" 2>&1 || got=$?; fi
    if [ "$got" = 2 ]; then pass=$((pass+1)); echo "  ok    a $stub ijson-jcs exits 2 ($mode)"
    else fail=$((fail+1)); echo "  FAIL  a $stub ijson-jcs exits 2 ($mode, got $got)"; sed 's/^/        /' "$WORK/out"; fi
  done
done

echo "scope"
fresh; mkdir -p "$WORK/t/.devcontainer" "$WORK/t/.vscode"
printf '// SPDX-License-Identifier: MPL-2.0\n{ "name": "x" }\n' > "$WORK/t/.devcontainer/devcontainer.json"
printf '// comment\n{ "b": 1, "a": 2 }\n' > "$WORK/t/.vscode/settings.json"
expect 0 "tool-demanded JSONC is skipped under --enforce" --enforce
names "2 JSONC carve-out(s) skipped" "the skips are counted, not hidden"
fresh; mkdir -p "$WORK/t/sub/deeper"; printf '{"b":1,"a":2}\n' > "$WORK/t/sub/deeper/x.json"
expect 1 "a non-canonical .json in a nested directory fails --enforce" --enforce
fresh; mkdir -p "$WORK/t/node_modules/p" "$WORK/t/.git"
printf '{"b":1,"a":2}\n' > "$WORK/t/node_modules/p/package.json"
printf '{"b":1,"a":2}\n' > "$WORK/t/.git/x.json"
expect 0 "node_modules/ and .git/ are not scanned" --enforce
fresh
expect 0 "an empty tree passes --enforce" --enforce
names "0 file(s) checked" "the empty tree reports zero files"

echo "names in reports"
# A line feed in a name could start a line with `::` and forge a workflow
# command in a CI log; control bytes and the backslash are shown as \xNN.
fresh; printf '{"b":1,"a":2}\n' > "$WORK/t/$(printf 'a\n::error::forged\\b\177.json')"
printf '{"b":1,"a":2}\n' > "$WORK/t/plain.json"
# Inside GitHub Actions `gate` adds one ::notice summary of its own, so the
# environment is set on each side rather than inherited from whoever runs this.
(cd "$WORK" && env -u GITHUB_ACTIONS "$SCRIPT" t) >"$WORK/out" 2>&1 || true
names 'NOT CANONICAL t/a\x0A::error::forged\x5Cb\x7F.json' "control bytes and a backslash in a name are escaped"
names 'NOT CANONICAL t/plain.json' "an ordinary name is unchanged"
# Outside Actions, no line may start with `::` at all. The runner trims leading
# blanks before reading a command, so an indented `::` counts too.
if grep -q '^[[:space:]]*::' "$WORK/out"; then fail=$((fail+1)); echo "  FAIL  outside Actions, no output line may start a workflow command"; sed 's/^/        /' "$WORK/out"
else pass=$((pass+1)); echo "  ok    outside Actions, no output line starts a workflow command"; fi
# Under Actions, ijson-jcs adds ONE workflow command of its own: the summary
# notice, built from counts only. That line, and no other, may start with `::`.
# (Testing for "no `::` line" here failed on every CI run: the tool's own
# notice is not a forgery, and a name can never reach the start of a line.)
(cd "$WORK" && GITHUB_ACTIONS=true "$SCRIPT" t) >"$WORK/out" 2>&1 || true
names 'NOT CANONICAL t/a\x0A::error::forged\x5Cb\x7F.json' "the name is escaped inside Actions too"
own='^::notice title=ijson-jcs \(report-only\)::ijson-jcs: [0-9]+ file\(s\) checked, [0-9]+ canonical, [0-9]+ not canonical, [0-9]+ invalid; [0-9]+ JSONC carve-out\(s\) skipped\. Fix with: ijson-jcs fix <file>$'
if [ "$(grep -c '^[[:space:]]*::' "$WORK/out")" = 1 ] && [ "$(grep -cE "$own" "$WORK/out")" = 1 ]; then
  pass=$((pass+1)); echo "  ok    under Actions, the only workflow command is the tool's own count-only notice"
else fail=$((fail+1)); echo "  FAIL  under Actions, the only workflow command may be the tool's own count-only notice"; sed 's/^/        /' "$WORK/out"; fi

echo "cannot list, and order"
fresh; mkdir -p "$WORK/t/locked"; printf '{"a":1}\n' > "$WORK/t/ok.json"; printf '{"a":1}\n' > "$WORK/t/locked/x.json"
chmod 000 "$WORK/t/locked"
if [ -r "$WORK/t/locked" ] || [ "$(id -u)" = 0 ]; then
  echo "  SKIP  an unlistable directory exits 2 (this user can read a mode-000 directory: run as an ordinary user)"
else
  got=0; (cd "$WORK" && "$SCRIPT" --enforce t) >"$WORK/out" 2>"$WORK/err" || got=$?
  if [ "$got" = 2 ] && [ ! -s "$WORK/out" ]; then
    pass=$((pass+1)); echo "  ok    an unlistable directory exits 2 under --enforce with nothing on stdout"
  else fail=$((fail+1)); echo "  FAIL  an unlistable directory exits 2 with nothing on stdout (exit $got)"; sed 's/^/        /' "$WORK/out" "$WORK/err"; fi
fi
chmod 755 "$WORK/t/locked"
# Bytewise order whatever the locale: every uppercase name sorts before every
# lowercase one. Run under a UTF-8 locale when one exists, so a script that
# forgot LC_ALL=C is caught; otherwise the check still holds under the C locale.
fresh
for n in b a B A; do printf '{"z":1,"a":2}\n' > "$WORK/t/$n.json"; done
locale_name=""
for candidate in en_US.UTF-8 en_US.utf8 en_GB.UTF-8 de_DE.UTF-8; do
  # A collating locale puts a before B; the C locale puts B first.
  if [ "$(printf 'B\0a\0' | LC_ALL="$candidate" sort -z 2>/dev/null | tr -d '\0' | head -c 1)" = a ]; then
    locale_name="$candidate"; break
  fi
done
(cd "$WORK" && LC_ALL="${locale_name:-C}" "$SCRIPT" t) >"$WORK/out" 2>&1 || true
order="$(grep -o 't/[A-Za-z]\.json' "$WORK/out" | tr '\n' ' ')"
if [ "$order" = "t/A.json t/B.json t/a.json t/b.json " ]; then
  pass=$((pass+1)); echo "  ok    files are listed in bytewise order (locale: ${locale_name:-C})"
else fail=$((fail+1)); echo "  FAIL  files are listed in bytewise order (got: $order; locale ${locale_name:-C})"; fi

echo "cannot look"
fresh
got=0; "$SCRIPT" "$WORK/does-not-exist" >"$WORK/out" 2>&1 || got=$?
if [ "$got" = 2 ]; then pass=$((pass+1)); echo "  ok    a missing path exits 2"
else fail=$((fail+1)); echo "  FAIL  a missing path exits 2 (got $got)"; fi
got=0; IJSON_JCS=ijson-jcs-not-installed "$SCRIPT" "$WORK/t" >"$WORK/out" 2>&1 || got=$?
if [ "$got" = 2 ]; then pass=$((pass+1)); echo "  ok    a missing ijson-jcs binary exits 2"
else fail=$((fail+1)); echo "  FAIL  a missing ijson-jcs binary exits 2 (got $got)"; fi

echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
