// SPDX-License-Identifier: MPL-2.0
// SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// k9-envelope.test.js: the K9 envelope grammar and the canonical validator agree.
//
//   bun 1-formats/k9/tools/k9-envelope.test.js
//
// spec/abnf/k9-envelope.abnf is normative for the K9 envelope (owner ruling
// 2026-12-24). k9-validate.sh implements the same checks at L0 by hand. This
// test runs both on every fixture, every tracked *.k9 and *.k9.ncl file in
// this repository and a set of mutants, and fails on any file where they give
// a different envelope verdict or a different dialect. Agreement is tested on
// this corpus, not proved for all inputs.
//
// The grammar is compiled with the coordination validator's apg-js
// (2-protocols/k9-coordination/tools/validate), so it needs
// `bun install --frozen-lockfile` there first. Exit 0 agree, 1 disagree,
// 2 cannot run.
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const HERE = import.meta.dir;
const ROOT = resolve(HERE, "../../..");
const COORD = join(ROOT, "2-protocols/k9-coordination/tools/validate");
const GRAMMAR = resolve(HERE, "../spec/abnf/k9-envelope.abnf");
const VALIDATOR = join(HERE, "k9-validate.sh");
// The L0 rules the envelope grammar decides. K9-E006 (line length) is the
// grammar's stated side condition and is compared separately; K9-E007 is the
// coordination body's, and K9-S012/K9-S014 look past the envelope.
const ENVELOPE_RULES = new Set(["K9-E001", "K9-E002", "K9-E003", "K9-E004", "K9-E005"]);
const DIALECTS = ["component-file", "coordination-file", "library-file"];
const MAX_LINE_OCTETS = 998;

if (!existsSync(join(COORD, "node_modules/apg-js"))) {
  console.error(`k9-envelope.test: apg-js is not installed; run \`bun install --frozen-lockfile\` in ${COORD}`);
  process.exit(2);
}
const { compile, parses } = await import(join(COORD, "validate.js"));
const grammar = compile(GRAMMAR);

/** The grammar's verdict: the CONFORMANCE conjunction in the grammar header. */
function byGrammar(bytes) {
  const dialect = DIALECTS.find((r) => parses(grammar, r, bytes))?.replace("-file", "") ?? "unclaimed";
  const lines = parses(grammar, "k9-lines", bytes);
  const licence = parses(grammar, "k9-licence-head", bytes);
  const long = bytes.toString("latin1").split("\n").some((l) => l.length > MAX_LINE_OCTETS);
  return { pass: lines && licence && dialect !== "unclaimed", dialect, long };
}

/** The validator's verdict on the same envelope rules, from --layer L0 --json. */
function byValidator(files) {
  // Bun.spawnSync takes an argv array and never starts a shell.
  const r = Bun.spawnSync(["bash", VALIDATOR, "--layer", "L0", "--json", "--no-route", "-q", ...files]);
  const out = r.stdout.toString();
  if (r.exitCode === 2 && !out) { console.error(r.stderr.toString()); process.exit(2); }
  return out.trim().split("\n").map((line) => {
    const v = JSON.parse(line);
    const rules = new Set(v.findings.map((f) => f.rule));
    return {
      file: v.file,
      pass: ![...rules].some((x) => ENVELOPE_RULES.has(x)),
      // The validator stops before classifying a file with a NUL byte.
      dialect: v.dialect || "unclaimed",
      long: rules.has("K9-E006"),
    };
  });
}

