-- SPDX-License-Identifier: MPL-2.0
-- A development root for the gate's controls: --safe, so it cannot
-- postulate, and its cone reaches prover-supplied modules.
{-# OPTIONS --safe --without-K --cubical-compatible #-}
module Dev.Root where

open import Agda.Primitive using (Level; lzero; lsuc; _⊔_)
open import Agda.Builtin.Nat using (Nat; suc)
open import Dev.Lemma using (two)

one : Level
one = lsuc lzero ⊔ lzero

three : Nat
three = suc two
