#!/usr/bin/env bun
// SPDX-License-Identifier: MPL-2.0
// deed_fmt — the minimal-reflow printer for DEED (deed.abnf v2.0.0).
// REFERENCE IMPLEMENTATION, NOT FOR MERGE: the No-JS ratchet admits no new hand-written
// JS in standards. This is the tested behaviour the AffineScript port must reproduce.
const DOC = String.raw`deed-fmt — fit every line of a deed within 998 octets, changing nothing else.

Usage: deed_fmt.js [--check | --write] FILE...
  (no flag)  print each file's verdict: SAME, WOULD (would change) or FAIL
  --check    as above, but exit 1 if any file would change or fails (for CI)
  --write    rewrite each file that needs it, in place

What it does. Only a physical line longer than MAX_LINE_OCTETS (998, deed.abnf
v1.3.0) is rewritten; every other byte of the file is kept. Such a line is
broken only at an existing run of spaces between two tokens, where token-sep
already admits a line-end, so the parse cannot change. It never breaks between
a keyword and its value, before a field's "!", after "'" or "(", or before a
trailing comment. The shallowest nesting level is broken first, packed
greedily to SOFT_WIDTH (499 octets); a continuation line is indented two
spaces per nesting level from the line its opening "(" is on. With these
settings the 1159-octet line the estate template once carried comes out
byte-identical to the template's own hand wrap (rsr-template-repo #356).

What it refuses. A file that is not a deed except for line length, and a line
that cannot fit because one string, atom or comment alone is too long (the
grammar has no way to continue a string across lines). Nothing is written then.

Its contract, checked on every run before anything is written: the output
passes deed_lint.js (including the 998-octet rule), parses to the same AST as
the input, keeps every comment and SPDX line unchanged and in order, and is a
fixpoint: formatting it again changes nothing. Any failure: exit 1, no output.

This is phase 1. A full canonical form (one layout for every deed) is a later
phase, behind its own flag; this tool deliberately changes as little as it can.`;

import { readFileSync, writeFileSync } from "node:fs";
import { validate, MAX_LINE_OCTETS } from "./deed_lint.js";

/** The width a reflowed line is packed to; lines are only reflowed past MAX_LINE_OCTETS. */
export const SOFT_WIDTH = Math.floor(MAX_LINE_OCTETS / 2);

const enc = new TextEncoder();
const octets = (s) => enc.encode(s).length;

export class FmtError extends Error {}

/**
 * Lossless tokenizer for a deed that is valid apart from line length: the
 * tokens' texts concatenate back to the input exactly. Kinds: hdr (an SPDX
 * header line), nl, ws (a run of spaces), cmt, str, lp, rp, q ("'"), atom
 * (every other token: keywords, symbols, integers, #-forms, the bang "!").
 */
export function tokenize(text) {
  const toks = [];
  let i = 0;
  const n = text.length;
  while (text.startsWith(";; SPDX-", i)) {
    const eol = text.indexOf("\n", i);
    if (eol === -1) throw new FmtError("SPDX header line has no line-end");
    toks.push({ k: "hdr", s: text.slice(i, eol) }, { k: "nl", s: "\n" });
    i = eol + 1;
  }
  while (i < n) {
    const c = text[i];
    const st = i;
    if (c === " ") {
      while (i < n && text[i] === " ") i++;
      toks.push({ k: "ws", s: text.slice(st, i) });
    } else if (c === "\n") {
      i++;
      toks.push({ k: "nl", s: "\n" });
    } else if (c === "\r") {
      i += 2;
      toks.push({ k: "nl", s: "\r\n" });
    } else if (c === ";") {
      while (i < n && text[i] !== "\n" && text[i] !== "\r") i++;
      toks.push({ k: "cmt", s: text.slice(st, i) });
    } else if (c === '"') {
      i++;
      while (i < n && text[i] !== '"') i += text[i] === "\\" ? 2 : 1;
      i++;
      toks.push({ k: "str", s: text.slice(st, i) });
    } else if (c === "(" || c === ")" || c === "'") {
      i++;
      toks.push({ k: c === "(" ? "lp" : c === ")" ? "rp" : "q", s: c });
    } else {
      while (i < n && !' \n\r();"\''.includes(text[i])) i++;
      toks.push({ k: "atom", s: text.slice(st, i) });
    }
  }
  return toks;
}

