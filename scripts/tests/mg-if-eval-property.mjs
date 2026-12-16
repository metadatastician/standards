// SPDX-License-Identifier: MPL-2.0
// SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
// hypatia: allow cicd_rules/javascript_detected -- test driver run under Bun; shells out to the bash function under test; zero dependencies.
//
// Differential property test for if_expr_skips_merge_group in
// scripts/check-required-contexts.sh, against the independent reference in
// mg-if-eval-reference.mjs.
//
//   bun scripts/tests/mg-if-eval-property.mjs [--script FILE] [--awk gawk|mawk]
//        [--seed N] [--count N] [--depth N] [--expect-fail] [--quiet]
//
// Properties, for each generated expression E (X = exact reference, C = policy):
//   P1 fail-closed   X == F          =>  the function says SKIP.
//   P2 agreement     E is modelled   =>  SKIP iff C == F  (and the evaluator did not ERR).
//   P3 policy bound  X == F          =>  C == F   (checks the policy model itself).
//   P4 unreadable    E has a token the reference cannot read  =>  SKIP.
// "Modelled" means the generator built E from the grammar the evaluator claims
// (no stray tokens, no comparison after a negation or group).
// Exit 0 all hold; 1 a property fails (seed and shrunk case printed); 2 cannot run.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { parse, exact, policy, Unmodelled } from './mg-if-eval-reference.mjs';

const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf(`--${k}`); return i < 0 ? d : argv[i + 1]; };
const flag = (k) => argv.includes(`--${k}`);
const SCRIPT = path.resolve(opt('script', new URL('../check-required-contexts.sh', import.meta.url).pathname));
const AWK = opt('awk', 'awk');
const SEED = Number(opt('seed', 20261216)), COUNT = Number(opt('count', 3000)), DEPTH = Number(opt('depth', 4));
const log = (...a) => { if (!flag('quiet')) console.log(...a); };

