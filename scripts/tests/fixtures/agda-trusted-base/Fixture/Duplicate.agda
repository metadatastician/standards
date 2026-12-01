-- SPDX-License-Identifier: MPL-2.0
-- Two postulates with one short name in one top-level module.  The reader
-- lists module|name, which would merge them, so it must refuse.
module Fixture.Duplicate where

module Inner where
  postulate X : Set

postulate X : Set
