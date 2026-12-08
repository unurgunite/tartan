/-
  TARTAN — Tests.

  Compile-time behavior tests for type normalization and subtyping.  `#guard`
  evaluates a boolean expression during elaboration, so a wrong expectation
  fails `lake build` without introducing test-only declarations or axioms.
-/
import Tartan
import Tartan.Tests.Generated
import Tartan.Tactics

open Tartan

/-! ## Type normalization -/

#guard Ty.normalize Ty.bot == Ty.bot
#guard Ty.normalize Ty.top == Ty.top
#guard Ty.normalize Ty.intTy == Ty.intTy

#guard Ty.normalize (Ty.union []) == Ty.bot
#guard Ty.normalize (Ty.inter []) == Ty.top
#guard Ty.normalize (Ty.union [Ty.intTy]) == Ty.intTy
#guard Ty.normalize (Ty.inter [Ty.intTy]) == Ty.intTy

#guard Ty.normalize (Ty.union [Ty.intTy, Ty.bot]) == Ty.intTy
#guard Ty.normalize (Ty.inter [Ty.intTy, Ty.top]) == Ty.intTy
#guard Ty.normalize (Ty.union [Ty.intTy, Ty.top]) == Ty.top
#guard Ty.normalize (Ty.inter [Ty.intTy, Ty.bot]) == Ty.bot

#guard Ty.normalize (Ty.union [Ty.stringTy, Ty.intTy]) == Ty.union [Ty.intTy, Ty.stringTy]
#guard Ty.normalize (Ty.inter [Ty.stringTy, Ty.intTy]) == Ty.inter [Ty.intTy, Ty.stringTy]
#guard Ty.normalize (Ty.union [Ty.intTy, Ty.intTy]) == Ty.intTy
#guard Ty.normalize (Ty.inter [Ty.intTy, Ty.intTy]) == Ty.intTy

#guard Ty.normalize (Ty.union [Ty.intTy, Ty.bot, Ty.union [Ty.stringTy, Ty.intTy]]) ==
  Ty.union [Ty.intTy, Ty.stringTy]
#guard Ty.normalize (Ty.inter [Ty.intTy, Ty.top, Ty.inter [Ty.stringTy, Ty.intTy]]) ==
  Ty.inter [Ty.intTy, Ty.stringTy]

#guard Ty.normalize (Ty.union [Ty.intTy, Ty.bot, Ty.union [Ty.stringTy, Ty.intTy], Ty.top]) == Ty.top
#guard Ty.normalize (Ty.inter [Ty.intTy, Ty.top, Ty.inter [Ty.stringTy, Ty.intTy], Ty.bot]) == Ty.bot

#guard Ty.normalize (Ty.nominal "Array" [Ty.union [Ty.intTy, Ty.bot]]) ==
  Ty.nominal "Array" [Ty.intTy]
#guard Ty.normalize (Ty.tuple [Ty.union [Ty.intTy, Ty.bot]]) == Ty.tuple [Ty.intTy]
#guard Ty.normalize (Ty.proc [Ty.union [Ty.intTy, Ty.bot]] (Ty.union [Ty.stringTy, Ty.bot])) ==
  Ty.proc [Ty.intTy] Ty.stringTy

#guard Ty.normalize (Ty.normalize (Ty.union [Ty.intTy, Ty.bot])) ==
  Ty.normalize (Ty.union [Ty.intTy, Ty.bot])
#guard Ty.normalize (Ty.normalize (Ty.inter [Ty.intTy, Ty.top])) ==
  Ty.normalize (Ty.inter [Ty.intTy, Ty.top])

/-! ## Type keys -/

#guard Ty.key Ty.bot == "0"
#guard Ty.key Ty.top == "1"
#guard Ty.key Ty.intTy == "4"
#guard Ty.key (Ty.union [Ty.intTy, Ty.stringTy]) == "9[4,6]"
#guard Ty.key (Ty.inter [Ty.intTy, Ty.stringTy]) == "a[4,6]"
#guard Ty.key (Ty.tuple [Ty.intTy]) == "b[4]"
#guard Ty.key (Ty.proc [Ty.intTy] Ty.stringTy) == "c[4]->6"
#guard Ty.key (Ty.nominal "Array" [Ty.intTy]) == "85:Array(4)"

