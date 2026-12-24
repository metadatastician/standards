# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# The INDEPENDENT reference for the merge-queue `if:` classifier. It shares no code
# with the guard's recursive-descent parser: it rewrites the text instead.
#   1. strip one ${{ }} wrapper;
#   2. refuse `!` directly before a comparison (GitHub reads !a == b as (!a) == b);
#   3. replace every SAFE atom by T or F (event_name is merge_group, always() is T,
#      cancelled() is F, `true` and `false` are themselves);
#   4. anything but T F ! & | ( ) left over means the text is not SAFE;
#   5. reduce with the boolean tables, in precedence order, until one value is left.
# If the whole text is not SAFE, the top-level || alternatives (outside parentheses,
# brackets, braces and single-quoted literals) are tried: a SAFE alternative that is
# true makes the condition true for any valid remainder (X || true is true).
# MODE=eval (default): one verdict per input line, RUN | SKIP | UNSAFE.
# MODE=subs: the shrink candidates of each input line (one per line).
function ltrim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
# replace each match of re in s by rep (non-overlapping, left to right)
function subst(s, re, rep,   out) {
  out = ""
  while (match(s, re)) { out = out substr(s, 1, RSTART - 1) rep; s = substr(s, RSTART + RLENGTH) }
  return out s
}
function atoms(t,   out, lit, op, rest, v) {
  out = ""
  while (1) {
    if (!match(t, /github\.event_name[ \t]*(==|!=)[ \t]*'[A-Za-z0-9_]+'/)) break
    lit = substr(t, RSTART, RLENGTH)
    op = (lit ~ /==/) ? "==" : "!="
    sub(/^[^']*'/, "", lit); sub(/'$/, "", lit)
    v = (tolower(lit) == "merge_group") ? 1 : 0
    if (op == "!=") v = 1 - v
    out = out substr(t, 1, RSTART - 1) (v ? "T" : "F")
    t = substr(t, RSTART + RLENGTH)
  }
  return out t
}
function reduce_text(s,   t, prev, i, l, r, c) {
  t = ltrim(s)
  if (t ~ /![ \t]*github\.event_name/) return ""
  t = atoms(t)
  t = subst(t, "always[ \t]*\\([ \t]*\\)", "T")
  t = subst(t, "cancelled[ \t]*\\([ \t]*\\)", "F")
  t = subst(t, "true", "T")
  t = subst(t, "false", "F")
  gsub(/[ \t]+/, "", t)
  if (t == "" || t ~ /[^TF!&|()]/) return ""
  while (1) {
    prev = t
    t = subst(t, "\\(T\\)", "T"); t = subst(t, "\\(F\\)", "F")
    if (t != prev) continue
    t = subst(t, "!T", "F"); t = subst(t, "!F", "T")
    if (t != prev) continue
    if (index(t, "T&&T")) { sub(/T&&T/, "T", t); continue }
    if (index(t, "T&&F")) { sub(/T&&F/, "F", t); continue }
    if (index(t, "F&&T")) { sub(/F&&T/, "F", t); continue }
    if (index(t, "F&&F")) { sub(/F&&F/, "F", t); continue }
    # || only where neither operand is bound by an && next to it
    changed = 0
    for (i = 1; i + 3 <= length(t); i++) {
      if (substr(t, i + 1, 2) != "||") continue
      l = substr(t, i, 1); r = substr(t, i + 3, 1)
      if (l !~ /[TF]/ || r !~ /[TF]/) continue
      if (i > 1 && substr(t, i - 1, 1) == "&") continue
      if (substr(t, i + 4, 1) == "&") continue
      t = substr(t, 1, i - 1) ((l == "T" || r == "T") ? "T" : "F") substr(t, i + 4)
      changed = 1; break
    }
    if (!changed) break
  }
  return (t == "T" || t == "F") ? t : ""
}
# split on top-level ||; leaves the pieces in PC[1..n]; -1 when unbalanced / quote open
function split_top(s,   i, n, c, depth, q, piece, np) {
  n = length(s); depth = 0; q = 0; piece = ""; np = 0
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (q) { piece = piece c; if (c == "'") q = 0; continue }
    if (c == "'") { q = 1; piece = piece c; continue }
    if (index("([{", c)) depth++
    else if (index(")]}", c)) { depth--; if (depth < 0) return -1 }
    if (depth == 0 && c == "|" && substr(s, i + 1, 1) == "|") { PC[++np] = piece; piece = ""; i++; continue }
    piece = piece c
  }
  if (q || depth != 0) return -1
  PC[++np] = piece
  return np
}
function verdict(e,   t, v, np, k) {
  t = ltrim(e)
  if (substr(t, 1, 1) == "@") return "UNSAFE"
  if (substr(t, 1, 3) == "${{" && substr(t, length(t) - 1) == "}}" && length(t) >= 5) t = substr(t, 4, length(t) - 5)
  v = reduce_text(t)
  if (v == "T") return "RUN"
  if (v == "F") return "SKIP"
  np = split_top(t)
  if (np > 1) for (k = 1; k <= np; k++) { if (reduce_text(PC[k]) == "T") return "RUN" }
  return "UNSAFE"
}
# shrink candidates: drop one space-separated chunk, or unwrap one balanced paren group
function subs(e,   n, a, i, j, out, k, d, c, st) {
  n = split(e, a, " ")
  for (i = 1; i <= n; i++) {
    out = ""
    for (j = 1; j <= n; j++) if (j != i) out = out (out == "" ? "" : " ") a[j]
    if (out != "") print out
  }
  for (i = 1; i <= length(e); i++) {
    if (substr(e, i, 1) != "(") continue
    d = 0
    for (k = i; k <= length(e); k++) {
      c = substr(e, k, 1)
      if (c == "(") d++
      else if (c == ")") { d--; if (d == 0) { print substr(e, 1, i - 1) substr(e, i + 1, k - i - 1) substr(e, k + 1); break } }
    }
  }
}
BEGIN { FS = "\n"; if (MODE == "") MODE = "eval" }
{ if (MODE == "subs") subs($0); else print verdict($0) }
