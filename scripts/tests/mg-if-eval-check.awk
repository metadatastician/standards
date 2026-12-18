# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# The properties of the differential test (scripts/tests/mg-if-eval-property-test.sh).
# Input, one row per expression, tab separated:
#   TAG  X  C  RC  VERDICT  EXPRESSION
# TAG from the generator (M modelled, J unreadable token, T precedence trap); X and C
# from mg-if-eval-ref.awk (T, F, U, or ? when unreadable / outside the policy);
# RC is the function's return (0 = it says SKIP, 1 = it says the job runs); VERDICT
# is the evaluator's own answer (SKIP, RUN, ERR, or NA for a version that has none).
#
#   P1 fail-closed   X == F  =>  SKIP.
#   P2 agreement     TAG M, C known  =>  SKIP iff C == F, and the evaluator did not ERR.
#   P3 policy bound  X == F  =>  C == F   (the policy model is never more permissive).
#   P4 unreadable    TAG J, X == ?   =>  SKIP.
#
#   -v REPORT=violations  prints  LINE <TAB> CLASS <TAB> MESSAGE <TAB> EXPRESSION
#   -v REPORT=stats       prints the counts
BEGIN { FS = "\t" }
{
  tag = $1; x = $2; c = $3; skip = ($4 == 0); verdict = $5; e = $6; n++
  if (x != "?") xc[x]++
  if (c != "?") cc[c]++
  tag == "M" ? mod++ : unmod++
  if (verdict == "ERR") rej++
  if (skip && x != "F" && x != "?") strict++
  msg = ""; cls = ""
  if (x == "?") {
    if (tag == "J" && !skip) { cls = "P4"; msg = "an expression with an unreadable token is not flagged" }
  } else {
    if (x == "F" && !skip) { cls = "P1"; msg = "FAIL-OPEN: the reference says definitely false, the guard says it runs" }
    else if (x == "F" && c != "?" && c != "F") { cls = "P3"; msg = "the policy model is more permissive than the exact reading" }
    else if (tag == "M" && c != "?" && skip != (c == "F")) { cls = "P2"; msg = "disagreement: policy " c ", guard " (skip ? "SKIP" : "RUN") }
    else if (tag == "M" && c != "?" && verdict == "ERR") { cls = "P2"; msg = "the evaluator rejected a modelled expression" }
  }
  if (cls != "") { bad++; byc[cls]++; if (REPORT == "violations") printf "%d\t%s\t%s\t%s\n", NR, cls, msg, e }
}
END {
  if (REPORT == "stats") {
    printf "N=%d modelled=%d unmodelled=%d evaluator-ERR=%d\n", n, mod, unmod, rej
    printf "exact reference T/F/U = %d/%d/%d   policy T/F/U = %d/%d/%d\n", xc["T"], xc["F"], xc["U"], cc["T"], cc["F"], cc["U"]
    printf "guard stricter than the exact reading (SKIP where X is not F): %d (the null-like policy; never the other way)\n", strict
    printf "violations=%d P1=%d P2=%d P3=%d P4=%d\n", bad, byc["P1"], byc["P2"], byc["P3"], byc["P4"]
    # A property that holds because nothing was exercised is not a result.
    if (!bad && !(xc["T"] && xc["F"] && xc["U"] && cc["T"] && cc["F"] && mod >= n / 2)) print "VACUOUS"
  }
  exit 0
}
