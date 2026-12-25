-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
||| The emitter test. It replaces emit-test.mjs: the estate allows no
||| hand-authored JavaScript, so the test is Idris2, compiled with the same
||| --cg javascript as the emitter and run under Bun.
module EmitTest

import Data.String
import Data.List
import System
import Emit

%default total

a, b, want : String
a = "idris2 0.7.0\nchez-scheme 10.0.0\ngmp 6.3.0\n"
b = "gmp 6.3.0\nidris2 0.7.0\nchez-scheme 10.0.0\n"
want = "(specifications->manifest\n (list\n  \"chez-scheme@10.0.0\"\n  \"gmp@6.3.0\"\n  \"idris2@0.7.0\"))\n"

cases : List (String, Bool)
cases =
  [ ("guix output is the expected text", emitGuix a == want)
  , ("guix output is the same for a reordered input", emitGuix a == emitGuix b)
  , ("nix output is the same for a reordered input", emitNix a == emitNix b)
  , ("a changed version changes the output",
     emitGuix a /= emitGuix "idris2 0.8.0\nchez-scheme 10.0.0\ngmp 6.3.0\n")
  , ("a malformed line is dropped, not guessed",
     emitGuix "idris2\n" == "(specifications->manifest\n (list))\n")
  ]

report : (String, Bool) -> IO ()
report (n, ok) = putStrLn ((if ok then "PASS " else "FAIL ") ++ n)

main : IO ()
main = do
  traverse_ report cases
  putStr (emitNix a)
  if all snd cases then exitSuccess else exitFailure
