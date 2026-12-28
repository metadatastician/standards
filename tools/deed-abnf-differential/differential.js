#!/usr/bin/env bun
// SPDX-License-Identifier: MPL-2.0
// hypatia: allow cicd_rules/javascript_detected -- conformance harness: apg-js is the ABNF engine; no AffineScript ABNF tooling exists yet
//
// Grammar-vs-gate differential for the DEED format.
//
//   bun differential.js [--cases N] [--generated N] [--seed S] [--edits E] [SEED.deed ...]
//
// deed.abnf is normative (D308); deed_lint.js is the gate that CI runs. This
// harness keeps them from drifting apart. It compiles deed.abnf (with the
// (egress …), (proof-scope …), (ci-gate …), (anchor …), (contractiles …), edict, verb-descriptile, ecosystem, state, meta, agentic, neurosym, rsr-scorecard and rsr-profile clause profiles and the shared rules of
// clauses/common.abnf) using apg-js, mutates every
// committed deed with a seeded generator, and asks both the grammar and the
// gate for a verdict on each variant:
//
//   * the gate accepts what the grammar rejects   → FAIL (the gate is lenient)
//   * the gate rejects what the grammar accepts   → FAIL, unless the gate's
//     reason is one of its validator-only rules (VALIDATOR_ONLY below), which
//     the grammar does not express
//
// Beside those edits it compares deeds generated from the grammar, every
// single-character insertion into one short deed, and a case flip of every
// letter of every %s literal. It prints how many of each it compared.
//
// Every valid fixture must also be accepted by both, every valid egress or anchor
// fixture's clause must parse as its clause rule, and every anchor fixture
// listed in ANCHOR_GRAMMAR_REJECTS must be refused by anchor.abnf itself, so the
// grammar stays an oracle and not a description. The run is deterministic for
// a given --seed, so a failure in CI reproduces locally with the same flags.
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import apg from "apg-js";
import { checkAgentic, checkEcosystem, checkNeurosym, checkRsrProfile, checkChoraLanguage, checkMeta, checkRsrScorecard, checkState, checkVerbDescriptile, choraRepoUuid, edictRuleIdsAt, FIXTURE_TODAY, LintError, rootChora, validate, verbOfDescriptile } from "../../1-formats/deed/tools/deed_lint.js";

const { apgApi, apgLib } = apg;
const ROOT = resolve(import.meta.dir, "../..");
const ABNF = join(ROOT, "1-formats/deed/spec/abnf");
const FIXTURES = join(ROOT, "1-formats/deed/tools/fixtures");

// The gate's checks that are semantic, not grammatical (deed_lint.js
// validate): the rules deed.abnf cannot say, or leaves to the validator. Each
// has a reason the gate gives, and at least one case that breaks that rule and
// no other: the grammar must accept the case and the gate must refuse it for
// that reason. A case is a committed fixture under fixtures/, or text built
// here, its id assembled at runtime, when scripts/check-uuid-v8.sh (which
// reads committed files by name) would flag it. The list is exhaustive for
// fixtures/invalid: one that the grammar accepts must be named here. The
// file-name rules, which need a name and not only a text, are checked with the
// names below.
const SPDX = ";; SPDX-License-Identifier: CC-BY-SA-4.0\n";
const withField = (f) => `${SPDX}(repo-deed :schema-version "1.0.0" ${f})\n`;
const V5_ID = `#uuid"b32d6be4-73ba-${5}73e-9d61-e57f43c75cd1"`;
const U5_ID = "#" + 'u5"github.com/o/x"';
const VALIDATOR_ONLY = [
  { rule: "schema-version-once", why: /form must carry exactly one :schema-version/,
    fixtures: ["invalid/inmissing-schema_chora.deed", "invalid/inschema-nested_chora.deed", "invalid/inschema-twice_chora.deed"] },
  { rule: "schema-version-string", why: /:schema-version must be a STRING value/, fixtures: ["invalid/inschema-symbol_chora.deed"] },
  { rule: "spdx-line-not-empty", why: /SPDX header line is empty/, fixtures: ["invalid/inheader-empty_chora.deed"] },
  { rule: "uuid8-colon", why: /uuid8 body .* has no ":"/s, fixtures: ["invalid/inu8-no-colon_chora.deed"] },
  { rule: "uuid8-domain", why: /uuid8 domain .* must be non-empty printable ASCII/s,
    fixtures: ["invalid/inu8-empty-domain_chora.deed", "invalid/inu8-space-domain_chora.deed"] },
  { rule: "boolean-word", why: /boolean meaning must use #t\/#f/, fixtures: ["invalid/intrue-literal_chora.deed"],
    texts: ["false", "yes", "no"].map((w) => withField(`:a ${w}`)) },
  { rule: "line-998", why: /a deed line is at most 998 octets/, fixtures: ["invalid/inline-999_chora.deed"] },
  { rule: "bang-placement", why: /'!' is allowed only directly after a rule's :id value in a contractile-deed/,
    fixtures: ["Bustfile.deed", "Dustfile.deed", "Mustfile.deed", "rules_praxis.deed", "top_chora.deed"].map((n) => `bang/invalid/${n}`) },
  { rule: "identity-no-u5", why: /identity field :\S+ carries a #u5 literal/, fixtures: ["invalid/inu5-identity_chora.deed"],
    texts: [withField(`:uuid ${U5_ID}`), withField(":a 1").trimEnd() + ` ; :uuid ${U5_ID}\n`] },
  { rule: "identity-v8", why: /identity field :\S+ carries a version \S id \(v5-identity\)/, fixtures: [],
    texts: [withField(`:uuid ${V5_ID}`), withField(":a 1").trimEnd() + ` ; :uuid ${V5_ID}\n`] },
];
const SEMANTIC = VALIDATOR_ONLY.map((r) => r.why);

function args(argv) {
  const opts = { cases: 4000, generated: 2000, seed: 20261104, edits: 3, seeds: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--cases") opts.cases = Number(argv[++i]);
    else if (a === "--generated") opts.generated = Number(argv[++i]);
    else if (a === "--seed") opts.seed = Number(argv[++i]);
    else if (a === "--edits") opts.edits = Number(argv[++i]);
    else opts.seeds.push(a);
  }
  return opts;
}

function compileGrammar() {
  // apg-js reads ASCII grammar text; non-ASCII occurs only in comments. The
  // RFC 5234 core rules the grammar uses are appended.
  const src =
    (readFileSync(join(ABNF, "deed.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/egress.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/proof-scope.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/ci-gate.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/common.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/anchor.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/contractiles.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/edict.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/verb-descriptile.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/ecosystem.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/state.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/meta.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/agentic.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/neurosym.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/rsr-profile.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/language.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/rsr-scorecard.abnf"), "utf8") + "\n" +
      readFileSync(join(ABNF, "clauses/praxis.abnf"), "utf8")).replace(/[^\x00-\x7f]/g, "?") +
    "\nSP = %x20\nDQUOTE = %x22\nALPHA = %x41-5A / %x61-7A\nDIGIT = %x30-39\n" +
    "VCHAR = %x21-7E\nCR = %x0D\nLF = %x0A\nCRLF = CR LF\n";
  const api = new apgApi(src);
  api.scan();
  if (!api.errors.length) api.parse();
  if (!api.errors.length) api.translate();
  if (!api.errors.length) api.attributes();
  if (api.errors.length) {
    console.error(api.errorsToAscii());
    process.exit(2);
  }
  return api.toObject();
}

// The grammar's UTF8-n rules are byte rules, so apg parses UTF-8 bytes.
function grammarAccepts(grammar, start, text) {
  return new apgLib.parser().parse(grammar, start, Array.from(Buffer.from(text, "utf8"))).success;
}

// True when the RSR scorecard profile accepts the text as a scorecard.
function checkRsrScorecardSafe(text, name) {
  try {
    return checkRsrScorecard(text, name) !== null;
  } catch (e) {
    if (!(e instanceof LintError)) throw e;
    return false;
  }
}

function gateVerdict(text) {
  try {
    validate(text);
    return { ok: true, why: "" };
  } catch (e) {
    return { ok: false, why: String(e.message || e) };
  }
}

// Sorted at every level, so a --seed picks the same documents on any
// filesystem and a CI failure reproduces locally.
function committedDeeds(dir, out = []) {
  for (const name of readdirSync(dir).sort()) {
    if (name === ".git" || name === "node_modules" || name === "target") continue;
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) {
      if (relative(ROOT, p).startsWith("1-formats/deed/tools/fixtures")) continue;
      committedDeeds(p, out);
    } else if (name.endsWith(".deed")) out.push(p);
  }
  return out;
}

// The text of the first top-level-or-nested (<name> …) clause. Strings and
// comments are skipped both while finding the clause and while balancing its
// parentheses: a comment may hold any text-char, a parenthesis included
// (`; disabled)`).
function clauseText(t, name) {
  const open = "(" + name;
  let depth = 0;
  let start = -1;
  for (let k = 0; k < t.length; k++) {
    const c = t[k];
    if (c === '"') {
      for (k++; k < t.length && t[k] !== '"'; k++) if (t[k] === "\\") k++;
    } else if (c === ";") {
      while (k < t.length && t[k] !== "\n") k++;
    } else if (c === "(") {
      if (start < 0 && t.startsWith(open, k) && /[\s);]/.test(t[k + open.length] ?? "")) start = k;
      if (start >= 0) depth++;
    } else if (c === ")" && start >= 0 && --depth === 0) {
      return t.slice(start, k + 1);
    }
  }
  return null;
}

