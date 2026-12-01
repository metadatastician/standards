-- SPDX-License-Identifier: MPL-2.0
-- Names that HTML escapes: <, >, &, and a quote.
module Fixture.Operators where

postulate
  _<&>_ : Set → Set → Set
  a'b   : Set
