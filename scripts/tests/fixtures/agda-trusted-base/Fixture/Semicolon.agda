-- SPDX-License-Identifier: MPL-2.0
-- The bypass reported on metadatastician/lintel#31: two postulates on one
-- line, separated by an explicit semicolon inside the layout block.
module Fixture.Semicolon where

postulate A : Set; Hidden : Set

postulate
  S₁ : Set; S₂ : Set
  S₃ : Set ;S₄ : Set
