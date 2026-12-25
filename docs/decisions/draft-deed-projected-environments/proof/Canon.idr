-- SPDX-License-Identifier: MPL-2.0
-- SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
||| Order-independence: a canonical sort gives the same list for any reordering.
||| Generic in the element type; the order laws are explicit hypotheses.
module Canon

%default total

public export
data Perm : List a -> List a -> Type where
  PNil   : Perm [] []
  PSkip  : {x : a} -> Perm xs ys -> Perm (x :: xs) (x :: ys)
  PSwap  : {x, y : a} -> {xs : List a} -> Perm (x :: y :: xs) (y :: x :: xs)
  PTrans : Perm xs ys -> Perm ys zs -> Perm xs zs

public export
insert : (lte : a -> a -> Bool) -> a -> List a -> List a
insert lte x [] = [x]
insert lte x (h :: t) = if lte x h then x :: h :: t else h :: insert lte x t

public export
canon : (lte : a -> a -> Bool) -> List a -> List a
canon lte [] = []
canon lte (x :: xs) = insert lte x (canon lte xs)

decB : (b : Bool) -> Either (b = True) (b = False)
decB True = Left Refl
decB False = Right Refl

insT : (lte : a -> a -> Bool) -> (x, h : a) -> (t : List a)
    -> lte x h = True -> insert lte x (h :: t) = x :: h :: t
insT lte x h t p = rewrite p in Refl

insF : (lte : a -> a -> Bool) -> (x, h : a) -> (t : List a)
    -> lte x h = False -> insert lte x (h :: t) = h :: insert lte x t
insF lte x h t p = rewrite p in Refl

tf : {0 b : Bool} -> b = True -> b = False -> Void
tf p q = case trans (sym p) q of Refl impossible

||| Laws a comparison must satisfy. For Nat they are proved below; for the
||| primitive String comparison they can only be ASSUMED.
public export
record Laws (lte : a -> a -> Bool) where
  constructor MkLaws
  total' : (x, y : a) -> lte x y = False -> lte y x = True
  anti   : (x, y : a) -> lte x y = True -> lte y x = True -> x = y
  trans' : (x, y, z : a) -> lte x y = True -> lte y z = True -> lte x z = True

-- both elements go in front of h
frontFront : (lte : a -> a -> Bool) -> Laws lte -> (x, y, h : a) -> (t : List a)
          -> lte x h = True -> lte y h = True
          -> insert lte x (y :: h :: t) = insert lte y (x :: h :: t)
frontFront lte l x y h t xh yh with (decB (lte x y), decB (lte y x))
  _ | (Left xy, Left yx) = case l.anti x y xy yx of Refl => Refl
  _ | (Left xy, Right yx) =
        trans (insT lte x y (h :: t) xy)
              (sym (trans (insF lte y x (h :: t) yx) (cong (x ::) (insT lte y h t yh))))
  _ | (Right xy, Left yx) =
        trans (trans (insF lte x y (h :: t) xy) (cong (y ::) (insT lte x h t xh)))
              (sym (insT lte y x (h :: t) yx))
  _ | (Right xy, Right yx) = absurd (tf (l.total' x y xy) yx)

-- x goes in front of h, y goes after it
frontBack : (lte : a -> a -> Bool) -> Laws lte -> (x, y, h : a) -> (r : List a)
         -> lte x h = True -> lte y h = False
         -> insert lte y (x :: h :: r) = x :: h :: insert lte y r
frontBack lte l x y h r xh yh with (decB (lte y x))
  _ | Left yx  = absurd (tf (l.trans' y x h yx xh) yh)
  _ | Right yx = trans (insF lte y x (h :: r) yx) (cong (x ::) (insF lte y h r yh))

export
insertComm : (lte : a -> a -> Bool) -> Laws lte -> (x, y : a) -> (xs : List a)
          -> insert lte x (insert lte y xs) = insert lte y (insert lte x xs)
insertComm lte l x y [] with (decB (lte x y), decB (lte y x))
  _ | (Left xy, Left yx) = case l.anti x y xy yx of Refl => Refl
  _ | (Left xy, Right yx) = trans (insT lte x y [] xy) (sym (insF lte y x [] yx))
  _ | (Right xy, Left yx) = trans (insF lte x y [] xy) (sym (insT lte y x [] yx))
  _ | (Right xy, Right yx) = absurd (tf (l.total' x y xy) yx)
insertComm lte l x y (h :: t) with (decB (lte x h), decB (lte y h))
  _ | (Left xh, Left yh) =
        trans (cong (insert lte x) (insT lte y h t yh))
              (trans (frontFront lte l x y h t xh yh)
                     (sym (cong (insert lte y) (insT lte x h t xh))))
  _ | (Left xh, Right yh) =
        trans (cong (insert lte x) (insF lte y h t yh))
              (trans (insT lte x h (insert lte y t) xh)
                     (sym (trans (cong (insert lte y) (insT lte x h t xh))
                                 (frontBack lte l x y h t xh yh))))
  _ | (Right xh, Left yh) =
        trans (trans (cong (insert lte x) (insT lte y h t yh))
                     (frontBack lte l y x h t yh xh))
              (sym (trans (cong (insert lte y) (insF lte x h t xh))
                          (insT lte y h (insert lte x t) yh)))
  _ | (Right xh, Right yh) =
        trans (cong (insert lte x) (insF lte y h t yh))
              (trans (insF lte x h (insert lte y t) xh)
                     (trans (cong (h ::) (insertComm lte l x y t))
                            (sym (trans (cong (insert lte y) (insF lte x h t xh))
                                        (insF lte y h (insert lte x t) yh)))))

||| THEOREM 5 (order-independence). Reordering the input never changes the
||| canonical form.
export
canonPerm : (lte : a -> a -> Bool) -> Laws lte -> Perm xs ys -> canon lte xs = canon lte ys
canonPerm lte l PNil = Refl
canonPerm lte l (PSkip {x} p) = cong (insert lte x) (canonPerm lte l p)
canonPerm lte l (PSwap {x} {y} {xs}) = insertComm lte l x y (canon lte xs)
canonPerm lte l (PTrans p q) = trans (canonPerm lte l p) (canonPerm lte l q)

-- The laws are satisfiable: a fully proved instance for Nat.
public export
lteN : Nat -> Nat -> Bool
lteN Z _ = True
lteN (S _) Z = False
lteN (S a) (S b) = lteN a b

totN : (x, y : Nat) -> lteN x y = False -> lteN y x = True
totN Z _ Refl impossible
totN (S _) Z _ = Refl
totN (S a) (S b) p = totN a b p

antiN : (x, y : Nat) -> lteN x y = True -> lteN y x = True -> x = y
antiN Z Z _ _ = Refl
antiN Z (S _) _ Refl impossible
antiN (S _) Z Refl _ impossible
antiN (S a) (S b) p q = cong S (antiN a b p q)

transN : (x, y, z : Nat) -> lteN x y = True -> lteN y z = True -> lteN x z = True
transN Z _ _ _ _ = Refl
transN (S _) Z _ Refl _ impossible
transN (S _) (S _) Z _ Refl impossible
transN (S a) (S b) (S c) p q = transN a b c p q

export
lawsN : Laws Canon.lteN
lawsN = MkLaws totN antiN transN
