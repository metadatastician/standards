-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
||| Experiment: the deed -> environment projection, stated before it is built.
||| Model only. Not wired to kyX, deed_lint or any real Guix/Nix output.
module EnvProjection

import Canon

%default total

public export
data Channel = MkChannel String String String      -- name, url, commit

public export
data Pin = MkPin String String                     -- name, version

||| What a provisioning praxis deed would declare.
public export
data Env = MkEnv (List Channel) (List Pin)

public export
data Target = Guix | Nix

-- Target ASTs: data, not strings. Rendering is a separate, later step.
public export
data GuixChannel = MkGuixChannel String String String
public export
data GuixSpec = MkGuixSpec String String
public export
data GuixOut = MkGuixOut (List GuixChannel) (List GuixSpec)   -- channels.scm, manifest.scm

public export
data FlakeInput = MkFlakeInput String String String
public export
data NixPkg = MkNixPkg String String
public export
data NixOut = MkNixOut (List FlakeInput) (List NixPkg)

public export
Out : Target -> Type
Out Guix = GuixOut
Out Nix  = NixOut

public export
gCh : Channel -> GuixChannel
gCh (MkChannel n u c) = MkGuixChannel n u c
public export
gChR : GuixChannel -> Channel
gChR (MkGuixChannel n u c) = MkChannel n u c
public export
gPk : Pin -> GuixSpec
gPk (MkPin n v) = MkGuixSpec n v
public export
gPkR : GuixSpec -> Pin
gPkR (MkGuixSpec n v) = MkPin n v

public export
nCh : Channel -> FlakeInput
nCh (MkChannel n u c) = MkFlakeInput n u c
public export
nChR : FlakeInput -> Channel
nChR (MkFlakeInput n u c) = MkChannel n u c
public export
nPk : Pin -> NixPkg
nPk (MkPin n v) = MkNixPkg n v
public export
nPkR : NixPkg -> Pin
nPkR (MkNixPkg n v) = MkPin n v

public export
project : (t : Target) -> Env -> Out t
project Guix (MkEnv cs ps) = MkGuixOut (map gCh cs) (map gPk ps)
project Nix  (MkEnv cs ps) = MkNixOut  (map nCh cs) (map nPk ps)

||| Read a generated artefact back into the deed's terms.
public export
retract : (t : Target) -> Out t -> Env
retract Guix (MkGuixOut cs ps) = MkEnv (map gChR cs) (map gPkR ps)
retract Nix  (MkNixOut cs ps)  = MkEnv (map nChR cs) (map nPkR ps)

mapRetract : (f : a -> b) -> (g : b -> a)
          -> ((x : a) -> g (f x) = x) -> (xs : List a) -> map g (map f xs) = xs
mapRetract f g h [] = Refl
mapRetract f g h (x :: xs) = cong2 (::) (h x) (mapRetract f g h xs)

gChRT : (c : Channel) -> gChR (gCh c) = c
gChRT (MkChannel _ _ _) = Refl
gPkRT : (p : Pin) -> gPkR (gPk p) = p
gPkRT (MkPin _ _) = Refl
nChRT : (c : Channel) -> nChR (nCh c) = c
nChRT (MkChannel _ _ _) = Refl
nPkRT : (p : Pin) -> nPkR (nPk p) = p
nPkRT (MkPin _ _) = Refl

||| THEOREM 1 (no residue). The artefact holds nothing the deed does not:
||| deleting it loses no information, so it can be regenerated on demand.
export
retractProject : (t : Target) -> (e : Env) -> retract t (project t e) = e
retractProject Guix (MkEnv cs ps) =
  cong2 MkEnv (mapRetract gCh gChR gChRT cs) (mapRetract gPk gPkR gPkRT ps)
retractProject Nix (MkEnv cs ps) =
  cong2 MkEnv (mapRetract nCh nChR nChRT cs) (mapRetract nPk nPkR nPkRT ps)

||| THEOREM 2 (targets agree). The Guix and Nix outputs of one deed
||| describe the same environment.
export
targetsAgree : (e : Env) -> retract Guix (project Guix e) = retract Nix (project Nix e)
targetsAgree e = trans (retractProject Guix e) (sym (retractProject Nix e))

||| THEOREM 3 (injective). Two different declarations never yield the same artefact.
export
projectInjective : (t : Target) -> (a, b : Env) -> project t a = project t b -> a = b
projectInjective t a b prf =
  trans (sym (retractProject t a)) (trans (cong (retract t) prf) (retractProject t b))

gChTR : (c : GuixChannel) -> gCh (gChR c) = c
gChTR (MkGuixChannel _ _ _) = Refl
gPkTR : (p : GuixSpec) -> gPk (gPkR p) = p
gPkTR (MkGuixSpec _ _) = Refl
nChTR : (c : FlakeInput) -> nCh (nChR c) = c
nChTR (MkFlakeInput _ _ _) = Refl
nPkTR : (p : NixPkg) -> nPk (nPkR p) = p
nPkTR (MkNixPkg _ _) = Refl

||| THEOREM 4 (write-back). Reading an artefact back into deed terms and
||| regenerating reproduces that artefact exactly.
export
projectRetract : (t : Target) -> (o : Out t) -> project t (retract t o) = o
projectRetract Guix (MkGuixOut cs ps) =
  cong2 MkGuixOut (mapRetract gChR gCh gChTR cs) (mapRetract gPkR gPk gPkTR ps)
projectRetract Nix (MkNixOut cs ps) =
  cong2 MkNixOut (mapRetract nChR nCh nChTR cs) (mapRetract nPkR nPk nPkTR ps)

||| Canonical form of a declaration: both lists sorted.
public export
canonEnv : (lc : Channel -> Channel -> Bool) -> (lp : Pin -> Pin -> Bool) -> Env -> Env
canonEnv lc lp (MkEnv cs ps) = MkEnv (canon lc cs) (canon lp ps)

||| THEOREM 5 (order-independence, lifted). Two declarations that differ only
||| in the order of their entries generate the same artefact, for any target.
export
projectOrderFree : (t : Target)
  -> (lc : Channel -> Channel -> Bool) -> Laws lc
  -> (lp : Pin -> Pin -> Bool) -> Laws lp
  -> Perm cs cs' -> Perm ps ps'
  -> project t (canonEnv lc lp (MkEnv cs ps)) = project t (canonEnv lc lp (MkEnv cs' ps'))
projectOrderFree t lc llc lp llp pc pp =
  cong (project t) (cong2 MkEnv (canonPerm lc llc pc) (canonPerm lp llp pp))
