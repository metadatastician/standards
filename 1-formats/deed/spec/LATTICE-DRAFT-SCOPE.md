# DRAFT scope: what ratifying the lattice profile would and would not do

24/12/2026. The word DRAFT does real work in this estate or it is
a label that destroys trust. This note fixes its scope for the
lattice profile, following the anchor/A7 pattern already in
standards (`clauses/anchor.abnf` DRAFT; tools README: "CI gates
only its own fixtures until the owner ratifies A7; it does not yet
run over a caller's committed deeds").

## DRAFT means, exactly

1. **Legal to write, not required anywhere.** A repo may carry a
   `(lattice …)` clause in its chora deed. No repo must. No lane
   goes red for lacking one; grey/no-files is a verdict, not a
   failure.
2. **Fixtures gate the profile, profile does not gate callers.**
   The 3 valid / 8 invalid fixtures must pass/fail as labelled in
   standards CI, including grammar-vs-gate differential where the
   harness supports clause modules. Lattice rules do not run over
   any consumer repo's committed deeds while DRAFT.
3. **Advisory where it runs at all.** If a consumer opts in early
   (prover-images is the candidate), findings are warnings.
   Enforce flip is Jonathan's per-repo decision, after green
   grids, never bundled into admission.
4. **Semantics are the contract being tested.** DRAFT is the
   period where `01-node-edge-semantics.md` can be wrong cheaply:
   a rel whose falsifier turns out un-runnable, a kind that
   splits, a field nobody maintains. Changes in DRAFT are profile
   edits with changelog lines; after ratification they are
   version bumps with migration.
5. **No claim upgrades.** DRAFT admission does not make the
   Idris2 schema CI-checked, any edge true, any projection fresh,
   or .deed adopted externally. Each of those keeps its own
   receipt or its own honest label.

## Ratification: the owner act and its criteria

Ratifying is Jonathan's explicit ruling, recorded with date and
reference in the module header (replacing PENDING), as A7 rulings
are recorded for anchor. Suggested criteria, all checkable:

- Name collision ruled (options A/B/C in admission proposal) and
  the losing names not used anywhere in the estate for this clause.
- One real consumer folded in: prover-images chora carries the
  clause, standalone clause-pack deleted, denominators unchanged
  (21 nodes / 44 edges / 13 images at fold time, or the delta
  explained in that PR).
- Fixtures green in standards CI over at least one full run with
  denominators stated (valid 3/3 pass, invalid 8/8 fail for the
  named rule, not for an incidental parse error).
- Validator rules implemented in `deed_lint` behind the profile,
  or ratification explicitly scoped to grammar+fixtures only with
  validator as a named follow-up. No silent gap between profile
  text and gate behaviour: grammar-vs-gate differential is the
  guard, and its result is stated either way.
- Semantics doc reviewed against one adversarial pass: every rel
  still has a runnable falsifier; no assertion without one.

## What ratification changes, and what it still does not

Changes: lattice rules may run over callers' committed deeds
(advisory first, enforce per repo by owner flip); profile changes
become versioned; other repos may adopt against a stable /1.
Still does not: oblige adoption, certify edge truth, merge
anything, or pull Joshua in before 16/01/2027. Review while
Joshua is free is owner-merge with green checks and an
orienteering receipt, per standing ruling.

## Exit and failure, stated in advance

If DRAFT shows the clause is wrong (semantics unmaintainable,
generator burden exceeds drift saved, name collision unresolvable
in practice), the exit is: delete the module and fixtures from
standards, prover-images keeps its clause-pack as a repo-local
file with generated projections, consumers of JSON/JSON-LD/llms.txt
notice nothing. That exit must stay cheap, which is why admission
touches no grammar major, no dispatch, and no other clause.
A DRAFT that cannot be withdrawn was never a draft.