/** Give every token its paren depth, and every ws token its neighbours. */
function annotate(toks) {
  let depth = 0;
  let prev = null;
  for (const t of toks) {
    if (t.k === "rp") depth--;
    t.depth = depth;
    if (t.k === "lp") depth++;
    if (t.k === "ws") t.prev = prev;
    if (!["ws", "nl", "cmt", "hdr"].includes(t.k)) prev = t;
  }
  let next = null;
  for (let j = toks.length - 1; j >= 0; j--) {
    if (toks[j].k === "ws") toks[j].next = next;
    else next = toks[j];
  }
}

/** May this run of spaces become a line-end? Always legal (token-sep); these are the tasteful ones. */
function breakable(t) {
  const { prev, next } = t;
  if (!prev || !next) return false;
  if (["nl", "rp", "cmt"].includes(next.k)) return false; // trailing space, before ")", before a trailing comment
  if (next.k === "atom" && next.s === "!") return false; // keep a field's bang with it
  if (prev.k === "atom" && prev.s.startsWith(":")) return false; // keyword and its value
  if (prev.k === "q" || prev.k === "lp") return false;
  return true;
}

/** Token indices per physical line (nl tokens excluded). */
function physLines(toks) {
  const lines = [[]];
  toks.forEach((t, j) => (t.k === "nl" ? lines.push([]) : lines[lines.length - 1].push(j)));
  return lines;
}

/**
 * Render one physical line, turning the ws tokens in `breaks` into line-ends.
 * openParens (mutated) maps each "(" still open to {lineIndent, rel}: the
 * indent of the line it is on and its nesting level counted from that line's
 * first token. A continuation line is indented lineIndent + 2 × rel of the
 * paren that encloses the break. Returns [{text, toks}].
 */
function renderLine(toks, idxs, breaks, openParens) {
  const stack = [...openParens.entries()].map(([lp, info]) => ({ lp, ...info }));
  const indentFor = (depth) => {
    const op = stack[depth - 1];
    return op ? op.lineIndent + 2 * op.rel : 0;
  };
  const first = idxs.find((j) => toks[j].k !== "ws");
  let lineIndent = idxs.length && toks[idxs[0]].k === "ws" ? toks[idxs[0]].s.length : 0;
  // A ")" carries the depth after it closes; the line still starts inside that paren.
  let lineBase = first === undefined ? 0 : toks[first].depth + (toks[first].k === "rp" ? 1 : 0);
  const out = [{ text: "", toks: [] }];
  let cur = out[0];
  for (const j of idxs) {
    const t = toks[j];
    if (t.k === "ws" && breaks.has(j)) {
      const ind = indentFor(t.depth);
      cur = { text: " ".repeat(ind), toks: [] };
      out.push(cur);
      lineIndent = ind;
      lineBase = t.depth;
      continue;
    }
    if (t.k === "lp") {
      const info = { lineIndent, rel: Math.max(1, t.depth - lineBase + 1) };
      stack.push({ lp: j, ...info });
      openParens.set(j, info);
    } else if (t.k === "rp") {
      const op = stack.pop();
      if (op) openParens.delete(op.lp);
    }
    if (t.k === "ws") t.indentHere = indentFor(t.depth);
    cur.text += t.s;
    cur.toks.push(j);
  }
  return out;
}

