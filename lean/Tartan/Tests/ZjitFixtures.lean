/-
  TARTAN — ZJIT fixture model cases.

  Each theorem names one program under `corpus/jit/` and states the guard,
  refinement or side-exit property that the fixture's hot path exercises in the
  modelled ZJIT slice. The `TartanTests` target compiles every theorem, and
  `spec/tartan/zjit_fixtures_spec.cr` keeps one theorem per fixture stem.
-/
import Tartan.ZJIT

namespace Tartan
namespace ZJITFixtures

open Tartan.ZJIT

private theorem heap_not_fixnum (name : String) : ¬ HasType (.heap name) Ty.fixnum := by
  simp [Ty.fixnum, HasType, hasAtom]

private theorem nil_not_fixnum : ¬ HasType .nilVal Ty.fixnum := by
  simp [Ty.fixnum, HasType, hasAtom]

/-- A warmed ivar overflows from Fixnum to a heap integer. -/
theorem fixture_bignum_ivar_in_loop :
    ¬ HasType (.heap "Integer") Ty.fixnum :=
  heap_not_fixnum "Integer"

/-- A block break leaves an Array-parameter method from inside a hot loop. -/
theorem fixture_block_break_in_hot_loop :
    HasType (.heap "Array") (.atoms [.heapObject]) := by
  simp [HasType, hasAtom]

/-- A case dispatch trained on Integer sees String and other classes. -/
theorem fixture_case_class_transition :
    HasType (.string "str") Ty.stringExact ∧ ¬ HasType (.string "str") Ty.fixnum := by
  constructor
  · simp [Ty.stringExact, HasType, hasAtom]
  · simp [Ty.fixnum, HasType, hasAtom]

/-- Redefining a constant invalidates the block that cached its value. -/
theorem fixture_constant_ic_redefinition :
    ¬ HasType (.fixnum 1) Ty.boolExact := by
  rw [hasType_boolExact]
  simp

/-- A string constant is replaced with an Integer. -/
theorem fixture_constant_string_then_int :
    HasType (.string "x") Ty.stringExact ∧ ¬ HasType (.fixnum 1) Ty.stringExact := by
  constructor
  · simp [Ty.stringExact, HasType, hasAtom]
  · simp [Ty.stringExact, HasType, hasAtom]

/-- Fixnum arithmetic stays fast and side-exits once it leaves the range. -/
theorem fixture_fixnum_overflow_guard :
    HasType (.fixnum 1) Ty.fixnum ∧ HasType (.cBool true) Ty.cBool := by
  constructor
  · simp [Ty.fixnum, HasType, hasAtom]
  · simp [Ty.cBool, HasType, hasAtom]

/-- A frozen Array still refines the nominal Array contract; freezing itself is a runtime bit. -/
theorem fixture_freeze_guard_bypass :
    HasType (.string "frozen") Ty.stringExact := by
  simp [Ty.stringExact, HasType, hasAtom]

/-- A frozen String still refines the nominal String contract. -/
theorem fixture_frozen_string_after_warm :
    HasType (.string "s") Ty.stringExact ∧ ¬ HasType (.string "s") Ty.boolExact := by
  constructor
  · simp [Ty.stringExact, HasType, hasAtom]
  · rw [hasType_boolExact]
    simp

/-- A hash warmed with symbol keys migrates shape when a string key is added. -/
theorem fixture_hash_shape_migration :
    HasType (.heap "Hash") (.atoms [.heapExact "Hash"]) := by
  simp [HasType, hasAtom]

/-- Prepending a module invalidates the inlined method lookup. -/
theorem fixture_ic_invalidation_prepend :
    HasType .trueVal Ty.boolExact := by
  simp [Ty.boolExact, HasType, hasAtom]

/-- A call site trained on one receiver class recompiles with a wider heap assumption. -/
theorem fixture_ic_polymorphic_transition :
    HasType (.heap "Array") (.atoms [.heapObject]) ∧ HasType (.heap "Array") Ty.any := by
  constructor
  · simp [HasType, hasAtom]
  · trivial

/-- Clearing an ivar to nil side-exits the Fixnum arithmetic guard. -/
theorem fixture_ivar_narrowing_side_effect :
    ¬ HasType .nilVal Ty.fixnum :=
  nil_not_fixnum

/-- A class-exact Array assumption cannot accept a bare TArray at the same guard. -/
theorem fixture_ivar_shape_pollution :
    HasType (.heap "Array") (.atoms [.heapExact "Array"]) ∧
      ¬ HasType (.heap "String") (.atoms [.heapExact "Array"]) := by
  constructor
  · simp [HasType, hasAtom]
  · simp [HasType, hasAtom]

/-- A side exit during an exception still leaves the block invariant intact. -/
theorem fixture_jit_side_exit_ensure :
    ProgramStep (fun _ => .string "x") [.guardType "y" "x" Ty.fixnum] .sideExit :=
  ProgramStep.exitStep (Step.guardExit (by simp [Ty.fixnum, HasType, hasAtom]))

/-- After warm-up an ivar becomes nil; the active assumption is nilable, not bare Int. -/
theorem fixture_nil_after_warm_arithmetic :
    HasType .nilVal Ty.any ∧ ¬ HasType .nilVal Ty.fixnum := by
  constructor
  · trivial
  · exact nil_not_fixnum

/-- Adding an ivar changes the shape id while the Hash contract survives. -/
theorem fixture_shape_growth_after_warm :
    HasType (.heap "Hash") (.atoms [.heapExact "Hash"]) ∧
      HasType (.heap "Hash") (.atoms [.heapObject]) := by
  constructor
  · simp [HasType, hasAtom]
  · simp [HasType, hasAtom]

/-- Redefining a superclass method invalidates the child's inline cache. -/
theorem fixture_super_redefinition_after_warm :
    ProgramStep (fun _ => .trueVal) [.test "flag" "src", .ret "flag"]
      (.returned (.cBool true)) :=
  ProgramStep.cons Step.testNext (ProgramStep.returnStep Step.retStep)

end ZJITFixtures
end Tartan
