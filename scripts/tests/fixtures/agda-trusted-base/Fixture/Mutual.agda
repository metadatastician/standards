-- SPDX-License-Identifier: MPL-2.0
-- Postulates in mutual, private, and instance blocks.
module Fixture.Mutual where

mutual
  postulate M : Set

  data D : Set where
    d : M → D

private
  postulate P : Set

private postulate P₂ : Set


postulate
  instance I : M
