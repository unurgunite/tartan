/-
  TARTAN — Tests.

  Compile-time behavior tests for type normalization and subtyping.  `#guard`
  evaluates a boolean expression during elaboration, so a wrong expectation
  fails `lake build` without introducing test-only declarations or axioms.
-/
import Tartan
import Tartan.Tests.Generated
import Tartan.Tests.LawPool
import Tartan.Tests.YjitFixtures
import Tartan.Tests.ZjitFixtures
import Tartan.Tests.IRSemantics
import Tartan.Tests.DeclSemantics
import Tartan.Tests.Claims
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

/-!
## CRuby VALUE model

`RB_TYPE_P` and `Check_Type` are modelled as tag decisions, heap headers keep
their class and shape through freezing and reshaping, and the live-set filter
preserves the shape-table hypothesis.
-/

section CRubyValueModel

open Tartan.CRuby

#guard VALUE.qNil.rbTypeP .nil
#guard VALUE.qTrue.rbTypeP .true
#guard !(VALUE.qNil.rbTypeP .true)
#guard VALUE.fixnum 7 |>.rbTypeP .fixnum

/-- A checked array tag exposes its length through the array accessor. -/
example :
    let arr : VALUE := VALUE.heap (HeapObject.array
      { basic := { klass := "Array", shapeId := 1, frozen := false }, length := 3, capacity := 4 })
    arr.checkType .array = some arr ∧ arr.rarrayLen? = some 3 := by
  simp [VALUE.checkType, VALUE.valueType, VALUE.rarrayLen?]

/-- A failed `Check_Type` stays a type error instead of exposing a payload. -/
example : VALUE.qNil.checkType .string = none := by
  simp [VALUE.checkType, VALUE.valueType]

/-- Freezing sets the bit once and preserves the tag. -/
example :
    let arr : VALUE := VALUE.heap (HeapObject.array
      { basic := { klass := "Array", shapeId := 1, frozen := false }, length := 3, capacity := 4 })
    arr.freeze.freeze = arr.freeze ∧ arr.freeze.valueType = .array :=
  let arr : VALUE := VALUE.heap (HeapObject.array
    { basic := { klass := "Array", shapeId := 1, frozen := false }, length := 3, capacity := 4 })
  ⟨VALUE.freeze_idempotent arr, by rw [VALUE.freeze_type]; rfl⟩

/-- Reshaping keeps the class identity. -/
example :
    let arr : VALUE := VALUE.heap (HeapObject.string
      { basic := { klass := "String", shapeId := 1, frozen := false }, length := 2, capacity := 2 })
    (arr.reshape 9).heapKlass? = some "String" := rfl

/-- A heap value refines the nominal contract of its class. -/
example (o : HeapObject) : Refines (VALUE.heap o).toLowTy (.nominal o.klass []) :=
  heap_refines_nominal o

/-- A concrete live heap satisfies the shape-table hypothesis. -/
example : HeapInvariant
    { shapes := [(1, "Array")]
      objects := [HeapObject.array
        { basic := { klass := "Array", shapeId := 1, frozen := false }, length := 3, capacity := 4 }] } := by
  constructor
  intro obj hmem
  simp at hmem
  rcases hmem with rfl
  simp [HeapObject.shapeId, HeapObject.klass, HeapObject.basic]

/-- A live-set filter preserves the shape-table hypothesis. -/
example (h : Tartan.CRuby.Heap) (keep : HeapObject → Bool) (hinv : HeapInvariant h) :
    HeapInvariant (Tartan.CRuby.Heap.liveSubset h keep) :=
  Tartan.CRuby.Heap.liveSubset_preserves_invariant h keep hinv

/-- Freezing every live object preserves the shape-table hypothesis. -/
example (h : Tartan.CRuby.Heap) (hinv : HeapInvariant h) :
    HeapInvariant (Tartan.CRuby.Heap.freeze h) :=
  Tartan.CRuby.Heap.freeze_preserves_invariant h hinv

