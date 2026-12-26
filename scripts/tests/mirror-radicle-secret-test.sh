#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The Radicle key must not be inherited by downloaded Rust/build code, and the
# mirror step must fail when nothing reached the network.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
yq_bin=${YQ_BIN:-yq}
command -v "$yq_bin" >/dev/null && command -v jq >/dev/null || { echo 'yq v4 and jq required' >&2; exit 2; }
"$yq_bin" -o=json '.jobs."mirror-radicle"' "$root/.github/workflows/mirror-reusable.yml" > "$tmp/job.json"
jq -e --arg secret '${{ secrets.RADICLE_KEY }}' '
  (has("env") | not) and
  ([.steps[] | select(.env.RADICLE_KEY == $secret) | .name] | sort == ["Check Radicle configuration", "Mirror to Radicle"]) and
  all(.steps[] | select(.name != "Check Radicle configuration" and .name != "Mirror to Radicle");
      (tojson | contains("${{ secrets.RADICLE_KEY") | not)) and
  all(.steps[] | select(.name == "Setup Rust" or .name == "Install Radicle" or .name == "Select runner stable Rust" or .name == "Mirror to Radicle");
      .if == "steps.radicle.outputs.configured == '\''true'\'' && vars.RADICLE_RID != '\'''\''") and
  ([.steps[] | select(.name == "Skipped (RADICLE_KEY not configured)" and
      .if == "steps.radicle.outputs.configured != '\''true'\''")] | length == 1) and
  ([.steps[] | select(.name == "Skipped (RADICLE_RID not configured)" and
      .if == "steps.radicle.outputs.configured == '\''true'\'' && vars.RADICLE_RID == '\'''\''")] | length == 1)
' "$tmp/job.json" >/dev/null || { echo 'Radicle key scope or missing-key guards changed' >&2; exit 1; }
for name in 'Check Radicle configuration' 'Install Radicle' 'Mirror to Radicle'; do
  jq -r --arg name "$name" '.steps[] | select(.name == $name) | .run' "$tmp/job.json" > "$tmp/$name.sh"
  [ -s "$tmp/$name.sh" ] || { echo "missing step: $name" >&2; exit 1; }
  bash -n "$tmp/$name.sh"
done
secret=$'example-private-key\nsecond-line'
for configured in true false; do
  : > "$tmp/output"
  key="$secret"; [ "$configured" = true ] || key=''
  RADICLE_KEY="$key" GITHUB_OUTPUT="$tmp/output" bash "$tmp/Check Radicle configuration.sh" > "$tmp/stdout" 2> "$tmp/stderr"
  [ "$(cat "$tmp/output")" = "configured=$configured" ]
  [ ! -s "$tmp/stdout" ] && [ ! -s "$tmp/stderr" ] || { echo 'configuration step logged sensitive data' >&2; exit 1; }
done
mkdir -p "$tmp/bin" "$tmp/home"
cat > "$tmp/bin/cargo" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[ "${RADICLE_KEY+x}" != x ] || { echo 'key leaked to cargo install' >&2; exit 1; }
[[ "$*" =~ ^install\ --locked\ radicle-cli@[0-9.]+\ radicle-node@[0-9.]+\ radicle-remote-helper@[0-9.]+$ ]]
SH
# `rad` and `git` stand in for the network: CASE picks what goes wrong. The key
# handling uses the real ssh-keygen.
cat > "$tmp/bin/rad" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[ "${RADICLE_KEY+x}" != x ] || { echo 'key leaked as rad process environment' >&2; exit 1; }
[ "$(stat -c '%a' "$RAD_HOME/keys/radicle")" = 600 ]
cmp -s "$RAD_HOME/keys/radicle" "$EXPECTED_FILE"
cmp -s <(cut -d' ' -f1,2 "$RAD_HOME/keys/radicle.pub") <(cut -d' ' -f1,2 "$EXPECTED_FILE.pub")
echo "rad $*" >> "$CALLS"
case "$1 ${2:-}" in
  'config init') echo '{"node":{"connect":[]}}' > "$RAD_HOME/config.json" ;;
  'node start') jq -e --arg seed "$SEED" '.node.connect == [$seed]' "$RAD_HOME/config.json" > /dev/null ;;
  'node status') echo z6Mknode ;;
  'node stop') ;;
  "seed $RID") [ "$CASE" != unreachable ] ;;
  "inspect $RID") ;;
  'sync --announce') [ "$CASE" != unannounced ] ;;
  *) echo "unexpected: rad $*" >&2; exit 1 ;;
esac
SH
cat > "$tmp/bin/git" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[ "${RADICLE_KEY+x}" != x ] || { echo 'key leaked as git process environment' >&2; exit 1; }
echo "git $*" >> "$CALLS"
case "$*" in
  'remote add radicle rad://zTEST/z6Mknode') ;;
  'push --force radicle HEAD:refs/heads/main') [ "$CASE" != rejected ] ;;
  'rev-parse HEAD') echo new ;;
  "--git-dir=$RAD_HOME/storage/zTEST rev-parse refs/heads/main")
    if [ "$CASE" = outsider ]; then echo old; else echo new; fi ;;
  *) echo "unexpected: git $*" >&2; exit 1 ;;
esac
SH
printf '#!/bin/sh\n' > "$tmp/bin/sleep"
chmod +x "$tmp"/bin/*
ssh-keygen -q -t ed25519 -N '' -C '' -f "$tmp/key"
ssh-keygen -q -t ed25519 -N 'passphrase' -C '' -f "$tmp/locked"
export PATH="$tmp/bin:$PATH" HOME="$tmp/home" GITHUB_PATH="$tmp/github-path"
export EXPECTED_FILE="$tmp/key" CALLS="$tmp/calls" RID=rad:zTEST SEED=z6Mkseed@seed.example:8776 NODE_ALIAS=owner-mirror
env -u RADICLE_KEY bash "$tmp/Install Radicle.sh"

# mirror CASE KEYFILE: run the mirror step as GitHub does; leaves $rc and $tmp/out.
mirror() {
  : > "$CALLS"; rm -rf "$tmp/runner"; mkdir "$tmp/runner"; rc=0
  CASE="$1" RUNNER_TEMP="$tmp/runner" RADICLE_KEY="$(cat "$2")" \
    bash -e "$tmp/Mirror to Radicle.sh" > "$tmp/out" 2>&1 || rc=$?
}
fail() { echo "$1" >&2; cat "$tmp/out" >&2; exit 1; }

mirror good "$tmp/key"
[ "$rc" = 0 ] || fail 'the mirror step failed with everything in place'
grep -q '^git push ' "$CALLS" && grep -q "^rad sync --announce $RID" "$CALLS" || fail 'nothing was pushed or announced'
for case in unreachable:'Could not fetch' rejected: outsider:'not one of its delegates' unannounced:; do
  mirror "${case%%:*}" "$tmp/key"
  [ "$rc" != 0 ] || fail "the mirror step passed although it was ${case%%:*}"
  [ -z "${case#*:}" ] || grep -q "${case#*:}" "$tmp/out" || fail "no reason given for ${case%%:*}"
  [ "$(tail -1 "$CALLS")" = 'rad node stop' ] || fail "the node was left running after ${case%%:*}"
done
mirror good "$tmp/locked"
[ "$rc" != 0 ] && grep -q 'without a passphrase' "$tmp/out" || fail 'a key with a passphrase was accepted'
echo 'PASS: Radicle key is step-scoped and never exported; the mirror step pushes, and fails when nothing was published'
