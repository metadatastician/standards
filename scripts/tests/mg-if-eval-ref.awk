# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# REFERENCE evaluator for job-level `if:` expressions on a merge_group run, for the
# differential property test (scripts/tests/mg-if-eval-property-test.sh). Written
# from GitHub's documented expression grammar and Kleene's strong three-valued
# tables, NOT from the awk inside scripts/check-required-contexts.sh, so the two can
# disagree. It never reads that awk.
#
#   awk -v MODE=eval -f mg-if-eval-ref.awk   < expressions   # prints  X <TAB> C
#   awk -v MODE=subs -f mg-if-eval-ref.awk   < expression    # prints every sub-term
#
# Grammar, loosest to tightest (GitHub "Evaluate expressions in workflows"):
#   or := and ('||' and)*            and := eq ('&&' eq)*
#   eq := rel (('=='|'!=') rel)*     rel := not (('<'|'<='|'>'|'>=') not)*
#   not := '!' not | primary
#   primary := '(' or ')' | literal | context | name '(' [or {',' or}] ')'
# Facts for event_name == 'merge_group': github.event_name is 'merge_group'; the pull
# request payload and github.event.number are null; github.head_ref and
# github.base_ref are ''; every other context and every function call is UNKNOWN.
# Truth values are T, F, U. Only F is a definite skip.
#
#   X  the exact reading: GitHub's loose equality (null, '' and false all coerce to
#      0, a non-numeric string to NaN, which equals nothing).
#   C  the guard's stated policy: exact, except that a null-like operand (the
#      pull request payload, head_ref, base_ref, the literal null) makes its
#      comparison, truth test and any enclosing negation definitely F. Stricter than
#      GitHub on purpose, so the guard can only err towards flagging.
# "?" means the line cannot be read (X) or lies outside the policy model (C).
function lower(s) { return tolower(s) }
function isnum(s) { return s ~ /^[+-]?[0-9]+(\.[0-9]+)?$/ }
function newnode(k, o, l, r, v) { nn++; K[nn] = k; O[nn] = o; L[nn] = l; R[nn] = r; V[nn] = v; return nn }

# ---- lexer ----
function lex(s,   i, c, j, t, d) {
  nt = 0; i = 1
  sub(/^[ \t]*\$\{\{/, "", s); sub(/\}\}[ \t]*$/, "", s)
  while (i <= length(s)) {
    c = substr(s, i, 1)
    if (c ~ /[ \t]/) { i++; continue }
    if (c == "'") {
      j = i + 1; t = ""
      while (j <= length(s)) {
        if (substr(s, j, 1) == "'") { if (substr(s, j + 1, 1) == "'") { t = t "'"; j += 2; continue } break }
        t = t substr(s, j, 1); j++
      }
      if (j > length(s)) return 0
      TT[++nt] = "s"; TV[nt] = t; i = j + 1; continue
    }
    d = substr(s, i, 2)
    if (d == "&&" || d == "||" || d == "==" || d == "!=" || d == "<=" || d == ">=") { TT[++nt] = "o"; TV[nt] = d; i += 2; continue }
    if (c == "(" || c == ")" || c == "," || c == "!" || c == "<" || c == ">") { TT[++nt] = "o"; TV[nt] = c; i++; continue }
    if (c ~ /[A-Za-z_0-9]/) {
      j = i
      while (j <= length(s) && substr(s, j, 1) ~ /[A-Za-z0-9_.*-]/) j++
      TT[++nt] = "i"; TV[nt] = substr(s, i, j - i); i = j; continue
    }
    return 0
  }
  return 1
}
function isop(v) { return p <= nt && TT[p] == "o" && TV[p] == v }

# ---- parser (precedence climbing) ----
function p_or(   l, r) { l = p_and(); while (!perr && isop("||")) { p++; r = p_and(); l = newnode("or", "||", l, r, "") } return l }
function p_and(   l, r) { l = p_eq(); while (!perr && isop("&&")) { p++; r = p_eq(); l = newnode("and", "&&", l, r, "") } return l }
function p_eq(   l, r, o) { l = p_rel(); while (!perr && (isop("==") || isop("!="))) { o = TV[p++]; r = p_rel(); l = newnode("cmp", o, l, r, "") } return l }
function p_rel(   l, r, o) { l = p_not(); while (!perr && (isop("<") || isop("<=") || isop(">") || isop(">="))) { o = TV[p++]; r = p_not(); l = newnode("cmp", o, l, r, "") } return l }
function p_not(   c) { if (isop("!")) { p++; c = p_not(); return newnode("not", "!", c, 0, "") } return p_primary() }
function p_primary(   t, e, n) {
  if (p > nt) { perr = 1; return 0 }
  t = p++
  if (TT[t] == "s") return newnode("str", "", 0, 0, TV[t])
  if (TT[t] == "o" && TV[t] == "(") { e = p_or(); if (perr || !isop(")")) { perr = 1; return 0 } p++; return e }
  if (TT[t] != "i") { perr = 1; return 0 }
  if (isop("(")) {
    p++
    if (!isop(")")) { p_or(); while (!perr && isop(",")) { p++; p_or() } }
    if (perr || !isop(")")) { perr = 1; return 0 }
    p++; return newnode("call", "", 0, 0, TV[t])
  }
  return newnode("id", "", 0, 0, TV[t])
}