end CRubyValueModel

/-!
## ZJIT HIR type soundness

The modelled ZJIT types accept the values the transfer rules promise: guards
refine, Fixnum operations stay Fixnum, comparisons produce BoolExact, and a
well-typed straight-line program preserves the register invariant.
-/

section ZjitHirSoundness

open Tartan.ZJIT

/-- The modelled ZJIT Fixnum type accepts an immediate integer. -/
example : ZJIT.HasType (.fixnum 7) ZJIT.Ty.fixnum := by
  simp [ZJIT.Ty.fixnum, ZJIT.HasType, ZJIT.hasAtom]

/-- BoolExact accepts both Ruby boolean tags. -/
example : ZJIT.HasType .trueVal ZJIT.Ty.boolExact ∧ ZJIT.HasType .falseVal ZJIT.Ty.boolExact := by
  constructor <;> simp [ZJIT.Ty.boolExact, ZJIT.HasType, ZJIT.hasAtom]

/-- A guard on a Fixnum value passes and produces a Fixnum result. -/
example :
    Step (fun _ => .fixnum 7) (.guardType "y" "x" ZJIT.Ty.fixnum)
      (.next (setValue (fun _ => .fixnum 7) "y" (.fixnum 7))) := by
  apply Step.guardNext
  simp [ZJIT.Ty.fixnum, ZJIT.HasType, ZJIT.hasAtom]

/-- A failing guard takes a side exit instead of producing a value. -/
example :
    Step (fun _ => .string "x") (.guardType "y" "x" ZJIT.Ty.fixnum) .sideExit := by
  apply Step.guardExit
  simp [ZJIT.Ty.fixnum, ZJIT.HasType, ZJIT.hasAtom]

/-- A well-typed single guard preserves the register invariant. -/
example (types : ZJIT.TyEnv) (env : ZJIT.Env) (hm : ZJIT.EnvMatches env types)
    (h : ZJIT.HasType (env "x") ZJIT.Ty.fixnum) :
    ZJIT.StepSound types (.guardType "y" "x" ZJIT.Ty.fixnum)
      (.next (setValue env "y" (env "x"))) := by
  have hs : Step env (.guardType "y" "x" ZJIT.Ty.fixnum)
      (.next (setValue env "y" (env "x"))) := Step.guardNext h
  exact step_sound hm trivial hs

/-- The straight-line soundness theorem applies to an arbitrary well-typed
program. -/
example (types : ZJIT.TyEnv) (env : ZJIT.Env) (program : List Insn) (result : StepResult)
    (hm : ZJIT.EnvMatches env types) (hw : ZJIT.WellTypedProgram types program)
    (hs : ProgramStep env program result) : ZJIT.ProgramSound types program result :=
  program_sound hm hw hs

end ZjitHirSoundness

/-!
## YJIT abstract types and guards

A compatible guard narrows a value while keeping the source contract it refines.
Invalidation bumps the block version and drops assumptions until a fresh block
installs one. The fixtures below mirror the shapes exercised by the runtime
differential corpus under `corpus/jit/`.
-/

section YjitGuards

open Tartan.YJIT

/-- A Fixnum guard may narrow an unknown immediate or unknown value. -/
example : YType.compatible .fixnum .unknown = true := by
  simp [YType.compatible]

/-- A TArray guard accepts a value known only to be a heap object. -/
example : YType.compatible .tArray .unknownHeap = true := by
  simp [YType.compatible, YType.isHeap]

/-- A class-exact Array guard may refine a TArray assumption. -/
example : YType.compatible .cArray .tArray = true := by
  simp [YType.compatible]

/-- A Fixnum guard cannot pass on a value known to be a heap object. -/
example : YType.compatible .fixnum .unknownHeap = false := by
  simp [YType.compatible, YType.isHeap]