/-! ## Normalization idempotence -/

example (t : Ty) : Ty.normalize (Ty.normalize t) = Ty.normalize t :=
  normalize_idempotent t

example (xs : List Ty) :
    Ty.normalizeList (Ty.normalizeList xs) = Ty.normalizeList xs :=
  normalizeList_idempotent xs

/-! ## Subtyping -/

example : Subtype Ty.intTy Ty.intTy := Subtype.refl Ty.intTy
example : Subtype Ty.bot Ty.intTy := Subtype.bot_l Ty.intTy
example : Subtype Ty.intTy Ty.top := Subtype.top_r Ty.intTy

example : Subtype Ty.intTy (Ty.union [Ty.intTy, Ty.stringTy]) :=
  Subtype.union_sup (by simp)

example : Subtype (Ty.inter [Ty.intTy, Ty.stringTy]) Ty.intTy :=
  Subtype.inter_elim (by simp)

example : Subtype Ty.intTy (Ty.inter [Ty.intTy, Ty.top]) := by
  apply Subtype.inter_intro
  intro member hmem
  simp at hmem
  rcases hmem with rfl | rfl
  · exact Subtype.refl Ty.intTy
  · exact Subtype.top_r Ty.intTy

example : Subtype (Ty.union [Ty.intTy, Ty.stringTy])
    (Ty.union [Ty.intTy, Ty.stringTy, Ty.floatTy]) := by
  apply Subtype.union_elim
  intro member hmem
  apply Subtype.union_sup
  simp at hmem ⊢
  rcases hmem with rfl | rfl <;> simp

example : Subtype (Ty.nominal "Array" [Ty.intTy])
    (Ty.nominal "Array" [Ty.union [Ty.intTy, Ty.stringTy]]) :=
  Subtype.nominal (SubtypeList.cons (Subtype.union_sup (by simp)) SubtypeList.nil)

example : Subtype (Ty.tuple [Ty.intTy])
    (Ty.tuple [Ty.union [Ty.intTy, Ty.stringTy]]) :=
  Subtype.tuple (SubtypeList.cons (Subtype.union_sup (by simp)) SubtypeList.nil)

example : Subtype (Ty.proc [Ty.union [Ty.intTy, Ty.stringTy]] Ty.intTy)
    (Ty.proc [Ty.intTy] Ty.intTy) :=
  Subtype.proc (SubtypeList.cons (Subtype.union_sup (by simp)) SubtypeList.nil)
    (Subtype.refl Ty.intTy)

/-! ## Tactics -/

example : Subtype Ty.intTy Ty.intTy := by
  tartan_solve

example : Subtype Ty.bot Ty.intTy := by
  tartan_solve

example : Subtype Ty.intTy Ty.top := by
  tartan_solve

example : Subtype Ty.intTy (Ty.union [Ty.intTy, Ty.stringTy]) := by
  tartan_solve

example : Subtype (Ty.inter [Ty.intTy, Ty.stringTy]) Ty.intTy := by
  tartan_solve

example : Subtype (Ty.union [Ty.intTy, Ty.stringTy])
    (Ty.union [Ty.intTy, Ty.stringTy, Ty.floatTy]) := by
  tartan_solve

example : Subtype (Ty.inter [Ty.intTy, Ty.stringTy, Ty.floatTy])
    (Ty.inter [Ty.intTy, Ty.stringTy]) := by
  tartan_solve

example : Subtype (Ty.nominal "Array" [Ty.intTy])
    (Ty.nominal "Array" [Ty.union [Ty.intTy, Ty.stringTy]]) := by
  tartan_solve

example : Subtype (Ty.tuple [Ty.intTy])
    (Ty.tuple [Ty.union [Ty.intTy, Ty.stringTy]]) := by
  tartan_solve

example : Subtype (Ty.proc [Ty.union [Ty.intTy, Ty.stringTy]] Ty.intTy)
    (Ty.proc [Ty.intTy] Ty.intTy) := by
  tartan_solve

example {a b c : Ty} (h1 : Subtype a b) (h2 : Subtype b c) : Subtype a c := by
  tartan_solve

