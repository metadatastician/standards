-- SPDX-License-Identifier: MPL-2.0
-- Guest region contract: abstract rule (PROPOSAL companion, not policy).
-- See docs/proposals/guest-region-contract.adoc.
--
-- Scope of what is checked here: containment of a (ptr,len) region in one
-- live block of a table, a write/read round-trip, a frame rule for a
-- points-to assertion under a write to a disjoint region, refusal of a
-- request that is not contained in a live block, the allocator obligation
-- WellFormed (live blocks pairwise disjoint) and the cross-block frame it
-- gives. Alignment, non-aliasing,
-- the f32 little-endian codec and every language binding are NOT in this
-- file. Self-contained: no standard library, no postulates.
{-# OPTIONS --safe --without-K --cubical-compatible #-}
module GuestRegion where

data Bool : Set where
  true false : Bool

_∧_ : Bool → Bool → Bool
true  ∧ b = b
false ∧ _ = false

if_then_else_ : {A : Set} → Bool → A → A → A
if true  then x else _ = x
if false then _ else y = y

data ℕ : Set where
  zero : ℕ
  suc  : ℕ → ℕ
{-# BUILTIN NATURAL ℕ #-}

_+_ : ℕ → ℕ → ℕ
zero  + n = n
suc m + n = suc (m + n)

-- Boolean order on ℕ; validity is defined by this decision procedure.
_≤ᵇ_ : ℕ → ℕ → Bool
zero  ≤ᵇ _     = true
suc _ ≤ᵇ zero  = false
suc m ≤ᵇ suc n = m ≤ᵇ n

_<ᵇ_ : ℕ → ℕ → Bool
m <ᵇ n = suc m ≤ᵇ n

data _≡_ {A : Set} (x : A) : A → Set where
  refl : x ≡ x
infix 4 _≡_

data Maybe (A : Set) : Set where
  nothing : Maybe A
  just    : A → Maybe A

data List (A : Set) : Set where
  []  : List A
  _∷_ : A → List A → List A
infixr 5 _∷_

-- A region (and a live block) is a base address and a length in bytes.
record Region : Set where
  constructor ⟨_,_⟩
  field
    ptr : ℕ
    len : ℕ
open Region public

Block : Set
Block = Region

-- The live-block table: blocks currently allocated to the guest.
Table : Set
Table = List Block

-- r lies wholly inside b.
inside : Region → Block → Bool
inside r b = (ptr b ≤ᵇ ptr r) ∧ ((ptr r + len r) ≤ᵇ (ptr b + len b))

-- r is valid iff it lies inside ONE live block (no straddling).
valid : Table → Region → Bool
valid []      r = false
valid (b ∷ t) r = if inside r b then true else valid t r

-- Address a is covered by region r.
covers : Region → ℕ → Bool
covers r a = (ptr r ≤ᵇ a) ∧ (a <ᵇ (ptr r + len r))

------------------------------------------------------------------------
-- Logic and arithmetic helpers (no stdlib).

data ⊥ : Set where

⊥-elim : {A : Set} → ⊥ → A
⊥-elim ()

record ⊤ : Set where
  constructor tt

record Σ (A : Set) (B : A → Set) : Set where
  constructor _,_
  field
    fst : A
    snd : B fst
infixr 4 _,_

_×_ : Set → Set → Set
A × B = Σ A (λ _ → B)

¬_ : Set → Set
¬ A = A → ⊥

sym : {A : Set} {x y : A} → x ≡ y → y ≡ x
sym refl = refl

trans : {A : Set} {x y z : A} → x ≡ y → y ≡ z → x ≡ z
trans refl q = q

t≢f : ¬ (true ≡ false)
t≢f ()

∧-fst : ∀ x y → x ∧ y ≡ true → x ≡ true
∧-fst true  y h = refl
∧-fst false y ()

∧-snd : ∀ x y → x ∧ y ≡ true → y ≡ true
∧-snd true  y h = h
∧-snd false y ()

∧-intro : ∀ {x y} → x ≡ true → y ≡ true → x ∧ y ≡ true
∧-intro refl refl = refl

≤ᵇ-trans : ∀ x y z → x ≤ᵇ y ≡ true → y ≤ᵇ z ≡ true → x ≤ᵇ z ≡ true
≤ᵇ-trans zero    y       z       _  _  = refl
≤ᵇ-trans (suc x) zero    z       () _
≤ᵇ-trans (suc x) (suc y) zero    _  ()
≤ᵇ-trans (suc x) (suc y) (suc z) h1 h2 = ≤ᵇ-trans x y z h1 h2

not-suc≤ : ∀ a → ¬ (suc a ≤ᵇ a ≡ true)
not-suc≤ zero    ()
not-suc≤ (suc a) h = not-suc≤ a h

false-if-not-true : (x : Bool) → ¬ (x ≡ true) → x ≡ false
false-if-not-true false _ = refl
false-if-not-true true  f = ⊥-elim (f refl)

------------------------------------------------------------------------
-- Disjointness and the allocator obligation (WellFormed).

-- Cell-wise disjointness: no cell of s is a cell of r.
Disjoint : Region → Region → Set
Disjoint r s = ∀ a → covers s a ≡ true → covers r a ≡ false

disjoint-sym : ∀ r s → Disjoint r s → Disjoint s r
disjoint-sym r s d a hr =
  false-if-not-true (covers s a)
    (λ hs → t≢f (trans (sym hr) (d a hs)))

-- A region inside a block covers only cells of that block.
inside-covers : ∀ r b a → inside r b ≡ true → covers r a ≡ true → covers b a ≡ true
inside-covers r b a i c =
  ∧-intro
    (≤ᵇ-trans (ptr b) (ptr r) a
      (∧-fst (ptr b ≤ᵇ ptr r) _ i) (∧-fst (ptr r ≤ᵇ a) _ c))
    (≤ᵇ-trans (suc a) (ptr r + len r) (ptr b + len b)
      (∧-snd (ptr r ≤ᵇ a) _ c) (∧-snd (ptr b ≤ᵇ ptr r) _ i))

-- A block that ends at or before c starts is disjoint from c.
before-disjoint : ∀ b c → (ptr b + len b) ≤ᵇ ptr c ≡ true → Disjoint b c
before-disjoint b c h a hc =
  false-if-not-true (covers b a) λ hb →
    not-suc≤ a
      (≤ᵇ-trans (suc a) (ptr c) a
        (≤ᵇ-trans (suc a) (ptr b + len b) (ptr c)
          (∧-snd (ptr b ≤ᵇ a) _ hb) h)
        (∧-fst (ptr c ≤ᵇ a) _ hc))

-- Membership of a block in the table.
data _∈_ (b : Block) : Table → Set where
  here  : ∀ {t}   → b ∈ (b ∷ t)
  there : ∀ {c t} → b ∈ t → b ∈ (c ∷ t)

-- b is disjoint from every block in t.
AllDisjoint : Block → Table → Set
AllDisjoint b []      = ⊤
AllDisjoint b (c ∷ t) = Disjoint b c × AllDisjoint b t

all-∈ : ∀ {b c t} → AllDisjoint b t → c ∈ t → Disjoint b c
all-∈ (d , _)  here       = d
all-∈ (_ , ds) (there c∈) = all-∈ ds c∈

-- ALLOCATOR OBLIGATION (GRC-ALLOC): the live blocks are pairwise disjoint.
-- Every guest's allocator must prove or test that it maintains this.
WellFormed : Table → Set
WellFormed []      = ⊤
WellFormed (b ∷ t) = AllDisjoint b t × WellFormed t

-- b and c are two entries of t at different positions.
data Distinct : Table → Block → Block → Set where
  head-left  : ∀ {b c t}   → c ∈ t → Distinct (b ∷ t) b c
  head-right : ∀ {b c t}   → b ∈ t → Distinct (c ∷ t) b c
  later      : ∀ {x b c t} → Distinct t b c → Distinct (x ∷ t) b c

wf-disjoint : ∀ {t b c} → Distinct t b c → WellFormed t → Disjoint b c
wf-disjoint (head-left c∈) (h , _) = all-∈ h c∈
wf-disjoint {b = b} {c = c} (head-right b∈) (h , _) =
  disjoint-sym c b (all-∈ h b∈)
wf-disjoint (later d)               (_ , wf) = wf-disjoint d wf

-- A valid region lies inside some live block.
valid-inside : ∀ t r → valid t r ≡ true → Σ Block (λ b → (b ∈ t) × (inside r b ≡ true))
valid-inside []      r ()
valid-inside (b ∷ t) r h = go (inside r b) refl h
  where
  shift : Σ Block (λ c → (c ∈ t) × (inside r c ≡ true))
        → Σ Block (λ c → (c ∈ (b ∷ t)) × (inside r c ≡ true))
  shift (c , (c∈ , i)) = c , (there c∈ , i)

  go : (x : Bool) → inside r b ≡ x → (if x then true else valid t r) ≡ true
     → Σ Block (λ c → (c ∈ (b ∷ t)) × (inside r c ≡ true))
  go true  e _  = b , (here , e)
  go false _ h' = shift (valid-inside t r h')

------------------------------------------------------------------------
module Heap (V : Set) where

  Mem : Set
  Mem = ℕ → V

  -- Unchecked write of src over the cells of r.
  write : Region → (ℕ → V) → Mem → Mem
  write r src m a = if covers r a then src a else m a

  -- Separation-logic points-to for a region: r ↦ vs holds in m.
  _↦_∈_ : Region → (ℕ → V) → Mem → Set
  r ↦ vs ∈ m = ∀ a → covers r a ≡ true → m a ≡ vs a

  private
    if-true : {A : Set} (b : Bool) (x y : A) → b ≡ true → (if b then x else y) ≡ x
    if-true .true x y refl = refl

    if-false : {A : Set} (b : Bool) (x y : A) → b ≡ false → (if b then x else y) ≡ y
    if-false .false x y refl = refl

  -- In-bounds write establishes points-to (write → read round-trip).
  write-establishes : ∀ r src m → r ↦ src ∈ write r src m
  write-establishes r src m a h = if-true (covers r a) (src a) (m a) h

  -- Frame (cell form): a write to r leaves every cell outside r unchanged.
  frame-cell : ∀ r src m a → covers r a ≡ false → write r src m a ≡ m a
  frame-cell r src m a h = if-false (covers r a) (src a) (m a) h

  -- Frame rule: {s ↦ w} write r {s ↦ w} when r and s are disjoint.
  frame : ∀ r s src w m → Disjoint r s → s ↦ w ∈ m → s ↦ w ∈ write r src m
  frame r s src w m d pts a h = trans (frame-cell r src m a (d a h)) (pts a h)

  -- Checked write: performs the write only for a valid region; else refuses.
  checked-write : Table → Region → (ℕ → V) → Mem → Maybe Mem
  checked-write t r src m = if valid t r then just (write r src m) else nothing

  refusal : ∀ t r src m → valid t r ≡ false → checked-write t r src m ≡ nothing
  refusal t r src m h = if-false (valid t r) _ _ h

  acceptance : ∀ t r src m → valid t r ≡ true → checked-write t r src m ≡ just (write r src m)
  acceptance t r src m h = if-true (valid t r) _ _ h

  -- Checked read: a valid region yields a reader; an invalid one refuses.
  checked-read : Table → Region → Mem → Maybe (ℕ → V)
  checked-read t r m = if valid t r then just m else nothing

  read-refusal : ∀ t r m → valid t r ≡ false → checked-read t r m ≡ nothing
  read-refusal t r m h = if-false (valid t r) _ _ h

  -- A region inside b is disjoint from every block disjoint from b.
  inside-disjoint : ∀ r b c → inside r b ≡ true → Disjoint b c → Disjoint r c
  inside-disjoint r b c i d a hc =
    false-if-not-true (covers r a) λ hr →
      t≢f (trans (sym (inside-covers r b a i hr)) (d a hc))

  -- Cross-block frame: in a well-formed table, a write through a region
  -- inside block b leaves every OTHER live block's points-to intact.
  frame-blocks : ∀ {t b c} r src w m → WellFormed t → Distinct t b c
               → inside r b ≡ true → c ↦ w ∈ m → c ↦ w ∈ write r src m
  frame-blocks {b = b} {c = c} r src w m wf d i pts =
    frame r c src w m (inside-disjoint r b c i (wf-disjoint d wf)) pts

-- One instance: the SNIFs failure shape (snifs Zig buffer guest).
-- A single live 8-byte block at address 16.
module Instance where
  open Heap ℕ

  live : Table
  live = ⟨ 16 , 8 ⟩ ∷ []

  freed : Table
  freed = []

  ok : Region
  ok = ⟨ 16 , 4 ⟩

  neighbour : Region   -- runs 4 bytes past the end of the block
  neighbour = ⟨ 20 , 8 ⟩

  ok-valid : valid live ok ≡ true
  ok-valid = refl

  neighbour-refused : valid live neighbour ≡ false
  neighbour-refused = refl

  stale-refused : valid freed ok ≡ false     -- same region after free
  stale-refused = refl

  zeroMem : Mem
  zeroMem _ = 0

  neighbour-write-refused : ∀ src → checked-write live neighbour src zeroMem ≡ nothing
  neighbour-write-refused src = refusal live neighbour src zeroMem refl

  stale-read-refused : checked-read freed ok zeroMem ≡ nothing
  stale-read-refused = read-refusal freed ok zeroMem refl

  -- Two adjacent live blocks: [16,24) and [24,32). Well formed.
  blockA blockB : Block
  blockA = ⟨ 16 , 8 ⟩
  blockB = ⟨ 24 , 8 ⟩

  two : Table
  two = blockA ∷ blockB ∷ []

  two-wf : WellFormed two
  two-wf = (before-disjoint blockA blockB refl , tt) , (tt , tt)

  -- A write through ok (inside blockA) keeps blockB's contents.
  write-keeps-neighbour : ∀ src w m → blockB ↦ w ∈ m → blockB ↦ w ∈ write ok src m
  write-keeps-neighbour src w m = frame-blocks {t = two} {b = blockA} {c = blockB} ok src w m two-wf (head-left here) refl

  -- The SNIFs#135 failure shape: an allocator hands out [20,28)
  -- overlapping the live block [16,24). The table is NOT well formed,
  -- and the frame fails: writing all of blockA clobbers cell 20 of the
  -- overlapping block.
  overlapping : Block
  overlapping = ⟨ 20 , 8 ⟩

  bad : Table
  bad = blockA ∷ overlapping ∷ []

  bad-not-wf : ¬ WellFormed bad
  bad-not-wf ((d , _) , _) = t≢f (d 20 refl)

  1≢0 : ¬ (1 ≡ 0)
  1≢0 ()

  overlap-breaks-frame :
    ¬ (overlapping ↦ (λ _ → 0) ∈ write blockA (λ _ → 1) zeroMem)
  overlap-breaks-frame p = 1≢0 (p 20 refl)
