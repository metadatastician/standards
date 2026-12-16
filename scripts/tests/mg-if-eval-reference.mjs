// SPDX-License-Identifier: MPL-2.0
// SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
// hypatia: allow cicd_rules/javascript_detected -- test oracle run under Bun; written independently of the awk it checks; zero dependencies.
//
// REFERENCE evaluator for job-level `if:` expressions on a merge_group run.
// Written from GitHub's documented expression grammar and Kleene's strong
// three-valued tables, NOT from the awk in scripts/check-required-contexts.sh, so
// the two can disagree. It never reads that awk.
//
// Grammar, loosest to tightest (GitHub "Evaluate expressions in workflows"):
//   or  := and ('||' and)*          and := eq ('&&' eq)*
//   eq  := rel (('=='|'!=') rel)*   rel := not (('<'|'<='|'>'|'>=') not)*
//   not := '!' not | primary
//   primary := '(' or ')' | literal | context | name '(' [or {',' or}] ')'
// Facts for event_name == 'merge_group':
//   github.event_name is 'merge_group'. The pull request payload and
//   github.event.number are null. github.head_ref and github.base_ref are ''.
//   Any other context and every function call is UNKNOWN.
// Truth values are 'T', 'F', 'U'. Only 'F' is a definite skip.

export class Unmodelled extends Error {}

export function parse(src) {
  const re = /\s*(?:('(?:[^']|'')*')|(&&|\|\||==|!=|<=|>=|<|>|!|\(|\)|,)|([A-Za-z_][A-Za-z0-9_.*-]*|[0-9]+(?:\.[0-9]+)?))/y;
  const toks = [];
  let i = 0;
  src = src.replace(/^\s*\$\{\{/, '').replace(/\}\}\s*$/, '');
  while (i < src.length) {
    if (/^\s*$/.test(src.slice(i))) break;
    re.lastIndex = i;
    const m = re.exec(src);
    if (!m) throw new Unmodelled(`cannot read ${JSON.stringify(src.slice(i, i + 8))}`);
    toks.push(m[1] ? { t: 'str', v: m[1].slice(1, -1).replace(/''/g, "'") }
      : m[2] ? { t: 'op', v: m[2] } : { t: 'id', v: m[3] });
    i = re.lastIndex;
  }
  let p = 0;
  const peek = () => toks[p], op = (v) => peek() && peek().t === 'op' && peek().v === v;
  const bin = (next, ops, k) => () => {
    let l = next();
    while (peek() && peek().t === 'op' && ops.includes(peek().v)) { const o = toks[p++].v; l = { k, o, l, r: next() }; }
    return l;
  };
  const or = bin(() => and(), ['||'], 'or'), and = bin(() => eq(), ['&&'], 'and');
  const eq = bin(() => rel(), ['==', '!='], 'cmp'), rel = bin(() => not(), ['<', '<=', '>', '>='], 'cmp');
  const not = () => (op('!') ? (p++, { k: 'not', c: not() }) : primary());
  const primary = () => {
    const t = toks[p++];
    if (!t) throw new Unmodelled('unexpected end');
    if (t.t === 'str') return { k: 'str', v: t.v };
    if (t.t === 'op' && t.v === '(') { const e = or(); if (!op(')')) throw new Unmodelled('missing )'); p++; return e; }
    if (t.t !== 'id') throw new Unmodelled(`unexpected ${t.v}`);
    if (op('(')) {
      p++;
      if (!op(')')) { or(); while (op(',')) { p++; or(); } }
      if (!op(')')) throw new Unmodelled('missing ) in call'); p++;
      return { k: 'call', v: t.v };
    }
    return { k: 'id', v: t.v };
  };
  const root = or();
  if (p !== toks.length) throw new Unmodelled('trailing tokens');
  return root;
}

const PRNULL = /^github\.(event\.pull_request(\.|$)|event\.number$)/i;
const PRSTR = /^github\.(head_ref|base_ref)$/i;
const tri = { not: (a) => (a === 'U' ? 'U' : a === 'T' ? 'F' : 'T'),
  and: (a, b) => (a === 'F' || b === 'F' ? 'F' : a === 'U' || b === 'U' ? 'U' : 'T'),
  or: (a, b) => (a === 'T' || b === 'T' ? 'T' : a === 'U' || b === 'U' ? 'U' : 'F') };

// ---- exact semantics: GitHub's loose equality and truthiness ---------------
const UNK = { u: true };
function value(n) {
  if (n.k === 'str') return n.v;
  if (n.k === 'call') return UNK;
  const id = n.v.toLowerCase();
  if (id === 'true') return true; if (id === 'false') return false; if (id === 'null') return null;
  if (/^[0-9.]+$/.test(id)) return Number(id);
  if (id === 'github.event_name') return 'merge_group';
  if (PRNULL.test(id)) return null;
  if (PRSTR.test(id)) return '';
  return UNK;
}
const num = (v) => (v === null ? 0 : typeof v === 'boolean' ? +v : typeof v === 'number' ? v
  : v.trim() === '' ? 0 : Number(v.trim()));
function truthy(v) { return v === UNK ? 'U' : (v === null || v === '' || v === 0 || v === false || Number.isNaN(v)) ? 'F' : 'T'; }
function looseEq(a, b) {
  if (typeof a === 'string' && typeof b === 'string') return a.toLowerCase() === b.toLowerCase();
  if (a === null && b === null) return true;
  return num(a) === num(b);   // NaN never equals anything
}
export function exact(n) {
  switch (n.k) {
    case 'not': return tri.not(exact(n.c));
    case 'and': return tri.and(exact(n.l), exact(n.r));
    case 'or': return tri.or(exact(n.l), exact(n.r));
    case 'cmp': {
      const a = operand(n.l), b = operand(n.r);
      if (a === UNK || b === UNK) return 'U';
      if (n.o === '==') return looseEq(a, b) ? 'T' : 'F';
      if (n.o === '!=') return looseEq(a, b) ? 'F' : 'T';
      const x = num(a), y = num(b);
      return (n.o === '<' ? x < y : n.o === '<=' ? x <= y : n.o === '>' ? x > y : x >= y) ? 'T' : 'F';
    }
    default: return truthy(value(n));
  }
}
const operand = (n) => (n.k === 'cmp' || n.k === 'and' || n.k === 'or' || n.k === 'not'
  ? ({ T: true, F: false, U: UNK })[exact(n)] : value(n));

// ---- the guard's stated policy: exact, except null-like operands are definite
// false in every comparison, truth test and negation (never more permissive than
// the exact reading, so a guard that follows it can only err towards flagging).
const nullLike = (n) => n.k === 'id' && (PRNULL.test(n.v) || PRSTR.test(n.v) || n.v.toLowerCase() === 'null');
export function policy(n) {
  switch (n.k) {
    case 'not': { const c = policy(n.c); return c.m ? { v: 'F', m: true } : { v: tri.not(c.v), m: false }; }
    case 'and': case 'or': { const l = policy(n.l), r = policy(n.r); return { v: tri[n.k](l.v, r.v), m: l.m || r.m }; }
    case 'cmp': {
      if (nullLike(n.l) || nullLike(n.r)) return { v: 'F', m: true };
      const a = operand(n.l), b = operand(n.r);
      if (a === UNK || b === UNK) return { v: 'U', m: false };
      if (n.o === '==' || n.o === '!=') return { v: exact(n), m: false };
      throw new Unmodelled('relational over two known operands');
    }
    default: return nullLike(n) ? { v: 'F', m: true } : { v: truthy(value(n)), m: false };
  }
}
