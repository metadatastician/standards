-- SPDX-License-Identifier: MPL-2.0
--
-- GateVerdict: how scripts/idris2-proof-gate.sh turns what it observed into
-- a verdict, as an interface contract (PROOF-POLICY section 1).
--
-- What is modelled. The gate makes observations about a set of proofs. Each
-- one holds, is broken, or could not be made. `verdict` is the rule that turns
-- the list of them into one of three answers, and the theorems say what each
-- answer means. A run that checked nothing, or could not check something, is
-- never reported as proved, and a run is refused only on evidence of a fault.
--
-- What is not modelled. Whether each observation is itself right: running
-- Idris2, reading its answers, and scanning the source. Those are inputs here,
-- not proved. The tie between this model and the shell text is the
-- exhaustive comparison in scripts/tests/idris2/idris2-proof-gate-test.sh over
-- the cases `main` prints (gate-verdict-cases.tsv beside this file). That tie
-- is TESTED, with bounds, not proved. The same test plants faults in real
-- proofs to measure the observations.
--
-- Check: idris2 --check --total GateVerdict.idr, from this directory.
-- Cases: idris2 GateVerdict.idr --exec main > gate-verdict-cases.tsv
module GateVerdict

%default total

||| One observation: it holds, it is broken, or it could not be made.
public export
data Fact = Holds | Broken | Unknown

public export
data Verdict = Proved | Refused | NotChecked

||| A fault found outranks anything that could not be checked, and anything
||| that could not be checked outranks what held.
public export
join : Verdict -> Verdict -> Verdict
join Refused _ = Refused
join _ Refused = Refused
join NotChecked _ = NotChecked
join _ NotChecked = NotChecked
join Proved Proved = Proved

public export
one : Fact -> Verdict
one Holds = Proved
one Broken = Refused
one Unknown = NotChecked

||| The verdict on the observations. No observations at all is not a pass.
public export
verdict : List Fact -> Verdict
verdict [] = NotChecked
verdict [f] = one f
verdict (f :: g :: fs) = join (one f) (verdict (g :: fs))

public export
data Every : (p : Fact -> Type) -> List Fact -> Type where
  Nil  : Every p []
  (::) : p f -> Every p fs -> Every p (f :: fs)

public export
data Some : (p : Fact -> Type) -> List Fact -> Type where
  Here  : p f -> Some p (f :: fs)
  There : Some p fs -> Some p (f :: fs)

joinProved : (a, b : Verdict) -> join a b = Proved -> (a = Proved, b = Proved)
joinProved Proved Proved _ = (Refl, Refl)
joinProved Proved Refused Refl impossible
joinProved Proved NotChecked Refl impossible
joinProved Refused _ Refl impossible
joinProved NotChecked Proved Refl impossible
joinProved NotChecked Refused Refl impossible
joinProved NotChecked NotChecked Refl impossible

joinRefused : (a, b : Verdict) -> join a b = Refused -> Either (a = Refused) (b = Refused)
joinRefused Refused _ _ = Left Refl
joinRefused Proved Refused _ = Right Refl
joinRefused NotChecked Refused _ = Right Refl
joinRefused Proved Proved Refl impossible
joinRefused Proved NotChecked Refl impossible
joinRefused NotChecked Proved Refl impossible
joinRefused NotChecked NotChecked Refl impossible

refusedRight : (a : Verdict) -> join a Refused = Refused
refusedRight Proved = Refl
refusedRight Refused = Refl
refusedRight NotChecked = Refl

oneProved : (f : Fact) -> one f = Proved -> f = Holds
oneProved Holds _ = Refl
oneProved Broken Refl impossible
oneProved Unknown Refl impossible

oneRefused : (f : Fact) -> one f = Refused -> f = Broken
oneRefused Broken _ = Refl
oneRefused Holds Refl impossible
oneRefused Unknown Refl impossible

||| No false pass: "proved" means every observation was made and holds.
export
provedMeansAllHold : (fs : List Fact) -> verdict fs = Proved -> Every (\f => f = Holds) fs
provedMeansAllHold [] Refl impossible
provedMeansAllHold [f] p = [oneProved f p]
provedMeansAllHold (f :: g :: fs) p =
  let (h, t) = joinProved (one f) (verdict (g :: fs)) p
  in oneProved f h :: provedMeansAllHold (g :: fs) t

||| Nothing checked is never "proved".
export
nothingIsNotProved : Not (verdict [] = Proved)
nothingIsNotProved Refl impossible

||| No false alarm: if every observation holds, and there is one, it is proved.
export
allHoldIsProved : (f : Fact) -> (fs : List Fact) ->
                  Every (\x => x = Holds) (f :: fs) -> verdict (f :: fs) = Proved
allHoldIsProved Holds [] [Refl] = Refl
allHoldIsProved Broken _ (Refl :: _) impossible
allHoldIsProved Unknown _ (Refl :: _) impossible
allHoldIsProved Holds (g :: fs) (Refl :: rest) = rewrite allHoldIsProved g fs rest in Refl

||| "Refused" always has a fault behind it, never just a missing tool.
export
refusedMeansFault : (fs : List Fact) -> verdict fs = Refused -> Some (\f => f = Broken) fs
refusedMeansFault [] Refl impossible
refusedMeansFault [f] p = Here (oneRefused f p)
refusedMeansFault (f :: g :: fs) p =
  case joinRefused (one f) (verdict (g :: fs)) p of
    Left h => Here (oneRefused f h)
    Right t => There (refusedMeansFault (g :: fs) t)

||| A fault is always refused, whatever else could not be checked.
export
faultIsRefused : (fs : List Fact) -> Some (\f => f = Broken) fs -> verdict fs = Refused
faultIsRefused [Broken] (Here Refl) = Refl
faultIsRefused [_] (There (Here _)) impossible
faultIsRefused [_] (There (There _)) impossible
faultIsRefused (Broken :: g :: fs) (Here Refl) = Refl
faultIsRefused (f :: g :: fs) (There t) =
  rewrite faultIsRefused (g :: fs) t in refusedRight (one f)

-- The case table: every list of up to five observations.

showFact : Fact -> String
showFact Holds = "y"
showFact Broken = "n"
showFact Unknown = "u"

showVerdict : Verdict -> String
showVerdict Proved = "proved"
showVerdict Refused = "refused"
showVerdict NotChecked = "not-checked"

listsOf : Nat -> List (List Fact)
listsOf Z = [[]]
listsOf (S k) = [ f :: fs | f <- [Holds, Broken, Unknown], fs <- listsOf k ]

line : List Fact -> String
line fs = concat (map showFact fs) ++ "\t" ++ showVerdict (verdict fs)

main : IO ()
main = traverse_ (putStrLn . line) (concatMap listsOf [0, 1, 2, 3, 4, 5])
