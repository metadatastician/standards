{-# OPTIONS --safe --without-K --cubical-compatible --exact-split --no-sized-types --no-guardedness #-}
-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
-- E1: the lemma instantiated, with no new proof, at two existing carriers.
module Instances where

open import ResourceAlgebra.Prelude
open import ResourceAlgebra.Core
open import PathLemma
import ResourceAlgebra.Instances.MaxPlusTop as T
import ResourceAlgebra.Instances.MinMax as M
import ResourceAlgebra.Instances.Loss as L

-- Trope quality loss read as worst-case-over-inputs, sum-along-path, with a
-- top for an unbounded (unrepairable) step: MaxPlusTop.
module TropeWorstCase = Paths T.MaxPlusTop T.MaxPlusTop-dioid T.MaxPlusTop-annihilating

-- Bottleneck reading (weakest hop): MinMax.
module Bottleneck = Paths M.MinMax M.MinMax-dioid M.MinMax-annihilating

-- The overflow found in tropecheck-rs (register TR-P0-1) cannot be stated
-- here: the carrier is ℕ, so 9223372036854775807 + 1 is not 0-ish.
big : Nat
big = 9223372036854775807

no-wrap : T.val big T.⊗t T.val 1 ≡ T.val 9223372036854775808
no-wrap = refl

-- and the unbounded step absorbs any finite later step (deception is not
-- repaired downstream, in this reading)
top-absorbs : ∀ n → T.top T.⊗t T.val n ≡ T.top
top-absorbs n = refl
