# Node and edge semantics: what a lattice clause asserts, and what falsifies it

24/12/2026. Scope: the lattice as instantiated in prover-images
(21 nodes, 44 edges) and proposed for general admission. Every
assertion below carries its falsifier. An assertion without a
falsifier is decoration and does not belong in a deed.

## 0. The frame

A `(lattice …)` clause is a descriptile: it says what the repo
*is* connected to, not what it promises. Promises are contractiles
(K9). A lattice edge is therefore a claim about the world at a
stated provenance, not a commitment. If the world moves, the edge
becomes false and must be edited; it is never "breached".

Three frame rules govern every node and edge:

1. **Closed node set, open world.** An edge endpoint must be a
   declared node (validator + Idris2 `EdgeOk`). But absence of a
   node asserts nothing about the world: the lattice is a census
   of what the maintainer chose to record, with denominator stated
   (`:generated` date, `:repo-head`). Unrecorded is unknown, not
   absent. The one exception is explicit: `absent-project` nodes
   plus `does-not-contain` edges, which exist precisely to make a
   *recorded* absence auditable (see 2.4).
2. **Provenance is part of the assertion.** Every edge carries
   `:provenance`. The assertion is not "X rel Y" but "X rel Y, as
   evidenced by P". An edge whose provenance cannot be re-run or
   re-read is stale, and staleness is a defect, not a nuance.
   Provenance strings must name a checkable thing: a tree, a
   manifest fetch, a packet, a table. "Known" is not provenance.
3. **Time is in the clause, not in the reader's head.**
   `:generated` and `:repo-head` pin the census. An edge true at
   that head may be false at the next; the deed does not claim
   otherwise. Consumers cite digest + date, never kind name alone
   (receipt rule: the fibre is carried by the receipt).

## 1. Node kinds: what declaring a node asserts

Declaring a node asserts: *this thing is in the census, under this
id, of this kind.* It asserts nothing else by itself; all relations
live on edges. Ids are unique within the clause (duplicate id =
invalid, Idris2 `NoDupIds`) and are namespaced by kind prefix
(`repo:`, `registry:`, `image:`, `absent:`) so an id cannot drift
kind silently.

### 1.1 `repository` (1 in prover-images)

Asserts: the census is anchored to this repo at `:head`.
Falsified by: the head not existing in that repo, or the clause
living in a different repo's chora deed than the node names.
Does not assert: ownership, canonical-forge status, or health.
Those are `(identity …)`, `(forges …)`, `(status …)` facts; the
lattice must not restate them (one home per fact).

### 1.2 `registry` (2)

Asserts: this registry namespace is a place publication is claimed
or denied about. Falsified by: the namespace not resolving as
named. Does not assert: that anything is published there (that is
edges), nor that the maintainer controls it. The prover-images
pair is the honest case: `ghcr-hyperpolymath` (detached, pulls
verified) and `ghcr-stuff-of-awe` (0/13) are both nodes, so the
denial has somewhere to attach.

### 1.3 `image` (13)

Asserts: a container image identity exists with exactly this
`:digest` (`sha256:` + 64 lower-case hex; shape proved in Idris2
`DigestShape`), this `:pin`, `:arch`, `:uid`, `:recipe`,
`:controls`. The digest is the identity; `:label` and `:tag-observed`
are observations, never identity, because tags move.
Falsified by: manifest fetch at the digest failing, digest
mismatch, recipe path absent at `:repo-head`, controls path absent.
Does not assert: that the image is safe, current, scanned, or
fit for any purpose. `:stance` and `:role` are classification,
falsified only by maintainer reclassification, and must never be
read as capability claims (e.g. Agda `:stance "cubical-mode"` is
mode in the binary, not the cubical library installed; exact
distinctions stated precisely or not at all).

### 1.4 `absent-project` (5)

Asserts: this project is *known to the census and has no image
recipe here* (`:status "no-image-recipe"`). This is the
absence-as-data move: in prose it is a paragraph someone forgets
to update; as a node it is countable (5) and its removal is a diff.
Falsified by: a recipe for it appearing in the tree (then the node
must be promoted to `image` or deleted in the same PR), or the
project never having been in scope (then it was never a census
fact). Does not assert: that the project should have an image,
that it lacks images elsewhere, or any judgement of it.
An absent-project node must carry no `:digest` (Idris2 `AbsentOk`);
a digest on an absent node is a contradiction the validator
rejects, not a curiosity.