// ---- seeded generator -------------------------------------------------------
function rng(seed) { let a = seed >>> 0; return () => { a = (a + 0x6D2B79F5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }
const R = rng(SEED), pick = (xs) => xs[Math.floor(R() * xs.length)], chance = (p) => R() < p;
const EVENT = ['merge_group', 'pull_request', 'push'];
const PR = ['github.event.pull_request.draft', 'github.event.pull_request.head.ref', 'github.event.number', 'github.head_ref', 'github.base_ref'];
const UNKREF = ['inputs.x', 'needs.a.result', 'vars.V', 'github.run_number', 'github.ref', 'matrix.os'];
const CALL = ['cancelled()', 'always()', 'success()', 'failure()', "contains(github.ref, 'x')", "hashFiles('a')"];
const LIT = ["'x'", "'main'", "''", 'true', 'false', 'null'];
const atom = () => {
  const r = R();
  if (r < 0.30) return { k: 'cmp', o: pick(['==', '!=']), l: 'github.event_name', r: chance(0.8) ? `'${pick(EVENT)}'` : pick(['null', 'true', "''"]) };
  if (r < 0.45) return { k: 'bare', s: pick(PR) };
  if (r < 0.55) return { k: 'cmp', o: pick(['==', '!=']), l: pick(PR), r: pick(LIT) };
  if (r < 0.70) return { k: 'bare', s: pick(CALL) };
  if (r < 0.78) return { k: 'bare', s: pick(UNKREF) };
  if (r < 0.88) return { k: 'cmp', o: pick(['==', '!=']), l: pick(UNKREF), r: pick(["'success'", "'x'", "''", 'true']) };
  if (r < 0.93) return { k: 'cmp', o: pick(['<', '<=', '>', '>=']), l: pick(UNKREF), r: pick(['3', '10']) };
  if (r < 0.97) return { k: 'bare', s: pick(['true', 'false']) };
  return { k: 'bare', s: 'null' };
};
function gen(d) {
  if (d === 0 || chance(0.25)) return { ...atom(), p: chance(0.1) };
  const r = R();
  if (r < 0.30) return { k: 'not', c: gen(d - 1), p: false };
  return { k: r < 0.65 ? 'and' : 'or', l: gen(d - 1), r: gen(d - 1), p: chance(0.1) };
}
const PREC = { or: 1, and: 2 };
function show(n, ctx = 0) {
  let s;
  if (n.k === 'bare') s = n.s;
  else if (n.k === 'cmp') s = `${n.l} ${n.o} ${n.r}`;
  else if (n.k === 'junk') s = n.s;
  else if (n.k === 'trap') s = `!${n.l} == ${n.r}`;           // GitHub reads (!l) == r
  else if (n.k === 'not') { const c = show(n.c, 9); s = '!' + (n.c.k === 'cmp' || n.c.k === 'and' || n.c.k === 'or' || n.c.k === 'trap' ? `(${show(n.c)})` : c); return s; }
  else { s = `${show(n.l, PREC[n.k])} ${n.k === 'and' ? '&&' : '||'} ${show(n.r, PREC[n.k] + 1)}`; if (ctx > PREC[n.k]) return `(${s})`; }
  return n.p ? `(${s})` : s;
}
const wrap = (n) => (n.k === 'bare' || n.k === 'not' ? n : { ...n, p: false });
// Most expressions are clean; a few carry a token the evaluator does not read, or
// a precedence trap, so the unmodelled paths are exercised too.
function make() {
  const e = gen(DEPTH), r = R();
  if (r < 0.04) return { n: { k: 'and', l: wrap(e), r: { k: 'junk', s: pick(['@', '?', '[0]']) }, p: false }, modelled: false, unreadable: true };
  if (r < 0.08) return { n: { k: 'or', l: wrap(e), r: { k: 'trap', l: pick(UNKREF), r: "'x'" }, p: false }, modelled: false, unreadable: false };
  return { n: e, modelled: true, unreadable: false };
}

// ---- the function under test (the real bash, batched) -----------------------
function extract(file) {
  const t = fs.readFileSync(file, 'utf8').split('\n');
  const fn = t.findIndex((l) => l === 'if_expr_skips_merge_group() {');
  if (fn < 0) throw new Error(`no if_expr_skips_merge_group in ${file}`);
  const end = t.findIndex((l, i) => i > fn && l === '}');
  const v = t.findIndex((l) => l === 'MG_EVAL_VERDICT=""');
  const a = t.findIndex((l) => l.startsWith('MG_EVAL_AWK='));
  const first = [v, a, fn].filter((i) => i >= 0).reduce((x, y) => Math.min(x, y));
  return t.slice(first, end + 1).join('\n');
}
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'mgprop-'));
process.on('exit', () => fs.rmSync(work, { recursive: true, force: true }));
fs.mkdirSync(path.join(work, 'bin'));
if (AWK !== 'awk') {
  const w = spawnSync('sh', ['-c', `command -v ${AWK}`], { encoding: 'utf8' }).stdout.trim();
  if (!w) { console.error(`awk flavour not installed: ${AWK}`); process.exit(2); }
  fs.symlinkSync(w, path.join(work, 'bin', 'awk'));
}
fs.writeFileSync(path.join(work, 'fn.sh'), extract(SCRIPT));
function run(exprs) {
  fs.writeFileSync(path.join(work, 'in.txt'), exprs.join('\n') + '\n');
  const driver = 'source "$1/fn.sh"; while IFS= read -r l; do if_expr_skips_merge_group "$l"; printf "%s\\t%s\\n" "$?" "${MG_EVAL_VERDICT:-NA}"; done <"$1/in.txt"';
  const r = spawnSync('bash', ['-c', driver, 'x', work], { encoding: 'utf8', env: { ...process.env, PATH: `${path.join(work, 'bin')}:${process.env.PATH}` }, maxBuffer: 1 << 26 });
  const lines = r.stdout.split('\n').filter(Boolean).map((l) => l.split('\t'));
  if (r.status !== 0 || lines.length !== exprs.length) { console.error('driver failed:', r.stderr.slice(0, 500)); process.exit(2); }
  return lines.map(([rc, v]) => ({ skip: rc === '0', verdict: v }));
}

