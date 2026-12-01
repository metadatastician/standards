-- SPDX-License-Identifier: MPL-2.0
-- Guest region contract: abstract rule (PROPOSAL companion, not policy).
-- See docs/proposals/guest-region-contract.adoc.
--
-- Scope of what is checked here: containment of a (ptr,len) region in one
-- live block of a table, a write/read round-trip, a frame rule for a
-- points-to assertion under a write to a disjoint region, and refusal of a
-- request that is not contained in a live block. Alignment, non-aliasing,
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

module Heap (V : Set) where

  Mem : Set
  Mem = ℕ → V

  -- Unchecked write of src over the cells of r.
  write : Region → (ℕ → V) → Mem → Mem
  write r src m a = if covers r a then src a else m a

  -- Separation-logic points-to for a region: r ↦ vs holds in m.
  _↦_∈_ : Region → (ℕ → V) → Mem → Set
  r ↦ vs ∈ m = ∀ a → covers r a ≡ true → m a ≡ vs a

  -- Disjointness of two regions, cell-wise.
  Disjoint : Region → Region → Set
  Disjoint r s = ∀ a → covers s a ≡ true → covers r a ≡ false

  private
    if-true : {A : Set} (b : Bool) (x y : A) → b ≡ true → (if b then x else y) ≡ x
    if-true .true x y refl = refl

    if-false : {A : Set} (b : Bool) (x y : A) → b ≡ false → (if b then x else y) ≡ y
    if-false .false x y refl = refl

    trans : {A : Set} {x y z : A} → x ≡ y → y ≡ z → x ≡ z
    trans refl q = q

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
