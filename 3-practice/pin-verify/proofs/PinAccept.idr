-- SPDX-License-Identifier: MPL-2.0
--
-- PinAccept: the accept rule of scripts/verify-pin-diff.sh
-- (metadatastician-governance#91), as an interface contract (PROOF-POLICY
-- section 1).
--
-- What is modelled. One pin moving from one release to another, described by
-- the facts the checker decides on. `verdict` is the order in which it decides,
-- and the theorems say what an accepted change cannot be.
--
-- What is not modelled. Reading git, YAML and lock files; finding the `uses:`
-- lines; the byte comparison; lock reachability; what an approved release does.
-- Those are inputs here, not proved. The tie between this model and the shell
-- text is the exhaustive differential test
-- scripts/tests/verify-pin-diff-test.sh over the cases `main` prints
-- (pin-accept-cases.tsv beside this file). That tie is TESTED, with bounds,
-- not proved.
--
-- Check: idris2 --check --total PinAccept.idr, from this directory.
-- Cases: idris2 PinAccept.idr --exec main > pin-accept-cases.tsv
module PinAccept

%default total

||| `uses: a@<sha> # vX` or `uses: a@vX`.
public export
data Style = Hash | Tag

||| The repository's actions.lock in the proposed change: absent; moved exactly
||| as approved; left as it was; holding a record that is not the approved one;
||| or holding a record no workflow reaches.
public export
data Lock = NoLock | Exact | Stale | Forged | Extra

public export
data Dir = Up | Down

public export
record Case where
  constructor MkCase
  style      : Style
  lock       : Lock
  approved   : Bool -- the new release is on the owner's list
  dir        : Dir
  held       : Bool
  sameAction : Bool
  otherEdit  : Bool -- any byte outside the moved reference differs

||| Why a change goes to a human.
public export
data Reason = NeedsLock | Held | Backwards | NotApproved | FileDiffers | LockWrong

||| A tag is only immutable if a lock records its commit.
public export
needsLock : Style -> Lock -> Bool
needsLock Tag NoLock = True
needsLock _ _ = False

public export
isDown : Dir -> Bool
isDown Down = True
isDown Up = False

public export
lockBad : Lock -> Bool
lockBad NoLock = False
lockBad Exact = False
lockBad _ = True

public export
firstFail : List (Bool, Reason) -> Maybe Reason
firstFail [] = Nothing
firstFail ((True, r) :: _) = Just r
firstFail ((False, _) :: rest) = firstFail rest

public export
checks : Case -> List (Bool, Reason)
checks c =
  [ (needsLock (style c) (lock c), NeedsLock)
  , (held c, Held)
  , (isDown (dir c), Backwards)
  , (not (approved c), NotApproved)
  , (otherEdit c || not (sameAction c), FileDiffers)
  , (lockBad (lock c), LockWrong)
  ]

||| `Nothing` is a pass.
public export
verdict : Case -> Maybe Reason
verdict c = firstFail (checks c)

-- ── Theorems ──────────────────────────────────────────────────────────────

step : {b : Bool} -> firstFail ((b, r) :: rest) = Nothing
    -> (b = False, firstFail rest = Nothing)
step {b = False} p = (Refl, p)
step {b = True} Refl impossible

||| Everything an accepted case is known to satisfy.
public export
record Safe (c : Case) where
  constructor MkSafe
  isApproved  : approved c = True
  notHeld     : held c = False
  forward     : dir c = Up
  untouched   : (otherEdit c = False, sameAction c = True)
  lockRight   : Either (lock c = NoLock) (lock c = Exact)
  tagIsLocked : style c = Tag -> lock c = Exact

notFalse : {b : Bool} -> not b = False -> b = True
notFalse {b = True} _ = Refl
notFalse {b = False} Refl impossible

noEdit : {o, s : Bool} -> (o || not s) = False -> (o = False, s = True)
noEdit {o = False} {s = True} _ = (Refl, Refl)
noEdit {o = False} {s = False} Refl impossible
noEdit {o = True} Refl impossible

onlyUp : {d : Dir} -> isDown d = False -> d = Up
onlyUp {d = Up} _ = Refl
onlyUp {d = Down} Refl impossible

goodLock : {l : Lock} -> lockBad l = False -> Either (l = NoLock) (l = Exact)
goodLock {l = NoLock} _ = Left Refl
goodLock {l = Exact} _ = Right Refl
goodLock {l = Stale} Refl impossible
goodLock {l = Forged} Refl impossible
goodLock {l = Extra} Refl impossible

tagLock : {s : Style} -> {l : Lock} -> needsLock s l = False
       -> Either (l = NoLock) (l = Exact) -> s = Tag -> l = Exact
tagLock _ (Right p) _ = p
tagLock n (Left Refl) Refl = case n of Refl impossible

||| No accepted change is unapproved, held, a downgrade, carries another edit,
||| swaps the action, or leaves a wrong lock; and a tag is always locked.
export
acceptedIsSafe : (c : Case) -> verdict c = Nothing -> Safe c
acceptedIsSafe c p0 =
  let (noNeed, p1) = step p0
      (nh, p2) = step p1
      (up, p3) = step p2
      (ap, p4) = step p3
      (ed, p5) = step p4
      (lk, _) = step p5
      locked = goodLock lk
  in MkSafe (notFalse ap) nh (onlyUp up) (noEdit ed) locked (tagLock noNeed locked)

||| The rule is not vacuous: an honest move is accepted, either way of pinning.
export
honestHash : verdict (MkCase Hash NoLock True Up False True False) = Nothing
honestHash = Refl

export
honestTag : verdict (MkCase Tag Exact True Up False True False) = Nothing
honestTag = Refl

-- ── The case table ────────────────────────────────────────────────────────

showStyle : Style -> String
showStyle Hash = "hash"
showStyle Tag = "tag"

showLock : Lock -> String
showLock NoLock = "none"
showLock Exact = "exact"
showLock Stale = "stale"
showLock Forged = "forged"
showLock Extra = "extra"

showDir : Dir -> String
showDir Up = "up"
showDir Down = "down"

yn : Bool -> String
yn True = "y"
yn False = "n"

showVerdict : Maybe Reason -> String
showVerdict Nothing = "pass"
showVerdict (Just NeedsLock) = "needs-lock"
showVerdict (Just Held) = "held"
showVerdict (Just Backwards) = "backwards"
showVerdict (Just NotApproved) = "not-approved"
showVerdict (Just FileDiffers) = "file-differs"
showVerdict (Just LockWrong) = "lock-wrong"

allCases : List Case
allCases =
  [ MkCase s l a d h same o
  | s <- [Hash, Tag], l <- [NoLock, Exact, Stale, Forged, Extra]
  , a <- [True, False], d <- [Up, Down], h <- [False, True]
  , same <- [True, False], o <- [False, True] ]

line : Case -> String
line c = showStyle (style c) ++ "\t" ++ showLock (lock c) ++ "\t" ++ yn (approved c)
      ++ "\t" ++ showDir (dir c) ++ "\t" ++ yn (held c) ++ "\t" ++ yn (sameAction c)
      ++ "\t" ++ yn (otherEdit c) ++ "\t" ++ showVerdict (verdict c)

main : IO ()
main = traverse_ (putStrLn . line) allCases
