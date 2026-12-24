# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
#
# The properties of the differential test (scripts/tests/mg-if-eval-property-test.sh).
# Input, one row per expression, tab separated:
#   TAG  REF  GUARD  EXPRESSION
# TAG from the generator (S safe, N0 near miss with no || to rescue it, N1 near miss
# with ||, R repair shape); REF is the independent reference's verdict; GUARD is the
# classifier's. Verdicts: RUN, SKIP, UNSAFE.
#
#   P1 agreement   GUARD == REF for every row. Inside SAFE that is exactness; outside
#                  it is "never a guess in either direction".
#   P2 closed      TAG N0  =>  GUARD == UNSAFE   (a near miss is never read as RUN or SKIP)
#   P3 total       TAG S   =>  GUARD is RUN or SKIP   (SAFE is never refused)
#   P4 repair      TAG R   =>  GUARD == RUN   (the one-line repair always works)
#
#   -v REPORT=violations  prints  LINE <TAB> CLASS <TAB> MESSAGE <TAB> EXPRESSION
#   -v REPORT=stats       prints the counts and flags a vacuous run
BEGIN { FS = "\t" }
{
  tag = $1; ref = $2; g = $3; e = $4
  for (i = 5; i <= NF; i++) e = e "\t" $i
  n++; cnt[g]++; tags[tag]++
  v = ""
  if (g != ref)              viol(NR, "P1", "guard " g " but reference " ref, e)
  if (tag == "N0" && g != "UNSAFE")        viol(NR, "P2", "near miss classified " g, e)
  if (tag == "S" && g == "UNSAFE")         viol(NR, "P3", "a SAFE expression was refused", e)
  if (tag == "R" && g != "RUN")            viol(NR, "P4", "a repaired expression was " g, e)
}
function viol(l, c, m, x) { nv++; if (REPORT == "violations") print l "\t" c "\t" m "\t" x }
END {
  if (REPORT == "stats") {
    printf "rows=%d RUN=%d SKIP=%d UNSAFE=%d S=%d N0=%d N1=%d R=%d\n", n, cnt["RUN"], cnt["SKIP"], cnt["UNSAFE"], tags["S"], tags["N0"], tags["N1"], tags["R"]
    printf "violations=%d\n", nv
    if (n < 100 || cnt["RUN"] * 10 < n || cnt["SKIP"] * 10 < n || cnt["UNSAFE"] * 10 < n) print "VACUOUS"
  }
}
