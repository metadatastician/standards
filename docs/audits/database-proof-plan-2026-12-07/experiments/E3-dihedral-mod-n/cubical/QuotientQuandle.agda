{-# OPTIONS --cubical --safe #-}
-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
-- Experiment E3, leg (b): quandles pass to set quotients.  FULL CUBICAL:
-- outside the estate's canonical profile; would need the separately
-- reviewed proof profile (PROOF-POLICY).  Not part of any repo.
--
-- Given a carrier with an operation that is idempotent, right-involutive
-- and self-distributive up to a relation R, where R is reflexive and the
-- operation respects R, the set quotient A / R is a quandle whose axioms
-- hold as PATHS (propositional equalities) in a genuine type.  No
-- arithmetic is used: this is the part that is the same for ℤ/n, for
-- knot diagrams modulo Reidemeister moves, and for any other quotient.
module QuotientQuandle where

open import Cubical.Foundations.Prelude
open import Cubical.HITs.SetQuotients

module Quot {ℓ ℓ'} {A : Type ℓ} (R : A → A → Type ℓ')
         (R-refl : ∀ a → R a a)
         (_▷_ : A → A → A)
         (▷-cong : ∀ a a' b b' → R a a' → R b b' → R (a ▷ b) (a' ▷ b'))
         (idem   : ∀ a → R (a ▷ a) a)
         (invol  : ∀ a b → R ((a ▷ b) ▷ b) a)
         (sdist  : ∀ a b c → R ((a ▷ b) ▷ c) ((a ▷ c) ▷ (b ▷ c)))
  where

  Q : Type (ℓ-max ℓ ℓ')
  Q = A / R

  _▶_ : Q → Q → Q
  _▶_ = setQuotBinOp R-refl R-refl _▷_ ▷-cong

  ▶-idem : ∀ x → x ▶ x ≡ x
  ▶-idem = elimProp (λ _ → squash/ _ _) (λ a → eq/ _ _ (idem a))

  ▶-invol : ∀ x y → (x ▶ y) ▶ y ≡ x
  ▶-invol = elimProp2 (λ _ _ → squash/ _ _) (λ a b → eq/ _ _ (invol a b))

  ▶-sdist : ∀ x y z → (x ▶ y) ▶ z ≡ (x ▶ z) ▶ (y ▶ z)
  ▶-sdist = elimProp3 (λ _ _ _ → squash/ _ _) (λ a b c → eq/ _ _ (sdist a b c))

  -- right translation is an equivalence-shaped bijection: its own inverse
  ▶-inj : ∀ x x' y → x ▶ y ≡ x' ▶ y → x ≡ x'
  ▶-inj x x' y p = sym (▶-invol x y) ∙ cong (_▶ y) p ∙ ▶-invol x' y

  -- the quotient map is a quandle homomorphism, by computation
  [▷] : ∀ a b → [ a ] ▶ [ b ] ≡ [ a ▷ b ]
  [▷] a b = refl
