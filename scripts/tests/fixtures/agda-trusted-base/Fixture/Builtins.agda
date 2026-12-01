-- SPDX-License-Identifier: MPL-2.0
-- BUILTIN-bound postulates and primitives.  A primitive is not a postulate.
module Fixture.Builtins where

open import Agda.Primitive using (Level)

postulate Str : Set
{-# BUILTIN STRING Str #-}

data Bool : Set where
  false true : Bool
{-# BUILTIN BOOL  Bool  #-}
{-# BUILTIN FALSE false #-}
{-# BUILTIN TRUE  true  #-}

primitive primStringEquality : Str → Str → Bool

postulate
  _<+>_ : Str → Str → Str
  Unbound : Set
