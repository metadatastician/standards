-- SPDX-License-Identifier: MPL-2.0
{-# OPTIONS --safe --without-K --cubical-compatible #-}
module Dev.Lemma where

open import Agda.Builtin.Nat using (Nat; zero; suc)

two : Nat
two = suc (suc zero)
