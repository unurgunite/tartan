/-
  TARTAN — Low level type algebra.

  `Tartan.Ty` describes what a source contract promises. `Tartan.LowTy` describes how a machine holds
  the value: a tagged `VALUE`, an Object Shape, a C primitive. The relation that ties the two algebras
  together lives in `Tartan.Refinement`.

  See `docs/adr/0004-layered-type-algebras-and-refinement.md` for the decision and for what is
  deliberately not here yet.
-/
import Init

namespace Tartan

/-- Machine level types: the tags a runtime distinguishes plus a union of them. -/
inductive LowTy where
  /-- No value at all. -/
  | bot : LowTy
  /-- Any `VALUE`, tag unknown to the analysis. -/
  | unknown : LowTy
  /-- The `nil` tag. -/
  | qNil : LowTy
  /-- The `false` tag. -/
  | qFalse : LowTy
  /-- The `true` tag. -/
  | qTrue : LowTy
  /-- An immediate integer word. -/
  | fixnum : LowTy
  /-- An immediate float word. -/
  | flonum : LowTy
  /-- A static symbol. -/
  | staticSymbol : LowTy
  /-- A heap object of a known class, whatever its shape. -/
  | heapBasic (klassName : String) : LowTy
  /-- A heap object of a known class and a known Object Shape. -/
  | heapShape (klassName : String) (shapeId : Nat) : LowTy
  /-- A union of machine representations, as a JIT guard or a C union field produces. -/
  | lowUnion : List LowTy → LowTy
  deriving Repr

namespace LowTy

/- `LowTy` carries a `List LowTy`, so `deriving DecidableEq` does not apply. The algebra gets the same
treatment as `Tartan.Ty`: a transparent `beq` with hand proved reflexivity and `LawfulBEq`. -/
mutual
  /-- Structural equality on low types. -/
  def beq : LowTy → LowTy → Bool
    | .bot, .bot => true
    | .unknown, .unknown => true
    | .qNil, .qNil => true
    | .qFalse, .qFalse => true
    | .qTrue, .qTrue => true
    | .fixnum, .fixnum => true
    | .flonum, .flonum => true
    | .staticSymbol, .staticSymbol => true
    | .heapBasic n, .heapBasic n' => n == n'
    | .heapShape n s, .heapShape n' s' => n == n' && s == s'
    | .lowUnion ms, .lowUnion ms' => beqList ms ms'
    | _, _ => false

  /-- Structural equality on low type lists. -/
  def beqList : List LowTy → List LowTy → Bool
    | [], [] => true
    | a :: as, b :: bs => beq a b && beqList as bs
    | _, _ => false
end

instance : BEq LowTy := ⟨beq⟩

/- Structural equality is reflexive. -/
mutual
  theorem beq_refl : ∀ a : LowTy, beq a a = true
    | .bot => rfl
    | .unknown => rfl
    | .qNil => rfl
    | .qFalse => rfl
    | .qTrue => rfl
    | .fixnum => rfl
    | .flonum => rfl
    | .staticSymbol => rfl
    | .heapBasic n => by simp [beq]
    | .heapShape n s => by simp [beq]
    | .lowUnion ms => by simp [beq, beqList_refl ms]

  theorem beqList_refl : ∀ xs : List LowTy, beqList xs xs = true
    | [] => rfl
    | x :: xs => by
        simp [beqList, beq_refl x, beqList_refl xs]
end

