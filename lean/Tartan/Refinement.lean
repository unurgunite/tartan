/-
  TARTAN — Refinement between the two type algebras.

  `Tartan.Refines : LowTy → Ty → Prop` states that a machine representation faithfully implements a
  source contract. This is the only place the two algebras meet: `Tartan.Types` stays free of VM
  details and `Tartan.LowTypes` stays free of source contracts.

  See `docs/adr/0004-layered-type-algebras-and-refinement.md`.
-/
import Tartan.Types
import Tartan.LowTypes

namespace Tartan

/-- A machine representation faithfully implements a source type. -/
inductive Refines : LowTy → Ty → Prop where
  /-- The empty set of values implements every contract. -/
  | bot (t : Ty) : Refines .bot t
  /-- Every representation implements the top contract. -/
  | top (l : LowTy) : Refines l .top
  /-- The `nil` tag implements `Nil`. -/
  | nil : Refines .qNil .nilTy
  /-- The `false` tag implements `Bool`. -/
  | bool_false : Refines .qFalse .boolTy
  /-- The `true` tag implements `Bool`. -/
  | bool_true : Refines .qTrue .boolTy
  /-- An immediate integer implements `Int`. -/
  | fixnum_int : Refines .fixnum .intTy
  /-- An immediate float implements `Float`. -/
  | flonum_float : Refines .flonum .floatTy
  /-- A static symbol implements `Symbol`. -/
  | symbol : Refines .staticSymbol .symbolTy
  /-- A heap object of a known class implements that nominal type. -/
  | heap_basic (klassName : String) : Refines (.heapBasic klassName) (.nominal klassName [])
  /-- A shaped heap object implements the nominal type of its class. -/
  | heap_shape (klassName : String) (shapeId : Nat) :
      Refines (.heapShape klassName shapeId) (.nominal klassName [])
  /-- A representation may refine one member of a source level union. -/
  | union_right {l : LowTy} {t : Ty} {ms : List Ty} :
      t ∈ ms → Refines l t → Refines l (.union ms)
  /-- A machine level union refines a source type when every member does. -/
  | low_union_left {ls : List LowTy} {t : Ty} :
      (∀ l ∈ ls, Refines l t) → Refines (.lowUnion ls) t
  /-- A more specific machine representation refines whatever the more general one refines. This is the
  bridge to `LowSubtype`, kept as a rule so every refinement derivation can use it without a case grid. -/
  | low_subtype {l₁ l₂ : LowTy} {t : Ty} : LowSubtype l₁ l₂ → Refines l₂ t → Refines l₁ t

/-- Low level subtyping weakens refinement: a guard that narrows the machine representation keeps the
source contract sound. -/
theorem refines_low_weaken {l₁ l₂ : LowTy} {t : Ty} (hs : LowSubtype l₁ l₂) (hr : Refines l₂ t) :
    Refines l₁ t :=
  .low_subtype hs hr

/-- A machine representation of a `Bool` may be either tag. -/
theorem refines_bool_union : Refines (.lowUnion [.qTrue, .qFalse]) .boolTy := by
  apply Refines.low_union_left
  intro l hl
  simp at hl
  rcases hl with rfl | rfl
  · exact .bool_true
  · exact .bool_false

/-- A machine representation of a nilable integer may be either a fixnum or the nil tag. -/
theorem refines_nilable_int : Refines (.lowUnion [.fixnum, .qNil]) (.union [.intTy, .nilTy]) := by
  apply Refines.low_union_left
  intro l hl
  simp at hl
  rcases hl with rfl | rfl
  · exact .union_right (by simp) .fixnum_int
  · exact .union_right (by simp) .nil

/-- A representation that refines a type also refines any union that contains it. -/
theorem refines_union_widen {l : LowTy} {t u : Ty} (h : Refines l t) : Refines l (.union [t, u]) :=
  .union_right (by simp) h

/-- Every machine representation refines the top contract. -/
theorem refines_top (l : LowTy) : Refines l .top :=
  .top l

/-- A shape change keeps the class, so it keeps the nominal contract. -/
theorem refines_shape_weaken {klassName : String} {shapeId : Nat} :
    Refines (.heapShape klassName shapeId) (.nominal klassName []) :=
  .heap_shape klassName shapeId

end Tartan