// The source text of each top-level field of the form whose keyword is in
// `names`, from its ":" to the end of its value, comments between them kept.
// Strings and comments are skipped, so a ":project" inside a string or a
// comment, or inside a nested clause, is never taken for a field.
function topLevelFields(t, names) {
  const out = [];
  const skipString = (k) => { for (k++; k < t.length && t[k] !== '"'; k++) if (t[k] === "\\") k++; return k; };
  const skipComment = (k) => { while (k < t.length && t[k] !== "\n") k++; return k; };
  let depth = 0;
  for (let k = 0; k < t.length; k++) {
    const c = t[k];
    if (c === '"') k = skipString(k);
    else if (c === ";") k = skipComment(k);
    else if (c === "(") depth++;
    else if (c === ")") depth--;
    else if (c === ":" && depth === 1 && /[\s(]/.test(t[k - 1] ?? " ")) {
      const m = /^:([a-z][a-z0-9-]*)/.exec(t.slice(k));
      if (!m || !names.has(m[1])) continue;
      let v = k + m[0].length;
      // separators and comments before the value
      for (;;) {
        if (/\s/.test(t[v] ?? "")) v++;
        else if (t[v] === ";") v = skipComment(v) + 1;
        else break;
      }
      let end;
      if (t[v] === '"') end = skipString(v) + 1;
      else if (t[v] === "(") {
        let d = 0;
        for (end = v; end < t.length; end++) {
          if (t[end] === '"') end = skipString(end);
          else if (t[end] === ";") end = skipComment(end);
          else if (t[end] === "(") d++;
          else if (t[end] === ")" && --d === 0) { end++; break; }
        }
      } else {
        for (end = v; end < t.length && !/[\s);]/.test(t[end]); end++);
      }
      out.push(t.slice(k, end));
      k = end - 1;
    }
  }
  return out;
}

// Invalid anchor fixtures whose defect the grammar itself expresses. Each must
// be a valid deed whose (anchor …) clause anchor.abnf refuses. The others in
// fixtures/anchor/invalid/ break a SEMANTIC side condition of the profile
// (exactly-once, uniqueness, date and version shape, placement), which only
// deed_lint.js --anchor checks.
const ANCHOR_GRAMMAR_REJECTS = [
  "clade-in-anchor_chora.deed", "empty-authority_chora.deed", "empty-subclause_chora.deed",
  "id-in-anchor_chora.deed", "metadata-unknown_chora.deed",
  "parent-relation-string_chora.deed", "parent-string_chora.deed", "parents-stray_chora.deed",
  "purpose-empty_chora.deed", "purpose-symbols_chora.deed", "satellite-string_chora.deed",
  "schema-symbol_chora.deed", "sem-files-boolean_chora.deed", "status-in-anchor_chora.deed",
  "sub-nested-clause_chora.deed", "wrong-schema_chora.deed",
];

const opts = args(process.argv.slice(2));
const grammar = compileGrammar();
const failures = [];
const fail = (kind, detail) => failures.push({ kind, detail });

