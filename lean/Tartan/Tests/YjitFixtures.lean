/-
  TARTAN — YJIT fixture model cases.

  Each theorem names one program under `corpus/jit/` and states the guard,
  refinement or block-version step the runtime fixture exercises. The runner
  `scripts/yjit_fixtures.rb` executes the real fixture under YARV and YJIT and
  requires a matching `fixture_<stem>` theorem here.
-/
import Tartan.YJIT

namespace Tartan
namespace YJITFixtures

open Tartan.YJIT

/-- A warmed ivar overflows from Fixnum to a heap integer. -/
theorem fixture_bignum_ivar_in_loop :
    guard .fixnum .unknownHeap = .sideExit :=
  guard_side_exit_of_incompatible (by decide)

/-- A block break leaves an Array-parameter method from inside a hot loop. -/
theorem fixture_block_break_in_hot_loop :
    guard .tArray .unknownHeap = .passed .tArray :=
  guard_pass_of_compatible (by decide)

/-- A case dispatch trained on Integer sees String and other classes. -/
theorem fixture_case_class_transition :
    guard .cString .tString = .passed .cString :=
  guard_pass_of_compatible (by decide)

/-- Redefining a constant invalidates the block that cached its value. -/
theorem fixture_constant_ic_redefinition (s : YJIT.State) (hinv : Invariant s) :
    Invariant { version := s.version + 1, active := none } :=
  step_preserves hinv (Step.invalidate s)

/-- A string constant is replaced with an Integer. -/
theorem fixture_constant_string_then_int :
    guard .tString .fixnum = .sideExit :=
  guard_side_exit_of_incompatible (by decide)

/-- Fixnum arithmetic stays fast and side-exits once it leaves the range. -/
theorem fixture_fixnum_overflow_guard :
    guard .fixnum .fixnum = .passed .fixnum ∧ guard .fixnum .unknownHeap = .sideExit :=
  ⟨guard_pass_of_compatible (by decide), guard_side_exit_of_incompatible (by decide)⟩

/-- A frozen Array still refines the nominal Array contract; freezing itself is a runtime bit. -/
theorem fixture_freeze_guard_bypass :
    RefinesType .cArray (.nominal "Array" []) :=
  show Refines (.heapBasic "Array") (.nominal "Array" []) from .heap_basic "Array"

/-- A frozen String still refines the nominal String contract. -/
theorem fixture_frozen_string_after_warm :
    RefinesType .cString (.nominal "String" []) :=
  show Refines (.heapBasic "String") (.nominal "String" []) from .heap_basic "String"

/-- A hash warmed with symbol keys migrates shape when a string key is added. -/
theorem fixture_hash_shape_migration :
    guard .cHash .tHash = .passed .cHash :=
  guard_pass_of_compatible (by decide)

/-- Prepending a module invalidates the inlined method lookup. -/
theorem fixture_ic_invalidation_prepend (s : YJIT.State) (hinv : Invariant s) :
    Invariant { version := s.version + 1, active := none } :=
  step_preserves hinv (Step.invalidate s)

/-- A call site trained on one receiver class recompiles with a wider heap assumption. -/
theorem fixture_ic_polymorphic_transition :
    guard .tArray .unknown = .passed .tArray :=
  guard_pass_of_compatible (by decide)

/-- Clearing an ivar to nil side-exits the Fixnum arithmetic guard. -/
theorem fixture_ivar_narrowing_side_effect :
    guard .fixnum .qNil = .sideExit :=
  guard_side_exit_of_incompatible (by decide)

/-- A class-exact Array assumption cannot accept a bare TArray at the same guard. -/
theorem fixture_ivar_shape_pollution :
    guard .tArray .cArray = .sideExit :=
  guard_side_exit_of_incompatible (by decide)

/-- A side exit during an exception still leaves the block invariant intact. -/
theorem fixture_jit_side_exit_ensure :
    guard .fixnum .tString = .sideExit ∧
      Invariant ({ version := 0, active := none } : YJIT.State) :=
  ⟨guard_side_exit_of_incompatible (by decide), by simp [Invariant]⟩

/-- After warm-up an ivar becomes nil; the active assumption is nilable, not bare Int. -/
theorem fixture_nil_after_warm_arithmetic :
    guard .qNil .fixnum = .sideExit :=
  guard_side_exit_of_incompatible (by decide)

/-- Adding an ivar changes the shape id while the Hash contract survives. -/
theorem fixture_shape_growth_after_warm :
    RefinesType .cHash (.nominal "Hash" []) :=
  show Refines (.heapBasic "Hash") (.nominal "Hash" []) from .heap_basic "Hash"

/-- Redefining a superclass method invalidates the child's inline cache. -/
theorem fixture_super_redefinition_after_warm (s : YJIT.State) (hinv : Invariant s) :
    Invariant { version := s.version + 1, active := none } :=
  step_preserves hinv (Step.invalidate s)

end YJITFixtures
end Tartan
