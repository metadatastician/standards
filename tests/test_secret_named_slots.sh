#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell
#
# Every named-secret-slot rule in config/gitleaks/estate-baseline.toml must
# report a literal in its slot and stay silent on a reference. Fails closed:
# no gitleaks, an unreadable report or an untested rule is a failure.
#
# Usage: GITLEAKS_BIN=/path/to/gitleaks tests/test_secret_named_slots.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
baseline="${BASELINE:-$root/config/gitleaks/estate-baseline.toml}"
command -v jq >/dev/null || { echo "FAIL: jq not found"; exit 1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

# Without GITLEAKS_BIN, fetch the version the estate's gate pins, by checksum.
bin="${GITLEAKS_BIN:-}"
if [ -z "$bin" ]; then
  version=8.18.4
  sha=ba6dbb656933921c775ee5a2d1c13a91046e7952e9d919f9bac4cec61d628e7d
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --max-time 120 \
    "https://github.com/gitleaks/gitleaks/releases/download/v${version}/gitleaks_${version}_linux_x64.tar.gz" \
    -o "$work/gitleaks.tar.gz"
  printf '%s  %s\n' "$sha" "$work/gitleaks.tar.gz" | sha256sum -c - >/dev/null
  tar -xzf "$work/gitleaks.tar.gz" -C "$work" gitleaks
  bin="$work/gitleaks"
fi
command -v "$bin" >/dev/null || { echo "FAIL: gitleaks not found ($bin)"; exit 1; }
fails=0; tested=""

# scan FILE CONTENT -> sets $found to the rule ids, one per line. Call it directly, never in a
# pipe or $( ): a scanner failure must stop the run, not read as "clean". The report stays
# outside the scanned tree: gitleaks would otherwise scan its own output.
found=""
scan() {
  rm -rf "$work/tree"; mkdir -p "$work/tree/$(dirname "$1")"
  printf '%s\n' "$2" > "$work/tree/$1"
  "$bin" detect --no-git --source "$work/tree" -c "$baseline" --redact \
    --exit-code 0 -f json -r "$work/report.json" >/dev/null 2>"$work/err" \
    || { echo "FAIL: scanner error: $(tail -1 "$work/err")" >&2; exit 1; }
  found="$(jq -r '.[].RuleID' "$work/report.json")" || { echo "FAIL: unreadable report" >&2; exit 1; }
}
caught() { # RULE FILE CONTENT
  tested="$tested $1"
  scan "$2" "$3"
  if grep -qx "$1" <<<"$found"; then echo "ok   caught  $1 ($2)"
  else echo "FAIL missed  $1 ($2)"; fails=$((fails + 1)); fi
}
clean() { # FILE CONTENT
  local got; scan "$1" "$2"; got="$(grep '^estate-' <<<"$found" || true)"
  if [ -z "$got" ]; then echo "ok   clean   $1"
  else echo "FAIL false alarm in $1: $got"; fails=$((fails + 1)); fi
}

# The word is assembled so that this file carries no literal in a slot.
w="plain""word"; n="123""456"; none="no""ne"; two="p""w"; q="'"; bt='`' 

caught estate-beam-cookie-assignment stapeln.toml "env = { RELEASE_COOKIE = \"$w\" }"
caught estate-beam-cookie-assignment lib/a.ex "System.get_env(\"RELEASE_COOKIE\", \"$w\")"
caught estate-beam-cookie-env-line Containerfile "ENV RELEASE_COOKIE=$w \\"$'\n'"    A=b"
caught estate-beam-cookie-env-line compose.yaml "      RELEASE_COOKIE: $w"
caught estate-beam-setcookie-flag rel/vm.args "-setcookie $w"
caught estate-beam-set-cookie-call lib/b.ex "Node.set_cookie(:$w)"
caught estate-beam-release-cookie mix.exs "releases: [app: [cookie: \"$w\"]]"
caught estate-phoenix-secret-key-base config/dev.exs "  secret_key_base: \"$w\","
caught estate-gleam-wisp-secret src/app.gleam "wisp_mist.handler(handle, \"$w\")"
caught estate-julia-cluster-cookie src/a.jl "Distributed.cluster_cookie(\"$w\")"
caught estate-julia-worker-flag run.sh "julia --project=. --worker=$w"
caught estate-julia-genie-secret config/secrets.jl "Genie.Secrets.secret_token!(\"$w\")"
caught estate-rust-jwt-literal src/a.rs "EncodingKey::from_secret(b\"$w\")"
caught estate-rust-rocket-secret Rocket.toml "secret_key = \"$w\""
caught estate-cargo-registry-token .cargo/credentials.toml "token = \"$w\""
caught estate-ocaml-dream-secret bin/main.ml "Dream.set_secret \"$w\""
caught estate-js-jwt-literal a.js "jwt.sign(payload, \"$w\")"
caught estate-js-session-secret b.js "app.use(session({ resave: false, secret: \"$w\" }))"
caught estate-php-wordpress-secret wp-config.php "define( 'AUTH_KEY', ${q}$w${q} );"
caught estate-php-wordpress-secret-dq wp-config.php "define(\"DB_PASSWORD\", \"$w\");"
caught estate-js-jwt-literal c.js "jwt.sign({ roles: [\"reader\", \"writer\"] }, \"$w\")"
caught estate-beam-set-cookie-call lib/c.ex "Node.set_cookie(node(), :$w)"
caught estate-beam-set-cookie-call src/d.erl "erlang:set_cookie(node(), '$w')"
caught estate-secret-default-value weak.yaml "p: \${POSTGRES_PASSWORD:-$n}"
caught estate-secret-default-value weak.sh "p=\${POSTGRES_PASSWORD:-$none}"
caught estate-erlang-set-cookie-atom src/e.erl "erlang:set_cookie(node(), $w)."
caught estate-js-session-secret c.js "session({ cookie: { secure: true }, secret: \"$w\" })"
caught estate-secret-default-value short.sh "p=\${POSTGRES_PASSWORD:-$two}"
caught estate-beam-cookie-assignment short.toml "RELEASE_COOKIE = \"ab\""
caught estate-php-wordpress-secret-dq wp-config.php "define(\"AUTH_KEY\", \"plain\\\$word\");"
caught estate-php-wordpress-secret-dq wp-config.php "define(\"DB_PASSWORD\", \"plain\$123\");"
caught estate-beam-cookie-env-line c.sh "export RELEASE_COOKIE=$w # cluster"
caught estate-beam-cookie-env-line c.yaml "      RELEASE_COOKIE: $w # cluster"
caught estate-rust-jwt-literal src/b.rs "EncodingKey::from_secret(br#\"$w\"#)"
caught estate-rust-jwt-literal src/c.rs "EncodingKey::from_secret(br\"$w\")"
caught estate-js-session-key-list d.js "session({ secret: [\"$w\", \"$none\"] })"
caught estate-js-session-key-list e.js "cookieSession({ keys: [process.env.K1, \"$w\"] })"
caught estate-js-jwt-literal f.js "jwt.sign(payload, \"$w\$x\")"
caught estate-js-session-secret g.js "session({ secret: \"$w\$x\" })"
caught estate-js-session-key-list h.js "cookieSession({ keys: [process.env[\"K1\"], \"$w\$x\"] })"
caught estate-secret-default-value q1.sh "p=\${POSTGRES_PASSWORD:-${q}$w${q}}"
caught estate-secret-default-value q2.sh "p=\${POSTGRES_PASSWORD:-\"$w\"}"
caught estate-token-default-value a.sh "t=\${GH_TOKEN:-$w}"
caught estate-secret-default-value compose.toml "url = \"\${POSTGRES_PASSWORD:-$w}\""

caught estate-beam-set-cookie-call lib/d.ex "Node.set_cookie(:\"worker@host\", :$w)"
caught estate-beam-set-cookie-call src/g.erl "erlang:set_cookie('worker@host', '$w')"
caught estate-rust-rocket-secret Rocket.toml "secret_key = ${q}$w${q}"
caught estate-cargo-registry-token .cargo/credentials.toml "token = ${q}$w${q}"
caught estate-js-session-key-list i.js "cookieSession({ keys: [\"$w\", \"YOUR_PASSWORD_HERE\"] })"
caught estate-js-session-key-list j.js "cookieSession({ keys: [\"YOUR_PASSWORD_HERE\", \"$w\"] })"
caught estate-js-session-secret k.js "session({ \"secret\": \"$w\" })"
caught estate-js-session-key-list l.js "cookieSession({ \"keys\": [\"$w\"] })"

caught estate-js-jwt-literal o.js "jwt.sign(payload, ${bt}$w${bt})"
caught estate-js-session-secret p.js "session({ secret: ${bt}$w${bt} })"
caught estate-js-session-key-list r.js "cookieSession({ keys: [${bt}$w${bt}] })"
caught estate-beam-set-cookie-call lib/f.ex "Node.set_cookie(:\"$w\")"

clean stapeln.toml 'env = { RELEASE_COOKIE = "${RELEASE_COOKIE}", RELEASE_DISTRIBUTION = "none" }'
clean compose.yaml '      RELEASE_COOKIE: ${RELEASE_COOKIE}'$'\n''      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set it}'
clean run.sh 'export RELEASE_COOKIE="$(cat "$RELEASE_COOKIE_FILE")"'$'\n''x="${K9_SECRETS_MAX_DEPTH:-500}" y="${GH_TOKEN:-}" z="${GH_TOKEN:-none}"'
clean mix.exs 'releases: [app: [cookie: System.fetch_env!("RELEASE_COOKIE")]]'
clean config/runtime.exs '  secret_key_base: System.fetch_env!("SECRET_KEY_BASE"),'
clean a.jl 'cluster_cookie(ENV["CLUSTER_COOKIE"])'
clean a.rs 'EncodingKey::from_secret(secret.as_bytes())'
clean a.js 'jwt.sign(payload, process.env.JWT_SECRET)'
clean b.js 'jwt.sign({ roles: ["reader", "writer"] }, process.env.JWT_SECRET)'
clean b.ex 'Node.set_cookie(Application.fetch_env!(:my_app, :cookie))'
clean c.ex 'Node.set_cookie(node(), Application.get_env(:my_app, :cookie))'
clean wp-config.php 'define("DB_PASSWORD", "$DB_PASSWORD"); define("AUTH_KEY", "{$auth_key}");'
clean wp-config-sample.php "define( 'AUTH_KEY', 'put your unique phrase here' );"
clean src/f.erl 'erlang:set_cookie(node(), Cookie).'
clean wp-config.php 'define("AUTH_KEY", "wordpress-" . getenv("AUTH_KEY"));'
clean src/b.gleam '#(wisp_mist.handler(handle, secret_key_base), "public-label")'
clean d.js 'cookieSession({ keys: [process.env.K1, process.env.K2] })'
clean e.js 'session({ secret: [process.env.S1, process.env.S2] })'
clean f.js 'cookieSession({ keys: [process.env["SESSION_KEY"]] })'
clean g.js 'session({ secret: [secrets.get("session-key"), process.env["OLD"]] })'
clean q.sh 'p="${POSTGRES_PASSWORD:-"$OTHER"}" r="${POSTGRES_PASSWORD:-}"'
clean docs/a.adoc.txt 'RELEASE_COOKIE="YOUR_PASSWORD_HERE"'
clean lib/e.ex 'Node.set_cookie(:"worker@host", Application.get_env(:my_app, :cookie))'
clean src/h.erl "erlang:set_cookie('worker@host', Cookie)."
clean Rocket.toml "secret_key = 'YOUR_PASSWORD_HERE'"
clean m.js 'jwt.sign(payload, "service-" + process.env.JWT_SECRET)'
clean n.js 'session({ secret: "service-" + process.env.SESSION_SECRET })'

clean s.js "jwt.sign(payload, ${bt}service-\${process.env.JWT_SECRET}${bt})"
clean t.js "session({ secret: ${bt}service-\${process.env.SESSION_SECRET}${bt} })"
clean u.js "cookieSession({ keys: [${bt}service-\${process.env.K}${bt}] })"
clean bt1.sh "p=\${POSTGRES_PASSWORD:-${bt}get_password${bt}}"
clean bt2.sh "t=\${GH_TOKEN:-${bt}get_token${bt}}"

# A rule nobody plants for is a rule nobody knows works.
while read -r id; do
  case " $tested " in *" $id "*) ;; *) echo "FAIL untested rule $id"; fails=$((fails + 1)) ;; esac
done < <(grep -oE '^id = "estate-[a-z-]+"' "$baseline" | cut -d'"' -f2)

echo "named secret slots: $fails failure(s)"
[ "$fails" -eq 0 ]