// 1. Fixtures: every valid fixture passes both; every valid egress or anchor
//    fixture's clause parses as its clause rule.
for (const [dir, clause] of [["valid", null], ["heads/valid", null], ["bang/valid", null], ["egress/valid", "egress"], ["proof-scope/valid", "proof-scope"], ["ci-gate/valid", "ci-gate"], ["anchor/valid", "anchor"], ["contractiles/valid", "contractiles"], ["rsr-scorecard/valid", "rsr-scorecard"], ["rsr-profile/valid", "rsr-profile"], ["chora-language/valid", "language"]]) {
  for (const name of readdirSync(join(FIXTURES, dir)).sort()) {
    const text = readFileSync(join(FIXTURES, dir, name), "utf8");
    if (!grammarAccepts(grammar, "deed", text)) fail("fixture rejected by deed.abnf", `${dir}/${name}`);
    const gate = gateVerdict(text);
    if (!gate.ok) fail("fixture rejected by deed_lint.js", `${dir}/${name}: ${gate.why}`);
    if (clause) {
      const e = clauseText(text, clause);
      // A deed without the clause is valid; a clause it has must parse.
      if (e !== null && !grammarAccepts(grammar, `${clause}-clause`, e)) fail(`${clause} fixture rejected by ${clause}.abnf`, `${dir}/${name}`);
      // Only a fixture named no-<clause>_… may lack the clause. Any other that
      // yields none means clauseText missed it, and the grammar check was
      // silently skipped.
      if (e === null && !name.startsWith(`no-${clause}`)) fail(`${clause} fixture has no extractable (${clause} …) clause`, `${dir}/${name}`);
    }
  }
}
// One reading. apg-js takes the first parse it finds, so it cannot see that a
// text has two. This counts every parse, over the opcodes apg-js compiled. A
// deed must have exactly one: with two, which lines are its header, or which
// separator a space belongs to, would depend on the parser.
{
  const ALT = 1, CAT = 2, REP = 3, RNM = 4, TRG = 5, TBS = 6;
  const parses = (start, text) => {
    const s = Buffer.from(text, "utf8");
    const memo = new Map();
    const add = (m, end, n) => m.set(end, (m.get(end) ?? 0) + n);
    // Where the opcode k of a rule can end when it starts at i, and in how many ways.
    const at = (ops, k, i) => {
      const o = ops[k];
      const out = new Map();
      if (o.type === ALT) for (const c of o.children) for (const [e, n] of at(ops, c, i)) add(out, e, n);
      else if (o.type === CAT || o.type === REP) {
        const seq = o.type === CAT;
        let ends = new Map([[i, 1]]);
        if (!seq && o.min === 0) add(out, i, 1);
        for (let t = 0; ends.size > 0 && t < (seq ? o.children.length : o.max); t++) {
          const next = new Map();
          for (const [e, n] of ends) for (const [f, m] of at(ops, seq ? o.children[t] : k + 1, e)) if (seq || f > e) add(next, f, n * m);
          ends = next;
          if (!seq && t + 1 >= o.min) for (const [e, n] of ends) add(out, e, n);
        }
        if (seq) return ends;
      } else if (o.type === RNM) {
        const key = o.index * (s.length + 1) + i;
        if (!memo.has(key)) memo.set(key, at(grammar.rules[o.index].opcodes, 0, i));
        return memo.get(key);
      } else if (o.type === TRG) { if (i < s.length && s[i] >= o.min && s[i] <= o.max) add(out, i + 1, 1); }
      else if (o.string.every((c, j) => s[i + j] === c || (o.type !== TBS && s[i + j] === c - 32 && c >= 97 && c <= 122))) add(out, i + o.string.length, 1);
      return out;
    };
    return at(grammar.rules.find((r) => r.name === start).opcodes, 0, 0).get(s.length) ?? 0;
  };
  const one = (start, text, name) => {
    const n = parses(start, text);
    if (n !== 1) fail(`deed.abnf reads a text in ${n} ways, not one`, `${name} as ${start}`);
  };
  for (const h of [";; SPDX-A\n", ";; SPDX-A\n;; SPDX-B\n", ";; SPDX-A\n;; SPDX-B\n; c\n\n;; SPDX-C\n"]) one("deed", `${h}(repo-deed :schema-version "1" :a '( ) (c :b (  x ) ) )\n`, JSON.stringify(h));
  for (const l of ["()", "( )", "(  )", "(\n)", "( ;c\n )", "( a )", "((  ) ( ))"]) one("list", l, JSON.stringify(l));
  for (const l of ["()", "( )", "(  )", '( "a" )']) { one("str-list", l, l); one("endpoints-field", `:endpoints ${l.replace("a", "a.example:443")}`, l); }
  for (const l of ["()", "( )", "( a  b )"]) one("symbol-list", l, l);
  for (const dir of ["valid", "heads/valid", "bang/valid"]) {
    for (const name of readdirSync(join(FIXTURES, dir)).sort()) one("deed", readFileSync(join(FIXTURES, dir, name), "utf8"), `${dir}/${name}`);
  }
}
for (const name of ANCHOR_GRAMMAR_REJECTS) {
  const text = readFileSync(join(FIXTURES, "anchor/invalid", name), "utf8");
  if (!grammarAccepts(grammar, "deed", text)) fail("anchor invalid fixture is not a valid deed", name);
  const e = clauseText(text, "anchor");
  if (e === null) fail("anchor invalid fixture has no (anchor …) clause", name);
  else if (grammarAccepts(grammar, "anchor-clause", e)) fail("anchor.abnf accepts a fixture it must refuse", name);
}
// Invalid proof-scope fixtures whose defect proof-scope.abnf itself expresses:
// a malformed corpus path, an empty or non-list :corpora, a non-string item or
// :reason, an unknown field and a nested clause. The others break a SEMANTIC
// side condition (each field once, no duplicate or nested path, :corpora
// present, placement), which only deed_lint.js --proof-scope checks.
const PROOF_SCOPE_GRAMMAR_REJECTS = [
  "absolute_chora.deed", "corpora-string_chora.deed", "corpora-symbol-item_chora.deed",
  "dot-segment_chora.deed", "dotdot_chora.deed", "double-slash_chora.deed", "empty-list_chora.deed",
  "hidden-dir_chora.deed", "nested-clause-inside_chora.deed", "no-trailing-slash_chora.deed",
  "reason-symbol_chora.deed", "unknown-field_chora.deed",
];
for (const name of PROOF_SCOPE_GRAMMAR_REJECTS) {
  const text = readFileSync(join(FIXTURES, "proof-scope/invalid", name), "utf8");
  if (!grammarAccepts(grammar, "deed", text)) fail("proof-scope invalid fixture is not a valid deed", name);
  const e = clauseText(text, "proof-scope");
  if (e === null) fail("proof-scope invalid fixture has no (proof-scope …) clause", name);
  else if (grammarAccepts(grammar, "proof-scope-clause", e)) fail("proof-scope.abnf accepts a fixture it must refuse", name);
}
// Invalid contractiles fixtures whose defect contractiles.abnf itself expresses:
// a member outside the four of A7 8.2 (a verdict included, YC05), a verb name
// that is not one of the six symbols, and an empty clause. The others break a
// SEMANTIC side condition (each verb once, each member once, the exact paths,
// placement, :contractiles_required), which only deed_lint.js --contractiles
// checks.
const CONTRACTILES_GRAMMAR_REJECTS = [
  "clause-field-bad_chora.deed", "empty-bad_chora.deed", "sub-clause-bad_chora.deed",
  "unknown-verb-bad_chora.deed", "verb-string-bad_chora.deed", "verdict-field-bad_chora.deed",
];
for (const name of CONTRACTILES_GRAMMAR_REJECTS) {
  const text = readFileSync(join(FIXTURES, "contractiles/invalid", name), "utf8");
  if (!grammarAccepts(grammar, "deed", text)) fail("contractiles invalid fixture is not a valid deed", name);
  const e = clauseText(text, "contractiles");
  if (e === null) fail("contractiles invalid fixture has no (contractiles …) clause", name);
  else if (grammarAccepts(grammar, "contractiles-clause", e)) fail("contractiles.abnf accepts a fixture it must refuse", name);
}
// Invalid RSR scorecard fixtures whose defect rsr-scorecard.abnf itself
// expresses: an unknown tier or verdict symbol, an integer where a decimal
// string goes, a field outside the clause, and an :assessed-at that is not an
// RFC 3339 UTC timestamp. The others break a SEMANTIC side condition
// (placement, :profile, counts, a real day in :assessed-at, the derived score
// and coverage, the provisional rules), which only deed_lint.js --rsr-scorecard
// checks; for them
// the grammar accepts the clause. Every invalid fixture is in one list or the other.
{
  const RSR_SCORECARD_GRAMMAR_REJECTS = [
    "assessed-at-malformed_praxis.deed", "score-integer_praxis.deed", "tier-unknown_praxis.deed", "unknown-field_praxis.deed",
    "verdict-unknown_praxis.deed",
  ];
  for (const name of readdirSync(join(FIXTURES, "rsr-scorecard/invalid")).sort()) {
    const text = readFileSync(join(FIXTURES, "rsr-scorecard/invalid", name), "utf8");
    if (!grammarAccepts(grammar, "deed", text)) fail("rsr-scorecard invalid fixture is not a valid deed", name);
    if (!gateVerdict(text).ok) fail("rsr-scorecard invalid fixture is refused by deed_lint.js itself", name);
    if (checkRsrScorecardSafe(text, name)) fail("deed_lint.js --rsr-scorecard accepts an invalid fixture", name);
    const e = clauseText(text, "rsr-scorecard");
    if (RSR_SCORECARD_GRAMMAR_REJECTS.includes(name)) {
      if (e === null || grammarAccepts(grammar, "rsr-scorecard-clause", e)) fail("rsr-scorecard.abnf accepts a fixture it must refuse", name);
    } else if (e !== null && !grammarAccepts(grammar, "rsr-scorecard-clause", e)) {
      fail("rsr-scorecard.abnf refuses a fixture listed as semantic only", name);
    }
  }
}
// (rsr-profile …) (A7 10, J39; clauses/rsr-profile.abnf). Invalid fixtures whose
// defect rsr-profile.abnf itself expresses: an unknown field or sub-clause, a
// value of the wrong kind, a non-prose (notes …), a (layout …) member other than
// (module :gate "…" :at ("…" …)), a (partial …) member other than
// (tier :capability "…" :carries ("…" …) :why "…"). The others break a SEMANTIC side condition
// (presence, once-only, placement, empty or repeated items, an :at path that
// is not a concrete repo-relative path),
// which only deed_lint.js --rsr-profile checks. Every invalid fixture is in
// one list or the other.
{
  const RSR_PROFILE_GRAMMAR_REJECTS = [
    "capabilities-symbols_chora.deed", "notes-clause_chora.deed", "notes-nonstring_chora.deed", "omitted-rationale-top_chora.deed",
    "policy-field_chora.deed", "role-symbol_chora.deed", "unknown-clause_chora.deed", "unknown-field_chora.deed",
    "layout-at-empty_chora.deed", "layout-at-string_chora.deed", "layout-empty_chora.deed", "layout-field_chora.deed",
    "layout-gate-symbol_chora.deed", "layout-in-notes_chora.deed", "layout-unknown-clause_chora.deed", "layout-unknown-member_chora.deed",
    "partial-empty_chora.deed", "partial-field_chora.deed", "partial-unknown-clause_chora.deed", "partial-unknown-member_chora.deed", "partial-carries-empty_chora.deed", "partial-carries-string_chora.deed", "partial-why-symbol_chora.deed",
  ];
  const RSR_PROFILE_SEMANTIC_ONLY = [
    "0-AI-MANIFEST.deed", "capabilities-duplicate_chora.deed", "capabilities-empty-no-preset_chora.deed", "capabilities-empty-string_chora.deed",
    "missing-version_chora.deed", "notes-duplicate_chora.deed",
    "no-capabilities-no-preset_chora.deed", "notes-twice_chora.deed", "preset-empty_chora.deed", "profile-nested_chora.deed",
    "profile-twice_chora.deed", "version-twice_chora.deed",
    "layout-at-absolute_chora.deed", "layout-at-alternation_chora.deed", "layout-at-dot_chora.deed", "layout-at-dotdot_chora.deed",
    "layout-at-duplicate_chora.deed", "layout-at-emptyseg_chora.deed", "layout-at-glob_chora.deed", "layout-gate-twice_chora.deed",
    "layout-no-at_chora.deed", "layout-no-gate_chora.deed", "layout-twice_chora.deed",
    "partial-twice_chora.deed", "partial-tier-twice_chora.deed", "partial-carries-duplicate_chora.deed", "partial-no-why_chora.deed", "partial-blank-why_chora.deed", "partial-no-carries_chora.deed", "partial-no-capability_chora.deed",
  ];
  const profileOk = (text, name) => {
    try {
      return checkRsrProfile(text, name) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  for (const name of readdirSync(join(FIXTURES, "rsr-profile/valid")).sort()) {
    if (!profileOk(readFileSync(join(FIXTURES, "rsr-profile/valid", name), "utf8"), name)) fail("rsr-profile valid fixture rejected by deed_lint.js --rsr-profile", name);
  }
  for (const name of readdirSync(join(FIXTURES, "rsr-profile/invalid")).sort()) {
    const text = readFileSync(join(FIXTURES, "rsr-profile/invalid", name), "utf8");
    if (!grammarAccepts(grammar, "deed", text)) fail("rsr-profile invalid fixture is not a valid deed", name);
    if (!gateVerdict(text).ok) fail("rsr-profile invalid fixture is refused by deed_lint.js itself", name);
    if (profileOk(text, name)) fail("deed_lint.js --rsr-profile accepts an invalid fixture", name);
    const e = clauseText(text, "rsr-profile");
    if (RSR_PROFILE_GRAMMAR_REJECTS.includes(name)) {
      if (e === null || grammarAccepts(grammar, "rsr-profile-clause", e)) fail("rsr-profile.abnf accepts a fixture it must refuse", name);
    } else if (RSR_PROFILE_SEMANTIC_ONLY.includes(name)) {
      if (e === null || !grammarAccepts(grammar, "rsr-profile-clause", e)) fail("rsr-profile.abnf refuses a fixture listed as semantic only", name);
    } else fail("rsr-profile invalid fixture is in neither list", name);
  }
}
// (language …) and (identity :thesis) in a chora (clauses/language.abnf; the
// CLADE mapping's [thesis] and [language] rows). Invalid fixtures whose defect
// language.abnf itself expresses: an unknown field, a clause inside, a value
// of the wrong kind, no member. The others break a SEMANTIC side condition
// (once-only, an empty or repeated list), or concern :thesis, which sits in
// (identity …) and is checked only by deed_lint.js --chora-language. Every
// invalid fixture is in one list or another.
{
  const LANGUAGE_GRAMMAR_REJECTS = [
    "empty-clause_chora.deed", "headline-string_chora.deed", "nested-clause_chora.deed", "paradigm-strings_chora.deed", "unknown-key_chora.deed",
  ];
  const LANGUAGE_SEMANTIC_ONLY = ["key-twice_chora.deed", "language-twice_chora.deed", "paradigm-empty_chora.deed", "targets-duplicate_chora.deed"];
  const THESIS_ONLY = ["thesis-empty_chora.deed", "thesis-symbol_chora.deed", "thesis-twice_chora.deed"];
  const languageOk = (text, name) => {
    try {
      return checkChoraLanguage(text, name) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  for (const name of readdirSync(join(FIXTURES, "chora-language/valid")).sort()) {
    if (!languageOk(readFileSync(join(FIXTURES, "chora-language/valid", name), "utf8"), name)) fail("chora-language valid fixture rejected by deed_lint.js --chora-language", name);
  }
  for (const name of readdirSync(join(FIXTURES, "chora-language/invalid")).sort()) {
    const text = readFileSync(join(FIXTURES, "chora-language/invalid", name), "utf8");
    if (!grammarAccepts(grammar, "deed", text)) fail("chora-language invalid fixture is not a valid deed", name);
    if (!gateVerdict(text).ok) fail("chora-language invalid fixture is refused by deed_lint.js itself", name);
    if (languageOk(text, name)) fail("deed_lint.js --chora-language accepts an invalid fixture", name);
    const e = clauseText(text, "language");
    if (LANGUAGE_GRAMMAR_REJECTS.includes(name)) {
      if (e === null || grammarAccepts(grammar, "language-clause", e)) fail("language.abnf accepts a fixture it must refuse", name);
    } else if (LANGUAGE_SEMANTIC_ONLY.includes(name)) {
      if (e === null || !grammarAccepts(grammar, "language-clause", e)) fail("language.abnf refuses a fixture listed as semantic only", name);
    } else if (!THESIS_ONLY.includes(name)) fail("chora-language invalid fixture is in no list", name);
  }
}
// And the converse: every invalid fixture NOT listed breaks only a semantic
// side condition, so the grammar accepts its clause. A fixture added to the
// corpus must be sorted into one list or the other.
for (const name of readdirSync(join(FIXTURES, "contractiles/invalid")).sort()) {
  if (CONTRACTILES_GRAMMAR_REJECTS.includes(name)) continue;
  const text = readFileSync(join(FIXTURES, "contractiles/invalid", name), "utf8");
  if (!grammarAccepts(grammar, "deed", text)) fail("contractiles invalid fixture is not a valid deed", name);
  const e = clauseText(text, "contractiles");
  if (e !== null && !grammarAccepts(grammar, "contractiles-clause", e)) fail("contractiles.abnf refuses a fixture listed as semantic only", name);
}

// Every rule only the gate enforces, held to its own cases (VALIDATOR_ONLY).
let validatorOnlyCases = 0;
for (const { rule, why, fixtures, texts = [] } of VALIDATOR_ONLY) {
  for (const [name, text] of [...fixtures.map((f) => [f, readFileSync(join(FIXTURES, f), "utf8")]), ...texts.map((t) => [JSON.stringify(t), t])]) {
    validatorOnlyCases++;
    if (!grammarAccepts(grammar, "deed", text)) fail(`${rule}: deed.abnf refuses a case that must break only this rule`, name);
    const gate = gateVerdict(text);
    if (gate.ok || !why.test(gate.why)) fail(`${rule}: deed_lint.js does not refuse a case for this rule`, `${name}: ${gate.ok ? "accepted" : gate.why}`);
  }
}
// The specification lists the same rules for a reader (its '[[validator-only]]'
// table). Each rule here has a row there that names its fixtures, and each row
// there is a rule here or one of the file-name rules.
{
  const spec = readFileSync(join(ROOT, "1-formats/deed/spec/DEED-GRAMMAR-SPEC.adoc"), "utf8");
  const table = spec.split("[[validator-only]]")[1]?.split("\n|===")[1] ?? "";
  const rows = new Map(table.split(/\n(?=\| `[a-z0-9-]+`\n)/).slice(1).map((r) => [/^\| `([a-z0-9-]+)`/.exec(r)[1], r]));
  const FILE_NAME_RULES = ["file-name", "head-matches-name", "estate-first"];
  for (const { rule, fixtures } of VALIDATOR_ONLY) {
    if (!rows.has(rule)) fail("a validator-only rule has no row in DEED-GRAMMAR-SPEC.adoc", rule);
    else for (const f of fixtures) if (!rows.get(rule).includes(f)) fail("a fixture is missing from its row in DEED-GRAMMAR-SPEC.adoc", `${rule}: ${f}`);
  }
  for (const r of FILE_NAME_RULES) if (!rows.has(r)) fail("a validator-only rule has no row in DEED-GRAMMAR-SPEC.adoc", r);
  for (const r of rows.keys()) if (!FILE_NAME_RULES.includes(r) && !VALIDATOR_ONLY.some((v) => v.rule === r)) fail("a row in DEED-GRAMMAR-SPEC.adoc is no rule of deed_lint.js", r);
}
for (const name of readdirSync(join(FIXTURES, "invalid")).sort()) {
  const listed = VALIDATOR_ONLY.some((r) => r.fixtures.includes(`invalid/${name}`));
  if (!listed && grammarAccepts(grammar, "deed", readFileSync(join(FIXTURES, "invalid", name), "utf8"))) {
    fail("an invalid fixture that deed.abnf accepts is not filed in VALIDATOR_ONLY", name);
  }
}

// Case flips, by literal. Every %s"…" literal of deed.abnf that holds a letter
// must appear in a host below, and each letter of the marked part («…») is
// flipped in turn. The grammar and the gate must both accept the host as
// written and both refuse every flip. A host is a deed, or a file name with
// the rule and the head it dispatches to. A new literal with no host fails.
let flips = 0;
{
  const flipAt = (s, k) => s.slice(0, k) + (s[k] === s[k].toLowerCase() ? s[k].toUpperCase() : s[k].toLowerCase()) + s.slice(k + 1);
  const abnf = readFileSync(join(ABNF, "deed.abnf"), "utf8").split("\n").map((l) => {
    let quoted = false;
    for (let k = 0; k < l.length; k++) {
      if (l[k] === '"') quoted = !quoted;
      else if (l[k] === ";" && !quoted) return l.slice(0, k);
    }
    return l;
  }).join("\n");
  const literals = new Set([...abnf.matchAll(/%s"([^"]*)"/g)].map((m) => m[1]).filter((s) => /[A-Za-z]/.test(s)));
  const id = '#uuid"«abcdefab-abcd-8abc-»«a»«bcd-abcdefabcdef»"';
  const heads = ["estate-deed", "repo-deed", "estate-atlas-deed", "praxis-deed", "contractile-deed", "descriptile-deed"];
  const texts = [
    `;; «SPDX-»A\n(repo-deed :schema-version "1.0.0")\n`,
    ...heads.map((h) => `;; SPDX-A\n(«${h}» :schema-version "1.0.0")\n`),
    withField(":a «#t»"), withField(":a «#f»"), withField(':a "\\«n»"'), withField(':a "\\«t»"'),
    withField(':a «#u5»"x"'), withField(':a «#u8»"d:x"'), withField(':a «#uuid»"abcdefab-abcd-8abc-abcd-abcdefabcdef"'),
    withField(`:a ${id}`), withField(':a #uuid"abcdefab-abcd-8abc-«b»bcd-abcdefabcdef"'),
  ];
  const names = [
    ["estate_chora.deed", "estate-file", "estate-deed"], ["ATLAS.deed", "atlas-file", "estate-atlas-deed"],
    ["0-AI-MANIFEST.deed", "manifest-file", "repo-deed"],
    ...["Intent", "Must", "Trust", "Adjust", "Dust", "Bust"].map((v) => [`${v}file.deed`, "contractile-file", "contractile-deed"]),
    ...["META", "STATE", "ECOSYSTEM", "AGENTIC", "NEUROSYM", "PLAYBOOK", "CLADE", "INTENT", "MUST", "TRUST", "ADJUST", "DUST", "BUST"]
      .map((n) => [`${n}.deed`, "descriptile-file", "descriptile-deed"]),
    // apg-js repeats possessively, so it cannot accept a legal <stem> name
    // (see the J14 names below): for these two only the gate is asked.
    ["0_praxis.deed", null, "praxis-deed"], ["0_chora.deed", null, "repo-deed"],
  ];
  const covered = [...texts.flatMap((t) => [...t.matchAll(/«([^»]*)»/g)].map((m) => m[1])), ...names.map(([n]) => n)];
  for (const l of literals) if (!covered.some((c) => c.includes(l))) fail("a %s literal of deed.abnf has no case-flip host", l);
  for (const host of texts) {
    const text = host.replace(/[«»]/g, "");
    if (!grammarAccepts(grammar, "deed", text) || !gateVerdict(text).ok) fail("a case-flip host is not a deed", text);
    let k = 0, marked = false;
    for (const c of host) {
      if (c === "«" || c === "»") { marked = c === "«"; continue; }
      if (marked && /[A-Za-z]/.test(c)) {
        const t = flipAt(text, k);
        flips++;
        if (grammarAccepts(grammar, "deed", t)) fail("deed.abnf accepts a case flip", JSON.stringify(t));
        if (gateVerdict(t).ok) fail("deed_lint.js accepts a case flip", JSON.stringify(t));
      }
      k += c.length;
    }
  }
  for (const [name, rule, head] of names) {
    const text = `;; SPDX-A\n(${head} :schema-version "1.0.0")\n`;
    const gate = (n) => { try { validate(text, n); return true; } catch { return false; } };
    if (!gate(name) || (rule && !grammarAccepts(grammar, rule, name))) fail("a case-flip file name does not dispatch", name);
    for (let k = 0; k < name.length; k++) {
      if (!/[A-Za-z]/.test(name[k])) continue;
      const n = flipAt(name, k);
      flips++;
      if (rule && grammarAccepts(grammar, rule, n)) fail("deed.abnf accepts a case flip of a file name", n);
      if (gate(n)) fail("deed_lint.js accepts a case flip of a file name", n);
    }
  }
}

// J17's bang (deed.abnf v1.5.0). Each invalid bang fixture is either refused
// by the grammar itself (a second bang, "!" glued to a value or to a word) or
// accepted by it and refused only by the gate's SEMANTIC placement check. Both
// lists are exhaustive, so a new fixture must be filed in one.
{
  const grammarRejects = ["Adjustfile.deed", "Intentfile.deed", "Trustfile.deed"];
  const semanticOnly = ["Bustfile.deed", "Dustfile.deed", "Mustfile.deed", "rules_praxis.deed", "top_chora.deed"];
  for (const name of readdirSync(join(FIXTURES, "bang/invalid")).sort()) {
    const text = readFileSync(join(FIXTURES, "bang/invalid", name), "utf8");
    const g = grammarAccepts(grammar, "deed", text);
    if (grammarRejects.includes(name)) {
      if (g) fail("deed.abnf accepts a bang fixture it must refuse", name);
    } else if (semanticOnly.includes(name)) {
      if (!g) fail("deed.abnf refuses a bang fixture listed as semantic only", name);
    } else fail("bang invalid fixture is in neither list", name);
    if (gateVerdict(text).ok) fail("deed_lint.js accepts an invalid bang fixture", name);
  }
}

// The edict form (A7 8.1, clauses/edict.abnf). Its fixtures are one case per
// directory, because an edict's file name is fixed by its verb. Every valid
// case is a valid deed for both, and each of its (rule …) clauses parses as
// edict-rule (and its (envelope …) as bust-envelope). Each invalid case is
// filed in one of two exhaustive lists: the grammar refuses its first rule,
// or the grammar accepts it and only deed_lint.js --edict refuses it.
const edictCases = (sub) => readdirSync(join(FIXTURES, "edict", sub)).sort().map((c) => {
  const dir = join(FIXTURES, "edict", sub, c);
  const name = readdirSync(dir).find((n) => n.endsWith(".deed"));
  return { c, file: join(dir, name), text: readFileSync(join(dir, name), "utf8") };
});
const allClauses = (t, name) => {
  const out = [];
  let rest = t;
  for (let e = clauseText(rest, name); e !== null; e = clauseText(rest, name)) {
    out.push(e);
    rest = rest.slice(rest.indexOf(e) + e.length);
  }
  return out;
};
for (const { c, text } of edictCases("valid")) {
  if (!grammarAccepts(grammar, "deed", text)) fail("edict valid fixture rejected by deed.abnf", c);
  const gate = gateVerdict(text);
  if (!gate.ok) fail("edict valid fixture rejected by deed_lint.js", `${c}: ${gate.why}`);
  for (const r of allClauses(text, "rule")) if (!grammarAccepts(grammar, "edict-rule", r)) fail("edict.abnf refuses a valid rule", `${c}: ${r.slice(0, 60)}`);
  for (const r of allClauses(text, "envelope")) if (!grammarAccepts(grammar, "bust-envelope", r)) fail("edict.abnf refuses a valid envelope", c);
}
{
  // A Bust envelope with no member: bust-envelope needs 1*envelope-member.
  const envelopeRejects = ["envelope-empty"];
  const grammarRejects = ["always-with-field", "clade-selector", "rule-extra-field", "two-selectors", "unknown-selector"];
  const semanticOnly = ["beholding-chora", "duplicate-id", "empty-text", "envelope-not-bust", "id-space", "intend-bang",
    "missing-requires", "missing-text", "no-comparator", "requires-other-verb", "selector-bang",
    "two-comparators", "unknown-clause", "verb-filename-mismatch", "witness-other"];
  for (const { c, text } of edictCases("invalid")) {
    const rule = clauseText(text, "rule");
    if (envelopeRejects.includes(c)) {
      const env = clauseText(text, "envelope");
      if (env === null || grammarAccepts(grammar, "bust-envelope", env)) fail("edict.abnf accepts an envelope it must refuse", c);
    } else if (grammarRejects.includes(c)) {
      if (rule === null || grammarAccepts(grammar, "edict-rule", rule)) fail("edict.abnf accepts a rule it must refuse", c);
    } else if (semanticOnly.includes(c)) {
      if (rule !== null && !grammarAccepts(grammar, "edict-rule", rule)) fail("edict.abnf refuses a rule listed as semantic only", c);
    } else fail("edict invalid fixture is in neither list", c);
  }
}

// The six verb descriptiles (A7 7.3, 8.5, clauses/verb-descriptile.abnf). One
// case per directory, as the edict form: DIR/{valid,invalid}/<case>/<VERB>.deed,
// with the verb's <Verb>file.deed beside it when the case checks YD02. Every
// valid case is a valid deed for both, passes the profile, and each (fact …)
// parses as verb-fact. Each invalid case is filed in one of two exhaustive
// lists: the grammar refuses its first fact, or the grammar accepts it (or it
// has no fact) and only deed_lint.js --verb-descriptile refuses it.
{
  const cases = (sub) => readdirSync(join(FIXTURES, "verb-descriptile", sub)).sort().map((c) => {
    const dir = join(FIXTURES, "verb-descriptile", sub, c);
    const name = readdirSync(dir).find((n) => verbOfDescriptile(n) !== null);
    const edict = readdirSync(dir).find((n) => /file\.deed$/.test(n));
    return { c, dir, file: join(dir, name), text: readFileSync(join(dir, name), "utf8"), edict: edict ? join(dir, edict) : null };
  });
  const profile = ({ dir, file, text, edict }) => {
    try {
      const repoUuid = choraRepoUuid(dir);
      const ruleIds = edict ? edictRuleIdsAt(edict, repoUuid) : undefined;
      return checkVerbDescriptile(text, file, { ruleIds, repoUuid, today: FIXTURE_TODAY }) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  for (const k of cases("valid")) {
    if (!grammarAccepts(grammar, "deed", k.text)) fail("verb descriptile valid fixture rejected by deed.abnf", k.c);
    if (!profile(k)) fail("verb descriptile valid fixture rejected by deed_lint.js --verb-descriptile", k.c);
    for (const f of allClauses(k.text, "fact")) if (!grammarAccepts(grammar, "verb-fact", f)) fail("verb-descriptile.abnf refuses a valid fact", `${k.c}: ${f.slice(0, 60)}`);
  }
  const grammarRejects = ["bust-grade-letter", "bust-grade-zero", "evidence-numeric", "evidence-unknown", "fact-clause-member", "fact-extra-field"];
  const semanticOnly = ["affirmed-by-string", "affirmed-impossible", "beholding-chora", "bust-missing-residual", "bust-value",
    "duplicate-witness", "edict-other-chora", "expired", "expires-before-affirmed", "inherent-outside-bust", "missing-affirmed", "missing-affirmed-by",
    "missing-evidence", "missing-value", "missing-witnesses", "of-chora-mismatch", "of-chora-u8-mismatch", "repo-uuid-twice", "rule-in-descriptile", "schema-major", "schema-not-version", "source-absolute",
    "unknown-clause", "witness-space", "witness-too-long", "witness-unknown"];
  for (const k of cases("invalid")) {
    if (!gateVerdict(k.text).ok) fail("verb descriptile invalid fixture is not a valid deed (YD01)", k.c);
    if (profile(k)) fail("deed_lint.js --verb-descriptile accepts an invalid fixture", k.c);
    const fact = clauseText(k.text, "fact");
    if (grammarRejects.includes(k.c)) {
      if (fact === null || grammarAccepts(grammar, "verb-fact", fact)) fail("verb-descriptile.abnf accepts a fact it must refuse", k.c);
    } else if (semanticOnly.includes(k.c)) {
      if (fact !== null && !grammarAccepts(grammar, "verb-fact", fact)) fail("verb-descriptile.abnf refuses a fact listed as semantic only", k.c);
    } else fail("verb descriptile invalid fixture is in neither list", k.c);
  }
}

// ECOSYSTEM.deed (A7 7.2, clauses/ecosystem.abnf). One case per directory:
// DIR/{valid,invalid}/<case>/ECOSYSTEM.deed, with an optional chora deed (YD07,
// YD08) and STRICT marker (J12) beside it. Every valid case is a valid deed for
// both, passes the profile, and each (related …) parses as eco-related and
// each ecosystem field as ecosystem-field. Each invalid case is filed in one of
// three exhaustive lists: the grammar refuses its first (related …), the
// grammar refuses one of its ecosystem fields, or only the profile refuses it.
{
  const ECO_FIELDS = new Set(["project", "ecosystem", "position-type", "purpose", "not", "pipeline-position", "chain", "pipeline-notes", "coordination"]);
  const fieldsOf = (t) => topLevelFields(t, ECO_FIELDS);
  const cases = (sub) => readdirSync(join(FIXTURES, "ecosystem", sub)).sort().map((c) => {
    const dir = join(FIXTURES, "ecosystem", sub, c);
    return { c, dir, file: join(dir, "ECOSYSTEM.deed"), text: readFileSync(join(dir, "ECOSYSTEM.deed"), "utf8") };
  });
  const profile = ({ dir, file, text }) => {
    try {
      const ch = rootChora(dir, { needName: true });
      const strict = readdirSync(dir).includes("STRICT");
      return checkEcosystem(text, file, { repoUuid: ch && ch.uuid, choraName: ch && ch.name, strict, today: FIXTURE_TODAY }) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  for (const k of cases("valid")) {
    if (!grammarAccepts(grammar, "deed", k.text)) fail("ecosystem valid fixture rejected by deed.abnf", k.c);
    if (!profile(k)) fail("ecosystem valid fixture rejected by deed_lint.js --ecosystem", k.c);
    for (const r of allClauses(k.text, "related")) if (!grammarAccepts(grammar, "eco-related", r)) fail("ecosystem.abnf refuses a valid (related …)", `${k.c}: ${r.slice(0, 60)}`);
    for (const f of fieldsOf(k.text)) if (!grammarAccepts(grammar, "ecosystem-field", f)) fail("ecosystem.abnf refuses a valid field", `${k.c}: ${f.slice(0, 60)}`);
  }
  const relatedRejects = ["related-clause-member", "related-extra-field", "relationship-extension-near-miss", "relationship-near-miss", "relationship-string", "relationship-unknown"];
  const fieldRejects = ["coordination-string", "not-not-list"];
  const semanticOnly = ["beholding-chora", "chora-no-name", "empty-purpose", "expired", "missing-affirmed", "missing-project", "missing-purpose",
    "of-chora-mismatch", "project-mismatch", "project-not-chora", "related-duplicate", "related-missing-notes",
    "rule-in-descriptile", "strict-no-uuid", "unknown-clause", "unknown-field"];
  for (const k of cases("invalid")) {
    if (!gateVerdict(k.text).ok) fail("ecosystem invalid fixture is not a valid deed (YD01)", k.c);
    if (profile(k)) fail("deed_lint.js --ecosystem accepts an invalid fixture", k.c);
    const r = clauseText(k.text, "related");
    if (relatedRejects.includes(k.c)) {
      if (r === null || grammarAccepts(grammar, "eco-related", r)) fail("ecosystem.abnf accepts a (related …) it must refuse", k.c);
    } else if (fieldRejects.includes(k.c)) {
      if (fieldsOf(k.text).every((f) => grammarAccepts(grammar, "ecosystem-field", f))) fail("ecosystem.abnf accepts every field of a case it must refuse", k.c);
    } else if (semanticOnly.includes(k.c)) {
      if (r !== null && !grammarAccepts(grammar, "eco-related", r)) fail("ecosystem.abnf refuses a (related …) listed as semantic only", k.c);
      for (const f of fieldsOf(k.text)) if (!grammarAccepts(grammar, "ecosystem-field", f)) fail("ecosystem.abnf refuses a field listed as semantic only", `${k.c}: ${f.slice(0, 60)}`);
    } else fail("ecosystem invalid fixture is in neither list", k.c);
  }
}

// STATE.deed (A7 7.2, J3, J15, YF03; clauses/state.abnf). One case per
// directory: DIR/{valid,invalid}/<case>/STATE.deed, with an optional chora deed
// (YD08, YF03) and STRICT marker beside it. Every valid case is a valid deed
// for both, passes the profile, and its (status …) parses as state-status and
// its (maturity …) as state-maturity. Each invalid case is filed in one of
// three exhaustive lists: the grammar refuses its first (status …), the
// grammar refuses its first (maturity …), or only the profile refuses it.
{
  const cases = (sub) => readdirSync(join(FIXTURES, "state", sub)).sort().map((c) => {
    const dir = join(FIXTURES, "state", sub, c);
    return { c, dir, file: join(dir, "STATE.deed"), text: readFileSync(join(dir, "STATE.deed"), "utf8") };
  });
  const profile = ({ dir, file, text }) => {
    try {
      const ch = rootChora(dir);
      const strict = readdirSync(dir).includes("STRICT");
      return checkState(text, file, { repoUuid: ch && ch.uuid, choraClauses: ch && ch.clauses, strict, today: FIXTURE_TODAY }) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  for (const k of cases("valid")) {
    if (!grammarAccepts(grammar, "deed", k.text)) fail("state valid fixture rejected by deed.abnf", k.c);
    if (!profile(k)) fail("state valid fixture rejected by deed_lint.js --state", k.c);
    for (const r of allClauses(k.text, "status")) if (!grammarAccepts(grammar, "state-status", r)) fail("state.abnf refuses a valid (status …)", `${k.c}: ${r.slice(0, 60)}`);
    for (const r of allClauses(k.text, "maturity")) if (!grammarAccepts(grammar, "state-maturity", r)) fail("state.abnf refuses a valid (maturity …)", `${k.c}: ${r.slice(0, 60)}`);
  }
  const statusRejects = ["aliases-not-list", "ended-not-date", "entry-phase-unknown", "entry-unknown-field", "history-field",
    "phase-string", "phase-unknown", "present-string", "since-not-date", "status-unknown-field"];
  const maturityRejects = ["level-string", "level-unknown", "maturity-unknown-field"];
  const semanticOnly = ["beholding-chora", "clause-constructor", "entry-missing-since", "expired", "history-twice", "maturity-in-chora-strict", "maturity-twice",
    "missing-affirmed", "missing-level", "missing-phase", "missing-status", "of-chora-mismatch", "phase-twice", "rule-in-descriptile",
    "since-impossible", "state-clause", "status-in-chora-strict", "status-twice", "unknown-clause", "unknown-field"];
  for (const k of cases("invalid")) {
    if (!gateVerdict(k.text).ok) fail("state invalid fixture is not a valid deed (YD01)", k.c);
    if (profile(k)) fail("deed_lint.js --state accepts an invalid fixture", k.c);
    const st = clauseText(k.text, "status");
    const mt = clauseText(k.text, "maturity");
    if (statusRejects.includes(k.c)) {
      if (st === null || grammarAccepts(grammar, "state-status", st)) fail("state.abnf accepts a (status …) it must refuse", k.c);
    } else if (maturityRejects.includes(k.c)) {
      if (mt === null || grammarAccepts(grammar, "state-maturity", mt)) fail("state.abnf accepts a (maturity …) it must refuse", k.c);
    } else if (semanticOnly.includes(k.c)) {
      for (const r of allClauses(k.text, "status")) if (!grammarAccepts(grammar, "state-status", r)) fail("state.abnf refuses a (status …) listed as semantic only", k.c);
      for (const r of allClauses(k.text, "maturity")) if (!grammarAccepts(grammar, "state-maturity", r)) fail("state.abnf refuses a (maturity …) listed as semantic only", k.c);
    } else fail("state invalid fixture is in neither list", k.c);
  }
}

// META.deed (A7 7.2, J29 to J32, YF04; clauses/meta.abnf). One case per
// directory, as STATE.deed. Every valid case is a valid deed for both, passes
// the profile, and each top-level META field parses as meta-field and each
// clause as its rule. Each invalid case is filed in one of two exhaustive
// lists: the grammar refuses one of its fields or clauses (and the map says
// which rule), or only the profile refuses it.
{
  const META_FIELDS = new Set(["version", "last-updated", "type", "languages", "license", "author", "design-rationale",
    "scoping-first", "execution-order", "axis-1", "axis-2", "axis-3", "corrective-first", "adaptive-second",
    "adaptive-focus", "perfective-third", "perfective-source", "build-tool", "container-runtime", "ci-platform", "package-manager", "inspiration"]);
  const CLAUSE_RULES = { "development-practices": "meta-practices", scoping: "meta-scoping", "axis-3": "meta-axis-3", adr: "meta-adr", ssg: "ssg-clause" };
  const fieldsOf = (t) => topLevelFields(t, META_FIELDS);
  const clausesOf = (t) => Object.entries(CLAUSE_RULES).flatMap(([n, rule]) => allClauses(t, n).map((c) => [rule, c]));
  const cases = (sub) => readdirSync(join(FIXTURES, "meta", sub)).sort().map((c) => {
    const dir = join(FIXTURES, "meta", sub, c);
    return { c, dir, file: join(dir, "META.deed"), text: readFileSync(join(dir, "META.deed"), "utf8") };
  });
  const profile = ({ dir, file, text }) => {
    try {
      const ch = rootChora(dir);
      const strict = readdirSync(dir).includes("STRICT");
      return checkMeta(text, file, { repoUuid: ch && ch.uuid, choraClauses: ch && ch.clauses, strict, today: FIXTURE_TODAY }) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  const grammarOk = (t) => fieldsOf(t).every((f) => grammarAccepts(grammar, "meta-field", f)) && clausesOf(t).every(([r, c]) => grammarAccepts(grammar, r, c));
  for (const k of cases("valid")) {
    if (!grammarAccepts(grammar, "deed", k.text)) fail("meta valid fixture rejected by deed.abnf", k.c);
    if (!profile(k)) fail("meta valid fixture rejected by deed_lint.js --meta", k.c);
    for (const f of fieldsOf(k.text)) if (!grammarAccepts(grammar, "meta-field", f)) fail("meta.abnf refuses a valid field", `${k.c}: ${f.slice(0, 60)}`);
    for (const [r, c] of clausesOf(k.text)) if (!grammarAccepts(grammar, r, c)) fail(`meta.abnf refuses a valid clause as ${r}`, `${k.c}: ${c.slice(0, 60)}`);
  }
  const grammarRejects = ["adr-date-not-date", "adr-inline-decision", "adr-status-unknown", "inspiration-empty", "inspiration-symbols", "languages-strings", "last-updated-not-date",
    "license-string", "practices-empty", "practices-tool-string", "practices-unknown", "scoping-empty", "scoping-first-string", "scoping-unknown", "ssg-trigger-string",
    "ssg-unknown", "tool-at-top", "type-string", "type-unknown"];
  const semanticOnly = ["adr-date-impossible", "adr-duplicate-id", "adr-missing-ref", "adr-ref-absolute", "adr-ref-dotdot", "adr-twice-status", "inspiration-duplicate", "inspiration-empty-string",
    "beholding-chora", "clause-constructor", "empty-author", "meta-clause", "meta-in-chora-strict", "missing-affirmed", "of-chora-mismatch",
    "practices-twice", "rule-in-descriptile", "ssg-twice", "unknown-clause", "unknown-field", "version-twice"];
  for (const k of cases("invalid")) {
    if (!gateVerdict(k.text).ok) fail("meta invalid fixture is not a valid deed (YD01)", k.c);
    if (profile(k)) fail("deed_lint.js --meta accepts an invalid fixture", k.c);
    if (grammarRejects.includes(k.c)) {
      if (grammarOk(k.text)) fail("meta.abnf accepts every field and clause of a case it must refuse", k.c);
    } else if (semanticOnly.includes(k.c)) {
      if (!grammarOk(k.text)) fail("meta.abnf refuses a field or clause of a case listed as semantic only", k.c);
    } else fail("meta invalid fixture is in neither list", k.c);
  }
}

// AGENTIC.deed (A7 7.2, 14.2, J19, J33, YD04, YD06, YF05; clauses/agentic.abnf).
// Laid out as META.deed: each top-level AGENTIC field parses as agentic-field
// and each clause as its rule; every invalid case is a grammar refusal or
// semantic only.
{
  const AG_FIELDS = new Set(["version", "last-updated", "tools", "project-specific"]);
  const CLAUSE_RULES = { patterns: "ag-patterns", permissions: "ag-permissions", integrity: "ag-integrity",
    methodology: "ag-methodology", hooks: "ag-hooks", settings: "ag-settings", "repo-settings": "ag-repo-settings" };
  const fieldsOf = (t) => topLevelFields(t, AG_FIELDS);
  const clausesOf = (t) => Object.entries(CLAUSE_RULES).flatMap(([n, rule]) => allClauses(t, n).map((c) => [rule, c]));
  const cases = (sub) => readdirSync(join(FIXTURES, "agentic", sub)).sort().map((c) => {
    const dir = join(FIXTURES, "agentic", sub, c);
    return { c, dir, file: join(dir, "AGENTIC.deed"), text: readFileSync(join(dir, "AGENTIC.deed"), "utf8") };
  });
  const profile = ({ dir, file, text }) => {
    try {
      const ch = rootChora(dir);
      const strict = readdirSync(dir).includes("STRICT");
      return checkAgentic(text, file, { repoUuid: ch && ch.uuid, choraClauses: ch && ch.clauses, strict, today: FIXTURE_TODAY }) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  const grammarOk = (t) => fieldsOf(t).every((f) => grammarAccepts(grammar, "agentic-field", f)) && clausesOf(t).every(([r, c]) => grammarAccepts(grammar, r, c));
  for (const k of cases("valid")) {
    if (!grammarAccepts(grammar, "deed", k.text)) fail("agentic valid fixture rejected by deed.abnf", k.c);
    if (!profile(k)) fail("agentic valid fixture rejected by deed_lint.js --agentic", k.c);
    for (const f of fieldsOf(k.text)) if (!grammarAccepts(grammar, "agentic-field", f)) fail("agentic.abnf refuses a valid field", `${k.c}: ${f.slice(0, 60)}`);
    for (const [r, c] of clausesOf(k.text)) if (!grammarAccepts(grammar, r, c)) fail(`agentic.abnf refuses a valid clause as ${r}`, `${k.c}: ${c.slice(0, 60)}`);
  }
  const grammarRejects = ["hooks-empty", "integrity-unknown", "patterns-unknown", "permissions-string", "relaxation-setting-unknown",
    "settings-no-affirmation", "tools-strings",
    "repo-settings-empty", "repo-settings-stray-field", "repo-settings-value-supplied"];
  const semanticOnly = ["agentic-clause", "agentic-in-chora-strict", "agentic-lang-ban", "agentic-model-pin", "beholding-chora",
    "clause-constructor", "methodology-both", "methodology-dir-absolute", "missing-affirmed", "of-chora-mismatch", "patterns-twice",
    "relaxation-missing-receipt", "relaxed-policy-change-unauthorised", "relaxed-policy-value", "relaxed-self-authorised",
    "relaxed-seq-duplicate", "relaxed-seq-gap", "relaxed-seq-not-one", "relaxed-unauthorised", "relaxed-unreported",
    "rule-in-descriptile", "settings-twice", "unknown-clause", "unknown-field", "version-twice",
    "repo-settings-bad-key", "repo-settings-duplicate-key", "repo-settings-expires-before-affirmed",
    "repo-settings-missing-expires", "repo-settings-missing-reason", "repo-settings-twice"];
  for (const k of cases("invalid")) {
    if (!gateVerdict(k.text).ok) fail("agentic invalid fixture is not a valid deed (YD01)", k.c);
    if (profile(k)) fail("deed_lint.js --agentic accepts an invalid fixture", k.c);
    if (grammarRejects.includes(k.c)) {
      if (grammarOk(k.text)) fail("agentic.abnf accepts every field and clause of a case it must refuse", k.c);
    } else if (semanticOnly.includes(k.c)) {
      if (!grammarOk(k.text)) fail("agentic.abnf refuses a field or clause of a case listed as semantic only", k.c);
    } else fail("agentic invalid fixture is in neither list", k.c);
  }
}

// NEUROSYM.deed (A7 7.2, J35 to J37, YD05, YF06; clauses/neurosym.abnf). Laid
// out as AGENTIC.deed: each top-level NEUROSYM field parses as neurosym-field
// and each clause as its rule; every invalid case is a grammar refusal or
// semantic only.
{
  const NS_FIELDS = new Set(["version", "last-updated", "rulesets"]);
  const CLAUSE_RULES = { hypatia: "ns-hypatia", "neural-config": "ns-neural", "symbolic-rules": "ns-symbolic" };
  const fieldsOf = (t) => topLevelFields(t, NS_FIELDS);
  const clausesOf = (t) => Object.entries(CLAUSE_RULES).flatMap(([n, rule]) => allClauses(t, n).map((c) => [rule, c]));
  const cases = (sub) => readdirSync(join(FIXTURES, "neurosym", sub)).sort().map((c) => {
    const dir = join(FIXTURES, "neurosym", sub, c);
    return { c, dir, file: join(dir, "NEUROSYM.deed"), text: readFileSync(join(dir, "NEUROSYM.deed"), "utf8") };
  });
  const profile = ({ dir, file, text }) => {
    try {
      const ch = rootChora(dir);
      const strict = readdirSync(dir).includes("STRICT");
      return checkNeurosym(text, file, { repoUuid: ch && ch.uuid, choraClauses: ch && ch.clauses, strict, today: FIXTURE_TODAY }) !== null;
    } catch (e) {
      if (!(e instanceof LintError)) throw e;
      return false;
    }
  };
  const grammarOk = (t) => fieldsOf(t).every((f) => grammarAccepts(grammar, "neurosym-field", f)) && clausesOf(t).every(([r, c]) => grammarAccepts(grammar, r, c));
  for (const k of cases("valid")) {
    if (!grammarAccepts(grammar, "deed", k.text)) fail("neurosym valid fixture rejected by deed.abnf", k.c);
    if (!profile(k)) fail("neurosym valid fixture rejected by deed_lint.js --neurosym", k.c);
    for (const f of fieldsOf(k.text)) if (!grammarAccepts(grammar, "neurosym-field", f)) fail("neurosym.abnf refuses a valid field", `${k.c}: ${f.slice(0, 60)}`);
    for (const [r, c] of clausesOf(k.text)) if (!grammarAccepts(grammar, r, c)) fail(`neurosym.abnf refuses a valid clause as ${r}`, `${k.c}: ${c.slice(0, 60)}`);
  }
  const grammarRejects = ["hypatia-unknown-member", "last-updated-bad", "neural-config-populated", "neurosym-rule-def-bad",
    "report-format-empty", "report-format-symbol", "report-format-unknown", "rulesets-empty", "rulesets-symbols", "scan-depth-string",
    "scan-depth-unknown", "scan-enabled-string"];
  const semanticOnly = ["beholding-chora", "clause-constructor", "hypatia-config-name", "hypatia-missing-member", "hypatia-twice",
    "missing-affirmed", "missing-hypatia", "neural-config-twice", "neurosym-clause", "neurosym-in-chora-strict", "of-chora-mismatch",
    "profile-clause", "profile-field", "rule-in-descriptile", "rulesets-duplicate", "rulesets-rule-id",
    "unknown-clause", "unknown-field", "version-twice"];
  for (const k of cases("invalid")) {
    if (!gateVerdict(k.text).ok) fail("neurosym invalid fixture is not a valid deed (YD01)", k.c);
    if (profile(k)) fail("deed_lint.js --neurosym accepts an invalid fixture", k.c);
    if (grammarRejects.includes(k.c)) {
      if (grammarOk(k.text)) fail("neurosym.abnf accepts every field and clause of a case it must refuse", k.c);
    } else if (semanticOnly.includes(k.c)) {
      if (!grammarOk(k.text)) fail("neurosym.abnf refuses a field or clause of a case listed as semantic only", k.c);
    } else fail("neurosym invalid fixture is in neither list", k.c);
  }
}

// A version 5 parent id (A1 rule V8) is refused by anchor.abnf itself. Built at
// run time, not committed: the repo carries no version 5 UUID literal
// (scripts/check-uuid-v8.sh --strict).
{
  const v5 = `(anchor :schema "hyperpolymath.anchor/1" :authority "a" (parents (parent :uuid #uuid"00000000-0000-${"5"}000-8000-0000000000b1")))`;
  const v8 = v5.replace("-5000-", "-8000-");
  if (grammarAccepts(grammar, "anchor-clause", v5)) fail("anchor.abnf accepts a version 5 parent id", v5);
  if (!grammarAccepts(grammar, "anchor-clause", v8)) fail("anchor.abnf refuses a version 8 parent id", v8);
  // ABNF quoted strings are case-insensitive: an uppercase variant nibble must
  // still be refused, as deed_lint refuses it.
  const upper = v8.replace("-8000-0000000000b1", "-A000-0000000000b1");
  if (grammarAccepts(grammar, "anchor-clause", upper)) fail("anchor.abnf accepts an uppercase variant nibble", upper);
  const lower = v8.replace("-8000-0000000000b1", "-a000-0000000000b1");
  if (!grammarAccepts(grammar, "anchor-clause", lower)) fail("anchor.abnf refuses a lowercase variant nibble", lower);
}

// The shared rules of common.abnf (A7 7.1, M3). No clause uses date-string or
// affirm-member yet, so they are held to their own accept and refuse lists
// here. The calendar check (2026-02-31) is SEMANTIC and belongs to the linter.
{
  const cases = [
    ["date-string", '"2026-11-13"', true], ["date-string", '"2026-12-31"', true],
    ["date-string", '"2026-02-31"', true], ["date-string", '"2026-13-01"', false],
    ["date-string", '"2026-00-10"', false], ["date-string", '"2026-11-32"', false],
    ["date-string", '"2026-11-00"', false], ["date-string", '"2026-1-13"', false],
    ["date-string", "2026-11-13", false], ["date-string", '"2026-11-13T00:00"', false],
    ["affirm-member", ':affirmed "2026-11-13"', true], ["affirm-member", ':expires "2027-11-13"', true],
    ["affirm-member", ":affirmed-by owner", true], ["affirm-member", ":affirmed-by agent", true],
    ["affirm-member", ":affirmed-by deed-lint", true], ["affirm-member", ":affirmed-by owner-review", true],
    ["affirm-member", ":affirmed-by agent-check", true], ["affirm-member", ':affirmed-by "owner"', false],
    ["affirm-member", ":affirmed #t", false], ["affirm-member", ":AFFIRMED \"2026-11-13\"", false],
    ["str-list1", "()", false], ["str-list1", '( "a" "b" )', true], ["str-list", "()", true],
  ];
  for (const [rule, text, want] of cases) {
    if (grammarAccepts(grammar, rule, text) !== want) fail(`common.abnf ${want ? "refuses" : "accepts"} ${rule}`, text);
  }
}

// The J14 file names (deed.abnf v1.4.0). The gate dispatches on the file name
// before parsing, so deed-filename is held to the same names as
// checkFilenameDispatch, case variants included. The heads/ fixtures must be
// deeds by deed.abnf, and the gate must accept heads/valid and refuse
// heads/invalid under their own names. Legal <stem>_chora.deed and _praxis.deed are
// not probed here: apg-js repeats possessively, so `stem` (which admits "_"
// and ".") swallows the suffix; RFC 5234 ABNF backtracks and accepts them.
{
  const names = [
    ["Mustfile.deed", true], ["Bustfile.deed", true], ["Intentfile.deed", true], ["STATE.deed", true],
    ["CLADE.deed", true], ["MUST.deed", true], ["ANCHOR.deed", false], ["mustfile.deed", false],
    ["MUSTFILE.deed", false], ["Meta.deed", false], ["State.deed", false], ["anchor.deed", false],
    ["Clade.deed", false], ["Statefile.deed", false], ["ATLAS.deed", true],
    // Stem refusals are probed: a name with no legal split is refused under
    // backtracking and possessive matching alike, so apg-js agrees here.
    ["_praxis.deed", false], ["a+b_praxis.deed", false], ["my tool_praxis.deed", false], ["_chora.deed", false],
  ];
  for (const [name, want] of names) {
    if (grammarAccepts(grammar, "deed-filename", name) !== want) fail(want ? "deed.abnf refuses a file name it must accept" : "deed.abnf accepts a file name it must refuse", name);
  }
  for (const dir of ["heads/valid", "heads/invalid"]) {
    for (const name of readdirSync(join(FIXTURES, dir)).sort()) {
      const text = readFileSync(join(FIXTURES, dir, name), "utf8");
      let gate = true;
      try { validate(text, name); } catch { gate = false; }
      if (gate !== (dir === "heads/valid")) fail(`gate ${gate ? "accepts" : "refuses"} a heads fixture under its own name`, `${dir}/${name}`);
      if (!grammarAccepts(grammar, "deed", text)) fail("heads fixture is not a deed by deed.abnf", `${dir}/${name}`);
    }
  }
}

// 2. Mutation differential over the committed deeds and the valid fixtures
//    (or the given seeds).
const validFixtures = ["valid", "heads/valid", "bang/valid", "egress/valid", "proof-scope/valid", "ci-gate/valid", "anchor/valid", "contractiles/valid", "rsr-scorecard/valid"].flatMap((dir) =>
  readdirSync(join(FIXTURES, dir)).sort().map((name) => join(FIXTURES, dir, name)),
);
const edictValid = readdirSync(join(FIXTURES, "edict/valid")).sort().flatMap((c) =>
  readdirSync(join(FIXTURES, "edict/valid", c)).filter((n) => n.endsWith(".deed")).map((n) => join(FIXTURES, "edict/valid", c, n)));
const seedFiles = opts.seeds.length ? opts.seeds : [...committedDeeds(ROOT), ...validFixtures, ...edictValid];
const texts = seedFiles.map((f) => readFileSync(f, "utf8"));
let state = opts.seed >>> 0;
const rnd = (k) => {
  state = (Math.imul(state, 1103515245) + 12345) & 0x7fffffff;
  return state % k;
};
// Edits aimed at the grammar's boundaries: separators and line-ends,
// comments, quoting, brackets, # forms, control and non-ASCII characters.
const ALPHABET = [" ", "  ", "\n", "\r", "\r\n", "\t", ";", ";c\n", "'", '"', "(", ")", ":", "#", "#t", "#u8", "#u5", "#uuid", "-4", "-8", "-A", "-B",
  "x", "Z", "7", "-", "_", ".", "\\", "\\n", "\\r", "\x7f", "\x01", "é", "©", "\u0085", "", "", ""];
const variants = [...texts];
// Directed probes. ABNF quoted strings are case-insensitive (RFC 5234 2.3),
// so a letter in #uuid that must be lowercase needs %s. Random edits rarely
// land on the variant nibble, so probe it directly.
for (const v of "AB") {
  variants.push(`;; SPDX-License-Identifier: CC-BY-SA-4.0\n(repo-deed :schema-version "1.0.0" :repo-uuid #uuid"b32d6be4-73ba-873e-${v}d61-e57f43c75cd1")\n`);
}
for (let k = 0; k < opts.cases; k++) {
  let t = texts[rnd(texts.length)];
  const edits = 1 + rnd(opts.edits);
  for (let e = 0; e < edits; e++) {
    const at = rnd(t.length + 1);
    const del = rnd(3) === 0 ? rnd(3) : 0;
    t = t.slice(0, at) + ALPHABET[rnd(ALPHABET.length)] + t.slice(at + del);
  }
  variants.push(t);
}

// The praxis deed profile (clauses/praxis.abnf): the (tooling ...) clause and its typed refusals.
// SEMANTIC checks (stale path, wrong extension, :schema-version once) are not the grammar's.
{
  const p = (body) => `(praxis-deed :schema-version "1.0.0" ${body})`;
  const set = (paths, check) => `(set :paths (${paths}) :check ${check})`;
  const accepts = {
    "tooling, one shell set": p(`(tooling ${set('"scripts/*.sh"', '"shell"')})`),
    "tooling, shell and js sets, a ** glob": p(`(tooling ${set('"scripts/*.sh" "tests/**/*.sh"', '"shell"')} ${set('"tools/*.mjs"', '"js"')})`),
    "tooling beside workspaces": p(`(workspaces (workspace :path "crates/x" :archetype "tool")) (tooling ${set('"a.sh"', '"shell"')})`),
    "empty tooling clause": p("(tooling)"),
  };
  const refuses = {
    "unknown :check value": p(`(tooling ${set('"a.sh"', '"python"')})`),
    "empty :check value": p(`(tooling ${set('"a.sh"', '""')})`),
    "empty :paths list": p(`(tooling ${set("", '"shell"')})`),
    "set missing :check": p(`(tooling (set :paths ("a.sh")))`),
    "set missing :paths": p(`(tooling (set :check "shell"))`),
    "bare-symbol :check": p(`(tooling (set :paths ("a.sh") :check shell))`),
    "unquoted glob": p(`(tooling (set :paths (a.sh) :check "shell"))`),
    "glob with a space": p(`(tooling ${set('"a b.sh"', '"shell"')})`),
    "unknown member of tooling": p(`(tooling (script :paths ("a.sh") :check "shell"))`),
  };
  for (const [n, t] of Object.entries(accepts)) if (!grammarAccepts(grammar, "praxis-form", t)) fail("praxis.abnf refuses a valid praxis deed", n);
  for (const [n, t] of Object.entries(refuses)) if (grammarAccepts(grammar, "praxis-form", t)) fail("praxis.abnf accepts a praxis deed it must refuse", n);
}

// 3. Deeds generated from the grammar itself. Edits of committed deeds stay
//    close to what people already write; these do not. The generator walks the
//    opcodes apg-js compiled from deed.abnf, so it is no second description:
//    every string it writes is a deed by construction. Two things are steered,
//    or the gate would refuse nearly all of them for a semantic reason and the
//    comparison would test little: one string :schema-version is written after
//    the doc-head, and a #u8 body mostly starts "d:". The bang is rare for the
//    same reason.
const generated = [];
{
  const ALT = 1, CAT = 2, REP = 3, RNM = 4, TRG = 5, TBS = 6, TLS = 7;
  const byName = Object.fromEntries(grammar.rules.map((r) => [r.name, r]));
  // apg-js stores a rule as a flat list: a REP or RNM's operand is the next opcode.
  const minLen = grammar.rules.map(() => Infinity);
  const size = (ops, k) => {
    const o = ops[k];
    if (o.type === ALT) return Math.min(...o.children.map((c) => size(ops, c)));
    if (o.type === CAT) return o.children.reduce((a, c) => a + size(ops, c), 0);
    if (o.type === REP) return o.min === 0 ? 0 : o.min * size(ops, k + 1);
    if (o.type === RNM) return minLen[o.index];
    return o.type === TRG ? 1 : o.string.length;
  };
  for (let changed = true; changed;) {
    changed = false;
    grammar.rules.forEach((r, i) => { const n = size(r.opcodes, 0); if (n < minLen[i]) { minLen[i] = n; changed = true; } });
  }
  // rnd()'s low bits repeat quickly (it is a power-of-two generator), so take
  // the high ones here: a small choice would otherwise follow a short cycle.
  const pick = (k) => Math.floor((rnd(0x7fffffff) / 0x7fffffff) * k);
  const walk = (ops, k, budget, out) => {
    const o = ops[k];
    if (o.type === ALT) {
      const by = [...o.children].sort((a, b) => size(ops, a) - size(ops, b));
      walk(ops, budget > 0 ? o.children[pick(o.children.length)] : by[0], budget, out);
    } else if (o.type === CAT) for (const c of o.children) walk(ops, c, budget, out);
    else if (o.type === REP) {
      const next = ops[k + 1];
      const bang = next.type === CAT && next.children.some((c) => ops[c].type === RNM && ops[c].index === byName.bang.index);
      const room = Math.min(o.max, o.min + 4) - o.min;
      const extra = budget <= 0 || room === 0 ? 0 : bang ? Number(pick(40) === 0) : pick(room + 1);
      for (let n = 0; n < o.min + extra; n++) walk(ops, k + 1, budget - 1, out);
    } else if (o.type === RNM) {
      const r = grammar.rules[o.index];
      const at = out.length;
      walk(r.opcodes, 0, budget, out);
      if (r.name === "uuid8" && pick(10) > 0) out.splice(at + 4, 0, 0x64, 0x3a); // #u8"d:…
      if (r.name === "doc-head") out.push(...Buffer.from(' :schema-version "1.0.0"'));
    } else if (o.type === TRG) out.push(o.min + pick(o.max - o.min + 1));
    else for (const c of o.string) out.push(c);
  };
  while (generated.length < opts.generated) {
    const out = [];
    walk(byName.deed.opcodes, 0, 3 + pick(5), out);
    if (out.length > 4000) continue;
    const t = Buffer.from(out).toString("utf8");
    generated.push(t);
    if (!grammarAccepts(grammar, "deed", t)) fail("deed.abnf refuses a string generated from it", JSON.stringify(t));
  }
}

// 4. One edit at a time, and all of them: every ASCII character put in at every
//    place of one short deed that holds every kind of value. Random edits draw
//    from ALPHABET, so a gate that let one more character into a symbol would
//    pass them.
const oneEdit = [];
{
  const text = `;; SPDX-A\n(contractile-deed :schema-version "1" (rule :id -7 !) :a #t :b #u5"n" :c #u8"d:n" ;c\n  :d (x.y "\\n") :e 's :f '() :g #uuid"b32d6be4-73ba-873e-9d61-e57f43c75cd1")\n`;
  if (!gateVerdict(text).ok) fail("the one-edit deed is not a deed", gateVerdict(text).why);
  for (let k = 0; k <= text.length; k++) for (let c = 0; c < 128; c++) oneEdit.push(text.slice(0, k) + String.fromCharCode(c) + text.slice(k));
}

// The comparison itself, over the variants, the generated deeds and the single edits. Every
// refusal the grammar does not share is counted under the rule that explains
// it, so a run says what it compared and not only that nothing failed.
const lenient = [];
const strict = [];
const compare = (texts) => {
  const n = { cases: texts.length, both: 0, neither: 0, byRule: {} };
  for (const t of texts) {
    const abnf = grammarAccepts(grammar, "deed", t);
    const gate = gateVerdict(t);
    if (abnf && gate.ok) n.both++;
    else if (!abnf && !gate.ok) n.neither++;
    else if (gate.ok) lenient.push(t);
    else {
      const known = VALIDATOR_ONLY.find((r) => r.why.test(gate.why));
      if (known) n.byRule[known.rule] = (n.byRule[known.rule] ?? 0) + 1;
      else strict.push({ t, why: gate.why });
    }
  }
  return n;
};
const mutated = compare(variants);
const fresh = compare(generated);
const single = compare(oneEdit);
// A generator the gate mostly refuses compares little. Half is far below what
// it gives (about seven in ten), so a drop below it means the steering broke.
if (fresh.both * 2 < fresh.cases) fail("the gate accepts under half of the generated deeds", `${fresh.both} of ${fresh.cases}`);
const shortest = (xs, key = (x) => x) => [...xs].sort((a, b) => key(a).length - key(b).length).slice(0, 3);
for (const t of shortest(lenient)) fail("deed_lint.js accepts what deed.abnf rejects", JSON.stringify(t));
for (const x of shortest(strict, (x) => x.t)) fail("deed_lint.js rejects what deed.abnf accepts", `${x.why}\n    ${JSON.stringify(x.t)}`);

const tally = (n) => `both accept ${n.both}, both refuse ${n.neither}, refused by the gate for a validator-only rule ` +
  `${Object.values(n.byRule).reduce((a, b) => a + b, 0)} (${Object.entries(n.byRule).sort().map(([r, c]) => `${r} ${c}`).join(", ") || "none"})`;
console.log(`deed-abnf-differential: seed ${opts.seed}`);
console.log(`  ${variants.length} variants of ${seedFiles.length} seed deeds: ${tally(mutated)}`);
console.log(`  ${generated.length} deeds generated from deed.abnf: ${tally(fresh)}`);
console.log(`  ${oneEdit.length} single edits of one deed: ${tally(single)}`);
console.log(`  ${VALIDATOR_ONLY.length} validator-only rules, ${validatorOnlyCases} cases; ${flips} case flips`);
console.log(`  gate lenient on ${lenient.length}, gate stricter for no known rule on ${strict.length}`);
if (failures.length) {
  for (const f of failures) console.log(`FAIL ${f.kind}: ${f.detail}`);
  process.exit(1);
}
console.log("PASS: deed_lint.js and deed.abnf agree");
