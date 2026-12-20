/-
  TARTAN — IR-to-EvalM bridge tests.

  Compile-time examples for the pure IR fragment: lowering into `Tartan.Expr`,
  preservation under `EvalM`, and a rejected ill-typed program.
-/
import Tartan.IR

open Tartan
open Tartan.IR

namespace Tartan.Tests.IRSemantics

private def emptyTyEnv : TyEnv := fun _ => none

private def letProgram : Tartan.IR.Expr :=
  .ret (.seq (.assign "x" (.lit .intTy none)) (.var "x"))

private theorem letProgramTyped : Typed emptyTyEnv letProgram .intTy := by
  apply Typed.ret
  apply Typed.assignSeq
  · rfl
  · exact Typed.lit _ _ _
  · apply Typed.var
    simp [TyEnv.extend]

private theorem letProgramCompiles :
    Compiles letProgram (.ret (.letE "x" (.lit .intTy none) (.var "x"))) := by
  apply Compiles.ret
  apply Compiles.assignSeq
  · exact Compiles.lit _ _
  · exact Compiles.var "x"

/-- The reference lowering agrees with the explicit semantic term. -/
example : lower letProgram = .ret (.letE "x" (.lit .intTy none) (.var "x")) := rfl

/-- `lower_spec` turns a compilation proof into the same equality. -/
example : lower letProgram = .ret (.letE "x" (.lit .intTy none) (.var "x")) :=
  lower_spec letProgramCompiles

/-- Branches lower structurally. -/
example :
    lower (.ite (.lit .boolTy (some true)) (.lit .intTy none) (.lit .stringTy none)) =
      .ite (.lit .boolTy (some true)) (.lit .intTy none) (.lit .stringTy none) := rfl

private def intValue : Value := ⟨.intTy, none⟩

private theorem letProgramEval :
    EvalM 2 (.ret (.letE "x" (.lit .intTy none) (.var "x")))
      State.empty intValue (State.empty.alloc "x" intValue) := by
  apply EvalM.ret
  apply EvalM.letE
  · exact EvalM.lit 0 .intTy none State.empty
  · refine EvalM.var 0 "x" (State.empty.alloc "x" intValue) 0 intValue ?_ ?_
    · simp [State.empty, State.alloc, Env.extend]
    · simp [State.empty, State.alloc, Heap.insert]

private theorem emptyWellFormed : State.WellFormed emptyTyEnv State.empty := by
  constructor
  · intro name T h
    simp [emptyTyEnv] at h
  · intro addr _h
    rfl

/-- A typed `let` followed by a return preserves its type under `EvalM`. -/
example :
    Subtype intValue.ty .intTy ∧
      State.WellFormed emptyTyEnv (State.empty.alloc "x" intValue) :=
  evalM_preserves_type_ir letProgramCompiles letProgramEval
    letProgramTyped emptyWellFormed

/-- A branch whose condition is a boolean literal preserves the arm type. -/
example :
    Typed emptyTyEnv
      (.ret (.ite (.lit .boolTy (some true)) (.lit .intTy none) (.lit .intTy none)))
      .intTy := by
  apply Typed.ret
  apply Typed.ite
  · exact Typed.lit _ _ _
  · exact Typed.lit _ _ _
  · exact Typed.lit _ _ _

/-- An ill-typed return is rejected: an `Int` literal is not a `String`. -/
example : ¬ Typed emptyTyEnv (.ret (.lit .intTy none)) .stringTy := by
  intro h
  cases h with
  | ret _ _ _ hvalue => cases hvalue

/-- An assignment sequence that does not bind a value has no typing rule. -/
example : ¬ Typed emptyTyEnv (.seq (.var "x") (.lit .intTy none)) .intTy := by
  intro h
  cases h

end Tartan.Tests.IRSemantics
