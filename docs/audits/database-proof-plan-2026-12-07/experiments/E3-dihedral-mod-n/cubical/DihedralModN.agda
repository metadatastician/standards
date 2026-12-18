{-# OPTIONS --cubical --safe #-}
-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
-- Experiment E3, leg (b), instance: the dihedral quandle R/(n) for any
-- commutative ring R and element n, as a set quotient, and ℤ/n in
-- particular.  FULL CUBICAL (see QuotientQuandle).  Not part of any repo.
module DihedralModN where

open import Cubical.Foundations.Prelude
open import Cubical.Foundations.Structure
open import Cubical.Data.Sigma
open import Cubical.HITs.SetQuotients
open import Cubical.Algebra.CommRing
open import Cubical.Algebra.CommRing.Instances.Int
open import Cubical.Tactics.CommRingSolver
import QuotientQuandle as QQ

module Dihedral {ℓ} (R : CommRing ℓ) (n : fst R) where
  open CommRingStr (snd R)
  private A = fst R

  _◃_ : A → A → A
  a ◃ b = ((1r + 1r) · b) - a

  -- congruent modulo n
  _≈_ : A → A → Type ℓ
  a ≈ b = Σ[ k ∈ A ] a ≡ b + k · n

  private
    l-refl : (a n : A) → a ≡ a + 0r · n
    l-refl a n = solve! R

    l-cong : (a b k l n : A) →
      ((1r + 1r) · (b + l · n)) - (a + k · n)
        ≡ (((1r + 1r) · b) - a) + (((1r + 1r) · l) - k) · n
    l-cong a b k l n = solve! R

    l-idem : (a n : A) → ((1r + 1r) · a) - a ≡ a + 0r · n
    l-idem a n = solve! R

    l-invol : (a b n : A) → ((1r + 1r) · b) - (((1r + 1r) · b) - a) ≡ a + 0r · n
    l-invol a b n = solve! R

    l-sdist : (a b c n : A) →
      ((1r + 1r) · c) - (((1r + 1r) · b) - a)
        ≡ (((1r + 1r) · (((1r + 1r) · c) - b)) - (((1r + 1r) · c) - a)) + 0r · n
    l-sdist a b c n = solve! R

  ≈-refl : ∀ a → a ≈ a
  ≈-refl a = 0r , l-refl a n

  ◃-cong : ∀ a a' b b' → a ≈ a' → b ≈ b' → (a ◃ b) ≈ (a' ◃ b')
  ◃-cong a a' b b' (k , p) (l , q) =
    (((1r + 1r) · l) - k) , cong₂ _◃_ p q ∙ l-cong a' b' k l n

  module Quandle = QQ.Quot _≈_ ≈-refl _◃_ ◃-cong
    (λ a → 0r , l-idem a n)
    (λ a b → 0r , l-invol a b n)
    (λ a b c → 0r , l-sdist a b c n)

-- ℤ/n as a type, with the quandle axioms as propositional equalities
module ℤmod (n : fst ℤCommRing) where
  open Dihedral ℤCommRing n public
  ℤ/n : Type
  ℤ/n = Quandle.Q

  idempotent : (x : ℤ/n) → x Quandle.▶ x ≡ x
  idempotent = Quandle.▶-idem

  right-involutive : (x y : ℤ/n) → (x Quandle.▶ y) Quandle.▶ y ≡ x
  right-involutive = Quandle.▶-invol

  self-distributive : (x y z : ℤ/n) →
    (x Quandle.▶ y) Quandle.▶ z ≡ (x Quandle.▶ z) Quandle.▶ (y Quandle.▶ z)
  self-distributive = Quandle.▶-sdist