/** Choose the breaks for one over-long physical line. Returns the Set of ws tokens to break at. */
function reflowLine(toks, idxs, openParensAtStart, lineNo) {
  const breaks = new Set();
  for (let guard = 0; guard < 1024; guard++) {
    const lines = renderLine(toks, idxs, breaks, new Map(openParensAtStart));
    const L = lines.find((l) => octets(l.text) > MAX_LINE_OCTETS);
    if (!L) return breaks;
    const cands = L.toks.filter((j) => j !== idxs[0] && toks[j].k === "ws" && breakable(toks[j]));
    if (!cands.length) {
      const big = L.toks.map((j) => toks[j]).filter((t) => t.k !== "ws").sort((a, b) => octets(b.s) - octets(a.s))[0];
      throw new FmtError(
        `line ${lineNo}: cannot fit within ${MAX_LINE_OCTETS} octets: a ${big.k === "str" ? "string" : big.k === "cmt" ? "comment" : "token"} ` +
          `of ${octets(big.s)} octets has no break point (deed.abnf has no string continuation)`,
      );
    }
    // Pack the whole output line greedily at the shallowest breakable level.
    const D = Math.min(...cands.map((j) => toks[j].depth));
    const level = new Set(cands.filter((j) => toks[j].depth === D));
    const seq = L.toks;
    const chunkAfter = (k) => {
      let n = 0;
      for (let m = k + 1; m < seq.length && !level.has(seq[m]); m++) n += octets(toks[seq[m]].s);
      return n;
    };
    let len = L === lines[0] ? 0 : L.text.length - L.text.trimStart().length;
    let content = false;
    let added = 0;
    for (let k = 0; k < seq.length; k++) {
      const j = seq[k];
      if (level.has(j) && content && len + octets(toks[j].s) + chunkAfter(k) > SOFT_WIDTH) {
        breaks.add(j);
        added++;
        len = toks[j].indentHere;
        continue;
      }
      len += octets(toks[j].s);
      if (toks[j].k !== "ws") content = true;
    }
    if (!added) {
      // Every chunk already fits SOFT_WIDTH together, yet the line is too long: break them all.
      for (const j of level) breaks.add(j);
    }
  }
  throw new FmtError(`line ${lineNo}: reflow did not converge`);
}

/** Reflow the over-long lines of a deed. No checks: use format() unless you are testing. */
export function reflow(text) {
  const toks = tokenize(text);
  if (toks.map((t) => t.s).join("") !== text) throw new FmtError("internal: tokenizer is not lossless on this input");
  annotate(toks);
  const lines = physLines(toks);
  const nls = toks.filter((t) => t.k === "nl");
  const openParens = new Map();
  let out = "";
  lines.forEach((idxs, li) => {
    const raw = idxs.map((j) => toks[j].s).join("");
    const breaks = octets(raw) > MAX_LINE_OCTETS ? reflowLine(toks, idxs, openParens, li + 1) : new Set();
    const le = li < nls.length ? nls[li].s : "";
    out += renderLine(toks, idxs, breaks, openParens).map((l) => l.text).join(le || "\n") + le;
  });
  return out;
}

const astOf = (text, filename, opts) => JSON.stringify(validate(text, filename, opts));
const commentsOf = (text) => tokenize(text).filter((t) => t.k === "cmt" || t.k === "hdr").map((t) => t.s);

/**
 * Format a deed and prove the result on the spot: it lints (998-octet rule
 * included), has the input's AST and comments, and is a fixpoint. Throws a
 * LintError for an input that is invalid for any reason but line length, and
 * an FmtError when a line cannot fit or a check fails.
 */
export function format(text, filename = null) {
  const before = astOf(text, filename, { lineLength: false });
  const out = reflow(text);
  if (astOf(out, filename) !== before) throw new FmtError("internal: the reflow changed the AST");
  const c0 = commentsOf(text), c1 = commentsOf(out);
  if (c0.length !== c1.length || c0.some((c, k) => c !== c1[k])) throw new FmtError("internal: the reflow changed a comment");
  if (reflow(out) !== out) throw new FmtError("internal: the reflow is not idempotent");
  return out;
}

function main(argv) {
  if (!argv.length || argv.includes("-h") || argv.includes("--help")) {
    console.log(DOC);
    return argv.length ? 0 : 2;
  }
  const mode = argv.includes("--write") ? "write" : argv.includes("--check") ? "check" : "report";
  const files = argv.filter((a) => !a.startsWith("--"));
  const unknown = argv.filter((a) => a.startsWith("--") && !["--write", "--check"].includes(a));
  if (unknown.length || (argv.includes("--write") && argv.includes("--check")) || !files.length) {
    console.error("usage: deed_fmt.js [--check | --write] FILE...");
    return 2;
  }
  let bad = 0;
  for (const f of files) {
    try {
      const text = readFileSync(f, "utf8");
      const out = format(text, f);
      if (out === text) console.log(`SAME  ${f}`);
      else if (mode === "write") {
        writeFileSync(f, out);
        console.log(`FMT   ${f}`);
      } else {
        console.log(`WOULD ${f}`);
        if (mode === "check") bad++;
      }
    } catch (e) {
      bad++;
      console.log(`FAIL  ${f}: ${e.line ? `line ${e.line}: ` : ""}${e.message}`);
    }
  }
  return bad ? 1 : 0;
}

if (import.meta.main) process.exit(main(process.argv.slice(2)));