## 2. Relations: what each `:rel` asserts and what falsifies it

The relation vocabulary is closed in v1: four rels. A new rel is a
profile version bump with semantics written here first, never a
free string (free strings are how dialect drift starts; the Idris2
schema currently accepts any non-empty rel, which is a known gap
the admission proposal closes at validator level).

### 2.1 `defines-recipe` — repository → image (13)

Asserts: at `:repo-head`, the tree contains the recipe named by
the image node's `:recipe`, and that recipe is the definition of
the image (not a copy, not a pointer elsewhere).
Falsified by: path absent at head; recipe building a different
pin than `:pin` declares; recipe present but superseded by another
definition the lattice does not name.
Does not assert: that the recipe builds, that it built the
published digest, or that CI runs it. Build evidence is a CI
receipt, not a lattice edge. Conflating "defines" with "built"
is the exact false-receipt failure this format exists to prevent.

### 2.2 `published-in` — image → registry (13)

Asserts: at provenance time, an anonymous manifest fetch at the
image's `:reference` (digest-pinned) succeeded in that registry.
Provenance in prover-images: "GHCR anonymous manifest 24/12/2026".
Falsified by: re-running the fetch and getting 401/403/404, or a
manifest whose digest differs. This is the strongest rel in the
set because its falsifier is one command anyone can run.
Does not assert: pullability tomorrow, tag stability, signature,
provenance attestation, or that the registry is the canonical
home. `published-in` the detached hyperpolymath namespace is true
and simultaneously not the desired end state; the lattice records
both facts without smoothing either.

### 2.3 `not-yet-published-in` — image → registry (13)

Asserts: at provenance time, publication in that registry was
attempted or checked and is not there, for the reason provenance
names ("GHCR token 403 0/13, REATTACH-PACKET"). The "not-yet" is
load-bearing: it asserts a blocked intention, not a permanent
absence and not indifference.
Falsified by: the image appearing in that registry (edge must flip
to `published-in` in the same change that publishes, or the deed
lies by omission), or the blocking reason being withdrawn (then
"not-yet" is stale even if still unpublished).
Does not assert: a date by which it will publish. A lattice edge
is not a promise; the publish gate belongs in a contractile or a
packet, and duplicating it here would create two homes for one
commitment.
Invariant: for a given image and registry, exactly one of
`published-in` / `not-yet-published-in` may hold. Both present, or
a registry node with neither for an image the census claims to
cover, is invalid. Denominator discipline: 13 images × 2 registries
= 26 publication edges, and the count is checkable by eye.

### 2.4 `does-not-contain` — repository → absent-project (5)

Asserts: the repo contains no recipe/image for this project, and
this absence is recorded deliberately against a named source
("README estate table").
Falsified by: a recipe appearing (see 1.4), or the source table
dropping the project (then the absence is no longer a census fact
and the node should go).
Does not assert: that containment is desired, planned, or refused.
It is the negative space that makes the positive census honest:
13 present + 5 recorded absent is a denominator; 13 present alone
is a boast.

## 3. What the whole clause asserts, and its falsifier

Together: *at `:repo-head` on `:generated`, this repo defines
recipes for exactly these 13 images, each published in registry A
and not yet in registry B for the stated reason, and contains no
recipe for these 5 named projects.* Falsified by any single edge
falsifier above, or by a recipe in the tree with no image node
(census incompleteness: the validator should count recipe paths
against image nodes where the repo layout makes that mechanical,
and say SKIPPED where it does not; skipped is never pass).

What it never asserts, at any version: safety, fitness, freshness
beyond `:generated`, upstream truth of pins, or that generated
projections (JSON, JSON-LD, index, llms.txt) are fresher than the
last generator run. Projections are generated, not promised; if a
projection and the clause disagree, the clause wins and the
projection is regenerated, never hand-patched.
