#!/usr/bin/env bun
// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath)
//
// agda-postulates.js: list every postulate in an Agda import cone, with the
// BUILTIN binding that gives it its meaning (PROOF-POLICY §8.4), as Agda
// itself reports them.  It reads no Agda source.
//
//   bun scripts/agda-postulates.js --html-dir DIR [--cone FILE.dot]
//
// DIR is what `agda --html --html-dir=DIR ROOT.agda` wrote: one page per
// module of the cone, including the modules the prover supplies.  In those
// pages Agda marks each name with the kind its own scope and type checking
// gave it, and links each occurrence to its definition site, so:
//   * a postulate is an anchor of class Postulate whose href is its own
//     position (its defining occurrence).  Agda's lexer and parser decided
//     what was declared, so layout, explicit braces, semicolons, comments,
//     pragmas, string literals and whitespace are all Agda's business, not
//     this script's;
//   * a binding is a {-# BUILTIN THING name #-} pragma whose name anchor
//     links to that definition site.  It is matched by position, so two
//     postulates with one short name cannot share a binding.
//
// Output, one line per postulate, sorted: "module|name|binding", where
// binding is "BUILTIN THING", or "-" when no BUILTIN pragma binds it.  The
// policy (which postulates are admissible) is the caller's:
// scripts/check-agda-trusted-base.sh.
//
// Exit 0: listed.  Exit 2: usage.  Exit 3: refused, because the pages do not
// have the shape this script reads (a missing or extra page against --cone,
// an anchor it cannot place, a pragma it cannot read, two postulates with
// one name in one module).  A refusal is a gate failure: extend the reader,
// never weaken it.
'use strict';
const fs = require('fs');
const path = require('path');

function die(code, msg) {
  process.stderr.write(`agda-postulates: ${msg}\n`);
  process.exit(code);
}
const refuse = (msg) => die(3, `REFUSE ${msg}`);

const ENTITIES = { lt: '<', gt: '>', amp: '&', quot: '"', apos: "'" };
function decode(s) {
  return s.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[A-Za-z]+);?/g, (m, e) => {
    if (!m.endsWith(';')) refuse(`an unterminated HTML entity ${JSON.stringify(m)}`);
    if (e[0] === '#') {
      return String.fromCodePoint(e[1] === 'x' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10));
    }
    if (!(e in ENTITIES)) refuse(`an unknown HTML entity ${m}`);
    return ENTITIES[e];
  });
}

// The anchors of one page, in order.  Agda writes each token of the source
// as <a id="POS" [href="PAGE#POS"] class="KIND ...">TEXT</a>, and each
// top-level name once more as an empty <a id="NAME"></a>.
function anchors(page, html) {
  const out = [];
  let markers = 0;
  const re = /<a\b([^>]*)>([^<]*)<\/a>/g;
  let m;
  while ((m = re.exec(html))) {
    const attrs = {};
    const rest = m[1].replace(/\s([a-z]+)="([^"]*)"/g, (_, k, v) => {
      if (k in attrs) refuse(`${page}: an anchor with two ${k} attributes`);
      attrs[k] = decode(v);
      return '';
    });
    if (rest.trim() !== '') refuse(`${page}: an anchor attribute this reader does not know: ${m[1]}`);
    if (m[2] === '') {
      // The empty <a id="NAME"></a> that marks a top-level name is not a
      // token.  Any other empty anchor is a shape this reader does not know.
      if (attrs.href !== undefined || attrs.class !== undefined || attrs.id === undefined) {
        refuse(`${page}: an empty anchor that is not a name marker: ${m[0]}`);
      }
      markers++;
      continue;
    }
    out.push({
      id: attrs.id,
      href: attrs.href,
      cls: (attrs.class || '').split(/\s+/).filter(Boolean),
      text: decode(m[2]),
    });
  }
  // Anything that looks like an anchor but was not read is a page this
  // reader does not understand.
  const opened = (html.match(/<a\b/g) || []).length;
  if (opened !== out.length + markers) refuse(`${page}: ${opened - out.length - markers} anchors this reader could not read`);
  return out;
}

