-- SPDX-License-Identifier: MPL-2.0
-- Guest region contract, question Q3 (PROPOSAL companion, not policy).
-- See docs/proposals/guest-region-contract.adoc, section 3.2 and Q3.
--
-- Question: does the affine/linear discipline of AffineScript, borrows
-- included, discharge the NON-ALIASED clause (contract 2.2, item 3)?
--
--   Non-aliased: no other region currently held *mutably* by the guest
--   overlaps r. (Shared read-only regions may overlap one another.)
--
-- What this module checks (all under --safe --without-K
-- --cubical-compatible, no postulates):
--
--   A. REFUTATION of the strong claim. The static rules of AffineScript
--      (quantity: a linear binding is used once; borrow: two borrows
--      conflict iff they share a ROOT VARIABLE and one is exclusive) see
--      names, kinds and roots, never addresses. Any discipline that sees
--      only that static information, and admits two simultaneously live
--      handles one of which writes, admits two such handles over the SAME
--      cells (oblivious-refuted). AffineScript admits them: the programs
--      CE-1, CE-2 and CE-5 recorded in the contract pass `affinescript
--      check`. Their snapshots are instances here (ce1-*, ce2-*, ce5-*).
--
--   B. OWNED handles, CONDITIONAL. If owned handles are created only by an
--      allocator step that hands out a block disjoint from every live
--      handle (GRC-ALLOC), split only into disjoint sub-regions, and never
--      duplicated (linearity), then every reachable set of owned handles
--      satisfies the non-aliased clause (owned-nonaliased,
--      owned-nonaliased-holders). Without the allocator premise or with a
--      duplication step the clause fails (dup-breaks).
--
--   C. BORROWED handles, CONDITIONAL and OPEN. The clause follows for
--      borrows of owned handles if, in addition, every borrow that writes
--      is an exclusive borrow (KindSound). KindSound does not hold in
--      AffineScript today: `&mut e` and `&e` get the same type, so a writer
--      takes `ref` and accepts a shared borrow (CE-5, ce5-not-kindsound).
--
-- The module is a MODEL. It proves nothing about lib/quantity.ml,
-- lib/borrow.ml or any guest's code; that correspondence is argued in the
-- contract, not checked.
{-# OPTIONS --safe --without-K --cubical-compatible #-}
module GuestRegionLinear where

open import GuestRegion

-- Every family below is defined by recursion on a list or a number, not as
-- an indexed data type, so that each pattern match is on a variable or an
-- absurd case. That keeps the module free of the "not yet supported by
-- Cubical Agda" warnings that indexed matches on concrete lists produce.

------------------------------------------------------------------------
-- Small helpers (no stdlib).

cong : {A B : Set} (f : A → B) {x y : A} → x ≡ y → f x ≡ f y
cong f refl = refl

subst : {A : Set} (P : A → Set) {x y : A} → x ≡ y → P x → P y
subst P refl p = p

infixr 1 _⊎_
data _⊎_ (A B : Set) : Set where
  inl : A → A ⊎ B
  inr : B → A ⊎ B

pred : ℕ → ℕ
pred zero    = zero
pred (suc n) = n

_≟_ : (m n : ℕ) → (m ≡ n) ⊎ ¬ (m ≡ n)
zero  ≟ zero  = inl refl
zero  ≟ suc n = inr λ ()
suc m ≟ zero  = inr λ ()
suc m ≟ suc n with m ≟ n
... | inl e = inl (cong suc e)
... | inr f = inr λ e → f (cong pred e)

map : {A B : Set} → (A → B) → List A → List B
map f []      = []
map f (x ∷ t) = f x ∷ map f t

-- Membership, and "two entries at different positions".
_∈ₗ_ : {A : Set} → A → List A → Set
x ∈ₗ []      = ⊥
x ∈ₗ (y ∷ t) = (x ≡ y) ⊎ (x ∈ₗ t)

Two : {A : Set} → List A → A → A → Set
Two []      x y = ⊥
Two (z ∷ t) x y = ((x ≡ z) × (y ∈ₗ t)) ⊎ (((y ≡ z) × (x ∈ₗ t)) ⊎ Two t x y)

∈ₗ-map : {A B : Set} (f : A → B) {x : A} (t : List A) → x ∈ₗ t → f x ∈ₗ map f t
∈ₗ-map f []      ()
∈ₗ-map f (y ∷ t) (inl refl) = inl refl
∈ₗ-map f (y ∷ t) (inr p)    = inr (∈ₗ-map f t p)

two-map : {A B : Set} (f : A → B) {x y : A} (t : List A)
        → Two t x y → Two (map f t) (f x) (f y)
two-map f []      ()
two-map f (z ∷ t) (inl (refl , p))       = inl (refl , ∈ₗ-map f t p)
two-map f (z ∷ t) (inr (inl (refl , p))) = inr (inl (refl , ∈ₗ-map f t p))
two-map f (z ∷ t) (inr (inr d))          = inr (inr (two-map f t d))

two-fst : {A : Set} {x y : A} (t : List A) → Two t x y → x ∈ₗ t
two-fst []      ()
two-fst (z ∷ t) (inl (e , _))       = inl e
two-fst (z ∷ t) (inr (inl (_ , p))) = inr p
two-fst (z ∷ t) (inr (inr d))       = inr (two-fst t d)

two-snd : {A : Set} {x y : A} (t : List A) → Two t x y → y ∈ₗ t
two-snd []      ()
two-snd (z ∷ t) (inl (_ , p))       = inr p
two-snd (z ∷ t) (inr (inl (e , _))) = inl e
two-snd (z ∷ t) (inr (inr d))       = inr (two-snd t d)

-- Two regions overlap when some cell is covered by both.
Overlap : Region → Region → Set
Overlap r s = Σ ℕ (λ a → (covers r a ≡ true) × (covers s a ≡ true))

overlap-not-disjoint : ∀ r s → Overlap r s → ¬ Disjoint r s
overlap-not-disjoint r s (a , (hr , hs)) d = t≢f (trans (sym hr) (d a hs))

------------------------------------------------------------------------
-- The guest's held handles and THE NON-ALIASED CLAUSE.

-- `own` is an owned handle binding; `shr` a shared borrow (`&e`);
-- `exc` an exclusive borrow (`&mut e`).
data Kind : Set where
  own shr exc : Kind

-- What the static checker can see of a held handle.
record Static : Set where
  constructor st
  field
    root   : ℕ     -- root variable of the place (lib/borrow.ml root_var)
    kind   : Kind
    writes : Bool  -- the handle is used to write: it is held MUTABLY
open Static public

-- A held handle: its static view and the cells it denotes at run time.
record Holder : Set where
  constructor _at_
  field
    static : Static
    reg    : Region
open Holder public

-- Contract 2.2 item 3, over everything the guest currently holds: for any
-- two handles at different positions, if the second is held mutably then
-- the two regions share no cell. Two read-only handles may overlap.
NonAliased : List Holder → Set
NonAliased H = ∀ {h k} → Two H h k → writes (static k) ≡ true
             → Disjoint (reg h) (reg k)

------------------------------------------------------------------------
-- A. The strong claim is false.

-- The AffineScript static rules as one predicate on the static view:
-- two held handles with the same root must both be shared borrows.
-- (Two `own` of one root is a duplicated linear binding, rejected by the
-- quantity checker; an exclusive borrow overlapping any other use of the
-- same root is rejected by lib/borrow.ml, find_conflicting_borrow and the
-- use-while-borrowed rule.) It mentions no address.
StaticOK : List Static → Set
StaticOK S = ∀ {s t} → Two S s t → root s ≡ root t
           → (kind s ≡ shr) × (kind t ≡ shr)

-- Any static discipline at all: if it admits two simultaneously live
-- handles of which one writes, it does not imply the clause, because it
-- cannot tell [16,24) from [16,24).
oblivious-refuted :
  (P : List Static → Set) (s t : Static) → writes t ≡ true → P (s ∷ t ∷ [])
  → ¬ (∀ H → P (map static H) → NonAliased H)
oblivious-refuted P s t w p claim =
  overlap-not-disjoint ⟨ 16 , 8 ⟩ ⟨ 16 , 8 ⟩ (16 , (refl , refl))
    (claim ((s at ⟨ 16 , 8 ⟩) ∷ (t at ⟨ 16 , 8 ⟩) ∷ []) p
      (inl (refl , inl refl)) w)

1≢0 : ¬ (1 ≡ 0)
1≢0 ()

0≢1 : ¬ (0 ≡ 1)
0≢1 ()

-- Two-element StaticOK when the roots differ.
static-ok-distinct-roots : ∀ k₀ w₀ k₁ w₁
  → StaticOK (st 0 k₀ w₀ ∷ st 1 k₁ w₁ ∷ [])
static-ok-distinct-roots k₀ w₀ k₁ w₁ (inl (refl , inl refl)) e = ⊥-elim (0≢1 e)
static-ok-distinct-roots k₀ w₀ k₁ w₁ (inl (refl , inr ()))   e
static-ok-distinct-roots k₀ w₀ k₁ w₁ (inr (inl (refl , inl refl))) e = ⊥-elim (1≢0 e)
static-ok-distinct-roots k₀ w₀ k₁ w₁ (inr (inl (refl , inr ())))   e
static-ok-distinct-roots k₀ w₀ k₁ w₁ (inr (inr (inl (_ , ()))))       e
static-ok-distinct-roots k₀ w₀ k₁ w₁ (inr (inr (inr (inl (_ , ()))))) e
static-ok-distinct-roots k₀ w₀ k₁ w₁ (inr (inr (inr (inr ()))))       e

-- THEOREM (strong claim refuted). AffineScript's static rules do not imply
-- the non-aliased clause.
strong-claim-false : ¬ (∀ H → StaticOK (map static H) → NonAliased H)
strong-claim-false =
  oblivious-refuted StaticOK (st 0 own true) (st 1 own true) refl
    (static-ok-distinct-roots own true own true)

-- CE-1 snapshot: two live @linear owned handles `a`, `b` from
-- region_new(16, 8), both written.
ce1 : List Holder
ce1 = (st 0 own true at ⟨ 16 , 8 ⟩) ∷ (st 1 own true at ⟨ 16 , 8 ⟩) ∷ []

ce1-static-ok : StaticOK (map static ce1)
ce1-static-ok = static-ok-distinct-roots own true own true

ce1-aliased : ¬ NonAliased ce1
ce1-aliased na =
  overlap-not-disjoint ⟨ 16 , 8 ⟩ ⟨ 16 , 8 ⟩ (16 , (refl , refl))
    (na (inl (refl , inl refl)) refl)

-- CE-2 snapshot: `&mut a` over [16,24) and `&mut b` over [20,28), both
-- live and both written.
ce2 : List Holder
ce2 = (st 0 exc true at ⟨ 16 , 8 ⟩) ∷ (st 1 exc true at ⟨ 20 , 8 ⟩) ∷ []

ce2-static-ok : StaticOK (map static ce2)
ce2-static-ok = static-ok-distinct-roots exc true exc true

ce2-aliased : ¬ NonAliased ce2
ce2-aliased na =
  overlap-not-disjoint ⟨ 16 , 8 ⟩ ⟨ 20 , 8 ⟩ (20 , (refl , refl))
    (na (inl (refl , inl refl)) refl)

-- CE-5 snapshot: ONE owned handle `a`, two live SHARED borrows `&a`, both
-- passed to a writer (`region_write(r: ref own Region, …)`).
ce5-h : Holder
ce5-h = st 0 shr true at ⟨ 16 , 8 ⟩

ce5 : List Holder
ce5 = ce5-h ∷ ce5-h ∷ []

ce5-static-ok : StaticOK (map static ce5)
ce5-static-ok (inl (refl , inl refl))       _ = refl , refl
ce5-static-ok (inl (refl , inr ()))         _
ce5-static-ok (inr (inl (refl , inl refl))) _ = refl , refl
ce5-static-ok (inr (inl (refl , inr ())))   _
ce5-static-ok (inr (inr (inl (_ , ()))))       _
ce5-static-ok (inr (inr (inr (inl (_ , ()))))) _
ce5-static-ok (inr (inr (inr (inr ()))))       _

ce5-aliased : ¬ NonAliased ce5
ce5-aliased na =
  overlap-not-disjoint ⟨ 16 , 8 ⟩ ⟨ 16 , 8 ⟩ (16 , (refl , refl))
    (na (inl (refl , inl refl)) refl)

------------------------------------------------------------------------
-- B. Owned handles under a capability discipline (conditional).

-- Pairwise disjointness of the owned handles, by membership.
PW : List Region → Set
PW []      = ⊤
PW (b ∷ t) = (∀ {c} → c ∈ₗ t → Disjoint b c) × PW t

-- The clause for owned handles: every owned handle may be written, so any
-- two at different positions are disjoint.
OwnedNonAliased : List Region → Set
OwnedNonAliased R = ∀ {r s} → Two R r s → Disjoint r s

pw-nonaliased : ∀ R → PW R → OwnedNonAliased R
pw-nonaliased []      _        ()
pw-nonaliased (b ∷ t) (f , _)  (inl (refl , s∈))       = f s∈
pw-nonaliased (b ∷ t) (f , _) {r} (inr (inl (refl , r∈))) = disjoint-sym b r (f r∈)
pw-nonaliased (b ∷ t) (_ , pw) (inr (inr d))           = pw-nonaliased t pw d

-- l lies within r, cell by cell.
Sub : Region → Region → Set
Sub l r = ∀ a → covers l a ≡ true → covers r a ≡ true

sub-disj : ∀ l r c → Sub l r → Disjoint r c → Disjoint l c
sub-disj l r c s d a hc =
  false-if-not-true (covers l a) λ hl → t≢f (trans (sym (s a hl)) (d a hc))

-- Pick R r R': R' is R with one occurrence of r taken out (consumed).
Pick : List Region → Region → List Region → Set
Pick []      r R' = ⊥
Pick (c ∷ t) r R' =
  ((r ≡ c) × (R' ≡ t)) ⊎ Σ (List Region) (λ t' → (R' ≡ c ∷ t') × Pick t r t')

pick-mem : ∀ R {r R' x} → Pick R r R' → x ∈ₗ R' → x ∈ₗ R
pick-mem []      ()
pick-mem (c ∷ t) (inl (refl , refl))       x∈       = inr x∈
pick-mem (c ∷ t) (inr (t' , (refl , p))) (inl e)  = inl e
pick-mem (c ∷ t) (inr (t' , (refl , p))) (inr x∈) = inr (pick-mem t p x∈)

pick-self : ∀ R {r R'} → Pick R r R' → r ∈ₗ R
pick-self []      ()
pick-self (c ∷ t) (inl (e , _))       = inl e
pick-self (c ∷ t) (inr (_ , (_ , p))) = inr (pick-self t p)

pick-pw : ∀ R {r R'} → PW R → Pick R r R' → PW R'
pick-pw []      _        ()
pick-pw (c ∷ t) (_ , pw) (inl (refl , refl))       = pw
pick-pw (c ∷ t) (f , pw) (inr (t' , (refl , p))) =
  (λ x∈ → f (pick-mem t p x∈)) , pick-pw t pw p

pick-disj : ∀ R {r R'} → PW R → Pick R r R' → ∀ {x} → x ∈ₗ R' → Disjoint r x
pick-disj []      _        ()
pick-disj (c ∷ t) (f , _)  (inl (refl , refl))       x∈ = f x∈
pick-disj (c ∷ t) {r} (f , _) (inr (t' , (refl , p))) (inl refl) =
  disjoint-sym c r (f (pick-self t p))
pick-disj (c ∷ t) (_ , pw) (inr (t' , (refl , p))) (inr x∈) =
  pick-disj t pw p x∈

-- The steps a linear guest can take on its owned handles. Every step
-- consumes what it uses; there is NO step that copies a handle, and NO
-- step that makes a handle from raw integers.
data Step : List Region → List Region → Set where
  -- GRC-ALLOC: the allocator hands out a block disjoint from every live one.
  alloc : ∀ {R b} → (∀ {c} → c ∈ₗ R → Disjoint b c) → Step R (b ∷ R)
  free  : ∀ {R r R'} → Pick R r R' → Step R R'
  split : ∀ {R r R' l m} → Pick R r R'
        → Sub l r → Sub m r → Disjoint l m → Step R (l ∷ m ∷ R')
  -- A write changes the heap, not the set of handles.
  write : ∀ {R} → Step R R

step-pw : ∀ {R R'} → PW R → Step R R' → PW R'
step-pw pw (alloc f) = f , pw
step-pw {R} pw (free p) = pick-pw R pw p
step-pw {R} pw (split {r = r} {R' = R'} {l = l} {m = m} p sl sm dlm) =
  head , ((λ {x} x∈ → sub-disj m r x sm (pick-disj R pw p x∈)) , pick-pw R pw p)
  where
  head : ∀ {x} → x ∈ₗ (m ∷ R') → Disjoint l x
  head (inl refl) = dlm
  head {x} (inr x∈) = sub-disj l r x sl (pick-disj R pw p x∈)
step-pw pw write = pw

data Reach : List Region → List Region → Set where
  done : ∀ {R} → Reach R R
  step : ∀ {R R' R''} → Step R R' → Reach R' R'' → Reach R R''

reach-pw : ∀ {R R'} → PW R → Reach R R' → PW R'
reach-pw pw done       = pw
reach-pw pw (step s r) = reach-pw (step-pw pw s) r

-- THEOREM (owned arm, conditional on the Step discipline). Every set of
-- owned handles reachable from none satisfies the clause.
owned-nonaliased : ∀ {R} → Reach [] R → OwnedNonAliased R
owned-nonaliased {R} r = pw-nonaliased R (reach-pw tt r)

-- The same, stated with NonAliased itself over the held handles: each
-- owned handle is an `own` holder that writes.
owned-holder : Region → Holder
owned-holder r = st 0 own true at r

holders : List Region → List Holder
holders R = map owned-holder R

∈ₗ-holders : ∀ R {h} → h ∈ₗ holders R → Σ Region (λ r → (r ∈ₗ R) × (reg h ≡ r))
∈ₗ-holders []      ()
∈ₗ-holders (r ∷ t) (inl refl) = r , (inl refl , refl)
∈ₗ-holders (r ∷ t) (inr p) with ∈ₗ-holders t p
... | s , (s∈ , e) = s , (inr s∈ , e)

holders-nonaliased : ∀ R → OwnedNonAliased R → NonAliased (holders R)
holders-nonaliased [] na ()
holders-nonaliased (r ∷ t) na (inl (refl , p)) _ with ∈ₗ-holders t p
... | s , (s∈ , refl) = na (inl (refl , s∈))
holders-nonaliased (r ∷ t) na (inr (inl (refl , p))) _ with ∈ₗ-holders t p
... | s , (s∈ , refl) = na (inr (inl (refl , s∈)))
holders-nonaliased (r ∷ t) na (inr (inr d)) w =
  holders-nonaliased t (λ d' → na (inr (inr d'))) d w

owned-nonaliased-holders : ∀ {R} → Reach [] R → NonAliased (holders R)
owned-nonaliased-holders {R} r = holders-nonaliased R (owned-nonaliased r)

-- Why the discipline is needed: a step that copies a handle, or one that
-- makes a handle from raw integers, reaches an aliased state. CE-1 is the
-- raw case; the `let b = a` program in the contract (ISO-1) is the copy
-- case for an owned handle not bound @linear.
dup-breaks : ∀ r a → covers r a ≡ true → ¬ OwnedNonAliased (r ∷ r ∷ [])
dup-breaks r a h na = t≢f (trans (sym h) (na (inl (refl , inl refl)) a h))

raw-mint-breaks : ¬ OwnedNonAliased (⟨ 16 , 8 ⟩ ∷ ⟨ 16 , 8 ⟩ ∷ [])
raw-mint-breaks = dup-breaks ⟨ 16 , 8 ⟩ 16 refl

-- The arithmetic split meets the split premises: ⟨p, k + n⟩ splits into
-- ⟨p, k⟩ and ⟨p + k, n⟩.
≤ᵇ-refl : ∀ n → n ≤ᵇ n ≡ true
≤ᵇ-refl zero    = refl
≤ᵇ-refl (suc n) = ≤ᵇ-refl n

≤ᵇ-+ : ∀ m n → m ≤ᵇ (m + n) ≡ true
≤ᵇ-+ zero    n = refl
≤ᵇ-+ (suc m) n = ≤ᵇ-+ m n

+-assoc : ∀ p k n → (p + k) + n ≡ p + (k + n)
+-assoc zero    k n = refl
+-assoc (suc p) k n = cong suc (+-assoc p k n)

split-left : ∀ p k n → Sub ⟨ p , k ⟩ ⟨ p , k + n ⟩
split-left p k n a h =
  ∧-intro (∧-fst (p ≤ᵇ a) _ h)
    (≤ᵇ-trans (suc a) (p + k) (p + (k + n)) (∧-snd (p ≤ᵇ a) _ h)
      (subst (λ x → (p + k) ≤ᵇ x ≡ true) (+-assoc p k n) (≤ᵇ-+ (p + k) n)))

split-right : ∀ p k n → Sub ⟨ p + k , n ⟩ ⟨ p , k + n ⟩
split-right p k n a h =
  ∧-intro (≤ᵇ-trans p (p + k) a (≤ᵇ-+ p k) (∧-fst ((p + k) ≤ᵇ a) _ h))
    (subst (λ x → suc a ≤ᵇ x ≡ true) (+-assoc p k n)
      (∧-snd ((p + k) ≤ᵇ a) _ h))

split-disjoint : ∀ p k n → Disjoint ⟨ p , k ⟩ ⟨ p + k , n ⟩
split-disjoint p k n = before-disjoint ⟨ p , k ⟩ ⟨ p + k , n ⟩ (≤ᵇ-refl (p + k))

-- An arithmetic split step, for any handle ⟨p, k + n⟩ the guest owns.
split-at : ∀ {R R'} p k n → Pick R ⟨ p , k + n ⟩ R'
         → Step R (⟨ p , k ⟩ ∷ ⟨ p + k , n ⟩ ∷ R')
split-at p k n pk =
  split pk (split-left p k n) (split-right p k n) (split-disjoint p k n)

-- Example run: allocate [16,24), split it at 4, write, free one half.
example : Reach [] (⟨ 20 , 4 ⟩ ∷ [])
example =
  step (alloc (λ ()))
    (step (split-at 16 4 4 (inl (refl , refl)))
      (step write
        (step (free (inl (refl , refl))) done)))

------------------------------------------------------------------------
-- C. Borrowed handles (conditional; OPEN for AffineScript).

-- At R i r: the i-th owned handle is r.
At : List Region → ℕ → Region → Set
At []      i       r = ⊥
At (c ∷ t) zero    r = r ≡ c
At (c ∷ t) (suc i) r = At t i r

at-mem : ∀ R {i r} → At R i r → r ∈ₗ R
at-mem []      {i}     ()
at-mem (c ∷ t) {zero}  e = inl e
at-mem (c ∷ t) {suc i} a = inr (at-mem t a)

at-disjoint : ∀ R {i j r s} → PW R → At R i r → At R j s → ¬ (i ≡ j)
            → Disjoint r s
at-disjoint []      {i} _ ()
at-disjoint (c ∷ t) {zero}  {zero}  _ _ _ ne = ⊥-elim (ne refl)
at-disjoint (c ∷ t) {zero}  {suc j} (f , _) refl b ne = f (at-mem t b)
at-disjoint (c ∷ t) {suc i} {zero} {r} (f , _) a refl ne =
  disjoint-sym c r (f (at-mem t a))
at-disjoint (c ∷ t) {suc i} {suc j} (_ , pw) a b ne =
  at-disjoint t pw a b (λ e → ne (cong suc e))

-- Each held borrow is rooted at an owned handle (its root is that
-- handle's position) and denotes cells inside it.
Rooted : List Region → List Holder → Set
Rooted R B = ∀ {h} → h ∈ₗ B
           → Σ Region (λ r → At R (root (static h)) r × Sub (reg h) r)

-- MISSING LEMMA for AffineScript: a borrow used to write is exclusive.
KindSound : List Holder → Set
KindSound B = ∀ {h} → h ∈ₗ B → writes (static h) ≡ true
            → kind (static h) ≡ exc

shr≢exc : ¬ (shr ≡ exc)
shr≢exc ()

-- LEMMA (borrowed arm, conditional). Owned handles pairwise disjoint,
-- borrows rooted in them, the borrow checker's root rule, and KindSound
-- together give the clause for the held borrows.
borrowed-nonaliased-if : ∀ R B → PW R → Rooted R B
  → StaticOK (map static B) → KindSound B → NonAliased B
borrowed-nonaliased-if R B pw rooted ok ks {h} {k} d w
  with root (static h) ≟ root (static k)
... | inl e =
  ⊥-elim (shr≢exc (trans (sym (Σ.snd (ok (two-map static B d) e)))
                         (ks (two-snd B d) w)))
... | inr ne with rooted (two-fst B d) | rooted (two-snd B d)
...   | r , (ar , sh) | s , (as , sk) =
  disjoint-sym (reg k) (reg h)
    (sub-disj (reg k) s (reg h) sk
      (disjoint-sym (reg h) s
        (sub-disj (reg h) r s sh (at-disjoint R pw ar as ne))))

-- CE-5 is rooted, passes the root rule, and is not KindSound: the missing
-- lemma is exactly what fails in AffineScript today.
ce5-rooted : Rooted (⟨ 16 , 8 ⟩ ∷ []) ce5
ce5-rooted (inl refl)       = ⟨ 16 , 8 ⟩ , (refl , λ a h → h)
ce5-rooted (inr (inl refl)) = ⟨ 16 , 8 ⟩ , (refl , λ a h → h)
ce5-rooted (inr (inr ()))

ce5-not-kindsound : ¬ KindSound ce5
ce5-not-kindsound ks = shr≢exc (ks (inl refl) refl)