// Mutants: one change each to a known-good component, library and
// coordination file, chosen to sit on the edges of the grammar.
const C = "K9!\n# SPDX-License-Identifier: MPL-2.0\n{ pedigree = {} }\n";
const L = "# SPDX-License-Identifier: MPL-2.0\nlet x = 1 in x\n";
const Y = "K9!\n# SPDX-License-Identifier: MPL-2.0\nmetadata:\n  schema: k9-coordination\n";
const MUTANTS = {
  "component.k9.ncl": C,
  "library.ncl": L,
  "coordination.k9": Y,
  "no-final-lf.k9.ncl": C.slice(0, -1),
  "magic-only.k9.ncl": "K9!",
  "empty.k9.ncl": "",
  "magic-lower.k9.ncl": C.replace("K9!", "k9!"),
  "magic-trailing-space.k9.ncl": C.replace("K9!", "K9! "),
  "magic-no-bang.k9.ncl": C.replace("K9!", "K9"),
  "magic-bom.k9.ncl": "\uFEFF" + C,
  "magic-line-2.k9.ncl": "# SPDX-License-Identifier: MPL-2.0\nK9!\n{ a = 1 }\n",
  "spdx-line-5.k9.ncl": "K9!\n#\n#\n#\n# SPDX-License-Identifier: MPL-2.0\n{ a = 1 }\n",
  "spdx-line-6.k9.ncl": "K9!\n#\n#\n#\n#\n# SPDX-License-Identifier: MPL-2.0\n{ a = 1 }\n",
  "spdx-no-space.k9.ncl": C.replace("# SPDX", "#SPDX"),
  "spdx-tab.k9.ncl": C.replace("# SPDX", "#\tSPDX"),
  "spdx-indented.k9.ncl": C.replace("# SPDX", " # SPDX"),
  "spdx-lowercase.k9.ncl": C.replace("SPDX-License-Identifier", "spdx-license-identifier"),
  "spdx-after-body.k9.ncl": "K9!\n{ a = 1 }\n# SPDX-License-Identifier: MPL-2.0\n",
  "body-indented.k9.ncl": C.replace("{ pedigree", "  { pedigree"),
  "body-binding.k9.ncl": C.replace("{ pedigree = {} }", "pedigree = {}"),
  "body-binding-quoted.k9.ncl": C.replace("{ pedigree = {} }", "a\"b = 1"),
  "body-let.k9.ncl": C.replace("{ pedigree = {} }", "let x = 1 in x"),
  "body-let-tab.k9.ncl": C.replace("{ pedigree = {} }", "let\tx = 1 in x"),
  "body-letx.k9.ncl": C.replace("{ pedigree = {} }", "letx = 1"),
  "body-let-colon.k9.ncl": C.replace("{ pedigree = {} }", "let: 1"),
  "body-string.k9.ncl": C.replace("{ pedigree = {} }", "\"s\""),
  "body-list.k9.ncl": C.replace("{ pedigree = {} }", "[1]"),
  "body-paren.k9.ncl": C.replace("{ pedigree = {} }", "(1)"),
  "body-digit.k9.ncl": C.replace("{ pedigree = {} }", "1"),
  "body-none.k9.ncl": "K9!\n# SPDX-License-Identifier: MPL-2.0\n# only comments\n\n",
  "body-after-blank-spaces.k9.ncl": "K9!\n# SPDX-License-Identifier: MPL-2.0\n   \n\t# note\n{ a = 1 }\n",
  "yaml-dashes.k9": Y.replace("metadata:", "---"),
  "yaml-four-dashes.k9": Y.replace("metadata:", "----"),
  "yaml-key-dotted.k9": Y.replace("metadata:", "a.b-c_d:"),
  "yaml-key-colon-eq.k9": Y.replace("metadata:", "a: = 1"),
  "yaml-no-magic.k9": Y.replace("K9!\n", ""),
  "dashes-no-magic.k9": "# SPDX-License-Identifier: MPL-2.0\n---\n",
  "library-with-magic-like.ncl": "# SPDX-License-Identifier: MPL-2.0\nK9 = 1\n",
  "nul.k9.ncl": C.replace("{ pedigree", "{\0 pedigree"),
  "crlf.k9.ncl": C.replace(/\n/g, "\r\n"),
  "cr-in-body.k9.ncl": C.replace("{}", "{\r}"),
  "line-998.k9.ncl": C + "#" + "x".repeat(997) + "\n",
  "line-999.k9.ncl": C + "#" + "x".repeat(998) + "\n",
  "high-octets.k9.ncl": C.replace("{}", "{ n = \"caf\u00e9\" }"),
};

const dir = mkdtempSync(join(tmpdir(), "k9-envelope-"));
let failed = 0, checked = 0;
try {
  const tracked = Bun.spawnSync(["git", "-C", ROOT, "ls-files", "-z", "*.k9", "*.k9.ncl", "1-formats/k9/tools/fixtures/*"]).stdout.toString()
    .split("\0").filter(Boolean).map((f) => join(ROOT, f));
  const mutants = Object.entries(MUTANTS).map(([name, text]) => {
    const p = join(dir, name);
    writeFileSync(p, Buffer.from(text, "utf8"));
    return p;
  });
  const files = [...tracked, ...mutants];
  const verdicts = byValidator(files);
  if (verdicts.length !== files.length) {
    console.error(`k9-envelope.test: the validator reported ${verdicts.length} files of ${files.length}`);
    process.exit(2);
  }
  for (const [i, f] of files.entries()) {
    const g = byGrammar(readFileSync(f)), v = verdicts[i];
    const name = f.startsWith(dir) ? `mutant ${f.slice(dir.length + 1)}` : f.slice(ROOT.length + 1);
    const same = g.pass === v.pass && g.long === v.long && (g.dialect === v.dialect || !g.pass);
    checked++;
    if (same) continue;
    failed++;
    console.log(`DISAGREE ${name}: grammar ${g.pass ? "pass" : "fail"}/${g.dialect}/long=${g.long}, validator ${v.pass ? "pass" : "fail"}/${v.dialect}/long=${v.long}`);
  }
} finally {
  rmSync(dir, { recursive: true, force: true });
}
console.log(`k9-envelope.test: ${checked - failed} of ${checked} files agree (${Object.keys(MUTANTS).length} mutants)`);
process.exit(failed ? 1 : 0);
