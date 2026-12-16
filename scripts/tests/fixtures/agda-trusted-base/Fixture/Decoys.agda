{-# OPTIONS --no-import-sorts #-}
-- SPDX-License-Identifier: MPL-2.0
-- The word postulate in comments, pragmas and a string literal, none of
-- which declares anything.  Exactly one real postulate: Real.
-- postulate LineComment : Set
{- postulate BlockComment : Set
   {- postulate NestedComment : Set -} -}
module Fixture.Decoys where

open import Agda.Primitive using () renaming (Set to Type)

postulate Str : Type
{-# BUILTIN STRING Str #-}

decoy : Str
decoy = "postulate InString : Set"

postulate Real : Type -- postulate AfterCode : Set
{-# WARNING_ON_USAGE decoy "postulate InPragma : Set" #-}
