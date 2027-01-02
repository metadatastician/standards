-- SPDX-License-Identifier: MPL-2.0
{-# OPTIONS --safe --without-K #-}
-- Zigzag testing proof scaffold (machine-checked mirror).
-- Checked with Agda 2.9.0, no postulates, no stdlib, under both
-- (1) --safe --without-K (this file pragma): exit 0, no warnings; and
-- (2) full Cubical --safe --cubical --without-K, both as a file
--     pragma on a copy and as a global CLI flag on this file as-is:
--     exit 0, no warnings either way.  The global flag is safe here
--     only because this scaffold imports nothing (no stdlib); applied
--     repo-wide it would pull standard-library modules into Cubical
--     mode, which is known to fail (Data.Fin.Permutation, exit 42,
--     MetaManifold check 13/12/2026) -- per-file pragma is the route
--     in a repository, global flag only for this standalone file.
-- gradeA-sound is proved via an explicit Bool code for Grade, avoiding
-- indexed matching on / injectivity of the gradeA constructor (the
-- previous proof drew UnsupportedIndexedMatch under Cubical).
-- Re-checked 14/12/2026. See paper Appendix A.1.
-- The Idris 2 port (ZigzagScaffold.idr) is structurally identical but
-- UNCHECKED in this environment (no Idris 2 compiler available).
module ZigzagScaffold where

data ⊥ : Set where
⊥-elim : {A : Set} → ⊥ → A
⊥-elim ()

data _≡_ {A : Set} (x : A) : A → Set where
  refl : x ≡ x

cong : {A B : Set} (f : A → B) {x y : A} → x ≡ y → f x ≡ f y
cong f refl = refl

sym : {A : Set} {x y : A} → x ≡ y → y ≡ x
sym refl = refl

data Bool : Set where true false : Bool

-- Bool discriminator, for constructor-distinctness without indexed
-- matching: transport along an equality of Bools.
data ⊤ : Set where tt : ⊤
IsTrue : Bool → Set
IsTrue true  = ⊤
IsTrue false = ⊥

transport-IsTrue : {b c : Bool} → b ≡ c → IsTrue b → IsTrue c
transport-IsTrue refl x = x

false≢true : false ≡ true → ⊥
false≢true eq = transport-IsTrue (sym eq) tt

infixr 20 _∧b_
_∧b_ : Bool → Bool → Bool
true ∧b b = b
false ∧b _ = false

data Nat : Set where zero : Nat; suc : Nat → Nat

record Σ (A : Set) (B : A → Set) : Set where
  constructor _,_
  field fst : A; snd : B fst
open Σ public

----------------------------------------------------------------------
-- 1. Formal model: aspects, states, events, steps, invariants
----------------------------------------------------------------------
-- A zigzag system is parameterised by its aspect inventory, state and
-- event types, a step relation, the aspects each event touches, and
-- the invariant each aspect owns.  Nothing here assumes the executor
-- agrees with the model: correspondence is a separate assumption (§6).

module Model
  (Aspect State Event : Set)
  (Step    : State → Event → State → Set)     -- model transition relation
  (Touched : Event → Aspect → Set)            -- aspects an event exercises
  (Inv     : Aspect → State → Set)            -- invariant owned by aspect
  where

  -- Global invariant: every aspect's invariant holds.
  AllInv : State → Set
  AllInv s = (a : Aspect) → Inv a s

  -- A route is a finite, model-valid sequence of steps (inductive, so
  -- an unlisted transition is unrepresentable, cf. paper §5.1).
  data Route : State → State → Set where
    done : {s : State} → Route s s
    cons : {s s' s'' : State} {e : Event}
         → Step s e s' → Route s' s'' → Route s s''

  -- Per-step assertion discipline: invariants hold at every
  -- intermediate state of the route, not only at the end (paper §4.2).
  data Checked : {s t : State} → Route s t → Set where
    done  : {s : State} → AllInv s → Checked (done {s})
    cons  : {s s' t : State} {e : Event} {st : Step s e s'} {r : Route s' t}
          → AllInv s → Checked r → Checked (cons st r)

  --------------------------------------------------------------------
  -- 2. Soundness lemma (conditional): a checked route ends in a
  --    state satisfying every aspect invariant, and every
  --    intermediate state did too.  This is soundness of the
  --    *assertion discipline*, not of the system: it assumes the
  --    per-step assertions were actually evaluated on the real
  --    executor states (correspondence, §6).
  --------------------------------------------------------------------
  sound-end : {s t : State} {r : Route s t} → Checked r → AllInv t
  sound-end (done h)     = h
  sound-end (cons _ c)   = sound-end c

  sound-start : {s t : State} {r : Route s t} → Checked r → AllInv s
  sound-start (done h)   = h
  sound-start (cons h _) = h

  -- Intersection exercised by a route: an ordered pair (a,b), a≠b in
  -- intent, such that some event on the route touches a and a later
  -- (or same) event touches b.  Coverage denominators are over the
  -- declared inventory only (paper §4.5); an undeclared aspect has
  -- no pair and therefore no coverage claim -- by construction.
  -- Some event on the route touches aspect a.
  data Touches : {s t : State} → Route s t → Aspect → Set where
    here-t : {s s' t : State} {e : Event} {st : Step s e s'} {r : Route s' t} {a : Aspect}
           → Touched e a → Touches (cons st r) a
    skip-t : {s s' t : State} {e : Event} {st : Step s e s'} {r : Route s' t} {a : Aspect}
           → Touches r a → Touches (cons st r) a

  data Crosses : {s t : State} → Route s t → Aspect → Aspect → Set where
    here  : {s s' t : State} {e : Event} {st : Step s e s'} {r : Route s' t}
            {a b : Aspect}
          → Touched e a → Touched e b → Crosses (cons st r) a b
    later : {s s' t : State} {e : Event} {st : Step s e s'} {r : Route s' t}
            {a b : Aspect}
          → Touched e a → Touches r b → Crosses (cons st r) a b
    skip  : {s s' t : State} {e : Event} {st : Step s e s'} {r : Route s' t}
            {a b : Aspect}
          → Crosses r a b → Crosses (cons st r) a b

  -- Cross-event intersection: a at one event, b at a later one.
  cross-events : {s s1 s2 : State} {e1 e2 : Event} {st1 : Step s e1 s1} {st2 : Step s1 e2 s2}
                 {a b : Aspect}
               → Touched e1 a → Touched e2 b
               → Crosses (cons st1 (cons st2 done)) a b
  cross-events ta tb = later ta (here-t tb)

  --------------------------------------------------------------------
  -- 3. Negative controls (paper §4.4): a control for aspect a is a
  --    state violating Inv a that the harness's assertion rejects.
  --    Lemma: if the assertion is exactly Inv a (correspondence of
  --    oracle), a caught control really is a violation -- the harness
  --    can fail.  Oracle strength itself is assumed, not proved.
  --------------------------------------------------------------------
  record NegControl (a : Aspect) : Set where
    field
      broken   : State
      violates : Inv a broken → ⊥
  open NegControl public

  control-sound : {a : Aspect} (c : NegControl a)
                → (Inv a (broken c) → ⊥)   -- harness rejects it
                → Inv a (broken c) → ⊥
  control-sound c rejects = rejects

----------------------------------------------------------------------
-- 4. Receipts and derived grade (paper §6.2-6.3)
--    Grade is a *function* of receipt evidence fields, computed by
--    the catalogue, never a field the repository sets.  Lemma:
--    top grade implies every evidence field was present.
----------------------------------------------------------------------
record Receipt : Set where
  field
    revisionsPinned    : Bool  -- exact system/model/harness commits
    inventoryDeclared  : Bool  -- aspects + owned invariants + owners
    seedReplayable     : Bool  -- generator, seed, replay artefact
    coverageStated     : Bool  -- vs inventory, gaps named
    faultsDeclared     : Bool  -- injection points + recovery asserts
    negControlsCaught  : Bool  -- >=1 broken invariant/aspect, caught
    correspondence     : Bool  -- model-executor evidence + gaps
    ondBoundaryStated  : Bool  -- observation model + residue channels
    unknownsNamed      : Bool  -- explicit unknowns, no silent pass
open Receipt public

data Grade : Set where
  gradeA gradePartial gradeNone : Grade

allEvidence : Receipt → Bool
allEvidence r = revisionsPinned r ∧b inventoryDeclared r ∧b
                seedReplayable r ∧b coverageStated r ∧b
                faultsDeclared r ∧b negControlsCaught r ∧b
                correspondence r ∧b ondBoundaryStated r ∧b
                unknownsNamed r

gradeOf : Bool → Grade
gradeOf true  = gradeA
gradeOf false = gradePartial

deriveGrade : Receipt → Grade
deriveGrade r = gradeOf (allEvidence r)

-- Explicit code for Grade: distinguishes gradeA from the other
-- constructors by computation, so the soundness proof below needs
-- neither indexed matching on an equality proof nor injectivity of
-- the gradeA constructor (unsupported under Cubical Agda).
gradeCode : Grade → Bool
gradeCode gradeA       = true
gradeCode gradePartial = false
gradeCode gradeNone    = false

-- Soundness of grade derivation: gradeA is unreachable unless the
-- conjunction of all evidence fields is true.  (No self-assignment:
-- Grade has no constructor taking a repository-supplied claim.)
-- Proof: apply gradeCode to the hypothesis; case on the evidence
-- Bool (an ordinary, non-indexed match).  The false case is closed
-- by Bool discrimination, not by matching on the equality.
gradeOf-A-sound : (b : Bool) → gradeOf b ≡ gradeA → b ≡ true
gradeOf-A-sound true  _  = refl
gradeOf-A-sound false eq = ⊥-elim (false≢true (cong gradeCode eq))

gradeA-sound : (r : Receipt) → deriveGrade r ≡ gradeA
             → allEvidence r ≡ true
gradeA-sound r eq = gradeOf-A-sound (allEvidence r) eq

----------------------------------------------------------------------
-- 5. OND observation boundary (paper §6.4): observable trace constant
--    over the secret, relative to a declared observation model.
----------------------------------------------------------------------
module OND (Secret Obs : Set) (observe : Secret → Obs) where
  Noninterfering : Set
  Noninterfering = (x y : Secret) → observe x ≡ observe y

  -- Residue: any function of the observation (timing, size, error
  -- shape...) inherits constancy -- residue channels cannot leak
  -- more than the declared observation, IF they factor through it.
  -- That factorisation is an assumption to discharge per channel.
  residue-safe : Noninterfering
               → {Residue : Set} (f : Obs → Residue)
               → (x y : Secret) → f (observe x) ≡ f (observe y)
  residue-safe ni f x y = cong f (ni x y)

----------------------------------------------------------------------
-- 6. Correspondence assumptions (NOT proved here; receipt fields):
--    (a) executor states/events correspond to model Step;
--    (b) per-step assertions evaluate Inv on real executor state;
--    (c) seed replay reproduces the route (determinism controlled);
--    (d) fault injection induces the declared failure, no more;
--    (e) residue channels factor through the declared observation.
--    Each is evidence to supply, with named gaps (paper §7.4).
--
-- 7. Completeness limit (paper §9): sampling is not exhaustion.
--    Formally: from Checked r for finitely many sampled routes,
--    ∀ routes Checked does not follow.  Countermodel shape: a system
--    with one additional transition to an invariant-violating state
--    that no sampled route takes; all sampled receipts are unchanged,
--    the universal claim is false.  Hence zigzag evidence supports
--    only the sampled claim; exhaustiveness needs proof obligations
--    (Idris/Creusot/Agda) with their own receipts and grades.
----------------------------------------------------------------------
