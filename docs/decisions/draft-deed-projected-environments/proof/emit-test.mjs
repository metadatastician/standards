// SPDX-License-Identifier: MPL-2.0
// SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
import { readFileSync } from "node:fs";
const src = readFileSync(process.argv[2], "utf8");
const m = new Function(src + "\n;return { g: kyx_emit_guix_manifest, n: kyx_emit_nix_shell };")();
const a = "idris2 0.7.0\nchez-scheme 10.0.0\ngmp 6.3.0\n", b = "gmp 6.3.0\nidris2 0.7.0\nchez-scheme 10.0.0\n";
const want = '(specifications->manifest\n (list\n  "chez-scheme@10.0.0"\n  "gmp@6.3.0"\n  "idris2@0.7.0"))\n';
let fail = 0;
const t = (name, ok) => { console.log((ok ? "PASS " : "FAIL ") + name); if (!ok) fail = 1; };
t("guix output is the expected text", m.g(a) === want);
t("guix output is the same for a reordered input", m.g(a) === m.g(b));
t("nix output is the same for a reordered input", m.n(a) === m.n(b));
t("a changed version changes the output", m.g(a) !== m.g(a.replace("0.7.0", "0.8.0")));
t("a malformed line is dropped, not guessed", m.g("idris2\n") === '(specifications->manifest\n (list))\n');
process.stdout.write(m.n(a));
process.exit(fail);
