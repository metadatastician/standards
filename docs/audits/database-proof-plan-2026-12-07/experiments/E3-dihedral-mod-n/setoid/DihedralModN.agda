{-# OPTIONS --safe --without-K --cubical-compatible #-}
-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
-- Experiment E3, leg (a): the dihedral quandle on ℤ/n as a SETOID, under
-- the estate's canonical flags.  Register QD-M1.  Not part of any repo.
--
-- Carrier ℤ, equality "congruent mod n", operation a ▷ b = 2b − a.
-- What is proved: ≈ is an equivalence, ▷ respects it, and the three
-- quandle axioms hold up to ≈.  What is NOT obtained: a type ℤ/n whose
-- propositional equality is congruence.  Every later user (colourings,
-- counting) must carry ≈ and the respect proofs by hand.
module DihedralModN where

open import Data.Integer using (ℤ; _+_; _-_; _*_; -_; +_; 0ℤ)
open import Data.Integer.Solver using (module +-*-Solver)
open import Data.Product using (Σ; _,_)
open import Relation.Binary.PropositionalEquality using (_≡_; refl)
open +-*-Solver

_▷_ : ℤ → ℤ → ℤ
a ▷ b = (+ 2) * b - a

module Mod (n : ℤ) where

  -- a ≈ b  when  a = b + k·n  for some k
  _≈_ : ℤ → ℤ → Set
  a ≈ b = Σ ℤ λ k → a ≡ b + k * n

  ≈-refl : ∀ a → a ≈ a
  ≈-refl a = 0ℤ , solve 2 (λ a n → a := a :+ con 0ℤ :* n) refl a n

  ≈-sym : ∀ {a b} → a ≈ b → b ≈ a
  ≈-sym {b = b} (k , refl) =
    - k , solve 3 (λ b k n → b := (b :+ k :* n) :+ (:- k) :* n) refl b k n

  ≈-trans : ∀ {a b c} → a ≈ b → b ≈ c → a ≈ c
  ≈-trans {c = c} (k , refl) (l , refl) =
    k + l , solve 4 (λ c k l n → (c :+ l :* n) :+ k :* n := c :+ (k :+ l) :* n) refl c k l n

  -- the operation is well defined on classes
  ▷-cong : ∀ {a a′ b b′} → a ≈ a′ → b ≈ b′ → (a ▷ b) ≈ (a′ ▷ b′)
  ▷-cong {a′ = a′} {b′ = b′} (k , refl) (l , refl) =
    (+ 2) * l - k ,
    solve 5 (λ a b k l n →
      con (+ 2) :* (b :+ l :* n) :- (a :+ k :* n)
        := (con (+ 2) :* b :- a) :+ (con (+ 2) :* l :- k) :* n)
      refl a′ b′ k l n

  -- quandle axioms, up to ≈ (each holds on the nose in ℤ)
  idempotent : ∀ a → (a ▷ a) ≈ a
  idempotent a = 0ℤ , solve 2 (λ a n → con (+ 2) :* a :- a := a :+ con 0ℤ :* n) refl a n

  right-involutive : ∀ a b → ((a ▷ b) ▷ b) ≈ a
  right-involutive a b =
    0ℤ , solve 3 (λ a b n → con (+ 2) :* b :- (con (+ 2) :* b :- a) := a :+ con 0ℤ :* n) refl a b n

  self-distrib : ∀ a b c → ((a ▷ b) ▷ c) ≈ ((a ▷ c) ▷ (b ▷ c))
  self-distrib a b c =
    0ℤ , solve 4 (λ a b c n →
      con (+ 2) :* c :- (con (+ 2) :* b :- a)
        := (con (+ 2) :* (con (+ 2) :* c :- b) :- (con (+ 2) :* c :- a)) :+ con 0ℤ :* n)
      refl a b c n

-- sanity: in ℤ/3, 1 ▷ 2 = 3 ≈ 0
_ : Mod._≈_ (+ 3) ((+ 1) ▷ (+ 2)) 0ℤ
_ = + 1 , refl
