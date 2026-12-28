// SPDX-License-Identifier: MPL-2.0
// bun test for deed_lint.js. Run: bun test 1-formats/deed/tools/
import { afterAll, describe, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { cpSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";
import { validate, blankComments, LintError, SELF_TEST_CASES, checkEgress, EgressError, checkCiGate, CiGateError, ciGateProfile, ciGateDrift, parseStrictJson, codepointCompare, checkProofScope, ProofScopeError, checkAnchor, AnchorError, profileCOfBody, readMustfileChecks, MustfileError, readProofReceipt, ProofReceiptError, readCheckerImages, loadCheckerImages, CheckerImagesError, CHECKER_IMAGES_URL, checkContractiles, ContractilesError, contractilePaths, CONTRACTILE_VERBS, checkEdict, EdictError, verbOfFilename, checkVerbDescriptile, VerbDescriptileError, verbOfDescriptile, choraRepoUuid, rootChora, FIXTURE_TODAY, checkEcosystem, EcosystemError, ECOSYSTEM_RELATIONSHIPS, checkState, StateError, STATE_PHASES, MATURITY_LEVELS, checkRsrScorecard, RsrScorecardError, RSR_TIERS, RSR_VERDICTS, checkMeta, MetaError, META_PROJECT_TYPES, ADR_STATUSES, checkAgentic, AgenticError, J19_SETTINGS, checkNeurosym, NeurosymError, SCAN_DEPTHS, REPORT_FORMATS, checkRsrProfile, RsrProfileError, checkChoraLanguage, ChoraLanguageError, CHORA_LANGUAGE_SPEC, checkChoraClade, ChoraCladeError, readCladeRegistry, RSR_PROFILE_FIELDS, layoutPathFault } from "./deed_lint.js";
import { generateContractileRegistry as generateRegistry } from "./deed_lint.js";

const HERE = dirname(fileURLToPath(import.meta.url));
const LINT = join(HERE, "deed_lint.js");
const FIX = join(HERE, "fixtures");
const HDR = ";; SPDX-License-Identifier: CC-BY-SA-4.0\n";

// The reader grades only with the checker-image list beside it (PROOF-POLICY
// §8.2): no argument selects another. A test that needs another list grades
// with a copy of the standards layout whose list is the test's, as the shell
// tests do with make_std. One copy per distinct list, removed at the end.
const requireCopy = createRequire(import.meta.url);
const READER_COPIES = new Map();
const COPY_ROOTS = [];
afterAll(() => { for (const d of COPY_ROOTS) rmSync(d, { recursive: true, force: true }); });
function readerWith(checkerImages) {
  const images = [];
  for (const [prover, byImage] of checkerImages)
    for (const [image, checkers] of byImage)
      for (const checker of checkers) images.push({ checker, evidence: "test list", image, prover });
  const list = JSON.stringify({ images, schema_version: "1.0.0" }) + "\n";
  if (!READER_COPIES.has(list)) {
    const root = mkdtempSync(join(tmpdir(), "deed-reader-"));
    COPY_ROOTS.push(root);
    const tools = join(root, "1-formats", "deed", "tools");
    mkdirSync(tools, { recursive: true });
    mkdirSync(join(root, "3-practice"));
    cpSync(LINT, join(tools, "deed_lint.js"));
    writeFileSync(join(root, "3-practice", "proof-checker-images.json"), list);
    READER_COPIES.set(list, requireCopy(join(tools, "deed_lint.js")).readProofReceipt);
  }
  return READER_COPIES.get(list);
}

/** Run validate on source; returns null if valid, else the error message. */
function verdict(src, filename) {
  try {
    validate(src, filename);
    return null;
  } catch (e) {
    if (e instanceof LintError) return e.message;
    throw e;
  }
}

// Expected verdicts of the 14 embedded Python self-test cases (name, valid?).
const EXPECTED = [
  ["valid-minimal", true],
  ["valid-nested", true],
  ["valid-booleans-uuid", true],
  ["invalid-equals", false],
  ["invalid-section", false],
  ["invalid-missing-schema", false],
  ["invalid-head", false],
  ["invalid-true-literal", false],
  ["invalid-tab", false],
  ["invalid-escape-u", false],
  ["invalid-trailing", false],
  ["invalid-no-header", false],
  ["valid-quoted-list-symbols-007", true],
  ["invalid-unbalanced", false],
];

// The specification's table of clause modules says each module's version and
// status, so a reader need not open every module. It must not drift from
// what each header says of itself.
describe("clause module status table (DEED-GRAMMAR-SPEC.adoc)", () => {
  const SPEC = join(import.meta.dir, "../spec");
  const table = readFileSync(join(SPEC, "DEED-GRAMMAR-SPEC.adoc"), "utf8").split("[[clause-modules]]")[1]?.split("\n|===")[1] ?? "";
  const rows = new Map([...table.matchAll(/^\| `([a-z-]+\.abnf)` ([0-9.]+)\n\| (\S+)/gm)].map((m) => [m[1], { version: m[2], status: m[3] }]));
  const modules = readdirSync(join(SPEC, "abnf/clauses")).filter((n) => n.endsWith(".abnf")).sort();
  test("the table is what gen-clause-module-table.sh generates", () => {
    const run = Bun.spawnSync(["bash", join(import.meta.dir, "gen-clause-module-table.sh"), "--check"]);
    expect(run.exitCode, run.stderr.toString()).toBe(0);
  });
  test("one row for each module, and no other", () => {
    expect([...rows.keys()].sort()).toEqual(modules);
  });
  for (const m of modules) {
    test(`${m}: version and DRAFT mark as in its header`, () => {
      const title = readFileSync(join(SPEC, "abnf/clauses", m), "utf8").split("\n").slice(3, 7).join(" ");
      const [, version, rest] = /, v([0-9.]+)(.*?)(?:; Prose|; Where|$)/.exec(title);
      expect(rows.get(m)?.version).toBe(version);
      expect(rows.get(m)?.status === "DRAFT").toBe(/DRAFT/.test(rest));
    });
  }
});

describe("embedded self-test cases", () => {
  test("14 cases, names and order match the Python", () => {
    expect(SELF_TEST_CASES.map((c) => [c.name, c.expectOk])).toEqual(EXPECTED);
  });
  for (const [name, ok] of EXPECTED) {
    test(`${name} -> ${ok ? "valid" : "error"}`, () => {
      const c = SELF_TEST_CASES.find((x) => x.name === name);
      expect(c).toBeDefined();
      expect(verdict(c.src) === null).toBe(ok);
    });
  }
});

// fixture filename -> regex the failure message must match (rule it names)
const RULE = {
  "incomment-control_chora.deed": /comment holds control character U\+0001/,
  "incomment-no-line-end_chora.deed": /comment has no line-end/,
  "indel-string_chora.deed": /raw control character U\+007F inside string/,
  "inheader-control_chora.deed": /SPDX header line holds control character U\+0001/,
  "inquote-space_chora.deed": /nothing may come between '/,
  "inequals_chora.deed": /'=' as a field separator/,
  "inescape-u_chora.deed": /illegal escape/,
  "inhead_chora.deed": /invalid doc-head/,
  "inmissing-schema_chora.deed": /exactly one :schema-version/,
  "inschema-nested_chora.deed": /exactly one :schema-version STRING field \(found 0\)/,
  "inschema-symbol_chora.deed": /:schema-version must be a STRING value/,
  "inschema-twice_chora.deed": /exactly one :schema-version STRING field \(found 2\)/,
  "inno-header_chora.deed": /at least one SPDX header/,
  "inheader-empty_chora.deed": /SPDX header line is empty/,
  "insection_chora.deed": /expected field/,
  "intab_chora.deed": /HTAB \(tab\)/,
  "intrailing_chora.deed": /trailing content/,
  "intrue-literal_chora.deed": /bare symbol 'true' is forbidden/,
  "inunbalanced_chora.deed": /unbalanced parens/,
  "inu5-identity_chora.deed": /identity field :repo-uuid carries a #u5 literal/,
  "inu7_chora.deed": /unrecognised #-form/,
  "inu8-empty-domain_chora.deed": /uuid8 domain '' must be non-empty/,
  "inu8-no-colon_chora.deed": /has no ":"/,
  "inu8-space-domain_chora.deed": /uuid8 domain .gv clade. must be non-empty printable ASCII/,
  "inu8-no-string_chora.deed": /uuid8 must be followed immediately by a string/,
  "inuuid-uppercase_chora.deed": /uuid literal body .* must be 8-4-4-4-12 lowercase hex/,
  "inuuid-short_chora.deed": /must be 8-4-4-4-12 lowercase hex/,
  "inuuid-no-string_chora.deed": /uuid literal must be followed immediately by a string/,
  "inline-999_chora.deed": /line is 999 octets; a deed line is at most 998 octets/,
  "inbot-bare-name_chora.deed": /expected field/,
};

describe("fixtures/valid", () => {
  for (const f of readdirSync(join(FIX, "valid")).filter((n) => n.endsWith(".deed")).sort()) {
    test(f, () => {
      const p = join(FIX, "valid", f);
      expect(verdict(readFileSync(p, "utf8"), p)).toBeNull();
    });
  }
});

describe("fixtures/invalid", () => {
  const files = readdirSync(join(FIX, "invalid")).filter((n) => n.endsWith(".deed")).sort();
  test("every invalid fixture has a rule mapping", () => {
    expect(files).toEqual(Object.keys(RULE).sort());
  });
  for (const f of files) {
    test(`${f} fails for its named rule`, () => {
      const p = join(FIX, "invalid", f);
      const msg = verdict(readFileSync(p, "utf8"), p);
      expect(msg).not.toBeNull();
      expect(msg).toMatch(RULE[f]);
    });
  }
});

describe("extra rules", () => {
  test("text-chars only: a bare CR or DEL in a header line or comment is refused", () => {
    const form = '(repo-deed :schema-version "1")\n';
    expect(verdict(";; SPDX-License-Identifier: CC-B\rY-SA-4.0\n" + form)).toMatch(/SPDX header line holds control character U\+000D/);
    expect(verdict(";; SPDX-License-Identifier: CC-BY-SA-4.0\r\n" + form)).toBeNull();
    expect(verdict(HDR + "; a \x7f\n" + form)).toMatch(/comment holds control character U\+007F/);
    expect(verdict(HDR + form + "; last comment\r\n")).toBeNull();
  });

  test("a separator before every field, clause and list value after the first", () => {
    const H = HDR + '(repo-deed :schema-version "1"';
    for (const ok of [' :a "x" :b "y")', " :a () :b ( ) :c (\n  x\n  ; c\n  y\n))", " (c :a \"x\") (d))", " (c\n:a 1))"]) {
      expect(verdict(H + ok + "\n")).toBeNull();
    }
    expect(verdict(H + ' :a "x":b "y")\n')).toMatch(/form needs a separator/);
    expect(verdict(H + ' :a "x"(c))\n')).toMatch(/form needs a separator/);
    expect(verdict(H + " :a 1(c))\n")).toMatch(/form needs a separator/);
    expect(verdict(H + ' (c :a "x")(d))\n')).toMatch(/form needs a separator/);
    expect(verdict(H + ' (c:a "x"))\n')).toMatch(/clause \(c\) needs a separator/);
    expect(verdict(H + ' (c :a "x"(d)))\n')).toMatch(/clause \(c\) needs a separator/);
    expect(verdict(H + ' :a ("A""B"))\n')).toMatch(/list values must be separated/);
    expect(verdict(H + " :a (x(y)))\n")).toMatch(/list values must be separated/);
  });

  test("quote: nothing between ' and what it quotes", () => {
    expect(verdict(HDR + "(repo-deed :schema-version \"1\" :a 'sym :b '(x y))\n")).toBeNull();
    expect(verdict(HDR + "(repo-deed :schema-version \"1\" :a ' sym)\n")).toMatch(/nothing may come between '/);
    expect(verdict(HDR + "(repo-deed :schema-version \"1\" :a ';c\nsym)\n")).toMatch(/nothing may come between '/);
  });

  test("filename dispatch mismatch", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1")\n', "x_praxis.deed")).toMatch(/doc-head\/filename mismatch/);
  });
  test("filename matching no pattern", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1")\n', "x.deed")).toMatch(/no deed dispatch pattern/);
  });
  // deed.abnf: praxis-file = stem "_praxis.deed", stem = 1*( ALPHA / DIGIT /
  // "-" / "." / "_" ). The praxis stem takes the same rule as the chora stem;
  // the "estate" exclusion is repo-file only, so estate_praxis.deed is legal.
  test("praxis filename stem follows the grammar's stem rule", () => {
    const praxis = HDR + '(praxis-deed :schema-version "1")\n';
    for (const name of ["x_praxis.deed", "my.tool-v2_praxis.deed", "contractile_rules_praxis.deed", "estate_praxis.deed", "dir/sub/A9_praxis.deed"]) {
      expect(verdict(praxis, name)).toBeNull();
    }
    for (const [name, stem] of [["_praxis.deed", "''"], ["my tool_praxis.deed", "'my tool'"], ["a+b_praxis.deed", "'a+b'"], ["café_praxis.deed", "'café'"]]) {
      const err = verdict(praxis, name);
      expect(err).toMatch(/illegal deed filename stem/);
      expect(err).toContain(`${stem} in ${name}`);
      expect(err).toMatch(/one or more ASCII letters, digits/);
      let line;
      try { validate(praxis, name); } catch (e) { line = e.line; }
      expect(line).toBe(1);
    }
  });
  test("chora filename stem refusal names the file too", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1")\n', "a+b_chora.deed")).toContain("'a+b' in a+b_chora.deed");
    expect(verdict(HDR + '(repo-deed :schema-version "1")\n', "_chora.deed")).toMatch(/illegal deed filename stem '' in _chora\.deed/);
  });
  test("canonical machine manifest selects repo-deed", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1")\n', "0-AI-MANIFEST.deed")).toBeNull();
    for (const head of ["estate-deed", "estate-atlas-deed", "praxis-deed"]) {
      expect(verdict(HDR + `(${head} :schema-version "1")\n`, "0-AI-MANIFEST.deed")).toMatch(/mismatch/);
    }
  });
  test("machine manifest filename is exact and case-sensitive", () => {
    for (const name of ["0-ai-manifest.deed", "0-AI-MANIFEST-copy.deed", "1-AI-MANIFEST.deed"]) {
      expect(verdict(HDR + '(repo-deed :schema-version "1")\n', name)).toMatch(/no deed dispatch pattern/);
    }
  });
  test("machine manifest clauses still require named fields", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" (purpose "text"))\n', "0-AI-MANIFEST.deed")).toMatch(/expected field/);
  });
  test("estate_chora.deed needs estate-deed", () => {
    expect(verdict(HDR + '(estate-deed :schema-version "1")\n', "estate_chora.deed")).toBeNull();
    expect(verdict(HDR + '(repo-deed :schema-version "1")\n', "estate_chora.deed")).toMatch(/mismatch/);
  });
  test("bare CR rejected", () => {
    expect(verdict(HDR + '(repo-deed\r:schema-version "1")\n')).toMatch(/bare CR/);
  });
  test("CRLF accepted", () => {
    expect(verdict(";; SPDX-License-Identifier: X\r\n(repo-deed\r\n :schema-version \"1\")\r\n")).toBeNull();
  });
  test("no trailing newline accepted", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1")')).toBeNull();
  });
  test("bad boolean token #true", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a #true)\n')).toMatch(/booleans are exactly/);
  });
  test("a comment ends a boolean, as it ends any token (deed.abnf token-sep)", () => {
    expect(verdict(HDR + "(repo-deed :schema-version \"1\" :a #t; note\n :b #f)\n")).toBeNull();
  });
  test("a boolean's lexeme is exactly #t or #f, whatever follows it", () => {
    const [, items] = validate(HDR + "(repo-deed :schema-version \"1\" :a #t; note\n :b #f)\n");
    const values = items.filter((it) => it[0] === "field" && it[1] !== "schema-version").map((it) => it[2]);
    expect(values).toEqual([["boolean", "#t"], ["boolean", "#f"]]);
  });
  test("non-string schema-version", () => {
    expect(verdict(HDR + "(repo-deed :schema-version 1)\n")).toMatch(/must be a STRING/);
  });
  test("number followed by identifier chars", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a 12ab)\n')).toMatch(/malformed token/);
  });
  test("validated AST preserves exact integer lexemes without JS precision loss", () => {
    const [head, items] = validate(HDR + '(repo-deed :schema-version "1" (entry\n :count 900719925474099312345\n :ceiling 0007\n :delta -12))', "sample_chora.deed");
    expect(head).toBe("repo-deed");
    expect(items[1]).toEqual(["clause", "entry", [
      ["field", "count", ["integer", "900719925474099312345"]],
      ["field", "ceiling", ["integer", "0007"]],
      ["field", "delta", ["integer", "-12"]],
    ]]);
  });
  test("only symbols/lists may be quoted", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a \'"s")\n')).toMatch(/may be quoted/);
  });
  test("unterminated string", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a "oops)')).toMatch(/unterminated string/);
  });
  test("uuid8: domain with a space is rejected", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :id #u8"gv clade:x")\n')).toMatch(/uuid8 domain/);
  });
  test("uuid8: name is unconstrained (empty, or holding further colons)", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :id #u8"d:")\n')).toBeNull();
    expect(verdict(HDR + '(repo-deed :schema-version "1" :id #u8"d:a:b c")\n')).toBeNull();
  });
  test("uuid8 is accepted inside a list and a clause", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" (c :ids (#u8"d:a" #u8"d:b")))\n')).toBeNull();
  });
  test("uuid5 stays legal alongside uuid8 (v1.1.0 is additive)", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a #u5"estate/chora" :b #u8"d:n")\n')).toBeNull();
  });
  test("uuid (v1.3.0): v5 and v8 are legal, in a field, a list and a clause", () => {
    // Assembled at runtime: scripts/check-uuid-v8.sh --strict scans this file
    // and rejects a literal version-5 UUID (see scripts/tests/uuid-v8-test.sh).
    const v5 = ["d9e987dc", "bb7b", "51aa", "839b", "3d8bbfe774c3"].join("-");
    expect(verdict(HDR + `(repo-deed :schema-version "1" :a #uuid"${v5}")\n`)).toBeNull();
    expect(verdict(HDR + '(repo-deed :schema-version "1" (c :ids (#uuid"b32d6be4-73ba-873e-9d61-e57f43c75cd1")))\n')).toBeNull();
  });
  test("uuid (v1.3.0): the literal admits versions 5 and 8 (identity fields want 8; the grammar admits both)", () => {
    for (const v of "58") {
      expect(verdict(HDR + `(repo-deed :schema-version "1" :a #uuid"b32d6be4-73ba-${v}73e-9d61-e57f43c75cd1")\n`)).toBeNull();
    }
  });
  test("uuid (v1.3.0): every variant nibble 8, 9, a, b is legal", () => {
    for (const v of "89ab") {
      expect(verdict(HDR + `(repo-deed :schema-version "1" :a #uuid"b32d6be4-73ba-873e-${v}d61-e57f43c75cd1")\n`)).toBeNull();
    }
  });
  test("uuid (v1.3.0): a variant nibble outside 8, 9, a, b is refused", () => {
    for (const v of "01234567cdef") {
      expect(verdict(HDR + `(repo-deed :schema-version "1" :a #uuid"b32d6be4-73ba-873e-${v}d61-e57f43c75cd1")\n`)).toMatch(new RegExp(`variant nibble ${v}`));
    }
  });
  test("uuid (v1.3.0): versions other than 5 and 8 are refused", () => {
    for (const v of "0123467") {
      expect(verdict(HDR + `(repo-deed :schema-version "1" :a #uuid"b32d6be4-73ba-${v}73e-9d61-e57f43c75cd1")\n`)).toMatch(/only 5 and 8/);
    }
  });
  test("uuid (v1.3.0): an escape, braces or a trailing character is refused", () => {
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a #uuid"b32d6be4-73ba-873e-9d61-e57f43c75cd1\\n")\n')).toMatch(/lowercase hex/);
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a #uuid"{b32d6be4-73ba-873e-9d61-e57f43c75cd1}")\n')).toMatch(/lowercase hex/);
    expect(verdict(HDR + '(repo-deed :schema-version "1" :a #uuidx"b32d6be4-73ba-873e-9d61-e57f43c75cd1")\n')).toMatch(/followed immediately by a string/);
  });
  test("line length (v1.3.0): 998 octets pass, 999 fail, counted in UTF-8 bytes", () => {
    const pad = (n) => "x".repeat(n);
    const line = (body) => `(repo-deed :schema-version "1" :n "${body}")`;
    const base = line("").length;
    expect(verdict(HDR + line(pad(998 - base)) + "\n")).toBeNull();
    expect(verdict(HDR + line(pad(998 - base)) + "\r\n")).toBeNull();
    expect(verdict(HDR + line(pad(999 - base)) + "\n")).toMatch(/line is 999 octets/);
    // "é" is 2 octets: 1 character fewer, same octet count.
    expect(verdict(HDR + line("é" + pad(997 - base)) + "\n")).toMatch(/line is 999 octets/);
    // The last line counts too, with no line-end.
    expect(verdict(HDR + line(pad(999 - base)))).toMatch(/line is 999 octets/);
  });
  test("line length (v1.3.0): a long comment or header line is refused too", () => {
    expect(verdict(HDR + ";" + "c".repeat(998) + "\n" + '(repo-deed :schema-version "1")\n')).toMatch(/at most 998 octets/);
  });
  test("error carries line number", () => {
    const e = (() => { try { validate(HDR + "(chora-deed)\n"); } catch (x) { return x; } })();
    expect(e.line).toBe(2);
    expect(String(e)).toMatch(/^line 2: /);
  });
});

