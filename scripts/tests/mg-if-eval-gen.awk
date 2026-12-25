# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# Seeded generator for the differential test of the merge-queue `if:` classifier
# (scripts/tests/mg-if-eval-property-test.sh). Output, one per line: TAG <TAB> EXPRESSION.
#   S   built only from the SAFE grammar (docs/MERGE-QUEUE-IF-GRAMMAR.adoc)
#   N0  a SAFE tree with ONE leaf replaced by a near miss, joined only with && and !,
#       so no top-level || alternative can rescue it: must be UNSAFE
#   N1  the same, but || is allowed, so an alternative may rescue it (no fixed verdict)
#   R   repair shape: ( balanced near-miss text ) || SAFE-true, or the other order: must be RUN
# Draws are made in separate statements: awk's evaluation order inside one
# expression is unspecified, and the same seed must give the same text under gawk and mawk.
# -v SEED=n -v COUNT=n -v DEPTH=n
function rnd(n) { return int(rand() * n) }
function pick(list, n,   a, k) { k = split(list, a, "|"); return a[1 + rnd(k)] }
function sp(   k) { k = rnd(4); return (k == 0) ? "" : (k == 3) ? "  " : " " }
function word(   w) { w = pick("merge_group|merge_group|pull_request|push|schedule|Merge_Group|a1"); return w }
function atom(   k, op, w, sa, sb) {
  k = rnd(10)
  if (k < 5) {
    if (rnd(2)) op = "=="; else op = "!="
    w = word(); sa = sp(); sb = sp()
    return "github.event_name" sa op sb "'" w "'"
  }
  if (k == 5) return "always()"
  if (k == 6) return "cancelled()"
  if (k == 7) return "true"
  if (k == 8) return "false"
  return "github.event_name == 'merge_group'"
}
# `!` may not directly precede a comparison (it would read as (!a) == b): parenthesise
function bang(a) { return (index(a, "github.event_name") == 1) ? "!(" a ")" : "!" a }
function safe(d,   k, a, b, o) {
  if (d <= 0) return atom()
  k = rnd(7)
  if (k == 0) return atom()
  if (k == 1) { a = safe(d - 1); return bang(a) }
  if (k == 2) { a = safe(d - 1); return "(" a ")" }
  if (k == 3) { a = safe(d - 1); return "!(" a ")" }
  o = sp(); a = safe(d - 1); b = safe(d - 1)
  if (k == 4 || k == 5) return a o "&&" o b
  return a o "||" o b
}
# no ||, so the near miss cannot be rescued by an alternative
function safe_and(d,   k, a, b) {
  if (d <= 0) return atom()
  k = rnd(5)
  if (k == 0) return atom()
  if (k == 1) { a = safe_and(d - 1); return bang(a) }
  if (k == 2) { a = safe_and(d - 1); return "(" a ")" }
  a = safe_and(d - 1); b = safe_and(d - 1)
  return a " && " b
}
function near(   k) {
  k = rnd(34)
  if (k == 0)  return "github.ref == 'refs/heads/main'"
  if (k == 1)  return "github.event.pull_request.draft"
  if (k == 2)  return "contains(github.ref, 'x')"
  if (k == 3)  return "success()"
  if (k == 4)  return "inputs.x"
  if (k == 5)  return "needs.a.result == 'success'"
  if (k == 6)  return "github.event_name == 1"
  if (k == 7)  return "'merge_group' == github.event_name"
  if (k == 8)  return "github.event_name == 'a b'"
  if (k == 9)  return "github.event_name == \"merge_group\""
  if (k == 10) return "Always()"
  if (k == 11) return "ALWAYS()"
  if (k == 12) return "null"
  if (k == 13) return "0"
  if (k == 14) return "1"
  if (k == 15) return "github.event_name"
  if (k == 16) return "github.event_name = 'x'"
  if (k == 17) return "github.event_name === 'x'"
  if (k == 18) return "!github.event_name == 'x'"
  if (k == 19) return "always"
  if (k == 20) return "always(1)"
  if (k == 21) return "cancelled("
  if (k == 22) return "true false"
  if (k == 23) return "@"
  if (k == 24) return "github.event_name == ''"
  if (k == 25) return "github.event_name == 'x-y'"
  if (k == 26) return "github.event_name == merge_group"
  if (k == 27) return "github.run_number >= 3"
  if (k == 28) return "failure()"
  if (k == 29) return "vars.X == 'y'"
  if (k == 30) return "github.event_name == 'merge_group' &"
  if (k == 31) return "( always()"
  if (k == 32) return "always() )"
  if (k == 33) return "${{ ${{ always() }} }}"
  return "x"
}
# replace one SAFE atom (the first, last or a random one) by a near miss
function with_near(s, nq,   pos, len, k, i, c, found, cnt, target, st, en) {
  # find atom spans: we replace the whole text of one atom token sequence by locating
  # one of the known atom spellings at a random occurrence
  cnt = 0
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i)
    if (index(c, "always()") == 1) { cnt++; sp_s[cnt] = i; sp_e[cnt] = i + 7 }
    else if (index(c, "cancelled()") == 1) { cnt++; sp_s[cnt] = i; sp_e[cnt] = i + 10 }
    else if (index(c, "true") == 1) { cnt++; sp_s[cnt] = i; sp_e[cnt] = i + 3 }
    else if (index(c, "false") == 1) { cnt++; sp_s[cnt] = i; sp_e[cnt] = i + 4 }
    else if (index(c, "github.event_name") == 1) {
      en = i + 16
      while (en <= length(s) && substr(s, en, 1) != "'") en++
      en++
      while (en <= length(s) && substr(s, en, 1) != "'") en++
      cnt++; sp_s[cnt] = i; sp_e[cnt] = en
    }
  }
  if (cnt == 0) return nq
  target = 1 + rnd(cnt)
  return substr(s, 1, sp_s[target] - 1) nq substr(s, sp_e[target] + 1)
}
BEGIN {
  srand(SEED + 0)
  if (COUNT == "") COUNT = 1000
  if (DEPTH == "") DEPTH = 4
  for (n = 0; n < COUNT; n++) {
    kind = rnd(10)
    d = rnd(DEPTH + 1)
    if (kind < 4) {
      e = safe(d); w = rnd(3)
      if (w == 0) e = "${{" sp() e sp() "}}"
      print "S\t" e
    } else if (kind < 6) {
      e = safe_and(d); q = near(); e = with_near(e, q)
      print "N0\t" e
    } else if (kind < 8) {
      e = safe(d); q = near(); e = with_near(e, q)
      print "N1\t" e
    } else {
      a = pick("github.event_name == 'merge_group'|always()|true|!cancelled()|github.event_name != 'push'")
      q = near()
      while (index(q, "cancelled(") == 1 || q == "( always()" || q == "always() )") q = near()
      b = with_near(safe(d), q)
      if (rnd(2)) e = "(" b ") || " a
      else e = a " || (" b ")"
      print "R\t" e
    }
  }
  # a handful of hand-written shapes the random draw rarely reaches
  print "N0\tgithub.ref == ' || always() || '"
  print "N0\t@block: >-"
  print "N0\t@quoted: 'x'"
  print "N0\tcontains(github.ref, ' || github.event_name == ''merge_group'' ') || github.run_number > 1"
  print "N0\tx[a || github.event_name == 'merge_group' || b]"
  print "N0\tcontains(github.ref, 'x') && (a || github.event_name == 'merge_group')"
}
