-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
||| The exported emitter. It calls the proven `project` and `canonEnv`.
||| Parsing the input lines and rendering the text are NOT proved; they are tested.
module Emit

import Data.String
import Data.List
import Canon
import EnvProjection

%default total

ltePin : Pin -> Pin -> Bool
ltePin (MkPin a v) (MkPin b w) = (a, v) <= (b, w)

lteCh : Channel -> Channel -> Bool
lteCh (MkChannel a _ _) (MkChannel b _ _) = a <= b

parsePin : String -> List Pin
parsePin l = case words l of
  [n, v] => [MkPin n v]
  _ => []

renderGuix : GuixOut -> String
renderGuix (MkGuixOut _ ps) =
  "(specifications->manifest\n (list" ++ concatMap (\(MkGuixSpec n v) => "\n  \"" ++ n ++ "@" ++ v ++ "\"") ps ++ "))\n"

renderNix : NixOut -> String
renderNix (MkNixOut _ ps) =
  "{ pkgs }: pkgs.mkShell { packages = [" ++ concatMap (\(MkNixPkg n v) => " pkgs." ++ n) ps ++ " ]; }\n"

env : String -> Env
env s = canonEnv lteCh ltePin (MkEnv [] (concatMap parsePin (lines s)))

||| Input: one "name version" per line, any order.
%export "javascript:kyx_emit_guix_manifest"
export
emitGuix : String -> String
emitGuix s = renderGuix (project Guix (env s))

%export "javascript:kyx_emit_nix_shell"
export
emitNix : String -> String
emitNix s = renderNix (project Nix (env s))

main : IO ()
main = pure ()