// ---- properties -------------------------------------------------------------
function check(text, got, tag) {
  let X = null, C = null, bad = [];
  try { const ast = parse(text); X = exact(ast); try { C = policy(ast).v; } catch (e) { if (!(e instanceof Unmodelled)) throw e; } }
  catch (e) { if (!(e instanceof Unmodelled)) throw e; if (tag.unreadable && !got.skip) bad.push('P4 an expression with an unreadable token is not flagged'); return { X, C, bad }; }
  if (X === 'F' && !got.skip) bad.push('P1 FAIL-OPEN: reference says definitely false, the guard says it runs');
  if (X === 'F' && C !== null && C !== 'F') bad.push('P3 the policy model is more permissive than the exact reading');
  if (tag.modelled && C !== null) {
    if (got.skip !== (C === 'F')) bad.push(`P2 disagreement: policy ${C}, guard ${got.skip ? 'SKIP' : 'RUN'}`);
    if (got.verdict === 'ERR') bad.push('P2 the evaluator rejected a modelled expression');
  }
  return { X, C, bad };
}
function shrink(n0, tag) {
  const fails = (n) => { const t = show(n); const g = run([t])[0]; return check(t, g, tag).bad.length > 0; };
  const subs = (n) => {
    const out = [];
    if (n.p) out.push({ ...n, p: false });
    if (n.k === 'not') out.push(n.c, ...subs(n.c).map((c) => ({ ...n, c })));
    if (n.k === 'and' || n.k === 'or') out.push(n.l, n.r, ...subs(n.l).map((l) => ({ ...n, l })), ...subs(n.r).map((r) => ({ ...n, r })));
    return out;
  };
  let cur = n0;
  for (let again = true; again;) { again = false; for (const c of subs(cur).sort((a, b) => show(a).length - show(b).length)) if (fails(c)) { cur = c; again = true; break; } }
  return show(cur);
}

// ---- main -------------------------------------------------------------------
const t0 = Date.now();
const cases = Array.from({ length: COUNT }, make), texts = cases.map((c) => show(c.n));
const got = run(texts);
const stat = { N: COUNT, X: { T: 0, F: 0, U: 0 }, C: { T: 0, F: 0, U: 0 }, modelled: 0, unmodelled: 0, strict: 0, rejected: 0 };
const failures = [];
cases.forEach((c, i) => {
  const r = check(texts[i], got[i], c);
  if (r.X) stat.X[r.X]++; if (r.C) stat.C[r.C]++;
  c.modelled ? stat.modelled++ : stat.unmodelled++;
  if (got[i].skip && r.X && r.X !== 'F') stat.strict++;
  if (got[i].verdict === 'ERR') stat.rejected++;
  if (r.bad.length) failures.push({ i, text: texts[i], bad: r.bad, c });
});
const secs = ((Date.now() - t0) / 1000).toFixed(1);
log(`script=${path.relative(process.cwd(), SCRIPT)} awk=${AWK} seed=${SEED} depth=${DEPTH}`);
log(`N=${stat.N} modelled=${stat.modelled} unmodelled=${stat.unmodelled} evaluator-ERR=${stat.rejected} runtime=${secs}s`);
log(`exact reference T/F/U = ${stat.X.T}/${stat.X.F}/${stat.X.U}   policy T/F/U = ${stat.C.T}/${stat.C.F}/${stat.C.U}`);
log(`guard stricter than the exact reading (SKIP where X is not F): ${stat.strict}  (the null-like policy; never the other way)`);
if (!failures.length) {
  // A property that holds because nothing was exercised is not a result.
  const vacuous = !(stat.X.T && stat.X.F && stat.X.U && stat.C.T && stat.C.F && stat.modelled >= COUNT / 2);
  if (vacuous) { console.error(`VACUOUS: not every truth value was exercised (X=${JSON.stringify(stat.X)} C=${JSON.stringify(stat.C)})`); process.exit(1); }
  log('PROPERTIES HOLD');
  process.exit(flag('expect-fail') ? 1 : 0);
}
log(`${failures.length} of ${COUNT} expressions violate a property (seed ${SEED}). First shrunk cases:`);
const seen = new Set(), perClass = {};
for (const f of failures) {
  const cls = f.bad[0].slice(0, 2);
  if ((perClass[cls] = perClass[cls] ?? 0) >= 2) continue;
  const min = shrink(f.c.n, f.c);
  if (seen.has(min)) continue; seen.add(min); perClass[cls]++;
  log(`  ${f.bad[0]}\n    expression: ${min}\n    original:   ${f.text}`);
}
log(`violations by property: ${JSON.stringify(failures.reduce((m, f) => { const c = f.bad[0].slice(0, 2); m[c] = (m[c] ?? 0) + 1; return m; }, {}))}`);
process.exit(flag('expect-fail') ? 0 : 1);
