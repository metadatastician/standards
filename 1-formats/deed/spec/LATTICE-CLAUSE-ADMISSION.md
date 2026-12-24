# Lattice clause admission proposal: into the chora deed, as a DRAFT clause profile

24/12/2026. For Jonathan's ruling. Nothing here merges itself.

## The ask, in one paragraph

Admit `(lattice …)` as a clause profile of `repo-deed`
(`<repo>_chora.deed`), DRAFT, in the anchor lane: a new module
`1-formats/deed/spec/abnf/clauses/lattice.abnf`, semantics prose
beside it, fixtures gating only themselves, validator rules in
`deed_lint` behind the profile flag, and no change to
`deed.abnf` v2.0.0, no new doc-head, no filename dispatch change.
Then `lattice/lattice.deed` in prover-images folds into
`prover-images_chora.deed` as its `(lattice …)` clause in that
repo's own PR, restoring one-deed-per-repo, and the standalone
clause-pack file is deleted there, not carried as a second deed.

## Why a clause profile, not a grammar change

- Every lattice clause is already a `clause` under deed.abnf
  v2.0.0 (`clause = "(" symbol *(token-sep (field / clause)) … ")"`).
  A chora deed carrying one passes `deed_lint` unchanged today.
  Admission therefore costs zero breaking change: every v2.0.0
  deed remains a v2.0.0 deed, with or without a lattice.
- The anchor precedent (Q11, A7 S1/J24) settled this shape:
  semantic authority that might have been its own file became a
  clause; ANCHOR.deed was withdrawn. A standalone `lattice.deed`
  is the same mistake in miniature, already labelled as such in
  its own header ("a lattice clause-pack, not a second repo deed").
- A new doc-head would need filename dispatch, a version major,
  and a migration story for one repo's census. Priced and refused.

## The name collision Jonathan must rule on

In standards, "lattice" already names the estate vocabulary
lattice: types, tropes, lattice, universal invariants in
`estate_chora.deed` (`1-formats/deed/README.adoc`). The
prover-images lattice is a provenance graph of nodes and edges.
Same word, two referents, labels are trust-bearing. Options:

A. **Keep `(lattice …)`, disambiguate by placement and schema.**
   Estate lattice lives in `estate-deed`; graph lattice only in
   `repo-deed`, at most one per deed, carrying
   `:schema "hyperpolymath.lattice/1"`. A reader who checks head +
   schema can never confuse them; a reader who greps "lattice"
   still can. Cost: permanent grep ambiguity. Benefit: zero rename
   churn, prover-images continuity, word matches the docs already
   written (LATTICE.adoc, WHY-DEED.adoc).
B. **Rename the clause `(provenance-lattice …)`.** Unambiguous
   everywhere, says what it is (edges carry provenance). Cost:
   rename in prover-images deed, generator, Idris2 module, docs;
   "lattice" in prose then points at a clause spelled differently.
C. **Rename to `(census …)`.** Shortest honest name for what it
   asserts (a dated census with denominators). Cost: loses the
   graph connotation, largest prose churn, new word to teach.

Recommendation: A, with the schema string mandatory and the
semantics doc opening with the disambiguation sentence. If
Jonathan prefers B, the packet is a rename away; C only if he
wants the census framing to lead. This is his ruling, recorded in
the PR, not Kenneth's default silently applied.

## Placement and shape rules (validator-enforced)

1. At most one `(lattice …)` clause, top level of `repo-deed`
   only. Nested, or in any other head: reject. (Anchor rule,
   same wording.)
2. `:schema "hyperpolymath.lattice/1"` exactly once; a reader
   refuses a major it does not know.
3. `:canonical-name`, `:repo`, `:repo-head`, `:generated` each
   exactly once. `:repo` is informative only; identity is the
   chora's `:repo-uuid`, never restated as authority here.
4. Nodes before edges is presentation, not semantics; order of
   fields and clauses is not semantic (deed.abnf form rule).
   Generators emit nodes-then-edges for diff legibility.
5. Closed vocabularies in /1: node kinds `repository`,
   `registry`, `image`, `absent-project`; rels `defines-recipe`,
   `published-in`, `not-yet-published-in`, `does-not-contain`.
   Extension is a profile minor with semantics prose first.
   (Closes the Idris2 free-string rel gap at validator level;
   schema tightening is a follow-up slice, not claimed here.)
6. Semantic rules ABNF cannot express, validator must: unique
   node ids; every edge endpoint declared; provenance non-empty;
   image nodes carry digest of exact shape and non-image nodes
   carry none; per image×registry exactly one publication rel;
   `does-not-contain` only repository→absent-project;
   `defines-recipe` only repository→image; publication rels only
   image→registry. Each rule has an invalid fixture (8 supplied).
7. Unknown fields inside node/edge: reject in /1. The bendy-Scheme
   risk is dialect drift; the profile is the spine. New fields
   arrive by profile version, with semantics, or not at all.

## ABNF module

`abnf/lattice.abnf` in this packet, staged for
`1-formats/deed/spec/abnf/clauses/lattice.abnf`. It borrows
`string`, `symbol`, `token-sep` from deed.abnf unchanged, follows
anchor.abnf header conventions (SPDX, DRAFT status, ruling line
left for Jonathan's ruling reference), and marks every
validator-enforced rule SEMANTIC in comments, as the estate
grammar already does. It grammars the prover-images instance
exactly: field sets per node kind are the union actually used
(13 image nodes share one field set; absent nodes carry
`:status` only beyond id/kind/label).

## Fixtures

Valid (3): minimal one-image census; full-shape excerpt (repo +
2 registries + 1 image + 1 absent, all 4 rels); empty-edge census
(nodes declared, no edges yet — legal, asserts census only).
Invalid (8), one rule each: dangling endpoint; duplicate node id;
image without digest; digest on absent-project; both publication
rels for one image×registry; unknown rel; unknown node kind;
lattice nested inside another clause. Fixtures are whole
`repo-deed` forms so grammar-vs-gate differential can run them
unchanged. DRAFT scope: these fixtures gate the profile; no
caller's committed deeds are gated by lattice rules until
ratification (anchor wording, deliberately reused).

## Migration: prover-images, after admission

1. Standards PR lands profile + fixtures (DRAFT). No repo changes.
2. prover-images PR: fold clause-pack into
   `prover-images_chora.deed`, delete `lattice/lattice.deed`,
   point `generate-lattice.py` at the chora clause, regenerate
   JSON/JSON-LD/index/llms.txt, validator denominators unchanged
   (21/44/13) as the receipt that nothing moved but location.
3. Idris2 schema: rel/kind closed-vocabulary tightening and CI
   typecheck with the pinned idris2 image are separate slices,
   packeted, not smuggled into either PR.

## What admission does not do

It does not ratify the profile, flip any lane to enforce, certify
any edge true, or oblige any other repo to carry a lattice.
Repos without a census to record carry no clause and lose
nothing. That asymmetry is the point: admission makes the clause
*legal and checkable*, adoption stays per-repo and priced.
