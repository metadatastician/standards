#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
wf="$repo/.github/workflows/boj-build.yml"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
# Exercise the script the runner executes, with the transport replaced locally.
awk '/^        run: \|$/ { copying=1; next }
     copying && /^          / { print substr($0,11); next }
     copying && /^[[:space:]]*$/ { print ""; next }
     copying { exit }' "$wf" > "$tmp/trigger.sh"
test -s "$tmp/trigger.sh"
grep -Fqx "        if: env.BOJ_URL != ''" "$wf"

cat > "$tmp/curl" <<'MOCK'
#!/usr/bin/env bash
set -eu
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
  case "${args[i]}" in
    --proto) test "${args[i+1]}" = '=https'; seen_proto=true ;;
    --data) jq -e --arg branch "$BRANCH_NAME" '.repo == "org/repo" and .branch == $branch and .engine == "casket"' <<< "${args[i+1]}" >/dev/null; seen_body=true ;;
  esac
done
test "${seen_proto:-false}" = true
test "${seen_body:-false}" = true
test "${args[-1]}" = 'https://example.invalid/cartridges/ssg-mcp/invoke'
printf '%s' "$HTTP_STATUS"
exit "$CURL_EXIT"
MOCK
chmod +x "$tmp/curl"
export PATH="$tmp:$PATH" REPO_NAME=org/repo BRANCH_NAME='quoted"branch' BOJ_URL=https://example.invalid/
for row in '204 0 0' '302 0 1' '401 0 1' '500 0 1' '000 28 28'; do
  read -r HTTP_STATUS CURL_EXIT expected <<< "$row"
  export HTTP_STATUS CURL_EXIT
  actual=0
  bash "$tmp/trigger.sh" > "$tmp/log" 2>&1 || actual=$?
  if [[ $actual != "$expected" ]]; then
    echo "HTTP $HTTP_STATUS, curl $CURL_EXIT: expected $expected, got $actual" >&2
    exit 1
  fi
done
echo "Optional trigger and five transport outcomes verified."