# ---- values: VT is one of s (string), n (null), b (bool), d (number), u (unknown) ----
function prnull(x) { return x ~ /^github\.event\.pull_request$/ || x ~ /^github\.event\.pull_request\./ || x ~ /^github\.event\.number$/ }
function prstr(x) { return x ~ /^github\.(head_ref|base_ref)$/ }
function value(n,   x) {
  if (K[n] == "str") { VT = "s"; VV = V[n]; return }
  if (K[n] == "call") { VT = "u"; VV = ""; return }
  if (K[n] != "id") { x = exact(n); if (x == "U") { VT = "u"; VV = "" } else { VT = "b"; VV = (x == "T") ? 1 : 0 } return }
  x = lower(V[n])
  if (x == "true" || x == "false") { VT = "b"; VV = (x == "true") ? 1 : 0; return }
  if (x == "null") { VT = "n"; VV = ""; return }
  if (x ~ /^[0-9]+(\.[0-9]+)?$/) { VT = "d"; VV = x + 0; return }
  if (x == "github.event_name") { VT = "s"; VV = "merge_group"; return }
  if (prnull(x)) { VT = "n"; VV = ""; return }
  if (prstr(x)) { VT = "s"; VV = ""; return }
  VT = "u"; VV = ""
}
function tonum(t, v,   s) {
  if (t == "n") return 0
  if (t == "b" || t == "d") return v + 0
  s = v; gsub(/^[ \t]+|[ \t]+$/, "", s)
  if (s == "") return 0
  return isnum(s) ? s + 0 : "NaN"
}
function numeq(a, b) { return (a != "NaN" && b != "NaN" && a + 0 == b + 0) }
function loose(t1, v1, t2, v2) {
  if (t1 == "s" && t2 == "s") return lower(v1) == lower(v2)
  if (t1 == "n" && t2 == "n") return 1
  return numeq(tonum(t1, v1), tonum(t2, v2))
}
function truthy(t, v) {
  if (t == "u") return "U"
  if (t == "n") return "F"
  if (t == "s") return (v == "") ? "F" : "T"
  return (v + 0 == 0) ? "F" : "T"
}
function knot(a) { return a == "U" ? "U" : (a == "T" ? "F" : "T") }
function kand(a, b) { return (a == "F" || b == "F") ? "F" : ((a == "U" || b == "U") ? "U" : "T") }
function kor(a, b) { return (a == "T" || b == "T") ? "T" : ((a == "U" || b == "U") ? "U" : "F") }

function exact(n,   a, b, ta, va, x, y, q) {
  if (K[n] == "not") return knot(exact(L[n]))
  if (K[n] == "and") { a = exact(L[n]); b = exact(R[n]); return kand(a, b) }
  if (K[n] == "or") { a = exact(L[n]); b = exact(R[n]); return kor(a, b) }
  if (K[n] == "cmp") {
    value(L[n]); ta = VT; va = VV; value(R[n])
    if (ta == "u" || VT == "u") return "U"
    if (O[n] == "==") return loose(ta, va, VT, VV) ? "T" : "F"
    if (O[n] == "!=") return loose(ta, va, VT, VV) ? "F" : "T"
    x = tonum(ta, va); y = tonum(VT, VV)
    if (x == "NaN" || y == "NaN") return "F"
    q = (O[n] == "<") ? (x + 0 < y + 0) : (O[n] == "<=") ? (x + 0 <= y + 0) : (O[n] == ">") ? (x + 0 > y + 0) : (x + 0 >= y + 0)
    return q ? "T" : "F"
  }
  value(n); return truthy(VT, VV)
}

# ---- the guard's policy (see the header) ----
function nulllike(n,   x) { if (K[n] != "id") return 0; x = lower(V[n]); return prnull(x) || prstr(x) || x == "null" }
function policy(n,   a, b, ta, va) {
  PM[n] = 0
  if (K[n] == "not") { a = policy(L[n]); if (PM[L[n]]) { PM[n] = 1; return "F" } return knot(a) }
  if (K[n] == "and" || K[n] == "or") {
    a = policy(L[n]); b = policy(R[n]); PM[n] = PM[L[n]] || PM[R[n]]
    return (K[n] == "and") ? kand(a, b) : kor(a, b)
  }
  if (K[n] == "cmp") {
    if (nulllike(L[n]) || nulllike(R[n])) { PM[n] = 1; return "F" }
    value(L[n]); ta = VT; va = VV; value(R[n])
    if (ta == "u" || VT == "u") return "U"
    if (O[n] == "==" || O[n] == "!=") return exact(n)
    perr_pol = 1; return "?"
  }
  if (nulllike(n)) { PM[n] = 1; return "F" }
  value(n); return truthy(VT, VV)
}

# ---- printing (for the shrinker): minimal parentheses by binding strength ----
function prec(n) { return K[n] == "or" ? 1 : K[n] == "and" ? 2 : K[n] == "cmp" ? 3 : 4 }
function show(n, ctx,   s) {
  if (K[n] == "str") s = "'" V[n] "'"
  else if (K[n] == "id") s = V[n]
  else if (K[n] == "call") s = V[n] "()"
  else if (K[n] == "not") s = "!" show(L[n], 4)
  else if (K[n] == "cmp") s = show(L[n], 4) " " O[n] " " show(R[n], 4)
  else s = show(L[n], prec(n)) " " O[n] " " show(R[n], prec(n) + 1)
  return (prec(n) < ctx) ? "(" s ")" : s
}
function parse(line) { nn = 0; p = 1; perr = 0; if (!lex(line)) return 0; root = p_or(); if (perr || p <= nt) return 0; return root }
{
  line = $0
  if (!parse(line)) { if (MODE == "eval") print "?\t?"; next }
  if (MODE == "eval") {
    perr_pol = 0; x = exact(root); c = policy(root)
    print x "\t" (perr_pol ? "?" : c)
  } else {
    for (i = 1; i <= nn; i++) if (K[i] != "call") print show(i, 0)
  }
}