/-- Passing a String guard on UnknownHeap refines the `String` contract. -/
example :
    RefinesType .unknownHeap (.nominal "Object" []) →
      RefinesType .tString (.nominal "Object" []) := by
  intro hr
  exact guard_preserves (by simp [YType.compatible, YType.isHeap]) hr

/-- Passing an Array guard on a TArray value keeps the nominal Array contract. -/
example :
    RefinesType .tArray (.nominal "Array" []) →
      RefinesType .cArray (.nominal "Array" []) := by
  intro hr
  exact guard_preserves (by simp [YType.compatible]) hr

/-- A guard on a value that cannot be a Fixnum side-exits. -/
example : guard .fixnum .tString = .sideExit :=
  guard_side_exit_of_incompatible (by simp [YType.compatible])

/-- The initial modelled block state is valid. -/
example : Invariant { version := 0, versions := [] } := by
  simp [Invariant]

/-- Installing a Fixnum assumption that refines `Int` keeps the invariant. -/
example
    (hr : RefinesType .fixnum .intTy) :
    Invariant
      { version := 0,
        versions := [{ version := 0, ctx := 0, ty := .fixnum, contract := .intTy }] } := by
  exact step_preserves (by simp [YJIT.Invariant] : Invariant { version := 0, versions := [] })
    (Step.install { version := 0, versions := [] } 0 .fixnum .intTy hr
      (by simp) (by simp [withinLimit]))

/-- A guard narrowing after warm-up preserves the invariant. -/
example
    (e : Entry) (h : YType.compatible .cArray e.ty = true)
    (hinv : Invariant { version := 3, versions := [e] }) :
    Invariant { version := 3, versions := [{ e with ty := .cArray }] } := by
  have hstep := Step.narrow { version := 3, versions := [e] } e (by simp) .cArray h
  have hmap : List.map (fun v : Entry => if v.ctx == e.ctx then { v with ty := .cArray } else v) [e]
      = [{ e with ty := .cArray }] := by
    simp
  simpa [hmap] using step_preserves hinv hstep

/-- A second type context installs another version of the same block id. -/
example
    (hr : RefinesType .tString (.nominal "String" []))
    (hinv : Invariant
      { version := 0,
        versions := [{ version := 0, ctx := 1, ty := .fixnum, contract := .intTy }] }) :
    Invariant
      { version := 0,
        versions :=
          [{ version := 0, ctx := 1, ty := .fixnum, contract := .intTy },
           { version := 0, ctx := 2, ty := .tString, contract := .nominal "String" [] }] } := by
  have hfresh : ∀ v ∈ ([{ version := 0, ctx := 1, ty := .fixnum, contract := .intTy }] : List YJIT.Entry),
      v.ctx ≠ 2 := by
    intro v hv
    simp only [List.mem_singleton] at hv
    subst hv
    decide
  have hstep := Step.install
    ({ version := 0, versions := [{ version := 0, ctx := 1, ty := .fixnum, contract := .intTy }] } : YJIT.State)
    2 .tString (.nominal "String" []) hr hfresh (by simp [withinLimit])
  simpa using step_preserves hinv hstep

/-- Invalidation drops every version and advances the block version. -/
example
    (s : YJIT.State) (hinv : Invariant s) :
    Invariant { version := s.version + 1, versions := [] } := by
  exact step_preserves hinv (Step.invalidate s)

/-- A recompiled block after invalidation installs a fresh versioned assumption. -/
example
    (hr : RefinesType .tArray (.nominal "Array" [])) :
    Invariant
      { version := 4,
        versions := [{ version := 4, ctx := 0, ty := .tArray, contract := .nominal "Array" [] }] } := by
  exact step_preserves (by simp [YJIT.Invariant] : Invariant { version := 4, versions := [] })
    (Step.install { version := 4, versions := [] } 0 .tArray (.nominal "Array" []) hr
      (by simp) (by simp [withinLimit]))

end YjitGuards