function main(argv) {
  let htmlDir = null;
  let conePath = null;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--html-dir') htmlDir = argv[++i];
    else if (a === '--cone') conePath = argv[++i];
    else die(2, `unknown argument ${JSON.stringify(a)}\nusage: agda-postulates.js --html-dir DIR [--cone FILE.dot]`);
  }
  if (!htmlDir) die(2, 'usage: agda-postulates.js --html-dir DIR [--cone FILE.dot]');
  if (!fs.statSync(htmlDir, { throwIfNoEntry: false })?.isDirectory()) die(2, `not a directory: ${htmlDir}`);

  const pages = fs.readdirSync(htmlDir).filter((f) => f.endsWith('.html')).sort();
  if (pages.length === 0) refuse(`no module pages in ${htmlDir}`);
  const modules = pages.map((p) => p.slice(0, -'.html'.length));

  // Coverage: the pages must be exactly the cone Agda reported.
  if (conePath) {
    const dot = fs.readFileSync(conePath, 'utf8');
    const cone = new Set([...dot.matchAll(/label="([^"]*)"/g)].map((m) => m[1]));
    if (cone.size === 0) refuse(`no modules in the dependency graph ${conePath}`);
    const have = new Set(modules);
    const missing = [...cone].filter((m) => !have.has(m)).sort();
    const extra = modules.filter((m) => !cone.has(m));
    if (missing.length) refuse(`modules of the cone with no page: ${missing.join(' ')}`);
    if (extra.length) refuse(`pages of modules outside the cone: ${extra.join(' ')}`);
  }

  const defs = new Map(); // "PAGE#POS" -> {module, name}
  const bindings = new Map(); // "PAGE#POS" -> "BUILTIN THING"
  for (const [k, page] of pages.entries()) {
    const module = modules[k];
    const html = fs.readFileSync(path.join(htmlDir, page), 'utf8');
    const toks = anchors(page, html);
    if (toks.length === 0) refuse(`${page}: no anchors`);
    const seen = new Set();
    for (const t of toks) {
      if (!t.cls.includes('Postulate')) continue;
      if (t.href === undefined || t.id === undefined) refuse(`${page}: a Postulate anchor with no position or link`);
      if (t.href !== `${page}#${t.id}`) continue; // an occurrence, not the definition
      if (t.text === '') refuse(`${page}: a postulate with no name at ${t.id}`);
      if (seen.has(t.text)) refuse(`${page}: two postulates named ${t.text} (this reader lists module|name, which would merge them)`);
      seen.add(t.text);
      defs.set(t.href, { module, name: t.text });
    }
    // Pragmas: {-# BUILTIN THING name #-} binds the definition name links to.
    for (let i = 0; i < toks.length; i++) {
      if (!(toks[i].text === '{-#' && toks[i].cls.includes('Symbol'))) continue;
      let j = i + 1;
      while (j < toks.length && !(toks[j].text === '#-}' && toks[j].cls.includes('Symbol'))) j++;
      if (j === toks.length) refuse(`${page}: an unterminated pragma at ${toks[i].id}`);
      const body = toks.slice(i + 1, j);
      i = j;
      if (body.length === 0 || body[0].text !== 'BUILTIN') continue;
      if (body.length !== 3 || body[2].href === undefined) {
        refuse(`${page}: a BUILTIN pragma this reader cannot read at ${toks[i].id}: ${body.map((b) => b.text).join(' ')}`);
      }
      const target = body[2].href.includes('#') ? body[2].href : null;
      if (!target) refuse(`${page}: a BUILTIN pragma whose name has no definition link`);
      const thing = `BUILTIN ${body[1].text}`;
      if (bindings.has(target) && bindings.get(target) !== thing) {
        refuse(`${page}: ${body[2].text} bound twice (${bindings.get(target)}, ${thing})`);
      }
      bindings.set(target, thing);
    }
  }

  const lines = [...defs.entries()].map(([pos, d]) => `${d.module}|${d.name}|${bindings.get(pos) ?? '-'}`);
  lines.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  if (lines.length) process.stdout.write(lines.join('\n') + '\n');
}

main(process.argv.slice(2));
