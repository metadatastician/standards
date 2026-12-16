-- SPDX-License-Identifier: MPL-2.0
-- A postulate in a where block, and one in a nested module.
module Fixture.Where where

f : Set₁
f = W
  where
  postulate W : Set₁

module Inner where
  postulate InInner : Set