example (h : Subtype Ty.intTy (Ty.union [Ty.intTy, Ty.stringTy])) :
    Subtype Ty.intTy (Ty.inter [Ty.union [Ty.intTy, Ty.stringTy], Ty.top]) := by
  tartan_narrow h Ty.top as narrowed
  exact narrowed

#guard_msgs (check error, substring := true) in
example : Subtype Ty.intTy Ty.stringTy := by
  tartan_solve

#guard_msgs (check error, substring := true) in
example (h : Subtype Ty.intTy Ty.intTy) :
    Subtype Ty.intTy (Ty.inter [Ty.intTy, Ty.stringTy]) := by
  tartan_narrow h Ty.stringTy as narrowed
  exact narrowed

/-!
## Layered semantics

The low level algebra refines the source level one. A runtime guard that narrows the machine
representation therefore never breaks the contract above it.
-/

section LowTypes

/-- Every low type refines the top contract. -/
example (l : LowTy) : Refines l .top := refines_top l

/-- A union of both boolean tags refines `Bool`. -/
example : Refines (.lowUnion [.qTrue, .qFalse]) .boolTy := refines_bool_union

/-- A fixnum or the nil tag refines a nilable integer. -/
example : Refines (.lowUnion [.fixnum, .qNil]) (.union [.intTy, .nilTy]) := refines_nilable_int

/-- A shape is below its class, so it refines the nominal contract. -/
example : LowSubtype (.heapShape "Foo" 3) (.heapBasic "Foo") := .shape_to_basic "Foo" 3

/-- Narrowing the machine representation keeps the source contract. -/
example : Refines (.heapShape "Foo" 3) (.nominal "Foo" []) :=
  refines_low_weaken (.shape_to_basic "Foo" 3) (.heap_basic "Foo")

/-- A low union is below any type above all its members. -/
example : LowSubtype (.lowUnion [.fixnum, .qNil]) .unknown :=
  .union_left (by intro m _; exact .unknown m)

/-- Structural equality on low types is reflexive. -/
example : LowTy.beq (.lowUnion [.fixnum, .qNil]) (.lowUnion [.fixnum, .qNil]) = true := rfl

/-- Structural equality on low types decides equality. -/
example (h : LowTy.beq (.heapShape "Foo" 3) (.heapShape "Foo" 3) = true) :
    (.heapShape "Foo" 3 : LowTy) = .heapShape "Foo" 3 := LowTy.eq_of_beq h

/-- Different shapes of one class are different low types. -/
example : LowTy.beq (.heapShape "Foo" 3) (.heapShape "Foo" 4) = false := rfl

end LowTypes

/-!
## Records

A record is a set of named fields. Subtyping is width (extra fields in the source) and depth
(covariant field types), and inheritance is driven by a relation the caller passes.
-/

section Records

/-- A record with an extra field is below the shorter record. -/
example : Subtype (.record [("x", .intTy), ("y", .stringTy)]) (.record [("x", .intTy)]) :=
  .record (RecordSubtype.cons (name := "x") (t := .intTy) (t' := .intTy)
    (by simp) .intTy (.nil _))

/-- Field types are covariant. -/
example : Subtype (.record [("x", .intTy)]) (.record [("x", .union [.intTy, .nilTy])]) :=
  .record (RecordSubtype.cons (name := "x") (t := .intTy) (t' := .union [.intTy, .nilTy])
    (by simp) (.union_sup (by simp)) (.nil _))

/-- A record is below itself. -/
example : Subtype (.record [("x", .intTy)]) (.record [("x", .intTy)]) :=
  subtype_refl _

/- Canonical field order does not depend on insertion order. -/
#guard (Ty.normalize (.record [("b", .intTy), ("a", .stringTy)]) ==
  Ty.normalize (.record [("a", .stringTy), ("b", .intTy)]))

/-- Normalization is idempotent on records. -/
example : Ty.normalize (Ty.normalize (.record [("b", .intTy), ("a", .stringTy)])) =
    Ty.normalize (.record [("b", .intTy), ("a", .stringTy)]) :=
  normalize_idempotent _

/-- Inheritance comes from the relation the caller passes, not from a hardcoded class table. -/
example : SubtypeWith (fun a b => a = "Child" ∧ b = "Parent")
    (.nominal "Child" []) (.nominal "Parent" []) :=
  .inherits ⟨rfl, rfl⟩

end Records
