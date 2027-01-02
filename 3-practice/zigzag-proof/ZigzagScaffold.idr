-- SPDX-License-Identifier: MPL-2.0
-- Zigzag testing proof scaffold, Idris 2 port.
-- STATUS: UNCHECKED -- no Idris 2 compiler was available in the
-- authoring environment.  The Agda mirror (ZigzagScaffold.agda) is
-- machine-checked (--safe --without-K, no postulates) and is the
-- evidence of record until this file is checked in CI.
module ZigzagScaffold

%default total

||| A zigzag system: aspect inventory, states, events, model step
||| relation, aspects touched per event, invariant owned per aspect.
||| Correspondence with a real executor is an assumption to evidence,
||| not a theorem of this scaffold.
parameters (Aspect, State, Event : Type)
           (Step : State -> Event -> State -> Type)
           (Touched : Event -> Aspect -> Type)
           (Inv : Aspect -> State -> Type)

  AllInv : State -> Type
  AllInv s = (a : Aspect) -> Inv a s

  data Route : State -> State -> Type where
    Done : Route s s
    Cons : Step s e s' -> Route s' t -> Route s t

  ||| Per-step assertion discipline (paper S4.2).
  data Checked : Route s t -> Type where
    CheckedDone : AllInv s -> Checked Done
    CheckedCons : AllInv s -> Checked r -> Checked (Cons st r)

  soundEnd : Checked r -> AllInv t
  soundEnd (CheckedDone h)   = h
  soundEnd (CheckedCons _ c) = soundEnd c

  ||| Some event on the route touches aspect a.
  data Touches : Route s t -> Aspect -> Type where
    HereT : Touched e a -> Touches (Cons st r) a
    SkipT : Touches r a -> Touches (Cons st r) a

  data Crosses : Route s t -> Aspect -> Aspect -> Type where
    Here  : Touched e a -> Touched e b -> Crosses (Cons st r) a b
    Later : Touched e a -> Touches r b -> Crosses (Cons st r) a b
    Skip  : Crosses r a b -> Crosses (Cons st r) a b

  record NegControl (a : Aspect) where
    constructor MkNegControl
    broken   : State
    violates : Inv a broken -> Void

||| Receipt evidence fields (paper S6.2).  Grade is derived by
||| function, never supplied by the tested repository (S6.3).
record Receipt where
  constructor MkReceipt
  revisionsPinned, inventoryDeclared, seedReplayable, coverageStated,
    faultsDeclared, negControlsCaught, correspondence,
    ondBoundaryStated, unknownsNamed : Bool

data Grade = GradeA | GradePartial | GradeNone

allEvidence : Receipt -> Bool
allEvidence r =
  revisionsPinned r && inventoryDeclared r && seedReplayable r &&
  coverageStated r && faultsDeclared r && negControlsCaught r &&
  correspondence r && ondBoundaryStated r && unknownsNamed r

gradeOf : Bool -> Grade
gradeOf True  = GradeA
gradeOf False = GradePartial

deriveGrade : Receipt -> Grade
deriveGrade r = gradeOf (allEvidence r)

||| Explicit code distinguishing GradeA, mirroring the Agda proof
||| route (no constructor-injectivity / indexed-match reliance).
gradeCode : Grade -> Bool
gradeCode GradeA       = True
gradeCode GradePartial = False
gradeCode GradeNone    = False

||| OND: observable trace constant over the secret (paper S6.4).
Noninterfering : (Secret, Obs : Type) -> (observe : Secret -> Obs) -> Type
Noninterfering Secret Obs observe = (x, y : Secret) -> observe x = observe y

residueSafe : Noninterfering Secret Obs observe -> (f : Obs -> Residue)
            -> (x, y : Secret) -> f (observe x) = f (observe y)
residueSafe ni f x y = cong f (ni x y)