/** Spawn `bun deed_lint.js ...args`; returns {code, out}. */
function cli(...args) {
  const r = Bun.spawnSync([process.execPath, LINT, ...args]);
  return { code: r.exitCode, out: r.stdout.toString() + r.stderr.toString() };
}

// A deed is UTF-8, and deed.abnf spells out the byte sequences. The files are
// written here, not committed: a tool that decodes loosely would misread them.
describe("a file that is not valid UTF-8 is refused", () => {
  const dir = mkdtempSync(join(tmpdir(), "deed-utf8-"));
  afterAll(() => rmSync(dir, { recursive: true, force: true }));
  const lint = (name, parts, ...flags) => {
    const file = join(dir, `${name}_chora.deed`);
    writeFileSync(file, Buffer.concat(parts.map((p) => Buffer.from(p))));
    return cli(...flags, file);
  };
  const inString = (bytes) => [HDR + '(repo-deed :schema-version "1.0.0"\n  :a "', bytes, '")\n'];
  const bad = {
    "stray-ff": [0xff], "lone-continuation": [0x80], "overlong-slash": [0xc0, 0xaf], "overlong-three": [0xe0, 0x80, 0xaf],
    "surrogate": [0xed, 0xa0, 0x80], "above-10ffff": [0xf4, 0x90, 0x80, 0x80], "cut-short": [0xe2, 0x82],
  };
  for (const [name, bytes] of Object.entries(bad)) {
    test(`${name} in a string, at its line`, () => {
      const r = lint(name, inString(bytes));
      expect(r.code).toBe(1);
      expect(r.out).toMatch(/line 3: the file is not valid UTF-8/);
    });
  }
  test("in an SPDX line, in a comment, and under a profile flag", () => {
    const form = '(repo-deed :schema-version "1.0.0")\n';
    expect(lint("spdx", [";; SPDX-License-Identifier: ", [0xff], "\n", form]).out).toMatch(/line 1: the file is not valid UTF-8/);
    expect(lint("comment", [HDR, "; ", [0xff], "\n", form]).out).toMatch(/line 2: the file is not valid UTF-8/);
    expect(lint("profile", inString([0xff]), "--egress").code).toBe(1);
  });
  test("two, three and four byte characters and U+FFFD itself still pass", () => {
    expect(lint("good", inString(Buffer.from("é€😀\uFFFD"))).code).toBe(0);
  });
});

