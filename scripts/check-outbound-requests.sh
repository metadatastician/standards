#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Outbound-request probe for 3-practice/HTTP-METHOD-POLICY.adoc (#1089).
#
# Usage: check-outbound-requests.sh [DIR]     (default: the current directory)
#
# Reads the code under DIR and fails on four things the policy forbids:
#
#   HM-4  a method-override header (X-HTTP-Method-Override and its variants)
#   HM-3  a curl write that also follows redirects: on a 307 or 308 curl sends
#         the write again, to wherever the redirect points
#   HM-7  a credential in a URL query parameter
#   HM-8  curl with certificate checks switched off
#
# A credential in the user part of a URL (user:password@host, or a token or
# variable before the @) also fails HM-7. REMOTE-URL-POLICY.adoc says how to
# pass a token instead: a git credential helper that reads the environment.
#
# This is a line scanner for shell-shaped code, not a proof that the code is
# free of OWASP Top 10 faults. What it cannot see (a method held in a variable,
# an HTTP client library's redirect setting, GraphQL mutations) is listed in
# the policy as review-only. Prose (.adoc, .md) and archives are not read.
#
# Exit 0 clean, 1 finding, 2 usage error or nothing to scan.
set -euo pipefail

root=${1:-.}
[ -d "$root" ] || { echo "$root: not a directory" >&2; exit 2; }
cd "$root"

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  list() { git ls-files -z --cached --others --exclude-standard; }
else
  list() { find . -type f -not -path '*/.git/*' -print0; }
fi

files=()
while IFS= read -r -d '' f; do
  f=${f#./}
  # This probe and its test spell the forbidden shapes out.
  case "$f" in
    scripts/check-outbound-requests.sh|scripts/tests/check-outbound-requests-test.sh) continue ;;
    9-archive/*|archive/*|*/archive/*) continue ;;
  esac
  case "${f##*/}" in
    *.sh|*.bash|*.yml|*.yaml|*.kyaml|*.js|*.mjs|*.cjs|*.rs|*.jl|*.ex|*.exs|*.affine|*.ncl|*.just) ;;
    Justfile|justfile|Containerfile|Dockerfile) ;;
    *) case "$f" in .githooks/*|hooks/*) ;; *) continue ;; esac ;;
  esac
  [ -f "$f" ] && files+=("$f")
done < <(list)
[ "${#files[@]}" -gt 0 ] || { echo 'no code files to scan' >&2; exit 2; }

awk '
  function report(rule, msg) { printf "%s:%d: %s: %s\n", FILENAME, first, rule, msg; bad = 1 }

  # One simple command. Reads curl options only, never the URL or a body.
  function curl_cmd(cmd,   t, n, i, j, w, c, method, follow, body, get, write, off) {
    if (!match(cmd, /(^|[^A-Za-z0-9_.\/-])curl[ \t]/)) return
    n = split(substr(cmd, RSTART + RLENGTH), t, /[ \t]+/)
    for (i = 1; i <= n; i++) {
      w = t[i]
      if (w ~ /^--/) {
        if (w == "--location" || w == "--location-trusted") follow = 1
        else if (w == "--insecure" || w == "--proxy-insecure") off = 1
        else if (w == "--get") get = 1
        else if (w == "--request") method = t[++i]
        else if (w ~ /^--request=/) method = substr(w, 11)
        else if (w ~ /^--(data|data-[a-z]+|json|form|form-string|upload-file)(=|$)/) { body = 1; if (w !~ /=/) i++ }
        else if (w == "--header" || w == "--output" || w == "--write-out" || w == "--user-agent") i++
      } else if (w ~ /^-[A-Za-z]/) {
        for (j = 2; j <= length(w); j++) {
          c = substr(w, j, 1)
          if (c == "L") follow = 1
          else if (c == "k") off = 1
          else if (c == "G") get = 1
          else if (c == "X") { method = (j < length(w)) ? substr(w, j + 1) : t[++i]; break }
          else if (c ~ /[dFT]/) { body = 1; if (j == length(w)) i++; break }
          else if (c ~ /[oHuAebcwxEKCDmrtyYzQPU]/) { if (j == length(w)) i++; break }
        }
      }
    }
    gsub(/["\047]/, "", method)
    write = (method ~ /^(POST|PUT|PATCH|DELETE)$/) || (body && !get && method == "")
    if (write && follow) report("HM-3", "curl write follows redirects; a 307 or 308 sends it again")
    if (off) report("HM-8", "curl with certificate checks off")
  }

  function check(line,   low, parts, n, i) {
    low = tolower(line)
    if (low ~ /x-http-method-override|x-method-override|x-http-method["\047 :]/)
      report("HM-4", "method-override header")
    if (low ~ /https?:\/\/[^ \t"\047<>]*[?&](access_token|api_key|apikey|client_secret|private_token|password|secret|token)=/)
      report("HM-7", "credential in a URL query")
    if (low ~ /https?:\/\/[^ \t"\047<>\/@]*:[^ \t"\047<>\/@]+@/ ||
        low ~ /https?:\/\/[^ \t"\047<>\/@]*(\$|gh[pousr]_|github_pat_)[^ \t"\047<>\/@]*@/)
      report("HM-7", "credential in the user part of a URL (REMOTE-URL-POLICY.adoc)")
    n = split(line, parts, / \|\|? | && |; /)
    for (i = 1; i <= n; i++) curl_cmd(parts[i])
  }

  function flush() { if (buf != "") check(buf); buf = "" }

  FNR == 1 { if (NR > 1) { save = FILENAME; FILENAME = prev; flush(); FILENAME = save } prev = FILENAME }
  buf == "" { first = FNR; if ($0 ~ /^[ \t]*(#|\/\/)/) next }
  {
    if ($0 ~ /\\$/) { buf = buf substr($0, 1, length($0) - 1) " "; next }
    buf = buf $0
    flush()
  }
  END { flush(); exit bad }
' "${files[@]}" >&2 || {
  echo 'Outbound-request check failed. Rules: 3-practice/HTTP-METHOD-POLICY.adoc' >&2
  exit 1
}
echo "OK: ${#files[@]} code file(s), no forbidden outbound-request shape"
