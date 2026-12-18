{-# OPTIONS --safe --without-K --cubical-compatible #-}
-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath)
module Reject where
open import ResourceAlgebra.Prelude
open import ResourceAlgebra.Core
-- claim distributivity for an arbitrary resource algebra: must be rejected
bad : (R : ResourceAlgebra) → let open ResourceAlgebra R in ∀ a b c → (a ⊕ b) ⊗ c ≡ (a ⊗ c) ⊕ (b ⊗ c)
bad R a b c = refl
