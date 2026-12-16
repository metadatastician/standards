# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# Seeded generator of job-level `if:` expressions for the differential property
# test (scripts/tests/mg-if-eval-property-test.sh).
#
#   awk -v SEED=20261216 -v COUNT=3000 -v DEPTH=4 -f mg-if-eval-gen.awk
#
# One line per expression: TAG <TAB> EXPRESSION.
#   M  modelled: built only from the grammar the evaluator claims to cover.
#   J  carries a token nothing can read (the guard must treat it as a skip).
#   T  carries a precedence trap `!x == 'y'` (GitHub reads it as `(!x) == 'y'`).
# The random source is a Park-Miller generator in plain double arithmetic, so a
# seed yields the same expressions under gawk, mawk and BSD awk (awk's own rand()
# differs between them).
function rnd() { SEEDV = (SEEDV * 48271) % 2147483647; return SEEDV / 2147483647 }
function pick(a, n) { return a[int(rnd() * n) + 1] }
function chance(p) { return rnd() < p }
# atom() returns the text and leaves its binding strength in AP (4 bare, 3 comparison).
function atom(   r, a, b, c) {
  r = rnd()
  if (r < 0.30) { a = pick(EQ, 2); b = chance(0.8); c = b ? "'" pick(EVENT, 3) "'" : pick(EVLIT, 3); AP = 3; return "github.event_name " a " " c }
  if (r < 0.45) { AP = 4; return pick(PRR, 5) }
  if (r < 0.55) { a = pick(PRR, 5); b = pick(EQ, 2); c = pick(LIT, 6); AP = 3; return a " " b " " c }
  if (r < 0.70) { AP = 4; return pick(CALLS, 6) }
  if (r < 0.78) { AP = 4; return pick(UNK, 6) }
  if (r < 0.88) { a = pick(UNK, 6); b = pick(EQ, 2); c = pick(UNKRHS, 4); AP = 3; return a " " b " " c }
  if (r < 0.93) { a = pick(UNK, 6); b = pick(REL, 4); c = pick(NUM, 2); AP = 3; return a " " b " " c }
  if (r < 0.97) { AP = 4; return pick(BOOL, 5) }
  if (r < 0.985) { AP = 3; return pick(LITCMP, 11) }
  AP = 4; return "null"
}
# gen(d, ctx): text of an expression that binds at least as tightly as ctx
# (or 1, and 2, comparison 3, bare or negation 4); wrapped in parentheses when
# it does not, and now and then when it need not.
function gen(d, ctx,   r, t, p, w, l) {
  if (d == 0 || chance(0.25)) { t = atom(); p = AP }
  else {
    r = rnd()
    if (r < 0.30)      { t = "!" gen(d - 1, 4); p = 4 }
    else if (r < 0.65) { l = gen(d - 1, 2); t = gen(d - 1, 3); t = l " && " t; p = 2 }
    else               { l = gen(d - 1, 1); t = gen(d - 1, 2); t = l " || " t; p = 1 }
  }
  w = (p < ctx) || (p < 4 && chance(0.1)) || (p == 4 && substr(t, 1, 1) != "!" && chance(0.03))
  return w ? "(" t ")" : t
}
BEGIN {
  SEEDV = SEED % 2147483647; if (SEEDV <= 0) SEEDV = 1
  if (DEPTH == "") DEPTH = 4
  split("==|!=", EQ, "|"); split("merge_group|pull_request|push", EVENT, "|")
  split("null|true|''", EVLIT, "|")
  split("github.event.pull_request.draft|github.event.pull_request.head.ref|github.event.number|github.head_ref|github.base_ref", PRR, "|")
  split("inputs.x|needs.a.result|vars.V|github.run_number|github.ref|matrix.os", UNK, "|")
  split("cancelled()|always()|success()|failure()|contains(github.ref, 'x')|hashFiles('a')", CALLS, "|")
  split("'x'|'main'|''|true|false|null", LIT, "|")
  split("'success'|'x'|''|true", UNKRHS, "|")
  split("<|<=|>|>=", REL, "|"); split("3|10", NUM, "|"); split("true|false|0|1|3", BOOL, "|")
  split("false != ''|'' == false|0 == false|1 == '1'|'a  b' == 'a b'|true == 1|'x' == true|0 != ''|3 == 3.0|'abc' == 'ABC'|true != 'true'", LITCMP, "|")
  split("@|?|[0]", JUNK, "|")
  for (i = 1; i <= COUNT; i++) {
    e = gen(DEPTH, 0); r = rnd()
    j = pick(JUNK, 3); u = pick(UNK, 6)
    if (r < 0.04)      printf "J\t(%s) && %s\n", e, j
    else if (r < 0.08) printf "T\t(%s) || !%s == 'x'\n", e, u
    else               printf "M\t%s\n", e
  }
}