describe("Mustfile check profile", () => {
  const one = '(check :id alpha :severity critical :discharge run :body "false")';
  const doc = (clauses) => HDR + '(praxis-deed :schema-version "1" ' + clauses + ')';
  test("unknown top-level fields must fail closed", () => {
    expect(() => readMustfileChecks(doc(':typo-check "false" ' + one), "test_praxis.deed")).toThrow(/unknown top-level/);
    expect(() => readMustfileChecks(doc(':canonical-name #t ' + one), "test_praxis.deed")).toThrow(/invalid type/);
    expect(() => readMustfileChecks(doc(':canonical-name "x" :canonical-name "y" ' + one), "test_praxis.deed")).toThrow(/duplicate top-level/);
    expect(() => readMustfileChecks(doc(':canonical-name "must" :beholding-chora #u8"chora:estate/github.com/o" ' + one), "test_praxis.deed")).not.toThrow();
    // Owner ruling Q2 (CHORA-SPEC 7.1): #u5 in an identity field is an error.
    // The literal is assembled at runtime so scripts/check-uuid-v8.sh does not
    // read this test as a deed.
    const u5 = "#" + 'u5"estate/chora"';
    expect(() => readMustfileChecks(doc(':canonical-name "must" :beholding-chora ' + u5 + ' ' + one), "test_praxis.deed")).toThrow(/identity field :beholding-chora carries a #u5 literal/);
    // U1b: the former id :previous-uuid is an identity field too.
    expect(() => validate(HDR + '(praxis-deed :schema-version "1" :canonical-name "x" :previous-uuid ' + u5 + ')')).toThrow(/identity field :previous-uuid carries a #u5 literal/);
    // Outside an identity field #u5 stays legal, and a line break between the
    // field and its value does not hide it.
    expect(() => validate(HDR + '(praxis-deed :schema-version "1" :canonical-name "x" :alias ' + u5 + ')')).not.toThrow();
    expect(() => validate(HDR + '(praxis-deed :schema-version "1" :canonical-name "x" :beholding-chora\n  ' + u5 + ')')).toThrow(/carries a #u5 literal/);
    // The rule is lexical, as in check-uuid-v8.sh (owner ruling of 2026-11-14,
    // "by name"): a field name and #u5 in a comment or a string fail too, and a
    // comment between a field and its value does not hide the value.
    expect(() => validate(HDR + '(praxis-deed :schema-version "1" :canonical-name "x") ; :repo-uuid ' + u5 + '\n')).toThrow(/identity field :repo-uuid carries a #u5 literal/);
    // A string that only mentions the field, with escaped quotes, holds no #u5 literal.
    const u5Quoted = "#" + 'u5\\"estate/chora\\"';
    expect(() => validate(HDR + '(praxis-deed :schema-version "1" :canonical-name "x" :note ":estate ' + u5Quoted + '")')).not.toThrow();
    expect(() => validate(HDR + '(praxis-deed :schema-version "1" :canonical-name "x" :beholding-chora ; note\n  ' + u5 + ')')).toThrow(/carries a #u5 literal/);
    // A ';' inside a string is not a comment, so stripping comments invents no field.
    expect(() => validate(HDR + '(praxis-deed :schema-version "1" :canonical-name "x" :alias (":repo-uuid ; example" ' + u5 + '))')).not.toThrow();
    expect(blankComments('a "b;c" ; d\ne')).toBe('a "b;c"    \ne');
  });
  test("A7 S2: a #u5 in each identity field the A7 profiles read is refused before any profile runs", () => {
    // These were the fixtures own-u5, parent-legacy-literal, related-uuid-legacy
    // and of-chora-u5 (edict and verb descriptile). Q2 makes each a parse
    // error, so the cases live here, with the literal assembled at runtime
    // (scripts/check-uuid-v8.sh reads committed files by name).
    const u5 = "#" + 'u5"github.com/o/x"';
    const anchor = '(anchor :schema "hyperpolymath.anchor/1" :authority "a")';
    const cases = [
      ["repo-uuid", HDR + '(repo-deed :schema-version "1" :canonical-name "x" :repo-uuid ' + u5 + ' ' + anchor + ')'],
      ["uuid", HDR + '(repo-deed :schema-version "1" :canonical-name "x" (anchor :schema "hyperpolymath.anchor/1" :authority "a" (parents (parent :uuid ' + u5 + '))))'],
      ["uuid", HDR + '(descriptile-deed :schema-version "1" :canonical-name "x" (related :name "p" :relationship parent :notes "n" :uuid ' + u5 + '))'],
      ["of-chora", HDR + '(contractile-deed :schema-version "1" :canonical-name "x" :of-chora ' + u5 + ')'],
      ["of-chora", HDR + '(descriptile-deed :schema-version "1" :canonical-name "x" :of-chora ' + u5 + ')'],
    ];
    for (const [field, text] of cases) {
      expect(() => validate(text)).toThrow(new RegExp(`identity field :${field} carries a #u5 literal`));
    }
  });
  test("multiline critical check survives parsing and has an executable body", () => {
    const checks = readMustfileChecks(doc('(check\n :id alpha\n :severity critical\n :discharge run\n :body "false")'), "test_praxis.deed");
    expect(checks).toEqual([{ id: "alpha", severity: "critical", discharge: "run", body: "false" }]);
  });
  test("missing clauses, fields, unknown severities and empty bodies are rejected", () => {
    expect(() => readMustfileChecks(doc(''), "test_praxis.deed")).toThrow(/no \(check/);
    expect(() => readMustfileChecks(doc(one.replace(' :body "false"', '')), "test_praxis.deed")).toThrow(/missing :body/);
    expect(() => readMustfileChecks(doc(one.replace('critical', 'critcal')), "test_praxis.deed")).toThrow(/unknown severity/);
    expect(() => readMustfileChecks(doc(one.replace('"false"', '""')), "test_praxis.deed")).toThrow(/empty :body/);
    expect(() => readMustfileChecks(doc(one.replace('run', 'unverified')), "test_praxis.deed")).toThrow(/unknown discharge/);
  });
  test("duplicate IDs, repeated fields, unrecognised fields and nested checks fail closed", () => {
    expect(() => readMustfileChecks(doc(one + ' ' + one), "test_praxis.deed")).toThrow(/duplicate check id/);
    expect(() => readMustfileChecks(doc(one.replace(':severity critical', ':severity high :severity critical')), "test_praxis.deed")).toThrow(/duplicate .*field/);
    expect(() => readMustfileChecks(doc(one.replace(':body "false"', ':body "false" :extra #t')), "test_praxis.deed")).toThrow(/unknown .*field/);
    expect(() => readMustfileChecks(doc('(group ' + one + ')'), "test_praxis.deed")).toThrow(/unexpected clause/);
    expect(() => readMustfileChecks(doc(one.replace(' :body "false"', ' (nested :a "x") :body "false"')), "test_praxis.deed")).toThrow(/nested clauses/);
  });
  test("a syntactically valid repo-deed is not a Mustfile praxis-deed", () => {
    expect(() => readMustfileChecks(HDR + '(repo-deed :schema-version "1" ' + one + ')')).toThrow(MustfileError);
  });
});


describe("proof-receipt profile (PROOF-POLICY §8.5)", () => {
  const C = "0123456789abcdef0123456789abcdef01234567";
  const OTHER = "fedcba9876543210fedcba9876543210fedcba98";
  // §8.5.1 manifests: FILES is the default input set, FILES2 a changed one.
  // D and D2 are their digests, so a receipt's :inputs-sha256 is derived.
  const FILES = [["src/A.agda", "1".repeat(64)], ["src/Sub/B.agda", "2".repeat(64)], ["x.agda-lib", "3".repeat(64)]];
  const FILES2 = [["src/A.agda", "4".repeat(64)], ["src/Sub/B.agda", "2".repeat(64)], ["x.agda-lib", "3".repeat(64)]];
  const digestOf = (files) => createHash("sha256").update(files.map(([p, h]) => `${h}  ${p}\n`).join(""), "utf8").digest("hex");
  const manifest = (files) => `\n  (inputs-manifest${files.map(([p, h]) => `\n    (file :path "${p}" :sha256 "${h}")`).join("")})`;
  const D = digestOf(FILES), D2 = digestOf(FILES2), T = "c".repeat(64);
  // §8.2: the digest-pinned image a checker ran in (owner ruling 2026-11-16).
  // PWG-1 counts it only when the checker-image list names it, with the checker
  // the receipt records, for the leg's prover (rulings 2026-11-18, 2026-11-30);
  // these tests grade with a list that names IMG and each leg's default checker
  // for all three, unless a test says otherwise.
  const IMG = "ghcr.io/hyperpolymath/prover-images/checker@sha256:" + "a".repeat(64);
  const CHECKER = { agda: "agda 2.6.4.3", rocq: "rocq", lean: "lean" };
  const images = (o = {}) => new Map(["agda", "rocq", "lean"].map((p) =>
    [p, new Map((o[p] ?? [IMG]).map((i) => [i, new Set([CHECKER[p]])]))]));
  const TEST_IMAGES = images();
  const rcpt = (o = {}) => `\n(receipt :run "${o.run ?? "https://ci/run/1"}" :commit "${o.commit ?? C}" :checker "${o.checker ?? "agda 2.6.4.3"}"`
    + ` :invocation "${o.inv ?? "agda --safe --without-K --cubical-compatible"}"`
    + (o.digest === null ? "" : ` :inputs-sha256 "${o.digest ?? D}"`)
    + ` :state ${o.rstate ?? "current"}${o.reason ? ` :reason "${o.reason}"` : ""}`
    + (o.image === null ? "" : ` :image "${o.image ?? IMG}"`)
    + (o.manifest === null || (o.manifest === undefined && o.digest === null) ? ""
      : o.manifest !== undefined ? o.manifest : manifest(o.digest === D2 ? FILES2 : FILES))
    + (o.axioms === null ? "" : ` ${o.axioms ?? "(axioms)"}`) + ")";
  const agda = (o = {}) => `\n(leg :prover agda :route source :token ${o.tok ?? "proven"} :state ${o.state ?? "AGDA-VERIFIED"} ${o.receipts ?? rcpt(o)})`;
  const recheck = (p, o = {}) => o.route === "unavailable" || o.route === "waived" || o.route === undefined && o.counted === false
    ? `\n(leg :prover ${p} :route ${o.route ?? "unavailable"} :reason "none yet")`
    : `\n(leg :prover ${p} :route ${o.route ?? "transported"} :token ${o.tok ?? "proven"} :state ${o.state ?? "RECONCILED"} ${rcpt({ checker: o.checker ?? p, inv: p, commit: o.commit, digest: o.digest, axioms: o.axioms, image: o.image })})`;
  const claim = (pwg, legs, o = {}) => `(claim :id "${o.id ?? "T-1"}" :pwg ${pwg} :foundation-diverse ${o.fd ?? "#f"} ${legs})`;
  const doc = (claims, o = {}) => HDR + `(praxis-deed :schema-version "1.0.0" :canonical-name "r" :profile ${o.profile ?? "proof-receipt"}`
    + ` :repository "${o.repo ?? "hyperpolymath/x"}" :source-commit "${o.commit ?? C}" ${o.extra ?? ""} ${claims})`;
  const read = (src, checkerImages = TEST_IMAGES) => readerWith(checkerImages)(src, "x_praxis.deed");
  const none = recheck("rocq", { counted: false }) + " " + recheck("lean", { counted: false });

  test("the worked example derives to PWG-3 and reports its trusted base", () => {
    const r = readProofReceipt(readFileSync(join(FIX, "proof-receipt", "example_praxis.deed"), "utf8"), "example_praxis.deed");
    expect(r.claims.map((c) => [c.id, c.pwg, c.foundation_diverse])).toEqual([["T-1", "PWG-3", false]]);
    expect(r.trusted_base.map((p) => p.name)).toEqual(["Level", "lzero", "lsuc", "_⊔_"]);
  });
  test("the worked echo example derives to PWG-1 through its echo (§8.5.2)", () => {
    // Its illustrative prover images count only under a list that names them.
    const fixChecker = { agda: "agda 2.6.4.3", rocq: "rocq 9.0.0", lean: "lean 4.19.0" };
    const fixImages = new Map(["agda", "rocq", "lean"].map((p) =>
      [p, new Map([["ghcr.io/hyperpolymath/prover-images/" + p + "@sha256:" + "e".repeat(64), new Set([fixChecker[p]])]])]));
    const text = readFileSync(join(FIX, "proof-receipt", "echo_praxis.deed"), "utf8");
    const r = readerWith(fixImages)(text, "echo_praxis.deed");
    expect(r.claims.map((c) => c.pwg)).toEqual(["PWG-1"]);
    expect(r.echoes.map((e) => e.image)).toEqual([r.source_commit, r.source_commit]);
    // Under the canonical list they are not checker images, so PWG-1 is refused.
    expect(() => readProofReceipt(text, "echo_praxis.deed")).toThrow(/records :pwg PWG-1, but .* support PWG-2ii/);
    // The same receipt with a base image on every leg is refused PWG-1 whatever
    // list it is graded with, unless that list names the base image.
    const base = text.replace(/ghcr\.io\/hyperpolymath\/prover-images\/(agda|rocq|lean)@sha256:e{64}/g,
      "docker.io/library/debian:trixie-slim@sha256:a29215f6a35e51e22adffa17f89e9d2ef06214e64a2bad10d765c46aea49f11f");
    expect(() => readProofReceipt(base, "echo_praxis.deed")).toThrow(/support PWG-2ii/);
    expect(() => readerWith(fixImages)(base, "echo_praxis.deed")).toThrow(/support PWG-2ii/);
    expect(readProofReceipt(base.replace(":pwg PWG-1", ":pwg PWG-2ii"), "echo_praxis.deed").claims[0].pwg).toBe("PWG-2ii");
    // Planted control (Codex P1-a): a listed image running another checker than
    // the list names, as when a checker is installed at run time inside it, is
    // not isolated. It derived PWG-1 before the checker was bound.
    const otherChecker = text.replace(':checker "rocq 9.0.0"', ':checker "coq 8.18.0 installed at run time"');
    expect(otherChecker).not.toBe(text);
    expect(() => readerWith(fixImages)(otherChecker, "echo_praxis.deed")).toThrow(/support PWG-2ii/);
    // Planted control (CodeRabbit on #1736): an importer of the reader cannot
    // pass its own list either. Given one that names these images, the reader
    // still grades with the list beside it, and PWG-1 is refused.
    expect(() => readProofReceipt(text, "echo_praxis.deed", { checkerImages: fixImages })).toThrow(/records :pwg PWG-1, but .* support PWG-2ii/);
  });
  test("each grade is derived from the legs, and only that grade is accepted", () => {
    const rocqOk = recheck("rocq"), leanOk = recheck("lean");
    expect(read(doc(claim("PWG-3", agda() + " " + none))).claims[0].pwg).toBe("PWG-3");
    expect(read(doc(claim("PWG-2i", agda() + " " + rocqOk + " " + recheck("lean", { counted: false })))).claims[0].pwg).toBe("PWG-2i");
    expect(read(doc(claim("PWG-2ii", agda() + " " + rocqOk + " " + recheck("lean", { commit: OTHER })))).claims[0].pwg).toBe("PWG-2ii");
    expect(read(doc(claim("PWG-1", agda() + " " + rocqOk + " " + leanOk))).claims[0].pwg).toBe("PWG-1");
    expect(read(doc(claim("ungraded", agda({ tok: "open", state: "AGDA-PENDING" }) + " " + none))).claims[0].pwg).toBe("ungraded");
  });
  test("PWG-1 needs every counted witness checked in a digest-pinned image (§8.2, ruling 2026-11-16)", () => {
    const at = (o) => agda(o.agda ?? {}) + " " + recheck("rocq", o.rocq ?? {}) + " " + recheck("lean", o.lean ?? {});
    // A fresh runner with version pins, but no image: the witness does not count toward PWG-1.
    expect(read(doc(claim("PWG-2ii", at({ rocq: { image: null } })))).claims[0].pwg).toBe("PWG-2ii");
    expect(read(doc(claim("PWG-2ii", at({ agda: { image: null } })))).claims[0].pwg).toBe("PWG-2ii");
    expect(() => read(doc(claim("PWG-1", at({ lean: { image: null } }))))).toThrow(/records :pwg PWG-1, but .* support PWG-2ii/);
    // The image does not raise a lower grade: it is a PWG-1 condition only.
    expect(read(doc(claim("PWG-3", agda() + " " + none))).claims[0].pwg).toBe("PWG-3");
    expect(read(doc(claim("PWG-3", agda({ image: null }) + " " + none))).claims[0].pwg).toBe("PWG-3");
    // A tag is not a pin; the reference must carry a sha256 digest.
    // Malformed names are refused too: an empty tag, an empty path component, a
    // doubled separator, two tags, an upper-case path (distribution/reference).
    const d = "a".repeat(64);
    for (const bad of ["ubuntu:24.04", "ubuntu@sha256:abc", "ubuntu:24.04@sha256:" + "A".repeat(64), "@sha256:" + d,
      "debian:@sha256:" + d, "debian/@sha256:" + d, "a//b@sha256:" + d, "a:b:c@sha256:" + d, "Ubuntu@sha256:" + d,
      "a".repeat(256) + "@sha256:" + d, "[2001:db8::1:5000/coq@sha256:" + d]) {
      expect(() => read(doc(claim("PWG-1", at({ rocq: { image: bad } }))))).toThrow(/:image must be an image reference pinned by digest/);
    }
    // Valid forms: a registry host with a port, a tag with upper case, no tag at all.
    for (const good of ["ghcr.io/o/coq:8.18@sha256:" + "b".repeat(64), "ghcr.io/o/checker:RC1@sha256:" + d,
      "localhost:5000/coq@sha256:" + d, "ubuntu@sha256:" + d, "docker.io/library/debian:trixie-slim@sha256:" + d,
      "[2001:db8::1]:5000/checker@sha256:" + d, "a".repeat(255) + "@sha256:" + d]) {
      expect(read(doc(claim("PWG-1", at({ rocq: { image: good } }))), images({ rocq: [good] })).claims[0].pwg).toBe("PWG-1");
    }
  });
  test("PWG-1 counts an image only when the checker-image list names it for that prover, digest included (§8.2, rulings 2026-11-18, 2026-11-30)", () => {
    const at = (o) => agda(o.agda ?? {}) + " " + recheck("rocq", o.rocq ?? {}) + " " + recheck("lean", o.lean ?? {});
    const d = "a".repeat(64);
    // A base image the checker was installed into at run time is not on the list.
    const base = "ubuntu:24.04@sha256:" + d;
    expect(read(doc(claim("PWG-2ii", at({ lean: { image: base } })))).claims[0].pwg).toBe("PWG-2ii");
    expect(() => read(doc(claim("PWG-1", at({ lean: { image: base } }))))).toThrow(/records :pwg PWG-1, but .* support PWG-2ii/);
    // The same name with another digest is a different image.
    const otherDigest = IMG.replace(/a{64}$/, "b".repeat(64));
    expect(() => read(doc(claim("PWG-1", at({ rocq: { image: otherDigest } }))))).toThrow(/support PWG-2ii/);
    // An image listed for one prover does not count for another.
    expect(() => read(doc(claim("PWG-1", at({}))), images({ lean: ["ghcr.io/o/other@sha256:" + d] }))).toThrow(/support PWG-2ii/);
    // An empty list, as when the list file is missing, grants no PWG-1.
    expect(read(doc(claim("PWG-2ii", at({}))), new Map()).claims[0].pwg).toBe("PWG-2ii");
    // The canonical list: the Rocq image counts for the rocq leg, and only there,
    // and only with the checker it ships as the receipt records it.
    const canonical = loadCheckerImages();
    const ROCQ = "rocq/rocq-prover:9.3.0@sha256:97a68f230e785726c3bab4ba17e1d416fdd630de4af4548eb49b08712f29af93";
    const ROCQ_CHECKER = "Rocq 9.3.0, then rocqchk";
    expect([...canonical.get("rocq")].map(([i, c]) => [i, [...c]])).toEqual([[ROCQ, [ROCQ_CHECKER]]]);
    expect(canonical.has("agda") || canonical.has("lean")).toBe(false);
    const withCanonicalRocq = new Map([...canonical, ["agda", images().get("agda")], ["lean", images().get("lean")]]);
    expect(read(doc(claim("PWG-1", at({ rocq: { image: ROCQ, checker: ROCQ_CHECKER } }))), withCanonicalRocq).claims[0].pwg).toBe("PWG-1");
    expect(() => read(doc(claim("PWG-1", at({ rocq: { image: ROCQ } }))), withCanonicalRocq)).toThrow(/support PWG-2ii/);
    expect(() => read(doc(claim("PWG-1", at({ agda: { image: ROCQ }, rocq: { image: ROCQ, checker: ROCQ_CHECKER }, lean: { image: ROCQ } }))), canonical)).toThrow(/support PWG-2ii/);
  });
  test("PWG-1 binds each listed image to the checker it ships (Codex P1-a)", () => {
    const at = (o) => agda(o.agda ?? {}) + " " + recheck("rocq", o.rocq ?? {}) + " " + recheck("lean", o.lean ?? {});
    // The receipt's :checker must be the one listed for its (prover, image).
    expect(read(doc(claim("PWG-1", at({})))).claims[0].pwg).toBe("PWG-1");
    expect(read(doc(claim("PWG-2ii", at({ lean: { checker: "lean 4.9.0, installed at run time" } })))).claims[0].pwg).toBe("PWG-2ii");
    expect(() => read(doc(claim("PWG-1", at({ lean: { checker: "lean 4.9.0, installed at run time" } }))))).toThrow(/support PWG-2ii/);
    // One image may ship several checkers when the list says so.
    const two = images(); two.get("lean").get(IMG).add("lean 4.9.0, installed at run time");
    expect(read(doc(claim("PWG-1", at({ lean: { checker: "lean 4.9.0, installed at run time" } }))), two).claims[0].pwg).toBe("PWG-1");
  });
  test("the checker-image list is strict, and the canonical one is well formed and canonical JSON", () => {
    const d = "a".repeat(64);
    const entry = (o = {}) => ({ checker: "c 1", evidence: "run 1", image: "o/c@sha256:" + d, prover: "rocq", ...o });
    const list = (images, extra = {}) => JSON.stringify({ images, schema_version: "1.0.0", ...extra });
    expect([...readCheckerImages(list([entry()])).get("rocq").get("o/c@sha256:" + d)]).toEqual(["c 1"]);
    expect(() => readCheckerImages(list([entry({ checker: "c|1" })]))).toThrow(/checker must not hold "\|"/);
    expect(() => readCheckerImages(list([entry({ checker: "c\n1" })]))).toThrow(/line break/);
    expect(readCheckerImages(list([entry(), entry({ checker: "c 2" })])).get("rocq").get("o/c@sha256:" + d).size).toBe(2);
    expect(readCheckerImages(list([])).size).toBe(0);
    expect(() => readCheckerImages("{")).toThrow(CheckerImagesError);
    expect(() => readCheckerImages("[]")).toThrow(/must be a JSON object/);
    expect(() => readCheckerImages(list([], { extra: 1 }))).toThrow(/exactly the keys images and schema_version/);
    expect(() => readCheckerImages(JSON.stringify({ images: [], schema_version: "2.0.0" }))).toThrow(/schema_version/);
    expect(() => readCheckerImages(list([entry({ prover: "isabelle" })]))).toThrow(/is not one of agda, rocq, lean/);
    expect(() => readCheckerImages(list([entry({ image: "o/c:1" })]))).toThrow(/NAME\[:TAG\]@sha256/);
    expect(() => readCheckerImages(list([entry({ evidence: " " })]))).toThrow(/evidence must be a non-empty string/);
    expect(() => readCheckerImages(list([{ ...entry(), note: "x" }]))).toThrow(/exactly the keys checker, evidence, image and prover/);
    expect(() => readCheckerImages(list([entry(), entry()]))).toThrow(/repeats rocq/);
    // A missing file is an empty list (no PWG-1), never an error.
    expect(loadCheckerImages(join(tmpdir(), "no-such-checker-images.json")).size).toBe(0);
    // The canonical file parses, and is written in canonical form (sorted keys, no
    // insignificant whitespace, one trailing newline): JCS for this ASCII content.
    const raw = readFileSync(CHECKER_IMAGES_URL, "utf8");
    const sortKeys = (v) => Array.isArray(v) ? v.map(sortKeys)
      : v && typeof v === "object" ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sortKeys(v[k])])) : v;
    expect(raw).toBe(JSON.stringify(sortKeys(JSON.parse(raw))) + "\n");
    expect(loadCheckerImages().get("rocq").size).toBe(1);
  });
  test("a recorded grade the receipts do not support is refused (grades are derived, not asserted)", () => {
    expect(() => read(doc(claim("PWG-2i", agda() + " " + none)))).toThrow(/records :pwg PWG-2i, but .* support PWG-3/);
    expect(() => read(doc(claim("PWG-3", agda() + " " + recheck("rocq") + " " + recheck("lean", { counted: false }))))).toThrow(/support PWG-2i/);
    expect(() => read(doc(claim("PWG-1", agda() + " " + recheck("rocq") + " " + recheck("lean", { commit: OTHER }))))).toThrow(/support PWG-2ii/);
  });
  test("what does not count: no §2.1 flags, no current receipt, BRIDGE-PENDING, argued", () => {
    expect(() => read(doc(claim("PWG-3", agda({ inv: "agda --safe --without-K" }) + " " + none)))).toThrow(/support ungraded/);
    expect(() => read(doc(claim("PWG-3", agda({ rstate: "superseded", reason: "old" }) + " " + none)))).toThrow(/support ungraded/);
    // §8.4: a stale receipt (inputs changed, no new run yet) counts toward no grade, and needs its reason.
    expect(() => read(doc(claim("PWG-3", agda({ rstate: "stale", reason: "the inputs changed" }) + " " + none)))).toThrow(/support ungraded/);
    expect(read(doc(claim("ungraded", agda({ rstate: "stale", reason: "the inputs changed" }) + " " + none))).claims[0].pwg).toBe("ungraded");
    expect(() => read(doc(claim("ungraded", agda({ rstate: "stale" }) + " " + none)))).toThrow(/stale receipt needs :reason/);
    expect(() => read(doc(claim("PWG-2i", agda() + " " + recheck("rocq", { state: "BRIDGE-PENDING" }) + " " + recheck("lean", { counted: false }))))).toThrow(/support PWG-3/);
    expect(() => read(doc(claim("PWG-2i", agda() + " " + recheck("rocq", { tok: "argued" }) + " " + recheck("lean", { counted: false }))))).toThrow(/support PWG-3/);
    expect(read(doc(claim("PWG-3", agda({ inv: "agda --safe --without-K --cubical --erasure" }) + " " + none))).claims[0].pwg).toBe("PWG-3");
  });
  test("foundation diversity is derived too (§8.3)", () => {
    const isa = `(leg :prover isabelle :route re-proved :token proven :state RECONCILED ${rcpt({ checker: "isabelle", inv: "isabelle build" })})`;
    expect(read(doc(claim("PWG-3", agda() + " " + none + " " + isa, { fd: "#t" }))).claims[0].foundation_diverse).toBe(true);
    expect(() => read(doc(claim("PWG-3", agda() + " " + none + " " + isa)))).toThrow(/foundation-diverse #f, but .* #t/);
    expect(() => read(doc(claim("PWG-3", agda() + " " + none, { fd: "#t" })))).toThrow(/foundation-diverse #t/);
    // §8.3 needs the statement correspondence recorded: a leg the kernel
    // accepted that is still BRIDGE-PENDING earns no tag.
    const pending = isa.replace(":state RECONCILED", ":state BRIDGE-PENDING");
    expect(read(doc(claim("PWG-3", agda() + " " + none + " " + pending))).claims[0].foundation_diverse).toBe(false);
    expect(() => read(doc(claim("PWG-3", agda() + " " + none + " " + pending, { fd: "#t" })))).toThrow(/foundation-diverse #t, but .* #f/);
  });
  test("malformed receipts fail closed", () => {
    const ok = claim("PWG-3", agda() + " " + none);
    expect(() => read(doc(ok, { profile: "mustfile" }))).toThrow(/:profile mustfile/);
    expect(() => read(doc(ok, { commit: "0123456" }))).toThrow(/full 40-character/);
    expect(() => read(doc(ok, { repo: "just-a-name" }))).toThrow(/OWNER\/REPO/);
    expect(() => read(doc(ok, { extra: ':grade "3"' }))).toThrow(/unknown field :grade/);
    expect(() => read(doc(""))).toThrow(/at least one \(claim/);
    expect(() => read(doc(ok + "\n" + ok))).toThrow(/duplicate claim id/);
    expect(() => read(doc(claim("PWG-3", none)))).toThrow(/no agda leg/);
    expect(() => read(doc(claim("PWG-3", agda() + " " + agda())))).toThrow(/two agda legs/);
    expect(() => read(doc(claim("PWG-3", agda({ receipts: rcpt() + " " + rcpt() }) + " " + none)))).toThrow(/more than one current receipt/);
    expect(() => read(doc(claim("PWG-3", agda({ receipts: rcpt({ rstate: "superseded" }) + " " + rcpt() }) + " " + none)))).toThrow(/superseded receipt needs :reason/);
    expect(() => read(doc(claim("PWG-3", agda({ commit: "abc" }) + " " + none)))).toThrow(/receipt :commit/);
    expect(() => read(doc(claim("PWG-3", agda() + ' (leg :prover rocq :route unavailable :token proven :reason "x") ' + recheck("lean", { counted: false }))))).toThrow(/carries no :token/);
    expect(() => read(doc(claim("PWG-3", agda() + ' (leg :prover rocq :route unavailable) ' + recheck("lean", { counted: false }))))).toThrow(/needs :reason/);
    expect(() => read(doc(claim("PWG-3", agda() + ' (leg :prover rocq :route source :token proven :state RECONCILED) ' + recheck("lean", { counted: false }))))).toThrow(/route source belongs to the agda leg/);
    expect(() => read(doc(claim("PWG-3", agda({ tok: "verified" }) + " " + none)))).toThrow(/:token verified .* not one of/);
    expect(() => read(doc(claim("PWG-3", agda() + " " + none), { extra: '(trusted-base)' }))).toThrow(/lists no \(primitive/);
    expect(() => readProofReceipt(HDR + '(repo-deed :schema-version "1" :x "y")')).toThrow(ProofReceiptError);
  });
  test("§8.5.1: every current receipt carries a well-formed :inputs-sha256", () => {
    const one = (o) => read(doc(claim("PWG-3", agda(o) + " " + none)));
    expect(one({}).claims[0].legs[0].receipts[0]["inputs-sha256"]).toBe(D);
    expect(() => one({ digest: null })).toThrow(/is current and is missing :inputs-sha256/);
    expect(() => one({ digest: "A".repeat(64) })).toThrow(/:inputs-sha256 must be 64 lowercase hex/);
    expect(() => one({ digest: "a".repeat(63) })).toThrow(/:inputs-sha256 must be 64 lowercase hex/);
    expect(() => one({ digest: "a".repeat(40) })).toThrow(/:inputs-sha256 must be 64 lowercase hex/);
    // A kept receipt that is not current may predate the field.
    const old = rcpt({ commit: OTHER, rstate: "superseded", reason: "old", digest: null, axioms: null });
    expect(read(doc(claim("PWG-3", agda({ receipts: rcpt() + " " + old }) + " " + none))).claims[0].pwg).toBe("PWG-3");
    // One commit has one input digest per prover.
    const twice = rcpt({ rstate: "superseded", reason: "rerun", digest: D2 });
    expect(() => read(doc(claim("PWG-3", agda({ receipts: rcpt() + " " + twice }) + " " + none)))).toThrow(/two different input digests/);
  });
  test("§8.5.1: every current receipt carries its (inputs-manifest …), and the digest is derived from it", () => {
    const one = (o) => read(doc(claim("PWG-3", agda(o) + " " + none)));
    const r = one({}).claims[0].legs[0].receipts[0];
    expect(r.inputs_manifest.map((m) => m.path)).toEqual(["src/A.agda", "src/Sub/B.agda", "x.agda-lib"]);
    expect(() => one({ manifest: null })).toThrow(/is current and is missing \(inputs-manifest/);
    expect(() => one({ manifest: manifest(FILES) + manifest(FILES) })).toThrow(/more than one \(inputs-manifest/);
    expect(() => one({ manifest: "\n(inputs-manifest)" })).toThrow(/lists no \(file/);
    // The digest must be the SHA-256 of the manifest.
    expect(() => one({ manifest: manifest(FILES2) })).toThrow(/is not the SHA-256 of its \(inputs-manifest/);
    // Form of each entry.
    const h = "1".repeat(64);
    const bad = (files) => () => one({ digest: digestOf(files), manifest: manifest(files) });
    expect(bad([["x.agda-lib", h], ["src/A.agda", h]])).toThrow(/out of order/);
    expect(bad([["Z.agda", h], ["a.agda", h]])()).toBeTruthy(); // "Z" (0x5a) sorts before "a" (0x61) in byte order
    expect(bad([["a.agda", h], ["a.agda", h]])).toThrow(/listed twice/);
    expect(bad([["./a.agda", h]])).toThrow(/no empty, "\." or "\.\." part/);
    expect(bad([["/a.agda", h]])).toThrow(/no empty/);
    expect(bad([["src//a.agda", h]])).toThrow(/no empty/);
    expect(bad([["../a.agda", h]])).toThrow(/no empty/);
    expect(bad([["src/", h]])).toThrow(/no empty/);
    expect(() => one({ digest: digestOf([["a\\b", h]]), manifest: '\n(inputs-manifest (file :path "a\\\\b" :sha256 "' + h + '"))' })).toThrow(/newline or a backslash/);
    expect(bad([["a.agda", "A".repeat(64)]])).toThrow(/:sha256 must be 64 lowercase hex/);
    expect(() => one({ manifest: '\n(inputs-manifest (file :path "a.agda"))' })).toThrow(/missing :sha256/);
    expect(() => one({ manifest: '\n(inputs-manifest (entry :path "a.agda"))' })).toThrow(/unexpected clause \(entry\)/);
    // A manifest needs the digest it derives.
    const kept = rcpt({ commit: OTHER, rstate: "superseded", reason: "old", digest: null, manifest: manifest(FILES) });
    expect(() => read(doc(claim("PWG-3", agda({ receipts: rcpt() + " " + kept }) + " " + none)))).toThrow(/needs :inputs-sha256/);
    // Byte order, not UTF-16 order: U+FF5E sorts before U+10000 in UTF-16 but after it in UTF-8.
    expect(bad([["\u{10000}.agda", h], ["\uFF5E.agda", h]])).toThrow(/out of order/);
    expect(bad([["\uFF5E.agda", h], ["\u{10000}.agda", h]])()).toBeTruthy();
  });
  test("§8.5.2: two manifests for one commit and one prover cannot differ", () => {
    const other = rcpt({ rstate: "superseded", reason: "rerun", digest: D2 });
    expect(() => read(doc(claim("PWG-3", agda({ receipts: rcpt() + " " + other }) + " " + none)))).toThrow(/two different input digests/);
  });
  test("§8.5.1: an (import …) records a pinned repository with its own derived manifest", () => {
    const IC = "9".repeat(40), h = "5".repeat(64);
    const IFILES = [["src/Algebra.agda", h], ["x.agda-lib", "6".repeat(64)]];
    const imp = (o = {}) => `\n  (import :repository "${o.repo ?? "o/sibling"}" :commit "${o.commit ?? IC}" :inputs-sha256 "${o.digest ?? digestOf(o.files ?? IFILES)}"`
      + (o.files ?? IFILES).map(([p, x]) => `\n    (file :path "${p}" :sha256 "${x}")`).join("") + ")";
    const one = (imports) => read(doc(claim("PWG-3", agda({ manifest: manifest(FILES) + imports }) + " " + none)));
    const r = one(imp()).claims[0].legs[0].receipts[0];
    expect(r.imports).toEqual([{ repository: "o/sibling", commit: IC, "inputs-sha256": digestOf(IFILES),
      files: IFILES.map(([path, sha256]) => ({ path, sha256 })) }]);
    expect(one("").claims[0].legs[0].receipts[0].imports).toEqual([]);
    expect(() => one(imp({ digest: D }))).toThrow(/import o\/sibling: :inputs-sha256 is not the SHA-256 of its files/);
    expect(() => one(imp({ repo: "nope" }))).toThrow(/:repository must be OWNER\/REPO/);
    expect(() => one(imp({ repo: "hyperpolymath/x" }))).toThrow(/does not import itself/);
    // Names are case-insensitive, and §8.6's alias names the same repository.
    expect(() => one(imp({ repo: "HyperPolymath/X" }))).toThrow(/does not import itself/);
    expect(() => one(imp({ repo: "o/sibling" }) + imp({ repo: "O/Sibling" }))).toThrow(/listed twice/);
    const std = (repo) => read(doc(claim("PWG-3", agda({ manifest: manifest(FILES) + imp({ repo }) }) + " " + none), { repo: "metadatastician/standards" }));
    expect(() => std("hyperpolymath/standards")).toThrow(/does not import itself/);
    expect(() => std("Metadatastician/Standards")).toThrow(/does not import itself/);
    expect(std("hyperpolymath/standards-other").claims[0].legs[0].receipts[0].imports).toHaveLength(1);
    expect(() => one(imp() + imp())).toThrow(/listed twice \(one pin per repository\)/);
    expect(() => one(imp({ commit: "abc" }))).toThrow(/:commit must be the full 40-character/);
    expect(() => one(imp({ files: [["b", h], ["a", h]] }))).toThrow(/import o\/sibling manifest path "a" is out of order/);
    expect(() => one(imp({ files: [["../a", h]] }))).toThrow(/no empty/);
    expect(() => one(imp({ files: [] }))).toThrow(/lists no \(file/);
    expect(() => one('\n  (import :repository "o/s" :commit "' + IC + '" (file :path "a" :sha256 "' + h + '"))')).toThrow(/missing :inputs-sha256/);
  });
  test("§8.5.4: a negative control is recorded, checked for form and never graded", () => {
    const REJ = [["src/A.agda", "1".repeat(64)], ["tests/reject/Bad.agda", "7".repeat(64)], ["x.agda-lib", "3".repeat(64)]];
    const ctl = (o = {}) => `\n  (control :path "${o.path ?? "tests/reject/Bad.agda"}" :prover ${o.prover ?? "agda"} :expect ${o.expect ?? "refused"}`
      + (o.receipts ?? rcpt({ digest: digestOf(o.files ?? REJ), manifest: manifest(o.files ?? REJ) })) + ")";
    const one = (controls, pwg = "PWG-3") => read(doc(claim(pwg, agda() + " " + none + controls)));
    const r = one(ctl()).claims[0];
    expect(r.pwg).toBe("PWG-3");
    expect(r.controls.map((c) => [c.path, c.prover, c.expect])).toEqual([["tests/reject/Bad.agda", "agda", "refused"]]);
    expect(one("").claims[0].controls).toEqual([]);
    // Never graded: a control does not raise or lower the grade.
    expect(() => one(ctl(), "PWG-2i")).toThrow(/support PWG-3/);
    // Its digest stays out of the per-commit agreement: same commit and prover, other inputs.
    expect(one(ctl()).claims[0].legs[0].receipts[0]["inputs-sha256"]).toBe(D);
    expect(() => one(ctl({ expect: "accepted" }))).toThrow(/:expect accepted .* not one of refused/);
    expect(() => one(ctl({ path: "./x.agda" }))).toThrow(/no empty/);
    expect(() => one(ctl() + ctl())).toThrow(/is listed twice/);
    expect(() => one(ctl({ receipts: "" }))).toThrow(/has no \(receipt/);
    expect(() => one(ctl({ files: FILES }))).toThrow(/the refused file is not in its current receipt/);
    expect(() => one(ctl({ receipts: rcpt({ digest: digestOf(REJ), manifest: manifest(REJ) }) + rcpt({ digest: digestOf(REJ), manifest: manifest(REJ) }) })))
      .toThrow(/more than one current receipt/);
    expect(() => one(ctl({ receipts: rcpt({ manifest: null }) }))).toThrow(/is missing \(inputs-manifest/);
    expect(() => one('\n  (control :path "tests/reject/Bad.agda" :expect refused)')).toThrow(/missing :prover/);
  });
  test("§8.4: every current receipt lists its axioms, and only disposition (c) counts", () => {
    const one = (axioms, pwg = "PWG-3") => read(doc(claim(pwg, agda({ axioms }) + " " + none)));
    expect(one("(axioms)").claims[0].legs[0].receipts[0].axioms).toEqual([]);
    expect(one('(axioms (axiom :name "funext" :disposition c))').claims[0].legs[0].receipts[0].axioms)
      .toEqual([{ name: "funext", disposition: "c" }]);
    expect(() => one(null)).toThrow(/is current and is missing \(axioms/);
    expect(() => one("(axioms) (axioms)")).toThrow(/more than one \(axioms/);
    expect(() => one('(axioms (axiom :name "x" :disposition a))')).toThrow(/:disposition a .* not one of b, c, debt/);
    expect(() => one('(axioms (axiom :name "x" :disposition c) (axiom :name "x" :disposition c))')).toThrow(/listed twice/);
    expect(() => one('(axioms (axiom :name "x"))')).toThrow(/missing :disposition/);
    expect(() => one('(axioms "x")')).toThrow();
    // An axiom that is debt or budgeted stops the leg from counting.
    expect(one('(axioms (axiom :name "x" :disposition debt))', "ungraded").claims[0].pwg).toBe("ungraded");
    expect(() => read(doc(claim("PWG-2i", agda() + " " + recheck("rocq", { axioms: '(axioms (axiom :name "x" :disposition b))' })
      + " " + recheck("lean", { counted: false }))))).toThrow(/support PWG-3/);
  });
  describe("§8.5.2: echoes of a history rewrite", () => {
    // S1 and S2 are pre-rewrite commits; C (the :source-commit) is their image.
    const S1 = "1111111111111111111111111111111111111111", S2 = "2222222222222222222222222222222222222222";
    const echo = (src, img, o = {}) => o.tree
      ? `\n(echo :source "${src}" :image "${img}" :witness tree-sha256 :tree-sha256 "${o.tree}")`
      : `\n(echo :source "${src}" :image "${img}" :witness inputs-sha256 ${(o.provers ?? ["agda", "rocq", "lean"]).map((p) => `(inputs :prover ${p} :sha256 "${o.d ?? D}")`).join(" ")})`;
    const legsAt = (commit) => agda({ commit }) + " " + recheck("rocq", { commit }) + " " + recheck("lean", { commit });
    const at = (commit, echoes, pwg = "PWG-1") => read(doc(claim(pwg, legsAt(commit)), { extra: echoes }));

    test("a receipt whose :commit has no echo and is not the :source-commit stops at PWG-2ii", () => {
      expect(at(S1, "", "PWG-2ii").claims[0].pwg).toBe("PWG-2ii");
      expect(() => at(S1, "")).toThrow(/records :pwg PWG-1, but .* support PWG-2ii/);
    });
    test("an echo whose inputs digest matches each leg lets the receipt count for its image", () => {
      const r = at(S1, echo(S1, C));
      expect(r.claims[0].pwg).toBe("PWG-1");
      expect(r.echoes).toEqual([{ source: S1, image: C, witness: "inputs-sha256", tree_sha256: null, inputs: { agda: D, rocq: D, lean: D } }]);
    });
    test("an echo without a matching witness does not count", () => {
      // The echo names no digest for the lean leg.
      expect(() => at(S1, echo(S1, C, { provers: ["agda", "rocq"] }))).toThrow(/support PWG-2ii/);
      // The echo's digest disagrees with the receipt at the same commit.
      expect(() => at(S1, echo(S1, C, { d: D2 }), "PWG-2ii")).toThrow(/two different input digests/);
    });
    test("a tree-sha256 echo covers every leg", () => {
      expect(at(S1, echo(S1, C, { tree: T })).claims[0].pwg).toBe("PWG-1");
    });
    test("echoes chain, and the fibre over one image holds several sources", () => {
      expect(at(S1, echo(S1, S2) + " " + echo(S2, C, { tree: T })).claims[0].pwg).toBe("PWG-1");
      expect(at(S1, echo(S1, C) + " " + echo(S2, C)).claims[0].pwg).toBe("PWG-1");
      // A chain that does not reach the :source-commit does not count.
      expect(() => at(S1, echo(S1, S2))).toThrow(/support PWG-2ii/);
    });
    test("the echo records themselves are checked", () => {
      const ok = claim("PWG-3", agda() + " " + none);
      const bad = (extra) => () => read(doc(ok, { extra }));
      expect(bad(echo(S1, C) + " " + echo(S1, S2))).toThrow(/one image only/);
      expect(bad(echo(S1, S1))).toThrow(/are the same commit/);
      expect(bad(echo(C, S1))).toThrow(/never a source/);
      expect(bad(echo(S1, S2) + " " + echo(S2, S1))).toThrow(/cycle/);
      expect(bad(echo("abc", C))).toThrow(/full 40-character/);
      expect(bad(`(echo :source "${S1}" :image "${C}" :witness tree-sha256)`)).toThrow(/needs :tree-sha256/);
      expect(bad(`(echo :source "${S1}" :image "${C}" :witness tree-sha256 :tree-sha256 "abc")`)).toThrow(/64 lowercase hex/);
      expect(bad(`(echo :source "${S1}" :image "${C}" :witness inputs-sha256)`)).toThrow(/at least one \(inputs/);
      expect(bad(`(echo :source "${S1}" :image "${C}" :witness tree)`)).toThrow(/:witness tree .* not one of/);
      expect(bad(`(echo :source "${S1}" :image "${C}" :witness inputs-sha256 :tree-sha256 "${T}" (inputs :prover agda :sha256 "${D}"))`)).toThrow(/carries no :tree-sha256/);
      expect(bad(`(echo :source "${S1}" :image "${C}" :witness inputs-sha256 (inputs :prover agda :sha256 "${D}") (inputs :prover agda :sha256 "${D}"))`)).toThrow(/two \(inputs/);
      expect(bad(echo(S1, S2, { tree: T }) + " " + echo(S2, C, { tree: "d".repeat(64) }))).toThrow(/two different tree-sha256/);
      expect(bad(echo(S1, C, { tree: T }) + " " + echo(S2, S1, { provers: ["agda"], d: D2 }))).toThrow(/input digests of its two commits differ/);
    });
  });
  test("--proof-receipt-json emits records for a valid receipt and no JSON otherwise", () => {
    const ok = cli("--proof-receipt-json", join(FIX, "proof-receipt", "example_praxis.deed"));
    expect(ok.code).toBe(0);
    expect(JSON.parse(ok.out).claims[0].pwg).toBe("PWG-3");
    const bad = cli("--proof-receipt-json", join(FIX, "valid", "minimal_chora.deed"));
    expect(bad.code).toBe(1);
    expect(bad.out).toMatch(/^FAIL /);
    expect(cli("--proof-receipt-json").code).toBe(2);
  });
});

describe("CLI", () => {
  test("--ast-json emits only validated, lossless structural data", () => {
    const p = join(FIX, "valid", "minimal_chora.deed");
    const r = cli("--ast-json", p);
    expect(r.code).toBe(0);
    const ast = JSON.parse(r.out);
    expect(ast.head).toBe("repo-deed");
    expect(ast.items.some((item) => item[0] === "field" && item[1] === "schema-version")).toBe(true);
  });
  test("--ast-json fails closed on invalid files, absent files, and ambiguous arguments", () => {
    const bad = cli("--ast-json", join(FIX, "invalid", "intab_chora.deed"));
    expect(bad.code).toBe(1);
    expect(bad.out).toContain("FAIL");
    expect(() => JSON.parse(bad.out)).toThrow();
    expect(cli("--ast-json", join(FIX, "not-found_chora.deed")).code).toBe(1);
    expect(cli("--ast-json").code).toBe(2);
    expect(cli("--ast-json", join(FIX, "valid", "minimal_chora.deed"), "extra.deed").code).toBe(2);
  });
  test("canonical machine manifest passes with its real filename", () => {
    const manifest = join(HERE, "../../../0-AI-MANIFEST.deed");
    const r = cli(manifest);
    expect(r.code).toBe(0);
    expect(r.out).toContain(`OK   ${manifest}`);
  });
  test("valid fixture exits 0", () => {
    const p = join(FIX, "valid", "minimal_chora.deed");
    const r = cli(p);
    expect(r.code).toBe(0);
    expect(r.out).toContain(`OK   ${p}`);
  });
  test("invalid fixture exits nonzero", () => {
    const p = join(FIX, "invalid", "intab_chora.deed");
    const r = cli(p);
    expect(r.code).not.toBe(0);
    expect(r.out).toContain(`FAIL ${p}: line 2: HTAB`);
  });
  test("mixed files exit nonzero", () => {
    expect(cli(join(FIX, "valid", "minimal_chora.deed"), join(FIX, "invalid", "intab_chora.deed")).code).toBe(1);
  });
  test("missing file exits nonzero", () => {
    expect(cli(join(FIX, "nope_chora.deed")).code).toBe(1);
  });
  test("no args prints usage, exit 2", () => {
    const r = cli();
    expect(r.code).toBe(2);
    expect(r.out).toContain("deed-lint");
  });
  test("--self-test exits 0", () => {
    const r = cli("--self-test");
    expect(r.code).toBe(0);
    expect(r.out).toContain("SELF-TEST OK");
  });
  test("--fixtures exits 0", () => {
    const r = cli("--fixtures", FIX);
    expect(r.code).toBe(0);
    expect(r.out).toContain("FIXTURES OK");
  });
});

// ─── (egress …) clause profile (ADR-009) ──────────────────────────────

const FIX_EGRESS = join(FIX, "egress");
const deeds = (sub) => readdirSync(join(FIX_EGRESS, sub)).filter((n) => n.endsWith(".deed")).sort();

describe("egress fixtures", () => {
  for (const n of deeds("valid")) {
    test(`valid/${n} passes`, () => {
      const f = join(FIX_EGRESS, "valid", n);
      expect(() => checkEgress(readFileSync(f, "utf8"), f)).not.toThrow();
    });
  }
  for (const n of deeds("invalid")) {
    // Every invalid fixture is a grammatical deed: it must fail on the
    // profile, never on deed.abnf, or it tests the wrong layer.
    test(`invalid/${n} is a valid deed but fails the profile`, () => {
      const f = join(FIX_EGRESS, "invalid", n);
      const src = readFileSync(f, "utf8");
      expect(() => validate(src, f)).not.toThrow();
      expect(() => checkEgress(src, f)).toThrow(EgressError);
    });
  }
});

describe("checkEgress result", () => {
  test("returns the declared jobs", () => {
    const f = join(FIX_EGRESS, "valid", "template-pair_chora.deed");
    const jobs = checkEgress(readFileSync(f, "utf8"), f);
    expect(jobs).toEqual([
      {
        workflow: ".github/workflows/push-email-notify.yml",
        job: "notify",
        secrets: ["SMTP_HOST", "SMTP_PORT", "SMTP_USER", "SMTP_PASS"],
        endpoints: ["secret:SMTP_HOST"],
        enforcement: "none",
      },
      {
        workflow: ".github/workflows/sonarqube.yml",
        job: "sonarqube",
        secrets: ["SONAR_TOKEN"],
        endpoints: ["sonarcloud.io", "*.sonarcloud.io:443", "var:SONAR_HOST"],
        enforcement: "harden-runner-block",
      },
    ]);
  });

  test("a deed without the clause declares nothing", () => {
    const f = join(FIX_EGRESS, "valid", "no-egress_chora.deed");
    expect(checkEgress(readFileSync(f, "utf8"), f)).toEqual([]);
  });

  test("the clause is refused outside a repo-deed", () => {
    const src = ';; SPDX-License-Identifier: CC-BY-SA-4.0\n(praxis-deed :schema-version "1.0.0" (egress))\n';
    expect(() => checkEgress(src, "tool_praxis.deed")).toThrow(EgressError);
  });
});

describe("CLI --egress", () => {
  test("counts the declared jobs of a valid deed", () => {
    const p = join(FIX_EGRESS, "valid", "template-pair_chora.deed");
    const r = cli("--egress", p);
    expect(r.code).toBe(0);
    expect(r.out).toContain(`OK   ${p} (2 egress jobs)`);
  });
  test("a profile violation exits nonzero and names the field", () => {
    const p = join(FIX_EGRESS, "invalid", "github-token_chora.deed");
    const r = cli("--egress", p);
    expect(r.code).toBe(1);
    expect(r.out).toContain(`FAIL ${p}: GITHUB_TOKEN is not listed`);
  });
  test("--egress-fixtures passes on the egress corpus", () => {
    const r = cli("--egress-fixtures", FIX_EGRESS);
    expect(r.code).toBe(0);
    expect(r.out).toContain("EGRESS FIXTURES OK");
  });
});

// ─── (proof-scope …) clause profile (PROOF-POLICY §3) ──────────────────

const FIX_PROOF_SCOPE = join(FIX, "proof-scope");
const proofScopeDeeds = (sub) => readdirSync(join(FIX_PROOF_SCOPE, sub)).filter((n) => n.endsWith(".deed")).sort();

// Each invalid fixture names the one rule it breaks; the message pins it, so a
// fixture that starts failing for a different reason is caught.
const PROOF_SCOPE_WHY = {
  "absolute_chora.deed": "is not a repository-relative directory",
  "corpora-string_chora.deed": ":corpora must be a list of strings",
  "corpora-symbol-item_chora.deed": ":corpora items must be strings",
  "corpora-twice_chora.deed": "repeats :corpora",
  "dot-segment_chora.deed": "is not a repository-relative directory",
  "dotdot_chora.deed": "is not a repository-relative directory",
  "double-slash_chora.deed": "is not a repository-relative directory",
  "duplicate_chora.deed": "lists the same path twice",
  "empty-list_chora.deed": ":corpora must not be empty",
  "hidden-dir_chora.deed": "is not a repository-relative directory",
  "missing-corpora_chora.deed": "is missing :corpora",
  "nested-clause-inside_chora.deed": "takes fields only",
  "nested-in-other_chora.deed": "only at the top level",
  "nested-path_chora.deed": "lies inside",
  "no-trailing-slash_chora.deed": "is not a repository-relative directory",
  "reason-symbol_chora.deed": ":reason must be a string",
  "reason-twice_chora.deed": "repeats :reason",
  "two-clauses_chora.deed": "at most one (proof-scope …) clause",
  "unknown-field_chora.deed": "has no field :exclude",
};

describe("proof-scope fixtures", () => {
  for (const n of proofScopeDeeds("valid")) {
    test(`valid/${n} passes`, () => {
      const f = join(FIX_PROOF_SCOPE, "valid", n);
      expect(() => checkProofScope(readFileSync(f, "utf8"), f)).not.toThrow();
    });
  }
  test("every invalid fixture has a pinned reason", () => {
    expect(proofScopeDeeds("invalid")).toEqual(Object.keys(PROOF_SCOPE_WHY).sort());
  });
  for (const n of proofScopeDeeds("invalid")) {
    // Every invalid fixture is a grammatical deed: it must fail on the
    // profile, never on deed.abnf, or it tests the wrong layer.
    test(`invalid/${n} is a valid deed but fails the profile`, () => {
      const f = join(FIX_PROOF_SCOPE, "invalid", n);
      const src = readFileSync(f, "utf8");
      expect(() => validate(src, f)).not.toThrow();
      expect(() => checkProofScope(src, f)).toThrow(ProofScopeError);
      expect(() => checkProofScope(src, f)).toThrow(PROOF_SCOPE_WHY[n]);
    });
  }
});

describe("checkProofScope result", () => {
  test("returns the declared corpora and reason", () => {
    const f = join(FIX_PROOF_SCOPE, "valid", "with-reason_chora.deed");
    expect(checkProofScope(readFileSync(f, "utf8"), f)).toEqual({
      corpora: ["proofs/", "tests/fixtures/provers/", "corpus_2.v1/"],
      reason: "per-prover test corpora (PROOF-POLICY §3)",
    });
  });
  test("a reason is optional", () => {
    const f = join(FIX_PROOF_SCOPE, "valid", "one-corpus_chora.deed");
    expect(checkProofScope(readFileSync(f, "utf8"), f)).toEqual({ corpora: ["proofs/"], reason: null });
  });
  test("a deed without the clause declares nothing", () => {
    const f = join(FIX_PROOF_SCOPE, "valid", "no-proof-scope_chora.deed");
    expect(checkProofScope(readFileSync(f, "utf8"), f)).toBeNull();
  });
  test("the clause is refused outside a repo-deed", () => {
    const src = ';; SPDX-License-Identifier: MPL-2.0\n(praxis-deed :schema-version "1.0.0" (proof-scope :corpora ("proofs/")))\n';
    expect(() => checkProofScope(src, "tool_praxis.deed")).toThrow("belongs in a repo-deed");
  });
});

describe("CLI --proof-scope", () => {
  test("counts the declared corpus paths of a valid deed", () => {
    const p = join(FIX_PROOF_SCOPE, "valid", "with-reason_chora.deed");
    const r = cli("--proof-scope", p);
    expect(r.code).toBe(0);
    expect(r.out).toContain(`OK   ${p} (3 corpus paths)`);
  });
  test("a profile violation exits nonzero and names the rule", () => {
    const p = join(FIX_PROOF_SCOPE, "invalid", "nested-path_chora.deed");
    const r = cli("--proof-scope", p);
    expect(r.code).toBe(1);
    expect(r.out).toContain(`FAIL ${p}: corpus path "proofs/coq/" lies inside "proofs/"`);
  });
  test("--proof-scope-fixtures passes on the proof-scope corpus", () => {
    const r = cli("--proof-scope-fixtures", FIX_PROOF_SCOPE);
    expect(r.code).toBe(0);
    expect(r.out).toContain("PROOF-SCOPE FIXTURES OK");
  });
  test("--proof-scope-fixtures fails on a directory with no fixtures", () => {
    const d = mkdtempSync(join(tmpdir(), "proof-scope-empty-"));
    try {
      const r = cli("--proof-scope-fixtures", d);
      expect(r.code).toBe(1);
      expect(r.out).toContain("PROOF-SCOPE FIXTURES FAILED");
    } finally {
      rmSync(d, { recursive: true, force: true });
    }
  });
});

// ─── (ci-gate …) clause profile (owner ruling 2026-12-01, "Mint emits both") ───

const FIX_CIGATE = join(FIX, "ci-gate");
const cgDeeds = (sub) => readdirSync(join(FIX_CIGATE, sub)).filter((n) => n.endsWith(".deed")).sort();
const CG_TEMPLATE = join(FIX_CIGATE, "valid", "template-14_chora.deed");
const CG_GOLDEN = join(FIX_CIGATE, "golden", "rsr-template-repo.json");
const CG_REPO = "hyperpolymath/rsr-template-repo";

/** A deed with these (job, workflow) checks. */
const cgDeed = (checks) =>
  ';; SPDX-License-Identifier: CC-BY-SA-4.0\n(repo-deed :schema-version "1.0.0" :canonical-name "x" :repo-uuid #u8"gv-clade-index:github.com/o/x" :beholding-chora #u8"chora:estate/github.com/o" (ci-gate ' +
  checks.map(([job, wf]) => `(check :job ${JSON.stringify(job)} :workflow ${JSON.stringify(wf)})`).join(" ") +
  "))\n";
const cgWf = (n) => `.github/workflows/${n}.yml`;
const cgJson = (checks, over = {}) =>
  JSON.stringify({ checks: checks.map(([job, workflow]) => ({ job, workflow })), repository: "o/x", schema_version: 2, ...over }) + "\n";

describe("ci-gate fixtures", () => {
  for (const n of cgDeeds("valid")) {
    test(`valid/${n} passes`, () => {
      const f = join(FIX_CIGATE, "valid", n);
      expect(() => checkCiGate(readFileSync(f, "utf8"), f)).not.toThrow();
    });
  }
  for (const n of cgDeeds("invalid")) {
    // Every invalid fixture is a grammatical deed: it fails on the profile only.
    test(`invalid/${n} is a valid deed but fails the profile`, () => {
      const f = join(FIX_CIGATE, "invalid", n);
      const src = readFileSync(f, "utf8");
      expect(() => validate(src, f)).not.toThrow();
      expect(() => checkCiGate(src, f) ?? (() => { throw new CiGateError("absent"); })()).toThrow(CiGateError);
    });
  }
});

describe("checkCiGate result", () => {
  test("a deed without the clause declares nothing (null), which --ci-gate then refuses", () => {
    const f = join(FIX_CIGATE, "invalid", "no-clause_chora.deed");
    expect(checkCiGate(readFileSync(f, "utf8"), f)).toBeNull();
  });
  test("the clause is refused outside a repo-deed", () => {
    const src = ';; SPDX-License-Identifier: CC-BY-SA-4.0\n(praxis-deed :schema-version "1.0.0" (ci-gate (check :job "a" :workflow ".github/workflows/a.yml")))\n';
    expect(() => checkCiGate(src, "tool_praxis.deed")).toThrow(CiGateError);
  });
  test("returns the checks in the deed's own order", () => {
    const f = join(FIX_CIGATE, "valid", "multi-check_chora.deed");
    expect(checkCiGate(readFileSync(f, "utf8"), f).map((c) => c.job)).toEqual([
      "scan / gitleaks",
      "🔴 GATE: Empty-linter (invisible characters)",
      "estate-rules",
    ]);
  });
});

describe("ci-gate profile emitter", () => {
  test("14 template checks are byte-identical to the suite golden file (suite a0760cea)", () => {
    const r = cli("--ci-gate-profile", CG_TEMPLATE, CG_REPO);
    expect(r.code).toBe(0);
    expect(r.out).toBe(readFileSync(CG_GOLDEN, "utf8"));
    expect(Buffer.from(r.out).equals(readFileSync(CG_GOLDEN))).toBe(true);
    expect(r.out.endsWith("}\n")).toBe(true);
    expect(r.out.endsWith("\n\n")).toBe(false);
  });
  test("sorts by code point, not by UTF-16 code unit", () => {
    // U+1F534 is D83D DD34 in UTF-16 (< FF5E) but a larger code point than U+FF5E.
    expect("🔴" < "～").toBe(true);
    expect(codepointCompare("🔴", "～")).toBe(1);
    const out = ciGateProfile([{ job: "🔴 red", workflow: cgWf("a") }, { job: "～ tilde", workflow: cgWf("a") }], "o/x");
    expect(out).toBe('{"checks":[{"job":"～ tilde","workflow":".github/workflows/a.yml"},{"job":"🔴 red","workflow":".github/workflows/a.yml"}],"repository":"o/x","schema_version":2}\n');
  });
  test("sorts by workflow before job", () => {
    const out = JSON.parse(ciGateProfile([{ job: "a", workflow: cgWf("b") }, { job: "z", workflow: cgWf("a") }], "o/x"));
    expect(out.checks.map((c) => c.job)).toEqual(["z", "a"]);
  });
  test("a bad OWNER/REPO is a usage error (exit 2) and prints no profile", () => {
    for (const bad of ["x", "o/..", "-o/x", "o/x/y", "o/x\n", ""]) {
      const r = cli("--ci-gate-profile", CG_TEMPLATE, bad);
      expect(r.code).toBe(2);
      expect(r.out).not.toContain("schema_version");
    }
  });
  test("a deed without the clause exits 1", () => {
    expect(cli("--ci-gate-profile", join(FIX_CIGATE, "invalid", "no-clause_chora.deed"), "o/x").code).toBe(1);
  });
  test("a missing deed exits 1", () => {
    expect(cli("--ci-gate-profile", join(FIX_CIGATE, "nope_chora.deed"), "o/x").code).toBe(1);
  });
});

describe("ci-gate drift", () => {
  const A = ["a", cgWf("a")];
  const B = ["b", cgWf("b")];
  const drift = (deedChecks, profile, repo = "o/x") => ciGateDrift(cgDeed(deedChecks), "x_chora.deed", profile, repo);

  test("the template deed and the golden profile are equal", () => {
    const r = cli("--ci-gate-drift", CG_TEMPLATE, CG_GOLDEN, CG_REPO);
    expect(r.code).toBe(0);
    expect(r.out).toContain("CI-GATE DRIFT: NONE");
  });
  test("equal sets pass whatever the deed's order", () => {
    expect(drift([B, A], cgJson([A, B])).ok).toBe(true);
  });
  test("a check removed from the deed fails: only in profile", () => {
    const r = drift([A], cgJson([A, B]));
    expect(r.ok).toBe(false);
    expect(r.lines).toEqual([`only in profile: ${cgWf("b")} :: b`]);
  });
  test("a check added to the profile fails (CLI, template deed with one check removed)", () => {
    const dir = mkdtempSync(join(tmpdir(), "cigate-"));
    try {
      const src = readFileSync(CG_TEMPLATE, "utf8").replace(/\n\s*\(check :job "estate-rules"[^\n]*\)/, "");
      expect(src).not.toBe(readFileSync(CG_TEMPLATE, "utf8"));
      const deed = join(dir, "x_chora.deed");
      writeFileSync(deed, src);
      const r = cli("--ci-gate-drift", deed, CG_GOLDEN, CG_REPO);
      expect(r.code).toBe(1);
      expect(r.out).toContain(`only in profile: ${cgWf("estate-rules")} :: estate-rules`);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
  test("a check only in the deed fails: only in deed", () => {
    const r = drift([A, B], cgJson([A]));
    expect(r.ok).toBe(false);
    expect(r.lines).toEqual([`only in deed: ${cgWf("b")} :: b`]);
  });
  test("same job name in another workflow is a different check", () => {
    const r = drift([["a", cgWf("a")]], cgJson([["a", cgWf("b")]]));
    expect(r.lines).toEqual([`only in deed: ${cgWf("a")} :: a`, `only in profile: ${cgWf("b")} :: a`]);
  });
  test("a repository mismatch fails", () => {
    const r = drift([A], cgJson([A], { repository: "o/other" }));
    expect(r.ok).toBe(false);
    expect(r.lines.join("\n")).toContain("repository mismatch");
  });
  test("unsorted checks fail even when the sets are equal", () => {
    const r = drift([A, B], cgJson([B, A]));
    expect(r.ok).toBe(false);
    expect(r.lines.join("\n")).toContain("not sorted");
  });
  test("UTF-16 order is not accepted where code point order is required", () => {
    const red = ["🔴 red", cgWf("a")];
    const tilde = ["～ tilde", cgWf("a")];
    expect(drift([red, tilde], cgJson([tilde, red])).ok).toBe(true); // code point order
    const r = drift([red, tilde], cgJson([red, tilde])); // UTF-16 order
    expect(r.ok).toBe(false);
    expect(r.lines.join("\n")).toContain("not sorted");
  });
  test("structural faults fail", () => {
    const bad = (profile) => drift([A], profile).ok;
    expect(bad(cgJson([A], { schema_version: 1 }))).toBe(false);
    expect(bad(cgJson([A], { differential: "yes" }))).toBe(false);
    expect(bad(cgJson([A], { extra: 1 }))).toBe(false);
    expect(bad(cgJson([]))).toBe(false);
    expect(bad(cgJson([["CI/gate", cgWf("a")]]))).toBe(false);
    expect(bad(cgJson([["a ", cgWf("a")]]))).toBe(false);
    expect(bad(cgJson([["a", "x.yml"]]))).toBe(false);
    expect(bad(cgJson([A, A]))).toBe(false);
    expect(bad('{"checks":[{"job":"a","workflow":".github/workflows/a.yml","x":1}],"repository":"o/x","schema_version":2}')).toBe(false);
    expect(bad("[]")).toBe(false);
  });
  test("the optional boolean differential member is accepted", () => {
    expect(drift([A], cgJson([A], { differential: true })).ok).toBe(true);
  });
  test("invalid JSON, a duplicate member, trailing content and an empty file fail closed", () => {
    expect(drift([A], "{").ok).toBe(false);
    expect(drift([A], "").ok).toBe(false);
    expect(drift([A], cgJson([A]) + "{}").ok).toBe(false);
    const dup = '{"checks":[{"job":"a","workflow":".github/workflows/a.yml"}],"repository":"o/x","repository":"o/x","schema_version":2}';
    expect(JSON.parse(dup).repository).toBe("o/x"); // JSON.parse would accept it
    const r = drift([A], dup);
    expect(r.ok).toBe(false);
    expect(r.lines.join("\n")).toContain("duplicate JSON member");
    const dupDeep = '{"checks":[{"job":"a","job":"b","workflow":".github/workflows/a.yml"}],"repository":"o/x","schema_version":2}';
    expect(drift([A], dupDeep).ok).toBe(false);
  });
  test("a missing clause fails closed", () => {
    const r = ciGateDrift(readFileSync(join(FIX_CIGATE, "invalid", "no-clause_chora.deed"), "utf8"), "x_chora.deed", cgJson([A]), "o/x");
    expect(r.ok).toBe(false);
    expect(r.lines[0]).toContain("no (ci-gate …) clause");
  });
  test("a deed that fails the profile fails closed", () => {
    const r = ciGateDrift(readFileSync(join(FIX_CIGATE, "invalid", "duplicate-pair_chora.deed"), "utf8"), "x_chora.deed", cgJson([A]), "o/x");
    expect(r.ok).toBe(false);
  });
  test("CLI: missing profile or deed file exits 1; usage errors exit 2", () => {
    expect(cli("--ci-gate-drift", CG_TEMPLATE, join(FIX_CIGATE, "golden", "absent.json"), CG_REPO).code).toBe(1);
    expect(cli("--ci-gate-drift", join(FIX_CIGATE, "absent_chora.deed"), CG_GOLDEN, CG_REPO).code).toBe(1);
    expect(cli("--ci-gate-drift", CG_TEMPLATE, CG_GOLDEN).code).toBe(2);
    expect(cli("--ci-gate-drift", CG_TEMPLATE, CG_GOLDEN, "not-a-repo").code).toBe(2);
    expect(cli("--ci-gate-drift", CG_TEMPLATE, CG_GOLDEN, "hyperpolymath/other").code).toBe(1);
  });
});

describe("parseStrictJson", () => {
  test("reads what JSON.parse reads, with objects as Maps", () => {
    const v = parseStrictJson('{"a":[1,-2.5e1,true,null,"\\u00e9\\ud83d\\udd34"]}');
    expect(v.get("a")).toEqual([1, -25, true, null, "é🔴"]);
  });
  test("refuses what JSON refuses", () => {
    for (const s of ["", "{", '{"a":1,}', "[1,]", "01", "'a'", '"\\x"', '"\n"', '"\\ud83d"', "﻿{}", "NaN"]) {
      expect(() => parseStrictJson(s)).toThrow(CiGateError);
    }
  });
});

describe("CLI --ci-gate", () => {
  test("counts the declared checks of a valid deed", () => {
    const r = cli("--ci-gate", CG_TEMPLATE);
    expect(r.code).toBe(0);
    expect(r.out).toContain(`OK   ${CG_TEMPLATE} (14 ci-gate checks)`);
  });
  test("an absent clause is an error in this mode", () => {
    const p = join(FIX_CIGATE, "invalid", "no-clause_chora.deed");
    const r = cli("--ci-gate", p);
    expect(r.code).toBe(1);
    expect(r.out).toContain(`FAIL ${p}: no (ci-gate …) clause`);
  });
  test("a profile violation exits nonzero and names the field", () => {
    const p = join(FIX_CIGATE, "invalid", "job-gate-context_chora.deed");
    const r = cli("--ci-gate", p);
    expect(r.code).toBe(1);
    expect(r.out).toContain(`FAIL ${p}: :job "CI/gate"`);
  });
  test("a deed that fails the ordinary lint fails first", () => {
    const dir = mkdtempSync(join(tmpdir(), "cigate-"));
    try {
      const p = join(dir, "x_chora.deed");
      writeFileSync(p, '(repo-deed :schema-version "1.0.0" (ci-gate (check :job "a" :workflow ".github/workflows/a.yml")))\n'); // no SPDX header
      expect(cli("--ci-gate", p).code).toBe(1);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
  test("--ci-gate-fixtures passes on the ci-gate corpus", () => {
    const r = cli("--ci-gate-fixtures", FIX_CIGATE);
    expect(r.code).toBe(0);
    expect(r.out).toContain("CI-GATE FIXTURES OK");
  });
  test("--ci-gate-fixtures fails when a side is empty", () => {
    const dir = mkdtempSync(join(tmpdir(), "cigate-"));
    try {
      mkdirSync(join(dir, "valid"));
      cpSync(CG_TEMPLATE, join(dir, "valid", "t_chora.deed"));
      expect(cli("--ci-gate-fixtures", dir).code).toBe(1);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

// ─── (anchor …) clause profile (DRAFT, A7; ruling Q11) ─────────────────

const FIX_ANCHOR = join(FIX, "anchor");
const anchorDeeds = (sub) => readdirSync(join(FIX_ANCHOR, sub)).filter((n) => n.endsWith(".deed")).sort();

// Each invalid fixture names the one rule it breaks; the message pins it, so a
// fixture that starts failing for a different reason is caught.
const ANCHOR_WHY = {
  "clade-in-anchor_chora.deed": "has no field :clade",
  "date-bad_chora.deed": "is not a real YYYY-MM-DD date",
  "date-impossible_chora.deed": "is not a real YYYY-MM-DD date",
  "empty-authority_chora.deed": ":authority must not be empty",
  "empty-subclause_chora.deed": "(anchor (ssg …)) is empty",
  "id-in-anchor_chora.deed": "has no field :id",
  "metadata-unknown_chora.deed": "has no field :owner",
  "mint-token-minted_chora.deed": "unfilled repo-init token",
  "mint-token-repo_chora.deed": "unfilled repo-init token",
  "mint-token-subject_chora.deed": "unfilled repo-init token",
  "missing-authority_chora.deed": "is missing :authority",
  "missing-schema_chora.deed": "is missing :schema",
  "nested-anchor_chora.deed": "only at the top level",
  "parent-duplicate_chora.deed": "twice",
  "parent-no-own-id_chora.deed": "needs the deed's own :repo-uuid",
  "parent-no-uuid_chora.deed": "is missing :uuid",
  "parent-relation-string_chora.deed": ":relation must be a symbol",
  "parent-self_chora.deed": "the deed's own :repo-uuid",
  "parent-self-u8_chora.deed": "the deed's own :repo-uuid",
  "parent-string_chora.deed": "got string",
  "parents-stray_chora.deed": "takes (parent …) clauses only",
  "praxis-head_praxis.deed": "belongs in a repo-deed",
  "purpose-empty_chora.deed": ":purpose must not be empty",
  "purpose-symbols_chora.deed": "items must be strings",
  "repeated-clause_chora.deed": "repeats (ssg …)",
  "repeated-field_chora.deed": "repeats :authority",
  "repo-uuid-twice_chora.deed": "carries one :repo-uuid",
  "satellite-string_chora.deed": "must be #t or #f",
  "schema-symbol_chora.deed": ":schema must be a string",
  "sem-files-absolute_chora.deed": "is not a repo-relative path",
  "sem-files-boolean_chora.deed": ":spec must be a string",
  "sem-files-escape_chora.deed": "is not a repo-relative path",
  "status-in-anchor_chora.deed": "has no clause (status …)",
  "sub-nested-clause_chora.deed": "takes fields only",
  "two-anchors_chora.deed": "at most one (anchor …)",
  "v1-subject_chora.deed": "needs hyperpolymath.anchor/2",
  "v2-identity_chora.deed": "is (subject …) in hyperpolymath.anchor/2",
  "v2-parents_chora.deed": "is gone in hyperpolymath.anchor/2: a parent",
  "v2-ssg_chora.deed": "is gone in hyperpolymath.anchor/2: site-build",
  "version-two-segment_chora.deed": "is not MAJOR.MINOR.PATCH",
  "wrong-schema_chora.deed": '"hyperpolymath.anchor/1"',
};

describe("anchor fixtures", () => {
  for (const n of anchorDeeds("valid")) {
    test(`valid/${n} passes`, () => {
      const f = join(FIX_ANCHOR, "valid", n);
      expect(() => checkAnchor(readFileSync(f, "utf8"), f, { template: n.startsWith("template-") })).not.toThrow();
    });
  }
  test("every invalid fixture has a stated reason, and every reason a fixture", () => {
    expect(anchorDeeds("invalid")).toEqual(Object.keys(ANCHOR_WHY).sort());
  });
  for (const n of anchorDeeds("invalid")) {
    // A grammatical deed that fails only the profile, for its own reason.
    test(`invalid/${n} is a valid deed but fails the profile: ${ANCHOR_WHY[n]}`, () => {
      const f = join(FIX_ANCHOR, "invalid", n);
      const src = readFileSync(f, "utf8");
      expect(() => validate(src, f)).not.toThrow();
      let err = null;
      try {
        checkAnchor(src, f);
      } catch (e) {
        err = e;
      }
      expect(err).toBeInstanceOf(AnchorError);
      expect(err.message).toContain(ANCHOR_WHY[n]);
    });
  }
});

describe("--anchor FILE... batch", () => {
  test("an unreadable path fails that file and the batch goes on", () => {
    const ok = join(FIX_ANCHOR, "valid", "minimal_chora.deed");
    const r = cli("--anchor", "/nonexistent/missing_chora.deed", ok);
    expect(r.code).toBe(1);
    expect(r.out).toContain("FAIL /nonexistent/missing_chora.deed: cannot read the file (ENOENT)");
    expect(r.out).toContain(`OK   ${ok}`);
  });
});

describe("checkAnchor result", () => {
  test("a deed without the clause has no anchor", () => {
    const f = join(FIX_ANCHOR, "valid", "no-anchor_chora.deed");
    expect(checkAnchor(readFileSync(f, "utf8"), f)).toBeNull();
  });
  test("returns the authority, the members and the parent ids", () => {
    const f = join(FIX_ANCHOR, "valid", "translated_chora.deed");
    expect(checkAnchor(readFileSync(f, "utf8"), f)).toEqual({
      authority: "upstream-canonical",
      members: ["(golden-path", "(implementation-policy", "(metadata", "(parents", "(semantic-authority-files", "(ssg", ":authority", ":schema"],
      parents: ["00000000-0000-8000-8000-0000000000b1", "00000000-0000-8000-8000-0000000000b2"],
      schema: "hyperpolymath.anchor/1",
      legacy: true,
    });
  });
  test("a /2 clause is read under v2.0.0 and is not legacy (A7 J27)", () => {
    const f = join(FIX_ANCHOR, "valid", "v2-subject_chora.deed");
    const a = checkAnchor(readFileSync(f, "utf8"), f);
    expect(a.schema).toBe("hyperpolymath.anchor/2");
    expect(a.legacy).toBe(false);
    expect(a.members).toContain("(subject");
  });
  test("the /1 warning names every move to /2: identity, parents and ssg (A7 J26, J27, J29)", () => {
    const { code, out } = cli("--anchor", join(FIX_ANCHOR, "valid", "translated_chora.deed"));
    expect(code).toBe(0);
    expect(out).toContain("(identity …) becomes (subject …)");
    expect(out).toContain("(parents …) moves to ECOSYSTEM.deed");
    expect(out).toContain("(ssg …) to META.deed");
    expect(out).toContain("J29");
  });
  test("the template's own clause, mint tokens included, passes in template mode", () => {
    const f = join(FIX_ANCHOR, "valid", "template-a55669e_chora.deed");
    expect(checkAnchor(readFileSync(f, "utf8"), f, { template: true }).authority).toBe("upstream-canonical");
  });
  test("the same clause outside template mode fails on its first token", () => {
    const f = join(FIX_ANCHOR, "valid", "template-a55669e_chora.deed");
    expect(() => checkAnchor(readFileSync(f, "utf8"), f)).toThrow(/unfilled repo-init token/);
  });
  test("a version 5 parent id is refused (A1 rule V8)", () => {
    // Built at run time: the repo carries no version 5 UUID literal (check-uuid-v8.sh --strict).
    const v5 = "00000000-0000-" + "5" + "000-8000-0000000000b1";
    const src = `;; SPDX-License-Identifier: CC-BY-SA-4.0
(repo-deed :schema-version "1.0.0" :canonical-name "x" :repo-uuid #uuid"00000000-0000-8000-8000-0000000000a7" :beholding-chora #uuid"00000000-0000-8000-8000-00000000e57a"
  (identity :primary-forge github :owner "o")
  (anchor :schema "hyperpolymath.anchor/1" :authority "a" (parents (parent :uuid #uuid"${v5}"))))
`;
    // :uuid is an identity field (CHORA-SPEC 7.1), so the grammar pass already
    // refuses a version 5 there (T30), before the anchor profile looks at it.
    expect(() => validate(src)).toThrow(/identity field :uuid carries a version 5 id \(v5-identity\)/);
    expect(() => checkAnchor(src)).toThrow();
  });
  test("a version 5 #uuid in any identity field is v5-identity; version 8 is accepted (A1 T30)", () => {
    const v5 = "00000000-0000-" + "5" + "000-8000-0000000000b1";
    const deed = (id) => `;; SPDX-License-Identifier: CC-BY-SA-4.0
(repo-deed :schema-version "1.0.0" :canonical-name "x" :repo-uuid #uuid"${id}" :beholding-chora #uuid"00000000-0000-8000-8000-00000000e57a")
`;
    expect(() => validate(deed(v5))).toThrow(/identity field :repo-uuid carries a version 5 id/);
    expect(() => validate(deed("00000000-0000-8000-8000-0000000000a7"))).not.toThrow();
    // Outside an identity field a version 5 #uuid stays legal (the registry alias).
    expect(() => validate(`;; SPDX-License-Identifier: CC-BY-SA-4.0
(praxis-deed :schema-version "1" :canonical-name "x" (alias :registry-v5 #uuid"${v5}"))
`)).not.toThrow();
  });
  test("profile C of a #u8 body matches scripts/uuid-v8.js", () => {
    expect(profileCOfBody("gv-clade-index:github.com/hyperpolymath/standards")).toBe("b32d6be4-73ba-873e-9d61-e57f43c75cd1");
  });
  test("leap days: 2028-02-29 is a date, 2026-02-29 is not", () => {
    const deed = (d) => `;; SPDX-License-Identifier: CC-BY-SA-4.0
(repo-deed :schema-version "1.0.0" :canonical-name "x" :repo-uuid #uuid"00000000-0000-8000-8000-0000000000a7" :beholding-chora #uuid"00000000-0000-8000-8000-00000000e57a"
  (identity :primary-forge github :owner "o")
  (anchor :schema "hyperpolymath.anchor/1" :authority "a" (metadata :last-updated "${d}")))
`;
    expect(() => checkAnchor(deed("2028-02-29"))).not.toThrow();
    expect(() => checkAnchor(deed("2026-02-29"))).toThrow(/not a real/);
    // Years 0000 to 0099 are not shifted into the 1900s.
    expect(() => checkAnchor(deed("0099-12-31"))).not.toThrow();
    expect(() => checkAnchor(deed("0000-02-29"))).not.toThrow();
    expect(() => checkAnchor(deed("0001-02-29"))).toThrow(/not a real/);
  });
  test("a field named after an Object.prototype property is an unknown field, not a crash", () => {
    const deed = (inner) => `;; SPDX-License-Identifier: CC-BY-SA-4.0
(repo-deed :schema-version "1.0.0" :canonical-name "x" :repo-uuid #uuid"00000000-0000-8000-8000-0000000000a7" :beholding-chora #uuid"00000000-0000-8000-8000-00000000e57a"
  (identity :primary-forge github :owner "o")
  (anchor :schema "hyperpolymath.anchor/1" :authority "a" ${inner}))
`;
    for (const name of ["constructor", "toString", "hasOwnProperty", "valueOf"]) {
      expect(() => checkAnchor(deed(`(metadata :${name} "x")`))).toThrow(AnchorError);
      expect(() => checkAnchor(deed(`:${name} "x"`))).toThrow(AnchorError);
    }
  });
});

describe("CLI --anchor", () => {
  test("reports a valid anchor and a deed without one", () => {
    const a = join(FIX_ANCHOR, "valid", "minimal_chora.deed");
    const b = join(FIX_ANCHOR, "valid", "no-anchor_chora.deed");
    const r = cli("--anchor", a, b);
    expect(r.code).toBe(0);
    expect(r.out).toContain(`OK   ${a} (anchor, authority "upstream-canonical")`);
    expect(r.out).toContain(`OK   ${b} (no anchor clause)`);
  });
  test("a profile violation exits nonzero and names the rule", () => {
    const p = join(FIX_ANCHOR, "invalid", "clade-in-anchor_chora.deed");
    const r = cli("--anchor", p);
    expect(r.code).toBe(1);
    expect(r.out).toContain(`FAIL ${p}: (anchor …) has no field :clade`);
  });
  test("--anchor-fixtures passes on the anchor corpus", () => {
    const r = cli("--anchor-fixtures", FIX_ANCHOR);
    expect(r.code).toBe(0);
    expect(r.out).toContain("ANCHOR FIXTURES OK");
  });
  test("the opaque uuid literal keeps its body in --ast-json", () => {
    const r = cli("--ast-json", join(FIX_ANCHOR, "valid", "minimal_chora.deed"));
    const ast = JSON.parse(r.out);
    expect(ast.items.find((it) => it[1] === "repo-uuid")[2]).toEqual(["uuid", "00000000-0000-8000-8000-0000000000a7"]);
  });
});

// A7 J14 (deed.abnf v1.4.0): the three new heads, by exact, case-sensitive
// file name. MUSTFILE.deed and Meta.deed are tested here, not as fixtures,
// because a case-insensitive filesystem would fold them onto mustfile.deed.
describe("J14 file-name heads", () => {
  const form = (head) => `${HDR}(${head} :schema-version "1.0.0")\n`;
  const verbs = ["Intent", "Must", "Trust", "Adjust", "Dust", "Bust"];
  const names = ["META", "STATE", "ECOSYSTEM", "AGENTIC", "NEUROSYM", "PLAYBOOK", "CLADE",
    "INTENT", "MUST", "TRUST", "ADJUST", "DUST", "BUST"];
  test("every <Verb>file.deed is a contractile-deed", () => {
    for (const v of verbs) expect(verdict(form("contractile-deed"), `${v}file.deed`)).toBeNull();
  });
  test("every ALL-CAPS descriptile name is a descriptile-deed", () => {
    for (const n of names) expect(verdict(form("descriptile-deed"), `${n}.deed`)).toBeNull();
  });
  test("ANCHOR.deed and the anchor-deed head are gone (deed.abnf v2.0.0, A7 S1, J24)", () => {
    expect(verdict(form("repo-deed"), "ANCHOR.deed")).toMatch(/matches no deed dispatch pattern/);
    expect(verdict(form("anchor-deed"))).toMatch(/invalid doc-head/);
  });
  test("a wrong case matches no dispatch pattern", () => {
    for (const [f, h] of [["MUSTFILE.deed", "contractile-deed"], ["mustfile.deed", "contractile-deed"],
      ["Meta.deed", "descriptile-deed"], ["State.deed", "descriptile-deed"], ["anchor.deed", "repo-deed"],
      ["Clade.deed", "descriptile-deed"]]) {
      expect(verdict(form(h), f)).toMatch(/matches no deed dispatch pattern/);
    }
  });
  test("a J14 name with another head is a mismatch", () => {
    expect(verdict(form("descriptile-deed"), "Mustfile.deed")).toMatch(/dispatches to contractile-deed/);
    expect(verdict(form("contractile-deed"), "MUST.deed")).toMatch(/dispatches to descriptile-deed/);
    expect(verdict(form("descriptile-deed"), "x_chora.deed")).toMatch(/dispatches to repo-deed/);
  });
  test("a deed with no file name may carry any of the new heads", () => {
    for (const h of ["contractile-deed", "descriptile-deed"]) expect(verdict(form(h))).toBeNull();
  });
});

// A7 8.2: the (contractiles …) attestation clause (YC01 to YC05). The fixture
// corpus covers what the deed alone decides; --root checks that the named
// files exist (YC02, YC03), which needs a repo tree, so it is tested here.
const FIX_CONTRACTILES = join(FIX, "contractiles");

describe("contractiles fixtures", () => {
  test("valid/ passes and invalid/ fails the profile", () => {
    for (const [sub, ok] of [["valid", true], ["invalid", false]]) {
      const dir = join(FIX_CONTRACTILES, sub);
      const names = readdirSync(dir).filter((n) => n.endsWith(".deed"));
      expect(names.length).toBeGreaterThan(0);
      for (const n of names) {
        let got = true;
        try {
          checkContractiles(readFileSync(join(dir, n), "utf8"), join(dir, n));
        } catch (e) {
          if (!(e instanceof LintError)) throw e;
          got = false;
        }
        expect([n, got]).toEqual([n, ok]);
      }
    }
  });
  test("a deed without the clause is outside the profile", () => {
    const p = join(FIX_CONTRACTILES, "valid", "no-contractiles_chora.deed");
    expect(checkContractiles(readFileSync(p, "utf8"), p)).toBeNull();
  });
  test("the summary lists the six verbs", () => {
    const p = join(FIX_CONTRACTILES, "valid", "minimal_chora.deed");
    expect(checkContractiles(readFileSync(p, "utf8"), p).verbs.sort()).toEqual(Object.keys(CONTRACTILE_VERBS).sort());
  });
  test("intend takes Intentfile.deed and INTENT.deed", () => {
    expect(contractilePaths("intend")).toEqual({
      declaration: ".machine_readable/contractiles/intend/Intentfile.deed",
      runner: ".machine_readable/contractiles/intend/intend.k9.ncl",
      reality: ".machine_readable/descriptiles/INTENT.deed",
    });
  });
});

describe("contractiles --root (YC02, YC03)", () => {
  const deed = readFileSync(join(FIX_CONTRACTILES, "valid", "minimal_chora.deed"), "utf8");
  /** A repo tree holding every named file except those listed in `omit`. */
  function tree(omit = []) {
    const root = mkdtempSync(join(tmpdir(), "contractiles-"));
    for (const v of Object.keys(CONTRACTILE_VERBS)) {
      for (const [k, p] of Object.entries(contractilePaths(v))) {
        if (omit.includes(`${v}.${k}`)) continue;
        mkdirSync(join(root, dirname(p)), { recursive: true });
        writeFileSync(join(root, p), "");
      }
    }
    return root;
  }
  const run = (omit) => {
    const root = tree(omit);
    try {
      checkContractiles(deed, "x_chora.deed", { root });
      return null;
    } catch (e) {
      if (!(e instanceof ContractilesError)) throw e;
      return e.message;
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  };
  test("passes when all eighteen files exist", () => {
    expect(run([])).toBeNull();
  });
  test("declaration-missing-bad", () => {
    expect(run(["trust.declaration"])).toMatch(/\(verb :name trust\) :declaration ".*Trustfile.deed" does not exist .*\(YC02\)/);
  });
  test("no-runner-bad (the file)", () => {
    expect(run(["dust.runner"])).toMatch(/\(verb :name dust\) :runner .* does not exist .*\(YC02\)/);
  });
  test("reality-missing-bad / no-descriptile-bad", () => {
    expect(run(["intend.reality"])).toMatch(/\(verb :name intend\) :reality ".*INTENT.deed" does not exist .*\(YC03\)/);
  });
});

describe("CLI --contractiles", () => {
  test("reports a valid clause and a deed without one", () => {
    const a = join(FIX_CONTRACTILES, "valid", "minimal_chora.deed");
    const b = join(FIX_CONTRACTILES, "valid", "no-contractiles_chora.deed");
    const r = cli("--contractiles", a, b);
    expect(r.code).toBe(0);
    expect(r.out).toContain(`OK   ${a} (contractiles, 6 verbs)`);
    expect(r.out).toContain(`OK   ${b} (no contractiles clause)`);
  });
  test("--root names the missing file", () => {
    const a = join(FIX_CONTRACTILES, "valid", "minimal_chora.deed");
    const root = mkdtempSync(join(tmpdir(), "contractiles-"));
    try {
      const r = cli("--contractiles", "--root", root, a);
      expect(r.code).toBe(1);
      expect(r.out).toContain("does not exist under");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });
  test("--root without a DIR is a usage error", () => {
    expect(cli("--contractiles", "--root").code).toBe(2);
  });
  test("--contractiles-fixtures passes on the corpus", () => {
    const r = cli("--contractiles-fixtures", FIX_CONTRACTILES);
    expect(r.code).toBe(0);
    expect(r.out).toContain("CONTRACTILES FIXTURES OK");
  });
});

// A7 J17 (deed.abnf v1.5.0): the bang token "!" marks a blocking rule. It may
// follow only the :id value of a top-level (rule …) in a contractile-deed.
describe("J17 bang", () => {
  const U = '#uuid"00000000-0000-8000-8000-0000000000a1"';
  const edict = (body) => `${HDR}(contractile-deed :schema-version "1.0.0" :canonical-name "x" :of-chora ${U} :verb must\n  ${body})\n`;
  test("a rule's :id may carry the bang, and the AST marks it", () => {
    const [, items] = validate(edict('(rule :id "m-a" ! :text "t")'), "Mustfile.deed");
    const id = items.find((it) => it[1] === "rule")[2].find((f) => f[1] === "id");
    expect(id).toEqual(["field", "id", ["string", "m-a"], true]);
  });
  test("a field without the bang keeps its three-element shape", () => {
    const [, items] = validate(edict('(rule :id "m-a" :text "t")'), "Mustfile.deed");
    expect(items.find((it) => it[1] === "rule")[2][0]).toEqual(["field", "id", ["string", "m-a"]]);
  });
  test("the bang may close the clause or follow a comment", () => {
    expect(verdict(edict('(rule :id "m-a" !)'), "Mustfile.deed")).toBeNull();
    expect(verdict(edict('(rule :id "m-a" ; why\n    ! :text "t")'), "Mustfile.deed")).toBeNull();
  });
  test("anywhere else it is refused", () => {
    const bad = /'!' is allowed only directly after a rule's :id value in a contractile-deed/;
    expect(verdict(edict('(rule :id "m-a" :text "t" !)'), "Mustfile.deed")).toMatch(bad);
    expect(verdict(edict('(group (rule :id "m-a" !))'), "Mustfile.deed")).toMatch(bad);
    expect(verdict(edict('(edict :id "m-a" !)'), "Mustfile.deed")).toMatch(bad);
    expect(verdict(`${HDR}(praxis-deed :schema-version "1.0.0"\n  (rule :id "p" !))\n`, "x_praxis.deed")).toMatch(bad);
  });
  test("a glued or doubled bang is not the token", () => {
    expect(verdict(edict('(rule :id "m-a"!)'), "Mustfile.deed")).toMatch(/needs a separator/);
    expect(verdict(edict('(rule :id "m-a" !x)'), "Mustfile.deed")).not.toBeNull();
    expect(verdict(edict('(rule :id "m-a" ! !)'), "Mustfile.deed")).not.toBeNull();
  });
  test("a symbol may still end in '!'", () => {
    expect(verdict(edict('(rule :id "m-a" :mode strict!)'), "Mustfile.deed")).toBeNull();
  });
});

// A7 8.1, 8.4, 8.5: the edict form of a contractile-deed (clauses/edict.abnf),
// and the J13 registry generated from the edicts (deed_lint.js --contractile-registry).
const FIX_EDICT = join(FIX, "edict");

describe("edict fixtures", () => {
  test("--edict-fixtures passes on the corpus", () => {
    const r = cli("--edict-fixtures", FIX_EDICT);
    expect(r.code).toBe(0);
    expect(r.out).toContain("EDICT FIXTURES OK");
  });
  test("a deed that is not a contractile-deed is outside the profile", () => {
    const p = join(FIX, "contractiles", "valid", "minimal_chora.deed");
    expect(checkEdict(readFileSync(p, "utf8"), p)).toBeNull();
  });
  test("the summary lists the rules and their bangs", () => {
    const p = join(FIX_EDICT, "valid", "adjust-sample", "Adjustfile.deed");
    const r = checkEdict(readFileSync(p, "utf8"), p);
    expect(r.verb).toBe("adjust");
    expect(r.rules.map((x) => [x.id, x.bang])).toEqual([["adj-alt-text", true], ["adj-contrast", false]]);
  });
  test("the file name fixes the verb, intend included", () => {
    expect(verbOfFilename("x/Intentfile.deed")).toBe("intend");
    expect(verbOfFilename("x/Intendfile.deed")).toBeNull();
    expect(verbOfFilename("x/Mustfile.deed")).toBe("must");
  });
  test("a clade selector is refused (W10)", () => {
    const p = join(FIX_EDICT, "invalid", "clade-selector", "Trustfile.deed");
    expect(() => checkEdict(readFileSync(p, "utf8"), p)).toThrow(EdictError);
  });
});

describe("contractile registry (J13)", () => {
  const root = join(FIX_EDICT, "registry", "root");
  const committed = join(root, ".machine_readable", "contractiles", "contractile_rules_praxis.deed");
  test("the committed fixture registry matches a fresh generation", () => {
    expect(generateRegistry(root, "metadatastician/standards")).toBe(readFileSync(committed, "utf8"));
  });
  test("class follows the verb and the bang; Bust carries the floor", () => {
    const t = generateRegistry(root, "metadatastician/standards");
    const [, items] = validate(t, "contractile_rules_praxis.deed");
    const defs = items.find((it) => it[1] === "rules")[2].map((d) => Object.fromEntries(d[2].map((f) => [f[1], f[2][1]])));
    const by = Object.fromEntries(defs.map((d) => [d.id, d]));
    expect(by["contractile/must/must-tests"].class).toBe("gate");
    expect(by["contractile/adjust/adj-alt-text"].class).toBe("gate");
    expect(by["contractile/adjust/adj-contrast"].class).toBe("advisory");
    expect(by["contractile/bust/bust-oob-parser"].floor).toBe("A7 8.5");
    expect(by["contractile/adjust/adj-contrast"].floor).toBeUndefined();
  });
  test("the committed fixture registry is its own fixed point", () => {
    const have = readFileSync(committed, "utf8");
    expect(generateRegistry(root, "metadatastician/standards", have)).toBe(have);
  });
  test("every one of the six edicts is required (J13)", () => {
    const tmp = mkdtempSync(join(tmpdir(), "registry-"));
    try {
      cpSync(root, tmp, { recursive: true });
      rmSync(join(tmp, ".machine_readable", "contractiles", "trust", "Trustfile.deed"));
      expect(() => generateRegistry(tmp, "metadatastician/standards")).toThrow(/missing: .*Trustfile\.deed/);
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  });
  test("a rule that leaves the edicts is retired, not deleted, and its id is not reused (A5 3.2)", () => {
    const tmp = mkdtempSync(join(tmpdir(), "registry-"));
    try {
      cpSync(root, tmp, { recursive: true });
      const must = join(tmp, ".machine_readable", "contractiles", "must", "Mustfile.deed");
      const src = readFileSync(must, "utf8");
      const kept = src.replace(/\n  \(rule :id "must-fmt"[^\n]*\)$/m, ")");
      writeFileSync(must, kept);
      const first = generateRegistry(tmp, "metadatastician/standards", readFileSync(committed, "utf8"));
      const [, items] = validate(first, "contractile_rules_praxis.deed");
      const defs = items.find((it) => it[1] === "rules")[2].map((d) => Object.fromEntries(d[2].map((x) => [x[1], x[2][1]])));
      const by = Object.fromEntries(defs.map((d) => [d.id, d]));
      expect(by["contractile/must/must-fmt"].status).toBe("retired");
      expect(by["contractile/must/must-tests"].status).toBe("active");
      expect(generateRegistry(tmp, "metadatastician/standards", first)).toBe(first);
      writeFileSync(must, src);
      expect(() => generateRegistry(tmp, "metadatastician/standards", first)).toThrow(/never reused/);
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  });
  test("--check fails when the registry is stale", () => {
    const tmp = mkdtempSync(join(tmpdir(), "registry-"));
    try {
      const out = join(tmp, "rules_praxis.deed");
      writeFileSync(out, "stale\n");
      const r = Bun.spawnSync(["bun", join(HERE, "deed_lint.js"), "--contractile-registry", "--root", root, "--out", out, "--check"]);
      expect(r.exitCode).toBe(1);
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  });
});

// A7 7.3, 8.5: the six verb descriptiles (clauses/verb-descriptile.abnf).
const FIX_VD = join(FIX, "verb-descriptile");

describe("verb descriptile fixtures", () => {
  test("--verb-descriptile-fixtures passes on the corpus", () => {
    const r = cli("--verb-descriptile-fixtures", FIX_VD);
    expect(r.code).toBe(0);
    expect(r.out).toContain("VERB DESCRIPTILE FIXTURES OK");
  });
  test("the file name fixes the verb, INTENT included", () => {
    expect(verbOfDescriptile("x/INTENT.deed")).toBe("intend");
    expect(verbOfDescriptile("x/INTEND.deed")).toBeNull();
    expect(verbOfDescriptile("x/BUST.deed")).toBe("bust");
    expect(verbOfDescriptile("x/STATE.deed")).toBeNull();
  });
  test("another descriptile is outside the profile", () => {
    const t = readFileSync(join(FIX_VD, "valid", "dust-empty", "DUST.deed"), "utf8");
    expect(checkVerbDescriptile(t, "STATE.deed")).toBeNull();
  });
  test("the summary lists each fact's witness and evidence", () => {
    const p = join(FIX_VD, "valid", "adjust-expires", "ADJUST.deed");
    const r = checkVerbDescriptile(readFileSync(p, "utf8"), p, { today: FIXTURE_TODAY });
    expect(r.verb).toBe("adjust");
    expect(r.facts).toEqual([{ witnesses: "adj-alt-text", evidence: "measured" }, { witnesses: "adj-contrast", evidence: "measured" }]);
  });
  test("with the edict's rule ids, an unknown witness is refused (YD02)", () => {
    const p = join(FIX_VD, "invalid", "witness-unknown", "MUST.deed");
    const t = readFileSync(p, "utf8");
    expect(checkVerbDescriptile(t, p).facts.length).toBe(1);
    expect(() => checkVerbDescriptile(t, p, { ruleIds: new Set(["must-tests", "must-fmt"]) })).toThrow(VerbDescriptileError);
  });
  test(":of-chora must equal the chora deed's :repo-uuid (YD08)", () => {
    const p = join(FIX_VD, "valid", "must-with-edict", "MUST.deed");
    const t = readFileSync(p, "utf8");
    expect(choraRepoUuid(join(FIX_VD, "valid", "must-with-edict"))).toBe("00000000-0000-8000-8000-0000000000a1");
    expect(checkVerbDescriptile(t, p, { repoUuid: "00000000-0000-8000-8000-0000000000a1" }).facts.length).toBe(2);
    expect(() => checkVerbDescriptile(t, p, { repoUuid: "00000000-0000-8000-8000-0000000000b2" })).toThrow(/YD08/);
  });
  test("the YD08 id lookup does not need the chora's :canonical-name; the ecosystem profile (YD07) does", () => {
    const dir = mkdtempSync(join(tmpdir(), "chora-noname-"));
    writeFileSync(join(dir, "x_chora.deed"), HDR + '(repo-deed :schema-version "1" :repo-uuid #uuid"00000000-0000-8000-8000-0000000000a1")\n');
    expect(choraRepoUuid(dir)).toBe("00000000-0000-8000-8000-0000000000a1");
    expect(rootChora(dir)).toEqual({ uuid: "00000000-0000-8000-8000-0000000000a1", name: null, clauses: [] });
    expect(() => rootChora(dir, { needName: true })).toThrow(/:canonical-name to check against \(YD07\)/);
  });
  test("--root without a directory is a usage error, not a skipped check", () => {
    const r = cli("--verb-descriptile", join(FIX_VD, "valid", "intent-basic", "INTENT.deed"), "--root");
    expect(r.code).toBe(2);
    expect(r.out).toContain("--root requires a DIR argument");
  });
  test("an empty --root is a usage error too", () => {
    const r = cli("--verb-descriptile", join(FIX_VD, "valid", "intent-basic", "INTENT.deed"), "--root", "");
    expect(r.code).toBe(2);
    expect(r.out).toContain("--root requires a DIR argument");
  });
  test("a Bust fact carries grades, not a value (8.5)", () => {
    const p = join(FIX_VD, "invalid", "bust-value", "BUST.deed");
    expect(() => checkVerbDescriptile(readFileSync(p, "utf8"), p)).toThrow(/no :value/);
  });
});

// A7 7.2, YD07: ECOSYSTEM.deed (clauses/ecosystem.abnf).
const FIX_ECO = join(FIX, "ecosystem");

describe("ecosystem fixtures", () => {
  test("--ecosystem-fixtures passes on the corpus", () => {
    const r = cli("--ecosystem-fixtures", FIX_ECO);
    expect(r.code).toBe(0);
    expect(r.out).toContain("ECOSYSTEM FIXTURES OK");
  });
  test("the descriptile header: :expires must not have passed (YD06), and :schema-version is three segments, major 1 (A7 Q5)", () => {
    const eco = join(FIX_ECO, "valid", "minimal", "ECOSYSTEM.deed");
    const vd = join(FIX_VD, "valid", "intent-basic", "INTENT.deed");
    const ecoText = readFileSync(eco, "utf8");
    const vdText = readFileSync(vd, "utf8");
    // An :expires of today has not passed; the day after it has.
    const exp = (s, d) => s.replace(/:affirmed-by agent/, `:affirmed-by agent :expires "${d}"`);
    expect(checkEcosystem(exp(ecoText, "2026-11-14"), eco, { today: "2026-11-14" }).warnings).toEqual([]);
    expect(() => checkEcosystem(exp(ecoText, "2026-11-14"), eco, { today: "2026-11-15" })).toThrow(/has passed .*\(YD06\)/);
    // A newer minor is read and warned; another major, or a non-version, is refused.
    const ver = (s, v) => s.replace(/:schema-version "1\.0\.0"/, `:schema-version "${v}"`);
    expect(checkEcosystem(ver(ecoText, "1.1.0"), eco, { today: FIXTURE_TODAY }).warnings).toEqual([expect.stringMatching(/newer minor .*\(A7 Q5\)/)]);
    expect(checkVerbDescriptile(ver(vdText, "1.2.0"), vd, { today: FIXTURE_TODAY }).warnings).toEqual([expect.stringMatching(/newer minor/)]);
    for (const v of ["2.0.0", "0.9.0", "1.0", "1.0.0-rc1", "01.0.0", "nonsense"]) {
      expect(() => checkEcosystem(ver(ecoText, v), eco, { today: FIXTURE_TODAY })).toThrow(/\(A7 Q5\)/);
      expect(() => checkVerbDescriptile(ver(vdText, v), vd, { today: FIXTURE_TODAY })).toThrow(/\(A7 Q5\)/);
    }
    // The command line prints the warning and passes.
    const dir = mkdtempSync(join(tmpdir(), "eco-minor-"));
    writeFileSync(join(dir, "ECOSYSTEM.deed"), ver(ecoText, "1.1.0"));
    const r = cli("--ecosystem", join(dir, "ECOSYSTEM.deed"));
    expect(r.code).toBe(0);
    expect(r.out).toMatch(/WARN .*newer minor/);
  });
  test("another descriptile is outside the profile", () => {
    const t = readFileSync(join(FIX_ECO, "valid", "minimal", "ECOSYSTEM.deed"), "utf8");
    expect(checkEcosystem(t, "STATE.deed")).toBeNull();
  });
  test("the closed relationship list has the 7 mapped terms, DESCRIPTILE-SPEC's 4, the 5 ruled 2026-11-14 and extension-of", () => {
    expect(ECOSYSTEM_RELATIONSHIPS.size).toBe(17);
    expect(ECOSYSTEM_RELATIONSHIPS.has("extension-of")).toBe(true);
    for (const t of ["standard-source", "minted-from", "registry", "parent", "downstream-consumer"]) expect(ECOSYSTEM_RELATIONSHIPS.has(t)).toBe(true);
    for (const t of ["sibling-standard", "data-dependency", "dispatch-target", "scanner-source", "mcp-host"]) expect(ECOSYSTEM_RELATIONSHIPS.has(t)).toBe(true);
  });
  test("each 2026-11-14 term is accepted, and a near miss of one is still refused", () => {
    const p = join(FIX_ECO, "valid", "operational-edges", "ECOSYSTEM.deed");
    const r = checkEcosystem(readFileSync(p, "utf8"), p, { today: FIXTURE_TODAY });
    expect(r.related.map((x) => x.relationship)).toEqual(["sibling-standard", "data-dependency", "dispatch-target", "scanner-source", "mcp-host"]);
    const q = join(FIX_ECO, "invalid", "relationship-near-miss", "ECOSYSTEM.deed");
    expect(() => checkEcosystem(readFileSync(q, "utf8"), q, { today: FIXTURE_TODAY })).toThrow(/:relationship must be one of/);
  });
  test("extension-of (ruled 2026-11-17) is accepted, and a near miss and an unknown term are still refused", () => {
    const p = join(FIX_ECO, "valid", "extension-of", "ECOSYSTEM.deed");
    const t = readFileSync(p, "utf8");
    const r = checkEcosystem(t, p, { today: FIXTURE_TODAY });
    expect(r.related.map((x) => x.relationship)).toEqual(["extension-of", "code-dependency"]);
    for (const c of ["relationship-extension-near-miss", "relationship-unknown"]) {
      const q = join(FIX_ECO, "invalid", c, "ECOSYSTEM.deed");
      expect(() => checkEcosystem(readFileSync(q, "utf8"), q, { today: FIXTURE_TODAY })).toThrow(/:relationship must be one of/);
    }
    // The same deed with any other spelling of the term is refused, and the message lists the new term.
    for (const bad of ["extends", "extension", "extension-for", "extensionof", "Extension-Of"]) {
      expect(() => checkEcosystem(t.replace(":relationship extension-of", `:relationship ${bad}`), p, { today: FIXTURE_TODAY })).toThrow(/:relationship must be one of .*extension-of/);
    }
    // The command line passes the valid case and fails the invalid one.
    expect(cli("--ecosystem", p).code).toBe(0);
    expect(cli("--ecosystem", join(FIX_ECO, "invalid", "relationship-extension-near-miss", "ECOSYSTEM.deed")).code).not.toBe(0);
  });
  test("the summary lists project and related entries", () => {
    const p = join(FIX_ECO, "valid", "template-model", "ECOSYSTEM.deed");
    const r = checkEcosystem(readFileSync(p, "utf8"), p);
    expect(r.project).toBe("example-game");
    expect(r.related.map((x) => x.relationship)).toEqual(["standard-source", "minted-from", "registry"]);
  });
  test("strict mode requires (related :uuid) (J12)", () => {
    const p = join(FIX_ECO, "invalid", "strict-no-uuid", "ECOSYSTEM.deed");
    const t = readFileSync(p, "utf8");
    expect(checkEcosystem(t, p).related.length).toBe(1);
    expect(() => checkEcosystem(t, p, { strict: true })).toThrow(EcosystemError);
  });
  test(":project must equal the chora deed's :canonical-name with --root (YD07)", () => {
    const r = cli("--ecosystem", "--root", join(FIX_ECO, "invalid", "project-not-chora"), join(FIX_ECO, "invalid", "project-not-chora", "ECOSYSTEM.deed"));
    expect(r.code).toBe(1);
    expect(r.out).toContain("YD07");
  });
  test("--root without a directory is a usage error", () => {
    const r = cli("--ecosystem", join(FIX_ECO, "valid", "minimal", "ECOSYSTEM.deed"), "--root");
    expect(r.code).toBe(2);
  });
});

// A7 7.2, J3, J15, YF03: STATE.deed (clauses/state.abnf).
const FIX_STATE = join(FIX, "state");

describe("state fixtures", () => {
  test("--state-fixtures passes on the corpus", () => {
    const r = cli("--state-fixtures", FIX_STATE);
    expect(r.code).toBe(0);
    expect(r.out).toContain("STATE FIXTURES OK");
  });
  test("the summary gives the phase, and a missing (maturity …) is unstated, never a default", () => {
    const full = join(FIX_STATE, "valid", "template-model", "STATE.deed");
    expect(checkState(readFileSync(full, "utf8"), full, { today: FIXTURE_TODAY })).toEqual({ phase: "active", maturity: "production", warnings: [] });
    const min = join(FIX_STATE, "valid", "minimal", "STATE.deed");
    expect(checkState(readFileSync(min, "utf8"), min, { today: FIXTURE_TODAY }).maturity).toBeNull();
  });
  test("the closed sets are the chora's, moved unchanged (J15)", () => {
    expect([...STATE_PHASES]).toEqual(["reserved", "incubating", "active", "dormant", "merged", "superseded", "archived", "extinct"]);
    expect([...MATURITY_LEVELS]).toEqual(["experimental", "alpha", "beta", "production", "lts"]);
  });
  test("the descriptile header applies: :expires must not have passed (YD06)", () => {
    const p = join(FIX_STATE, "valid", "minimal", "STATE.deed");
    const t = readFileSync(p, "utf8").replace(/:affirmed-by agent/, ':affirmed-by agent :expires "2026-11-14"');
    expect(checkState(t, p, { today: "2026-11-14" }).warnings).toEqual([]);
    expect(() => checkState(t, p, { today: "2026-11-15" })).toThrow(StateError);
  });
  test("YF03: a chora (status …) is warned with --root, and refused with --strict", () => {
    const dir = join(FIX_STATE, "valid", "status-in-chora-lax");
    const lax = cli("--state", "--root", dir, join(dir, "STATE.deed"));
    expect(lax.code).toBe(0);
    expect(lax.out).toMatch(/WARN .*still carries \(status …\).*\(J15, YF03\)/);
    const strict = cli("--state", "--root", dir, "--strict", join(dir, "STATE.deed"));
    expect(strict.code).toBe(1);
    expect(strict.out).toMatch(/refused in strict mode/);
    // Without the chora deed alongside, YF03 has nothing to read.
    expect(cli("--state", "--strict", join(dir, "STATE.deed")).code).toBe(0);
  });
  test("another descriptile is outside the profile, and STATE.deed is outside the ecosystem profile", () => {
    const p = join(FIX_STATE, "valid", "minimal", "STATE.deed");
    const t = readFileSync(p, "utf8");
    expect(checkState(t, "ECOSYSTEM.deed")).toBeNull();
    expect(checkEcosystem(t, "STATE.deed")).toBeNull();
  });
  test("--root without a directory is a usage error", () => {
    const r = cli("--state", join(FIX_STATE, "valid", "minimal", "STATE.deed"), "--root");
    expect(r.code).toBe(2);
  });
});

// The RSR scorecard (clauses/rsr-scorecard.abnf v0.2.0; owner ruling 2026-11-14,
// ratified the same day with :assessor and :assessed-at).
const FIX_RSR = join(FIX, "rsr-scorecard");

describe("rsr-scorecard profile", () => {
  test("--rsr-scorecard-fixtures passes on the corpus", () => {
    const r = cli("--rsr-scorecard-fixtures", FIX_RSR);
    expect(r.code).toBe(0);
    expect(r.out).toContain("RSR SCORECARD FIXTURES OK");
  });
  test("the summary carries the tier, the score and each criterion", () => {
    const p = join(FIX_RSR, "valid", "provisional_praxis.deed");
    const r = checkRsrScorecard(readFileSync(p, "utf8"), p);
    expect(r).toMatchObject({ repo: "example-game", assessor: "hypatia rsr_score 0.1.0", assessedAt: "2026-11-14T19:33:12Z", tier: "none", score: 70.59, provisional: true });
    expect(r.criteria.map((c) => c.verdict)).toEqual(["pass", "pass", "partial", "fail", "unverified", "na"]);
    expect(RSR_TIERS).toEqual(["none", "bronze", "silver", "gold", "rhodium"]);
    expect(RSR_VERDICTS).toEqual(["pass", "partial", "fail", "unverified", "na"]);
  });
  test("a deed with no scorecard is outside the profile", () => {
    const p = join(FIX, "valid", "rsr-template-repo_chora.deed");
    expect(checkRsrScorecard(readFileSync(p, "utf8"), p)).toBeNull();
  });
  test("the score is derived: one changed verdict refuses the recorded score", () => {
    const p = join(FIX_RSR, "valid", "provisional_praxis.deed");
    const t = readFileSync(p, "utf8").replace(":weight \"1.5\" :verdict fail", ":weight \"1.5\" :verdict pass");
    expect(() => checkRsrScorecard(t, p)).toThrow(/derived, not asserted/);
  });
  test(":assessor and :assessed-at are required, once each", () => {
    const p = join(FIX_RSR, "valid", "minimal_praxis.deed");
    const t = readFileSync(p, "utf8");
    expect(() => checkRsrScorecard(t.replace(/^ *:assessor .*\n/m, ""), p)).toThrow(/missing :assessor/);
    expect(() => checkRsrScorecard(t.replace(/^ *:assessed-at .*\n/m, ""), p)).toThrow(/missing :assessed-at/);
    expect(() => checkRsrScorecard(t.replace(/^( *):assessor (.*)$/m, "$1:assessor $2\n$1:assessor $2"), p)).toThrow(/repeats :assessor/);
    expect(() => checkRsrScorecard(t.replace(/:assessor "[^"]*"/, ':assessor ""'), p)).toThrow(/:assessor must not be empty/);
  });
  test(":assessed-at is one RFC 3339 UTC spelling naming a real day", () => {
    const p = join(FIX_RSR, "valid", "minimal_praxis.deed");
    const t = readFileSync(p, "utf8");
    const at = (v) => t.replace(/:assessed-at "[^"]*"/, `:assessed-at "${v}"`);
    expect(checkRsrScorecard(at("2028-02-29T23:59:59Z"), p).assessedAt).toBe("2028-02-29T23:59:59Z");
    for (const bad of ["2026-11-14", "2026-11-14T19:33:12", "2026-11-14 19:33:12Z", "2026-11-14T19:33:12+00:00",
      "2026-11-14T19:33:12.5Z", "2026-11-14t19:33:12z", "2026-11-14T24:00:00Z", "2026-11-14T19:33:60Z"]) {
      expect(() => checkRsrScorecard(at(bad), p)).toThrow(/RFC 3339 UTC timestamp/);
    }
    expect(() => checkRsrScorecard(at("2026-02-31T00:00:00Z"), p)).toThrow(/does not name a real day/);
    expect(() => checkRsrScorecard(t.replace(/:assessed-at "[^"]*"/, ":assessed-at now"), p)).toThrow(RsrScorecardError);
  });
  test("a scorecard never sits in the chora deed", () => {
    const p = join(FIX_RSR, "invalid", "in-chora_chora.deed");
    expect(() => checkRsrScorecard(readFileSync(p, "utf8"), p)).toThrow(RsrScorecardError);
  });
  test("--rsr-scorecard reports each file", () => {
    const ok = cli("--rsr-scorecard", join(FIX_RSR, "valid", "minimal_praxis.deed"));
    expect(ok.code).toBe(0);
    expect(ok.out).toMatch(/OK .*tier gold, score 100, 1 criteria/);
    const bad = cli("--rsr-scorecard", join(FIX_RSR, "invalid", "overclaim_praxis.deed"));
    expect(bad.code).toBe(1);
    expect(bad.out).toMatch(/FAIL .*:provisional must be #t/);
  });
});

// A7 7.2, J29 to J32, YF04: META.deed (clauses/meta.abnf).
const FIX_META = join(FIX, "meta");

describe("meta fixtures", () => {
  test("--meta-fixtures passes on the corpus", () => {
    const r = cli("--meta-fixtures", FIX_META);
    expect(r.code).toBe(0);
    expect(r.out).toContain("META FIXTURES OK");
  });
  test("the template model reads whole: its ADRs are referenced by path (J31)", () => {
    const p = join(FIX_META, "valid", "template-model", "META.deed");
    const r = checkMeta(readFileSync(p, "utf8"), p, { today: FIXTURE_TODAY });
    expect(r.adrs).toEqual([
      { id: "ADR-001", status: "accepted", ref: "docs/decisions/ADR-001.adoc" },
      { id: "ADR-002", status: "superseded", ref: "docs/decisions/ADR-002.adoc" },
    ]);
    expect(r.warnings).toEqual([]);
  });
  test("the closed sets are the mapping's", () => {
    expect([...META_PROJECT_TYPES]).toEqual(["library", "binary", "service", "website", "monorepo"]);
    expect([...ADR_STATUSES]).toEqual(["proposed", "accepted", "deprecated", "superseded", "rejected"]);
  });
  test("an inline ADR body is refused with the J31 reason, for each of :context, :decision and :consequences", () => {
    const p = join(FIX_META, "valid", "minimal", "META.deed");
    const t = readFileSync(p, "utf8");
    for (const k of ["context", "decision", "consequences"]) {
      const bad = t.replace(/\)\s*$/, ` (adr :id "ADR-001" :status accepted :date "2026-03-16" :ref "docs/a.adoc" :${k} "x"))\n`);
      expect(() => checkMeta(bad, p, { today: FIXTURE_TODAY })).toThrow(/referenced, never restated.*\(J31\)/);
    }
  });
  test("YF04: a chora (meta …) is warned with --root, and refused with --strict", () => {
    const dir = join(FIX_META, "valid", "meta-in-chora-lax");
    const lax = cli("--meta", "--root", dir, join(dir, "META.deed"));
    expect(lax.code).toBe(0);
    expect(lax.out).toMatch(/WARN .*still carries \(meta …\).*\(J30, YF04\)/);
    const strict = cli("--meta", "--root", dir, "--strict", join(dir, "META.deed"));
    expect(strict.code).toBe(1);
    expect(strict.out).toMatch(/refused in strict mode/);
  });
  test("the descriptile header applies: :expires must not have passed (YD06)", () => {
    const p = join(FIX_META, "valid", "minimal", "META.deed");
    const t = readFileSync(p, "utf8").replace(/:affirmed-by agent/, ':affirmed-by agent :expires "2026-11-14"');
    expect(checkMeta(t, p, { today: "2026-11-14" }).warnings).toEqual([]);
    expect(() => checkMeta(t, p, { today: "2026-11-15" })).toThrow(MetaError);
  });
  test("another descriptile is outside the profile", () => {
    const t = readFileSync(join(FIX_META, "valid", "minimal", "META.deed"), "utf8");
    expect(checkMeta(t, "STATE.deed")).toBeNull();
  });
  test("--root without a directory is a usage error", () => {
    expect(cli("--meta", join(FIX_META, "valid", "minimal", "META.deed"), "--root").code).toBe(2);
  });
});

// Names that are properties of Object.prototype are not members (#1594 review):
// each profile refuses them as unknown, and none crashes.
describe("prototype-named members are unknown, not crashes", () => {
  test("(constructor …) in META.deed and STATE.deed, and :constructor in an RSR criterion", () => {
    const meta = join(FIX_META, "valid", "minimal", "META.deed");
    const mt = readFileSync(meta, "utf8").replace(/\)\s*$/, ' (constructor :a "b") (toString :c "d"))\n');
    expect(() => checkMeta(mt, meta, { today: FIXTURE_TODAY })).toThrow(/has no clause \(constructor …\)/);
    const st = join(FIX, "state", "valid", "minimal", "STATE.deed");
    const stt = readFileSync(st, "utf8").replace(/\)\s*$/, ' (constructor :a "b"))\n');
    expect(() => checkState(stt, st, { today: FIXTURE_TODAY })).toThrow(/has no clause \(constructor …\)/);
    const rsr = join(FIX, "rsr-scorecard", "valid", "minimal_praxis.deed");
    const rt = readFileSync(rsr, "utf8").replace('(criterion :id "1.1.2"', '(criterion :constructor "x" :id "1.1.2"');
    expect(() => checkRsrScorecard(rt, rsr)).toThrow(/has no field :constructor/);
  });
});

// A7 7.2, 14.2, J19, J33, YD04, YD06, YF05: AGENTIC.deed (clauses/agentic.abnf).
const FIX_AG = join(FIX, "agentic");

describe("agentic fixtures", () => {
  test("--agentic-fixtures passes on the corpus", () => {
    const r = cli("--agentic-fixtures", FIX_AG);
    expect(r.code).toBe(0);
    expect(r.out).toContain("AGENTIC FIXTURES OK");
  });
  test("J19: an authorised, reported relaxation is recorded but not accepted, so affirmation stays required", () => {
    const p = join(FIX_AG, "valid", "relaxed-authorised-reported", "AGENTIC.deed");
    const r = checkAgentic(readFileSync(p, "utf8"), p, { today: FIXTURE_TODAY });
    expect(r.affirmationRequired).toBe(true);
    expect(r.warnings).toEqual([expect.stringMatching(/recorded but not accepted.*\(J19, J4\)/)]);
  });
  test("O-9: (repo-settings (exception …)) is read beside the J19 (settings …) clause and changes nothing in it", () => {
    const p = join(FIX_AG, "valid", "repo-settings-with-j19", "AGENTIC.deed");
    const r = checkAgentic(readFileSync(p, "utf8"), p, { today: FIXTURE_TODAY });
    expect(r.affirmationRequired).toBe(true);
    expect(r.warnings).toEqual([]);
  });
  test("O-9: an expired exception is warned, not refused (the applier honours it one more cycle)", () => {
    const p = join(FIX_AG, "valid", "repo-settings-exceptions", "AGENTIC.deed");
    const r = checkAgentic(readFileSync(p, "utf8"), p, { today: "2027-06-01" });
    expect(r.warnings).toEqual(expect.arrayContaining([expect.stringMatching(/"allow_merge_commit" expired on 2027-05-14/)]));
  });
  test("O-9: an exception never supplies a value, and every member is required", () => {
    const v = join(FIX_AG, "invalid", "repo-settings-value-supplied", "AGENTIC.deed");
    expect(() => checkAgentic(readFileSync(v, "utf8"), v, { today: FIXTURE_TODAY })).toThrow(/has no field :value/);
    const r = join(FIX_AG, "invalid", "repo-settings-missing-reason", "AGENTIC.deed");
    expect(() => checkAgentic(readFileSync(r, "utf8"), r, { today: FIXTURE_TODAY })).toThrow(/is missing :reason \(O-9\)/);
  });
  test("J19: the settings are exactly the three of 14.2", () => {
    expect([...J19_SETTINGS]).toEqual(["affirmation.required", "affirmation.may-change", "affirmation.report-to"]);
  });
  test("J19: a change never authorises itself — an entry adding its own actor is judged by the clause's :may-change", () => {
    const p = join(FIX_AG, "invalid", "relaxed-self-authorised", "AGENTIC.deed");
    expect(() => checkAgentic(readFileSync(p, "utf8"), p, { today: FIXTURE_TODAY })).toThrow(/:changed-by agent is not in :may-change \(owner\)/);
  });
  test("YD04: a model pin and a language list are each refused with their own reason", () => {
    const pin = join(FIX_AG, "invalid", "agentic-model-pin", "AGENTIC.deed");
    expect(() => checkAgentic(readFileSync(pin, "utf8"), pin, { today: FIXTURE_TODAY })).toThrow(/no model pin.*\(YD04\)/);
    const ban = join(FIX_AG, "invalid", "agentic-lang-ban", "AGENTIC.deed");
    expect(() => checkAgentic(readFileSync(ban, "utf8"), ban, { today: FIXTURE_TODAY })).toThrow(/no language list.*\(YD04, YL3\)/);
  });
  test("YF05: a chora (agentic …) is warned with --root, and refused with --strict", () => {
    const dir = join(FIX_AG, "valid", "agentic-in-chora-lax");
    const lax = cli("--agentic", "--root", dir, join(dir, "AGENTIC.deed"));
    expect(lax.code).toBe(0);
    expect(lax.out).toMatch(/WARN .*still carries \(agentic …\).*\(J33, YF05\)/);
    expect(cli("--agentic", "--root", dir, "--strict", join(dir, "AGENTIC.deed")).code).toBe(1);
  });
  test("another descriptile is outside the profile", () => {
    const t = readFileSync(join(FIX_AG, "valid", "minimal", "AGENTIC.deed"), "utf8");
    expect(checkAgentic(t, "META.deed")).toBeNull();
  });
  test("--root without a directory is a usage error", () => {
    expect(cli("--agentic", join(FIX_AG, "valid", "minimal", "AGENTIC.deed"), "--root").code).toBe(2);
  });
});

const FIX_NS = join(FIX, "neurosym");
describe("neurosym fixtures", () => {
  const read = (sub, c) => {
    const p = join(FIX_NS, sub, c, "NEUROSYM.deed");
    return [readFileSync(p, "utf8"), p];
  };
  test("--neurosym-fixtures passes on the corpus", () => {
    const r = cli("--neurosym-fixtures", FIX_NS);
    expect(r.code).toBe(0);
    expect(r.out).toContain("NEUROSYM FIXTURES OK");
  });
  test("the template model reads back its hypatia settings", () => {
    const r = checkNeurosym(...read("valid", "template-model"), { today: FIXTURE_TODAY });
    expect(r.scanEnabled).toBe(true);
    expect(r.scanDepth).toBe("standard");
    const off = checkNeurosym(...read("valid", "scan-off-quick"), { today: FIXTURE_TODAY });
    expect(off.scanEnabled).toBe(false);
    expect(off.scanDepth).toBe("quick");
  });
  test("scan depth is the closed set of the ruled mapping row", () => {
    expect([...SCAN_DEPTHS]).toEqual(["quick", "standard", "deep"]);
  });
  test("report format is Hypatia's closed set of four, as a string", () => {
    expect([...REPORT_FORMATS]).toEqual(["json", "text", "github", "sarif"]);
    const [text, p] = read("valid", "minimal");
    expect(text).toContain(':report-format "json"');
    for (const f of REPORT_FORMATS) {
      expect(checkNeurosym(text.replace(':report-format "json"', `:report-format "${f}"`), p, { today: FIXTURE_TODAY })).not.toBeNull();
    }
    expect(() => checkNeurosym(...read("invalid", "report-format-unknown"), { today: FIXTURE_TODAY })).toThrow(/must be one of json text github sarif, as a string/);
    expect(() => checkNeurosym(...read("invalid", "report-format-symbol"), { today: FIXTURE_TODAY })).toThrow(/:report-format\) must be a non-empty string/);
    expect(() => checkNeurosym(...read("invalid", "report-format-empty"), { today: FIXTURE_TODAY })).toThrow(/:report-format\) must be a non-empty string/);
  });
  test("YD05: (symbolic-rules) holds no rule definition", () => {
    expect(() => checkNeurosym(...read("invalid", "neurosym-rule-def-bad"), { today: FIXTURE_TODAY })).toThrow(/no rule definition.*\(YD05\)/);
  });
  test("J37: (neural-config) holds no member", () => {
    expect(() => checkNeurosym(...read("invalid", "neural-config-populated"), { today: FIXTURE_TODAY })).toThrow(NeurosymError);
  });
  test("J36: the A2ML @profile marker does not translate, as a clause or a field", () => {
    for (const c of ["profile-clause", "profile-field"]) {
      expect(() => checkNeurosym(...read("invalid", c), { today: FIXTURE_TODAY })).toThrow(/does not translate \(J36\)/);
    }
  });
  test(":rulesets selects A5 domains and never names a rule", () => {
    expect(() => checkNeurosym(...read("invalid", "rulesets-rule-id"), { today: FIXTURE_TODAY })).toThrow(/not an A5 rule domain/);
  });
  test("YF06: a chora (neurosym …) is warned with --root, and refused with --strict", () => {
    const dir = join(FIX_NS, "valid", "neurosym-in-chora-lax");
    const lax = cli("--neurosym", "--root", dir, join(dir, "NEUROSYM.deed"));
    expect(lax.code).toBe(0);
    expect(lax.out).toMatch(/WARN .*still carries \(neurosym …\).*\(J35, YF06\)/);
    expect(cli("--neurosym", "--root", dir, "--strict", join(dir, "NEUROSYM.deed")).code).toBe(1);
  });
  test("another descriptile is outside the profile", () => {
    expect(checkNeurosym(read("valid", "minimal")[0], "AGENTIC.deed")).toBeNull();
  });
});

const FIX_RP = join(FIX, "rsr-profile");
describe("rsr-profile clause (A7 J39)", () => {
  test("--rsr-profile-fixtures passes on the corpus", () => {
    const r = cli("--rsr-profile-fixtures", FIX_RP);
    expect(r.code).toBe(0);
    expect(r.out).toContain("RSR PROFILE FIXTURES OK");
  });
  test("--rsr-profile-keys prints the clause's one key set", () => {
    const r = cli("--rsr-profile-keys");
    expect(r.code).toBe(0);
    expect(r.out.trim().split("\n")).toEqual([...RSR_PROFILE_FIELDS.map((k) => ":" + k), "(notes)", "(layout)", "(partial)"]);
  });
  test("the canon's own clause conforms", () => {
    for (const p of ["standards_chora.deed"]) {
      const f = join(import.meta.dir, "..", "..", "..", p);
      expect(checkRsrProfile(readFileSync(f, "utf8"), f)).not.toBeNull();
    }
  });
  test("an unknown key refuses the clause, never skips it", () => {
    const p = join(FIX_RP, "invalid", "unknown-field_chora.deed");
    expect(() => checkRsrProfile(readFileSync(p, "utf8"), p)).toThrow(/has no field :description.*J39/);
  });
  test("a :role inside (notes …) is prose, not the profile's role", () => {
    const p = join(FIX_RP, "valid", "notes-role-prose_chora.deed");
    expect(checkRsrProfile(readFileSync(p, "utf8"), p).role).toBeNull();
  });
  test("a deed without the clause is outside the profile", () => {
    const p = join(FIX, "valid");
    const f = readdirSync(p).find((n) => n.endsWith("_chora.deed") && !readFileSync(join(p, n), "utf8").includes("(rsr-profile"));
    expect(checkRsrProfile(readFileSync(join(p, f), "utf8"), join(p, f))).toBeNull();
  });
  test("(layout …) returns its bindings in order", () => {
    const p = join(FIX_RP, "valid", "layout-binding_chora.deed");
    expect(checkRsrProfile(readFileSync(p, "utf8"), p).layout).toEqual([
      { gate: "abi.ipkg", at: ["src/interface/abi.ipkg"] },
      { gate: "src/interface/abi/|src/interface/Abi/", at: ["src/abi/"] },
    ]);
  });
  test("a profile without (layout …) has no bindings", () => {
    const p = join(FIX_RP, "valid", "minimal_chora.deed");
    expect(checkRsrProfile(readFileSync(p, "utf8"), p).layout).toEqual([]);
  });
  test("(partial …) returns its tiers, and a profile without one has none", () => {
    const p = join(FIX_RP, "valid", "partial-tier_chora.deed");
    expect(checkRsrProfile(readFileSync(p, "utf8"), p).partial).toEqual([
      { capability: "governance-tier", carries: ["MAINTAINERS.adoc"], why: "no audit has been held yet" },
    ]);
    const m = join(FIX_RP, "valid", "minimal_chora.deed");
    expect(checkRsrProfile(readFileSync(m, "utf8"), m).partial).toEqual([]);
  });
  test("a (tier …) without a reason, or with a blank one, is refused", () => {
    for (const [name, why] of [["partial-no-why", /missing :why/], ["partial-blank-why", /:why\)\)\) must be a non-blank string/]]) {
      const p = join(FIX_RP, "invalid", `${name}_chora.deed`);
      expect(() => checkRsrProfile(readFileSync(p, "utf8"), p)).toThrow(why);
    }
  });
  test("an :at path is concrete and inside the repo", () => {
    for (const [path, ok] of [["src/interface/abi.ipkg", true], ["proofs/", true], ["/abs", false], ["a/../b", false],
      ["./a", false], ["a//b", false], ["a/*.rs", false], ["a|b", false], ["a?", false], ["a[b]", false], ["", false], ["a\\b", false], ["a\nb", false]]) {
      expect(layoutPathFault(path) === null).toBe(ok);
    }
  });
  test("an unknown (module …) member refuses the clause (J39)", () => {
    const p = join(FIX_RP, "invalid", "layout-unknown-member_chora.deed");
    expect(() => checkRsrProfile(readFileSync(p, "utf8"), p)).toThrow(/has no field :why.*J39/);
  });
  test("errors are RsrProfileError", () => {
    const p = join(FIX_RP, "invalid", "profile-twice_chora.deed");
    expect(() => checkRsrProfile(readFileSync(p, "utf8"), p)).toThrow(RsrProfileError);
  });
});

// (language …) and (identity :thesis) in a chora (clauses/language.abnf; the
// CLADE mapping's [thesis] and [language] rows, owner rulings 2026-11-15 and 2026-11-19).
const FIX_CL = join(FIX, "chora-language");
describe("chora (language …) and :thesis", () => {
  test("--chora-language-fixtures passes on the corpus", () => {
    const r = cli("--chora-language-fixtures", FIX_CL);
    expect(r.code).toBe(0);
    expect(r.out).toContain("CHORA LANGUAGE FIXTURES OK");
  });
  test("--chora-language-keys prints the clause's one key set", () => {
    const r = cli("--chora-language-keys");
    expect(r.code).toBe(0);
    expect(r.out.trim().split("\n")).toEqual([":paradigm", ":compile-targets", ":headline-feature"]);
    expect(Object.keys(CHORA_LANGUAGE_SPEC)).toEqual(["paradigm", "compile-targets", "headline-feature"]);
  });
  test("the full fixture reads whole", () => {
    const p = join(FIX_CL, "valid", "full_chora.deed");
    expect(checkChoraLanguage(readFileSync(p, "utf8"), p)).toEqual({
      language: { paradigm: ["functional", "affine", "typed"], "compile-targets": ["typed-wasm", "wasm-gc"], "headline-feature": "affine-types" },
      thesis: "A language for affine things.",
    });
  });
  test("a deed with neither reads as null, and the clause outside a chora deed is refused", () => {
    const t = HDR + '(repo-deed :schema-version "1.0.0" :canonical-name "x" :repo-uuid #uuid"00000000-0000-8000-8000-000000000801" :beholding-chora #uuid"00000000-0000-8000-8000-0000000000e5" (identity :primary-forge github :owner "o"))\n';
    expect(checkChoraLanguage(t, "x_chora.deed")).toBeNull();
    const m = HDR + '(repo-deed :schema-version "1.0.0" :canonical-name "x" (language :headline-feature a))\n';
    expect(() => checkChoraLanguage(m, "0-AI-MANIFEST.deed")).toThrow(ChoraLanguageError);
  });
});

// (clade (placement …)) in a chora (CHORA-SPEC 11.2, owner ruling CA1, T57 to T60).
const FIX_CC = join(FIX, "chora-clade");
describe("chora (clade (placement …))", () => {
  const reg = readCladeRegistry(readFileSync(join(FIX_CC, "registry_praxis.deed"), "utf8"));
  const read = (sub, n, opts = {}) => {
    const p = join(FIX_CC, sub, n);
    return checkChoraClade(readFileSync(p, "utf8"), p, { registry: reg, ...opts });
  };
  test("--chora-clade-fixtures passes on the corpus", () => {
    const r = cli("--chora-clade-fixtures", FIX_CC);
    expect(r.code).toBe(0);
    expect(r.out).toContain("CHORA CLADE FIXTURES OK");
  });
  test("T57: placements equal to the registry's pass silently, also with a scheme left out", () => {
    expect(read("valid", "placements-ok_chora.deed").warnings).toEqual([]);
    expect(read("valid", "scheme-left-out-ok_chora.deed").warnings).toEqual([]);
  });
  test("T59: a placement set that differs from the registry's is reported, and the registry's is returned", () => {
    const r = read("valid", "registry-stale_chora.deed");
    expect(r.warnings).toHaveLength(1);
    expect(r.warnings[0]).toContain("the registry's is used");
    expect(r.placements.map((p) => `${p.category}:${p.primary ? "primary" : p.rank}`).sort()).toEqual(["db:1", "gv:primary"]);
  });
  test("a #u8 :repo-uuid finds the record by id when owner and name have moved", () => {
    expect(read("valid", "u8-moved-ok_chora.deed").warnings).toEqual([]);
  });
  test("a :membership single scheme refuses a ranked placement", () => {
    expect(() => read("invalid", "single-membership-ranked-bad_chora.deed")).toThrow(/membership single/);
  });
  test("U1b: a deed is matched to its record by an alias id or by :previous-uuid", () => {
    // A deed that still carries the reminted id is found, and warns (U1b, Q2; T34).
    const w = read("valid", "alias-id-warn_chora.deed").warnings;
    expect(w.length).toBe(1);
    expect(w[0]).toContain("former id of this repo, reminted under U1b");
    expect(read("valid", "previous-uuid-ok_chora.deed").warnings).toEqual([]);
    // T34: a :previous-uuid that is not one of the record's alias ids is refused.
    const pp = join(FIX_CC, "valid", "previous-uuid-ok_chora.deed");
    const notAlias = readFileSync(pp, "utf8").replace('previous-uuid #uuid"00000000-0000-8000-8000-000000000904"', 'previous-uuid #uuid"00000000-0000-8000-8000-000000000903"');
    expect(() => checkChoraClade(notAlias, pp, { registry: reg })).toThrow(/not a former id the registry keeps/);
    const p = join(FIX_CC, "valid", "alias-id-warn_chora.deed");
    const noAlias = { ...reg, repos: reg.repos.map((r) => ({ ...r, aliases: [] })) };
    expect(checkChoraClade(readFileSync(p, "utf8"), p, { registry: noAlias }).warnings[0]).toContain("holds no record");
  });
  test("U1b: the id checks run against a registry whether or not the deed has a (clade …) clause", () => {
    const strip = (t) => t.replace(/\n  \(clade [^\n]*\)\)/, ")");
    const p = join(FIX_CC, "valid", "alias-id-warn_chora.deed");
    const bare = strip(readFileSync(p, "utf8"));
    expect(bare).not.toContain("(clade");
    expect(checkChoraClade(bare, p)).toBeNull();
    const r = checkChoraClade(bare, p, { registry: reg });
    expect(r.form).toBe("none");
    expect(r.warnings[0]).toContain("former id of this repo, reminted under U1b");
    const pp = join(FIX_CC, "valid", "previous-uuid-ok_chora.deed");
    const ok = strip(readFileSync(pp, "utf8"));
    expect(ok).not.toContain("(clade");
    expect(checkChoraClade(ok, pp, { registry: reg })).toBeNull();
    const notAlias = ok.replace('previous-uuid #uuid"00000000-0000-8000-8000-000000000904"', 'previous-uuid #uuid"00000000-0000-8000-8000-000000000903"');
    expect(() => checkChoraClade(notAlias, pp, { registry: reg })).toThrow(/not a former id the registry keeps/);
  });
  test("U1b: the id checks run on the withdrawn flat form too", () => {
    const flat = (t) => t.replace("(clade (placement :scheme clade-12 :category rm :primary #t))", "(clade :primary rm)");
    const p = join(FIX_CC, "valid", "alias-id-warn_chora.deed");
    const f = flat(readFileSync(p, "utf8"));
    expect(f).toContain("(clade :primary rm)");
    const r = checkChoraClade(f, p, { registry: reg });
    expect(r.form).toBe("flat");
    expect(r.warnings.some((w) => w.includes("former id of this repo, reminted under U1b"))).toBe(true);
    expect(r.warnings.some((w) => w.includes("withdrawn flat form"))).toBe(true);
    const pp = join(FIX_CC, "valid", "previous-uuid-ok_chora.deed");
    const ok = flat(readFileSync(pp, "utf8"));
    expect(checkChoraClade(ok, pp, { registry: reg }).warnings.length).toBe(1);
    const notAlias = ok.replace('previous-uuid #uuid"00000000-0000-8000-8000-000000000904"', 'previous-uuid #uuid"00000000-0000-8000-8000-000000000903"');
    expect(() => checkChoraClade(notAlias, pp, { registry: reg })).toThrow(/not a former id the registry keeps/);
  });
  test("U1b: a :previous-uuid that is not an id is refused, not skipped (T34)", () => {
    const pp = join(FIX_CC, "valid", "previous-uuid-ok_chora.deed");
    const notId = readFileSync(pp, "utf8").replace('#uuid"00000000-0000-8000-8000-000000000904"', '"00000000-0000-8000-8000-000000000904"');
    expect(notId).toContain(':previous-uuid "');
    expect(() => checkChoraClade(notId, pp, { registry: reg })).toThrow(/:previous-uuid is not a version 8 id/);
  });
  test("T60: the flat form warns, and --strict refuses it", () => {
    expect(read("valid", "flat-form-warn_chora.deed").form).toBe("flat");
    expect(read("valid", "flat-form-warn_chora.deed").warnings[0]).toContain("withdrawn flat form");
    expect(() => read("valid", "flat-form-warn_chora.deed", { strict: true })).toThrow(ChoraCladeError);
  });
  test("T58: an unknown scheme or category is refused only against a registry", () => {
    const p = join(FIX_CC, "invalid", "unknown-scheme-bad_chora.deed");
    expect(() => checkChoraClade(readFileSync(p, "utf8"), p, { registry: reg })).toThrow(/does not declare/);
    expect(checkChoraClade(readFileSync(p, "utf8"), p).warnings).toEqual([]);
  });
  test("the estate's own chora deeds read in the placement shape", () => {
    for (const p of [join(HERE, "..", "..", "..", "standards_chora.deed"), join(FIX, "valid", "rsr-template-repo_chora.deed")]) {
      expect(checkChoraClade(readFileSync(p, "utf8"), p).form).toBe("placement");
    }
  });
});

describe("validate opts.lineLength (for deed_fmt)", () => {
  const H = ";; SPDX-License-Identifier: MPL-2.0\n";
  const long = `${H}(repo-deed :schema-version "1.0.0" :x "${"a".repeat(1200)}")\n`;
  test("the 998-octet rule applies by default", () => {
    expect(() => validate(long)).toThrow(/at most 998 octets/);
  });
  test("lineLength: false skips only that rule and returns the same AST shape", () => {
    const [head, items] = validate(long, null, { lineLength: false });
    expect(head).toBe("repo-deed");
    expect(items[1]).toEqual(["field", "x", ["string", "a".repeat(1200)]]);
  });
  test("lineLength: false still enforces every other rule", () => {
    expect(() => validate(`${H}(repo-deed\t:schema-version "1.0.0")\n`, null, { lineLength: false })).toThrow(/HTAB/);
    expect(() => validate(`${H}(repo-deed :x "a")\n`, null, { lineLength: false })).toThrow(/schema-version/);
  });
});

// The praxis deed's (tooling (set :paths (...) :check "shell"|"js")) clause
// (clauses/praxis.abnf). The gate is generic: it lints the shape and exposes the
// clause through --ast-json. The typed refusals (unknown :check, empty :paths,
// a set missing a member) are the grammar's, and are exercised by
// tools/deed-abnf-differential. A SEMANTIC check (stale path, wrong extension)
// is the engine's, not the gate's.
describe("praxis-deed (tooling …) clause", () => {
  const dir = mkdtempSync(join(tmpdir(), "deed-praxis-"));
  afterAll(() => rmSync(dir, { recursive: true, force: true }));
  const write = (name, body) => { const p = join(dir, name); writeFileSync(p, HDR + body); return p; };
  const VALID = `(praxis-deed
  :schema-version "1.0.0"
  :archetype "docs"
  (tooling
    (set :paths ("scripts/*.sh" "tests/**/*.sh") :check "shell")
    (set :paths ("tools/*.mjs") :check "js")))
`;
  test("a valid tooling clause lints and is exposed, lossless, by --ast-json", () => {
    const p = write("valid_praxis.deed", VALID);
    expect(cli(p).code).toBe(0);
    const r = cli("--ast-json", p);
    expect(r.code).toBe(0);
    const ast = JSON.parse(r.out);
    expect(ast.head).toBe("praxis-deed");
    const tooling = ast.items.find((i) => i[0] === "clause" && i[1] === "tooling");
    expect(tooling).toBeDefined();
    const sets = tooling[2].filter((s) => s[0] === "clause" && s[1] === "set");
    expect(sets.length).toBe(2);
    const field = (s, n) => s[2].find((f) => f[0] === "field" && f[1] === n);
    expect(field(sets[0], "check")[2]).toEqual(["string", "shell"]);
    expect(field(sets[0], "paths")[2][1].map((x) => x[1])).toEqual(["scripts/*.sh", "tests/**/*.sh"]);
    expect(field(sets[1], "check")[2]).toEqual(["string", "js"]);
  });
  test("a tooling clause with an unbalanced bracket fails closed", () => {
    const p = write("broken_praxis.deed", VALID.replace('"js")))', '"js")'));
    expect(cli(p).code).toBe(1);
    expect(cli("--ast-json", p).code).toBe(1);
  });
});
