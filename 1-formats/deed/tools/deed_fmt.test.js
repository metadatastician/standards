// SPDX-License-Identifier: MPL-2.0
// bun test for deed_fmt.js. Run: bun test 1-formats/deed/tools/
// REFERENCE TESTS, NOT FOR MERGE: port these to the AffineScript printer.
import { describe, expect, test } from "bun:test";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { format, reflow, tokenize, FmtError, SOFT_WIDTH } from "./deed_fmt.js";
import { validate, LintError, MAX_LINE_OCTETS } from "./deed_lint.js";

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, "..", "..", "..");
const enc = new TextEncoder();
const octets = (s) => enc.encode(s).length;
const H = ";; SPDX-License-Identifier: MPL-2.0\n";
const ast = (t, f = null) => JSON.stringify(validate(t, f, { lineLength: false }));
const maxLine = (t) => Math.max(...t.split("\n").map((l) => octets(l.replace(/\r$/, ""))));

/** Join a seeded share of a deed's line-ends (never one that ends a comment) into single spaces. */
function squash(text, seed, share) {
  let x = seed >>> 0;
  const rnd = () => ((x = (x * 1664525 + 1013904223) >>> 0) / 2 ** 32);
  const toks = tokenize(text);
  let out = "";
  for (let k = 0; k < toks.length; k++) {
    const t = toks[k], prev = toks[k - 1];
    if (t.k === "nl" && prev && !["cmt", "hdr", "nl"].includes(prev.k) && rnd() < share) {
      out = out.replace(/ +$/, "") + " ";
      if (toks[k + 1] && toks[k + 1].k === "ws") k++;
      continue;
    }
    out += t.s;
  }
  return out;
}

/** Every .deed under dir that is valid apart from line length. */
function validDeeds(dir) {
  const found = [];
  const walk = (d) => {
    for (const e of readdirSync(d)) {
      if (e === ".git" || e === "node_modules" || e === "invalid") continue;
      const p = join(d, e);
      if (statSync(p).isDirectory()) walk(p);
      else if (e.endsWith(".deed")) {
        try {
          validate(readFileSync(p, "utf8"), p, { lineLength: false });
          found.push(p);
        } catch {
          /* not a valid deed for some other reason: not this tool's input */
        }
      }
    }
  };
  walk(dir);
  return found;
}

describe("the template's 1159-octet line", () => {
  const golden = readFileSync(join(HERE, "fixtures/fmt/template-wrap_chora.deed"), "utf8");
  const lines = golden.split("\n");
  const at = lines.findIndex((l) => l.includes('(directory :id "container-templates"'));
  const joined = [...lines.slice(0, at), [lines[at], lines[at + 1].trimStart(), lines[at + 2].trimStart()].join(" "), ...lines.slice(at + 3)].join("\n");

  test("the joined line is over the limit and the linter refuses it", () => {
    expect(octets(joined.split("\n")[at])).toBeGreaterThan(MAX_LINE_OCTETS);
    expect(() => validate(joined, "template-wrap_chora.deed")).toThrow(LintError);
  });
  test("deed_fmt restores rsr-template-repo #356's hand wrap byte for byte", () => {
    expect(format(joined, "template-wrap_chora.deed")).toBe(golden);
  });
  test("the golden file is already a fixpoint", () => {
    expect(format(golden, "template-wrap_chora.deed")).toBe(golden);
  });
});

describe("contract on every valid deed in this repository, squashed", () => {
  const deeds = validDeeds(REPO);
  test("there are deeds to check", () => expect(deeds.length).toBeGreaterThan(20));
  for (const f of deeds) {
    test(f.slice(REPO.length + 1), () => {
      const text = readFileSync(f, "utf8");
      const before = ast(text, f);
      for (let s = 0; s < 3; s++) {
        const sq = squash(text, s * 7919 + 1, [0.5, 0.9, 1][s]);
        expect(ast(sq, f)).toBe(before);
        let out;
        try {
          out = format(sq, f);
        } catch (e) {
          // The only acceptable refusal: one token is longer than a line may be.
          expect(e).toBeInstanceOf(FmtError);
          expect(e.message).toMatch(/no break point/);
          continue;
        }
        expect(maxLine(out)).toBeLessThanOrEqual(MAX_LINE_OCTETS);
        expect(() => validate(out, f)).not.toThrow();
        expect(ast(out, f)).toBe(before);
        expect(reflow(out)).toBe(out);
      }
    });
  }
});