/- Structural equality implies propositional equality. -/
mutual
  theorem eq_of_beq : ∀ {a b : LowTy}, beq a b = true → a = b
    | .bot, .bot, _ => rfl
    | .unknown, .unknown, _ => rfl
    | .qNil, .qNil, _ => rfl
    | .qFalse, .qFalse, _ => rfl
    | .qTrue, .qTrue, _ => rfl
    | .fixnum, .fixnum, _ => rfl
    | .flonum, .flonum, _ => rfl
    | .staticSymbol, .staticSymbol, _ => rfl
    | .heapBasic n, .heapBasic n', h => by
        simp [beq] at h
        subst h
        rfl
    | .heapShape n s, .heapShape n' s', h => by
        simp [beq, Bool.and_eq_true] at h
        obtain ⟨hn, hs⟩ := h
        subst hn
        subst hs
        rfl
    | .lowUnion ms, .lowUnion ms', h => by
        simp [beq] at h
        have hm : ms = ms' := eq_of_beqList h
        subst hm
        rfl
    | .bot, .unknown, h => by simp [beq] at h
    | .bot, .qNil, h => by simp [beq] at h
    | .bot, .qFalse, h => by simp [beq] at h
    | .bot, .qTrue, h => by simp [beq] at h
    | .bot, .fixnum, h => by simp [beq] at h
    | .bot, .flonum, h => by simp [beq] at h
    | .bot, .staticSymbol, h => by simp [beq] at h
    | .bot, .heapBasic _, h => by simp [beq] at h
    | .bot, .heapShape _ _, h => by simp [beq] at h
    | .bot, .lowUnion _, h => by simp [beq] at h
    | .unknown, .bot, h => by simp [beq] at h
    | .unknown, .qNil, h => by simp [beq] at h
    | .unknown, .qFalse, h => by simp [beq] at h
    | .unknown, .qTrue, h => by simp [beq] at h
    | .unknown, .fixnum, h => by simp [beq] at h
    | .unknown, .flonum, h => by simp [beq] at h
    | .unknown, .staticSymbol, h => by simp [beq] at h
    | .unknown, .heapBasic _, h => by simp [beq] at h
    | .unknown, .heapShape _ _, h => by simp [beq] at h
    | .unknown, .lowUnion _, h => by simp [beq] at h
    | .qNil, .bot, h => by simp [beq] at h
    | .qNil, .unknown, h => by simp [beq] at h
    | .qNil, .qFalse, h => by simp [beq] at h
    | .qNil, .qTrue, h => by simp [beq] at h
    | .qNil, .fixnum, h => by simp [beq] at h
    | .qNil, .flonum, h => by simp [beq] at h
    | .qNil, .staticSymbol, h => by simp [beq] at h
    | .qNil, .heapBasic _, h => by simp [beq] at h
    | .qNil, .heapShape _ _, h => by simp [beq] at h
    | .qNil, .lowUnion _, h => by simp [beq] at h
    | .qFalse, .bot, h => by simp [beq] at h
    | .qFalse, .unknown, h => by simp [beq] at h
    | .qFalse, .qNil, h => by simp [beq] at h
    | .qFalse, .qTrue, h => by simp [beq] at h
    | .qFalse, .fixnum, h => by simp [beq] at h
    | .qFalse, .flonum, h => by simp [beq] at h
    | .qFalse, .staticSymbol, h => by simp [beq] at h
    | .qFalse, .heapBasic _, h => by simp [beq] at h
    | .qFalse, .heapShape _ _, h => by simp [beq] at h
    | .qFalse, .lowUnion _, h => by simp [beq] at h
    | .qTrue, .bot, h => by simp [beq] at h
    | .qTrue, .unknown, h => by simp [beq] at h
    | .qTrue, .qNil, h => by simp [beq] at h
    | .qTrue, .qFalse, h => by simp [beq] at h
    | .qTrue, .fixnum, h => by simp [beq] at h
    | .qTrue, .flonum, h => by simp [beq] at h
    | .qTrue, .staticSymbol, h => by simp [beq] at h
    | .qTrue, .heapBasic _, h => by simp [beq] at h
    | .qTrue, .heapShape _ _, h => by simp [beq] at h
    | .qTrue, .lowUnion _, h => by simp [beq] at h
    | .fixnum, .bot, h => by simp [beq] at h
    | .fixnum, .unknown, h => by simp [beq] at h
    | .fixnum, .qNil, h => by simp [beq] at h
    | .fixnum, .qFalse, h => by simp [beq] at h
    | .fixnum, .qTrue, h => by simp [beq] at h
    | .fixnum, .flonum, h => by simp [beq] at h
    | .fixnum, .staticSymbol, h => by simp [beq] at h
    | .fixnum, .heapBasic _, h => by simp [beq] at h
    | .fixnum, .heapShape _ _, h => by simp [beq] at h
    | .fixnum, .lowUnion _, h => by simp [beq] at h
    | .flonum, .bot, h => by simp [beq] at h
    | .flonum, .unknown, h => by simp [beq] at h
    | .flonum, .qNil, h => by simp [beq] at h
    | .flonum, .qFalse, h => by simp [beq] at h
    | .flonum, .qTrue, h => by simp [beq] at h
    | .flonum, .fixnum, h => by simp [beq] at h
    | .flonum, .staticSymbol, h => by simp [beq] at h
    | .flonum, .heapBasic _, h => by simp [beq] at h
    | .flonum, .heapShape _ _, h => by simp [beq] at h
    | .flonum, .lowUnion _, h => by simp [beq] at h
    | .staticSymbol, .bot, h => by simp [beq] at h
    | .staticSymbol, .unknown, h => by simp [beq] at h
    | .staticSymbol, .qNil, h => by simp [beq] at h
    | .staticSymbol, .qFalse, h => by simp [beq] at h
    | .staticSymbol, .qTrue, h => by simp [beq] at h
    | .staticSymbol, .fixnum, h => by simp [beq] at h
    | .staticSymbol, .flonum, h => by simp [beq] at h
    | .staticSymbol, .heapBasic _, h => by simp [beq] at h
    | .staticSymbol, .heapShape _ _, h => by simp [beq] at h
    | .staticSymbol, .lowUnion _, h => by simp [beq] at h
    | .heapBasic _, .bot, h => by simp [beq] at h
    | .heapBasic _, .unknown, h => by simp [beq] at h
    | .heapBasic _, .qNil, h => by simp [beq] at h
    | .heapBasic _, .qFalse, h => by simp [beq] at h
    | .heapBasic _, .qTrue, h => by simp [beq] at h
    | .heapBasic _, .fixnum, h => by simp [beq] at h
    | .heapBasic _, .flonum, h => by simp [beq] at h
    | .heapBasic _, .staticSymbol, h => by simp [beq] at h
    | .heapBasic _, .heapShape _ _, h => by simp [beq] at h
    | .heapBasic _, .lowUnion _, h => by simp [beq] at h
    | .heapShape _ _, .bot, h => by simp [beq] at h
    | .heapShape _ _, .unknown, h => by simp [beq] at h
    | .heapShape _ _, .qNil, h => by simp [beq] at h
    | .heapShape _ _, .qFalse, h => by simp [beq] at h
    | .heapShape _ _, .qTrue, h => by simp [beq] at h
    | .heapShape _ _, .fixnum, h => by simp [beq] at h
    | .heapShape _ _, .flonum, h => by simp [beq] at h
    | .heapShape _ _, .staticSymbol, h => by simp [beq] at h
    | .heapShape _ _, .heapBasic _, h => by simp [beq] at h
    | .heapShape _ _, .lowUnion _, h => by simp [beq] at h
    | .lowUnion _, .bot, h => by simp [beq] at h
    | .lowUnion _, .unknown, h => by simp [beq] at h
    | .lowUnion _, .qNil, h => by simp [beq] at h
    | .lowUnion _, .qFalse, h => by simp [beq] at h
    | .lowUnion _, .qTrue, h => by simp [beq] at h
    | .lowUnion _, .fixnum, h => by simp [beq] at h
    | .lowUnion _, .flonum, h => by simp [beq] at h
    | .lowUnion _, .staticSymbol, h => by simp [beq] at h
    | .lowUnion _, .heapBasic _, h => by simp [beq] at h
    | .lowUnion _, .heapShape _ _, h => by simp [beq] at h

  theorem eq_of_beqList : ∀ {xs ys : List LowTy}, beqList xs ys = true → xs = ys
    | [], [], _ => rfl
    | [], _ :: _, h => by simp [beqList] at h
    | _ :: _, [], h => by simp [beqList] at h
    | x :: xs, y :: ys, h => by
        simp [beqList, Bool.and_eq_true] at h
        have hx : x = y := eq_of_beq h.1
        have hxs : xs = ys := eq_of_beqList h.2
        subst hx
        subst hxs
        rfl
end

instance : LawfulBEq LowTy where
  rfl := beq_refl _
  eq_of_beq := eq_of_beq

end LowTy

/-- Low level subtyping. A shape refines its class, a union is below anything above all its members, and
anything below a member is below the union. -/
inductive LowSubtype : LowTy → LowTy → Prop where
  /-- Every low type is below itself. -/
  | refl (l : LowTy) : LowSubtype l l
  /-- Nothing is below everything. -/
  | bot (l : LowTy) : LowSubtype .bot l
  /-- Everything is below the unknown tag, which stands for any `VALUE`. -/
  | unknown (l : LowTy) : LowSubtype l .unknown
  /-- An object keeps its class when it changes shape. -/
  | shape_to_basic (klassName : String) (shapeId : Nat) :
      LowSubtype (.heapShape klassName shapeId) (.heapBasic klassName)
  /-- A union is below any type above all of its members. -/
  | union_left {ms : List LowTy} {l : LowTy} :
      (∀ m ∈ ms, LowSubtype m l) → LowSubtype (.lowUnion ms) l
  /-- Anything below a member is below the union. -/
  | union_right {l m : LowTy} {ms : List LowTy} :
      m ∈ ms → LowSubtype l m → LowSubtype l (.lowUnion ms)

end Tartan
