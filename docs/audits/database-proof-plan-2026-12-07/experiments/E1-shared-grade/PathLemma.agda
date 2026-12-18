{-# OPTIONS --safe --without-K --cubical-compatible --exact-split --no-sized-types --no-guardedness #-}
-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
-- Experiment E1 (proof-plan register SH-1, TR-CHK).  Not part of any repo.
--
-- The trope checker's missing lemma, proved once for every resource algebra
-- that is a dioid and annihilating:
--
--   (the alternatives over a list of incoming grades) then one more step g
--     ≡ the alternatives over (each incoming grade then g)
--
-- This is what lets a node-by-node accumulation (what `acc` computes) be
-- read as "alternatives over all root-to-output paths of the sequence of
-- edge grades" (what the goal says).  Binary case = Core's distribʳ.
module PathLemma where

open import ResourceAlgebra.Prelude
open import ResourceAlgebra.Core

data Seq (A : Set) : Set where
  []  : Seq A
  _∷_ : A → Seq A → Seq A
infixr 5 _∷_

mapS : {A B : Set} → (A → B) → Seq A → Seq B
mapS f []       = []
mapS f (x ∷ xs) = f x ∷ mapS f xs

module Paths (R : ResourceAlgebra) (D : IsDioid R) (Z : IsAnnihilating R) where
  open ResourceAlgebra R
  open IsDioid D
  open IsAnnihilating Z

  -- alternatives over a list
  ⨁ : Seq Grade → Grade
  ⨁ []       = 𝟘
  ⨁ (a ∷ as) = a ⊕ ⨁ as

  -- sequence along a path
  ⨂ : Seq Grade → Grade
  ⨂ []       = 𝟙
  ⨂ (g ∷ gs) = g ⊗ ⨂ gs

  -- n-ary right distributivity (the fuse step, any arity including 0)
  fuse-then-step : ∀ as g → ⨁ as ⊗ g ≡ ⨁ (mapS (_⊗ g) as)
  fuse-then-step []       g = annihilˡ g
  fuse-then-step (a ∷ as) g =
    trans (distribʳ a (⨁ as) g) (cong ((a ⊗ g) ⊕_) (fuse-then-step as g))

  -- hence: extending every path by the same tail commutes with fusing
  fuse-then-path : ∀ as gs → ⨁ as ⊗ ⨂ gs ≡ ⨁ (mapS (_⊗ ⨂ gs) as)
  fuse-then-path as gs = fuse-then-step as (⨂ gs)

  -- order-independence of a two-input fuse (the verdict cannot depend on
  -- which input the checker visits first)
  fuse-comm : ∀ a b g → (a ⊕ b) ⊗ g ≡ (b ⊕ a) ⊗ g
  fuse-comm a b g = cong (_⊗ g) (IsAltMonoid.comm alt a b)
