{-# OPTIONS --safe --without-K --cubical-compatible #-}
-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
-- Experiment E2 (register VS-R).  Not part of any repo.
--
-- echo-types/proofs/agda/EchoPartialSection.agda already holds the Agda
-- source for the guarded-fill and merge rungs (R3, R9) that
-- verisimdb/formal/Recovery.v rechecks.  It holds NO Agda source for the
-- convergence rung (R10): step_progress, iter_9_fixpoint and
-- iter_9_no_conflicts exist only in Rocq.
--
-- This file ports the DEFINITIONS and STATEMENTS of that rung to Agda so
-- the two sides can be reconciled.  Statements are given as types.  Only
-- the three marked "proved here" have inhabitants; the rest are OPEN in
-- Agda.  Nothing is postulated.
module RecoveryStatements where

open import Data.Bool.Base using (Bool; true; false; not; if_then_else_)
open import Data.Maybe.Base using (Maybe; just; nothing)
open import Data.Nat.Base using (ℕ; zero; suc; _<_)
open import Data.List.Base using (List; []; _∷_; length; filter; cartesianProduct)
open import Data.Product.Base using (_×_; _,_; proj₁; proj₂; ∃-syntax)
open import Data.Sum.Base using (_⊎_)
open import Relation.Nullary.Decidable.Core using (Dec; yes; no)
open import Relation.Binary.PropositionalEquality using (_≡_; refl; _≢_)

data Modality : Set where
  Graph Vector Tensor Semantic Document Temporal Provenance Spatial : Modality

all : List Modality
all = Graph ∷ Vector ∷ Tensor ∷ Semantic ∷ Document ∷ Temporal ∷ Provenance ∷ Spatial ∷ []

module Kernel (Ident Val : Set)
              (conflict : Val → Val → Bool)
              (propose′ : Ident → (Modality → Maybe Val) → Modality → Maybe Val)
  where

  record Octad : Set where
    constructor mk
    field
      oid : Ident
      φ   : Modality → Maybe Val
  open Octad

  propose : Octad → Modality → Maybe Val
  propose o = propose′ (oid o) (φ o)

  is-just : Maybe Val → Bool
  is-just (just _) = true
  is-just nothing  = false

  present : Octad → Modality → Bool
  present o m = is-just (φ o m)

  filterᵇ : {A : Set} → (A → Bool) → List A → List A
  filterᵇ p []       = []
  filterᵇ p (x ∷ xs) = if p x then x ∷ filterᵇ p xs else filterᵇ p xs

  missing : Octad → List Modality
  missing o = filterᵇ (λ m → not (present o m)) all

  -- guarded fill: keep what is there, take the proposal where there is nothing
  fillφ : Maybe Val → Maybe Val → Maybe Val
  fillφ (just v) _ = just v
  fillφ nothing  p = p

  fill : Octad → Octad
  fill o = mk (oid o) (λ m → fillφ (φ o m) (propose o m))

  conflictφ : Maybe Val → Maybe Val → Bool
  conflictφ (just a) (just b) = conflict a b
  conflictφ (just _) nothing  = false
  conflictφ nothing  _        = false

  conflictAt : Octad → Modality × Modality → Bool
  conflictAt o p = conflictφ (φ o (proj₁ p)) (φ o (proj₂ p))

  nconflicts : Octad → ℕ
  nconflicts o = length (filterᵇ (conflictAt o) (cartesianProduct all all))

  overwritePresent : Val → Octad → Octad
  overwritePresent d o = mk (oid o) (λ m → ow (φ o m))
    where ow : Maybe Val → Maybe Val
          ow (just _) = just d
          ow nothing  = nothing

  module Step (winner : Octad → Maybe Modality) where

    pick : Octad → Maybe Modality → Octad
    pick o nothing  = o
    pick o (just w) = pick′ (φ o w)
      where pick′ : Maybe Val → Octad
            pick′ (just d) = overwritePresent d o
            pick′ nothing  = o

    decide : ℕ → Octad → Octad
    decide zero    o = o
    decide (suc _) o = pick o (winner o)

    normalise : Octad → Octad
    normalise o = decide (nconflicts o) o

    step : Octad → Octad
    step o = normalise (fill o)

    iter : ℕ → Octad → Octad
    iter zero    o = o
    iter (suc k) o = iter k (step o)

    LexLt : ℕ × ℕ → ℕ × ℕ → Set
    LexLt (a , b) (c , d) = (a < c) ⊎ ((a ≡ c) × (b < d))

    μ : Octad → ℕ × ℕ
    μ o = length (missing o) , nconflicts o

    -- hypotheses of the Rocq section, as types
    ConflictRefl : Set
    ConflictRefl = ∀ x → conflict x x ≡ false

    WinnerSome : Set
    WinnerSome = ∀ o → nconflicts o ≢ 0 → ∃[ w ] ∃[ d ] (winner o ≡ just w × φ o w ≡ just d)

    -- R3, proved here ------------------------------------------------------
    fill-preserves-id : ∀ o → oid (fill o) ≡ oid o
    fill-preserves-id o = refl

    fill-guarded : ∀ o m v → φ o m ≡ just v → φ (fill o) m ≡ just v
    fill-guarded o m v h = fillφ-just (φ o m) (propose o m) h
      where fillφ-just : ∀ x p {v} → x ≡ just v → fillφ x p ≡ just v
            fillφ-just (just _) p h = h
            fillφ-just nothing  p ()

    iter-unfold : ∀ n o → iter (suc n) o ≡ iter n (step o)
    iter-unfold n o = refl

    -- R10, statements only: OPEN in Agda, proved in Rocq (Recovery.v) -------
    StepProgress : Set
    StepProgress = ConflictRefl → WinnerSome →
      ∀ o → (step o ≡ o) ⊎ LexLt (μ (step o)) (μ o)

    Iter9Fixpoint : Set
    Iter9Fixpoint = ConflictRefl → WinnerSome → ∀ o → step (iter 9 o) ≡ iter 9 o

    Iter9NoConflicts : Set
    Iter9NoConflicts = ConflictRefl → WinnerSome → ∀ o → nconflicts (iter 9 o) ≡ 0

    IterPreservesId : Set
    IterPreservesId = ∀ n o → oid (iter n o) ≡ oid o