describe("minimal change", () => {
  const long = `(c :a ${'"' + "x".repeat(300) + '"'} :b ${'"' + "y".repeat(300) + '"'} :c ${'"' + "z".repeat(300) + '"'} :d ${'"' + "w".repeat(300) + '"'})`;
  const text = `${H}; keep this comment\n(repo-deed :schema-version "1.0.0"\n  :short "kept as it was"   \n  ${long}\n  :tail #t) ; and this one\n`;

  test("a deed with no long line is returned unchanged", () => {
    const ok = `${H}(repo-deed :schema-version "1.0.0"   :odd    "spacing is kept")\n`;
    expect(format(ok)).toBe(ok);
  });
  test("only the over-long line changes; every other line keeps its bytes", () => {
    const out = format(text);
    const a = text.split("\n"), b = out.split("\n");
    expect(b.slice(0, 4)).toEqual(a.slice(0, 4)); // header, comment, form head, odd spacing
    expect(b.slice(-2)).toEqual(a.slice(-2)); // the tail line and the end
    expect(b.length).toBeGreaterThan(a.length);
  });
  test("comments survive in order", () => {
    const cm = (t) => tokenize(t).filter((x) => x.k === "cmt").map((x) => x.s);
    expect(cm(format(text))).toEqual(cm(text));
  });
  test("CRLF line-ends stay CRLF, including the new ones", () => {
    const crlf = text.replace(/\n/g, "\r\n");
    const out = format(crlf);
    expect(out.replace(/\r\n/g, "")).not.toContain("\n");
    expect(ast(out)).toBe(ast(crlf));
  });
  test("packing follows SOFT_WIDTH: no reflowed line needlessly exceeds it", () => {
    const out = format(text);
    const fresh = out.split("\n").filter((l) => !text.split("\n").includes(l));
    for (const l of fresh) expect(octets(l)).toBeLessThanOrEqual(Math.max(SOFT_WIDTH, 320));
  });
});

describe("where a line may break", () => {
  test("never between a keyword and its value", () => {
    const vals = Array.from({ length: 40 }, (_, k) => `:k${k} "${"v".repeat(40)}"`).join(" ");
    const out = format(`${H}(repo-deed :schema-version "1.0.0" (c ${vals}))\n`);
    for (const l of out.split("\n")) expect(l).not.toMatch(/:k\d+$/);
  });
  test("never before a field's bang", () => {
    const rules = Array.from({ length: 30 }, (_, k) => `(rule :id r${k} ! :text "${"t".repeat(30)}")`).join(" ");
    const src = `${H}(contractile-deed :schema-version "1.0.0" ${rules})\n`;
    const out = reflow(src);
    for (const l of out.split("\n")) expect(l.trimStart().startsWith("!")).toBe(false);
  });
  test("never inside a list's leading paren or after a quote", () => {
    const items = Array.from({ length: 80 }, (_, k) => `sym${k}`).join(" ");
    const out = format(`${H}(repo-deed :schema-version "1.0.0" :l '(${items}) :m (${items}))\n`);
    expect(out).not.toMatch(/'\n/);
    expect(out).not.toMatch(/\(\n/);
    expect(maxLine(out)).toBeLessThanOrEqual(MAX_LINE_OCTETS);
  });
});

describe("refusals (nothing is written)", () => {
  test("a string longer than a line refuses, naming the string", () => {
    const src = `${H}(repo-deed :schema-version "1.0.0" :big "${"a".repeat(1200)}")\n`;
    expect(() => format(src)).toThrow(FmtError);
    expect(() => format(src)).toThrow(/string of 1202 octets has no break point/);
  });
  test("input invalid for another reason is the linter's error, not a reflow", () => {
    const tab = `${H}(repo-deed\t:schema-version "1.0.0")\n`;
    expect(() => format(tab)).toThrow(LintError);
    const head = `${H}(not-a-deed :schema-version "1.0.0")\n`;
    expect(() => format(head)).toThrow(LintError);
  });
  test("the filename dispatch still applies", () => {
    const ok = `${H}(repo-deed :schema-version "1.0.0")\n`;
    expect(() => format(ok, "x_praxis.deed")).toThrow(LintError);
  });
});
