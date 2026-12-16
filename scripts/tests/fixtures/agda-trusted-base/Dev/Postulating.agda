-- SPDX-License-Identifier: MPL-2.0
-- A development module that postulates.  Checked without --safe, the gate
-- must still refuse it: a development module of the cone declares no
-- postulate.
{-# OPTIONS --without-K --cubical-compatible #-}
module Dev.Postulating where

open import Dev.Lemma using (two)

postulate Sneaky : Set; AlsoSneaky : Set
