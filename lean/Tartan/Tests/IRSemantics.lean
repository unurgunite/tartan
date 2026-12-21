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

/-- A narrowing branch types its then arm under the narrowed subject. -/
private def narrowedEnv : TyEnv := TyEnv.extend emptyTyEnv "value" .stringTy

private def narrowProgram : Tartan.IR.Expr :=
  .ret (.narrow .isA (.var "value") .stringTy (.var "value") (.lit .stringTy none))

private theorem narrowProgramTyped : Typed narrowedEnv narrowProgram .stringTy := by
  have hΓ : narrowedEnv "value" = some .stringTy := by unfold narrowedEnv TyEnv.extend; simp
  have hThen : Typed (TyEnv.extend narrowedEnv "value" .stringTy) (.var "value") .stringTy :=
    Typed.var _ "value" .stringTy (by unfold TyEnv.extend; simp)
  exact Typed.ret _ _ _ (Typed.narrowVar narrowedEnv .isA "value" .stringTy .stringTy .stringTy
    (.var "value") (.lit .stringTy none) hΓ Subtype.stringTy hThen (Typed.lit narrowedEnv .stringTy none))

/-- A narrowing branch lowers to the narrowing node, test type included. -/
example : lower narrowProgram =
    .ret (.narrow .isA (.var "value") .stringTy (.var "value") (.lit .stringTy none)) := rfl

/-- Rebinding an existing local at its own type is typed without extending the
context, so the lowered `letE` is not a fresh binding. -/
private def rebindEnv : TyEnv := TyEnv.extend emptyTyEnv "x" .intTy

private def rebindProgram : Tartan.IR.Expr :=
  .ret (.seq (.assign "x" (.lit .intTy none)) (.var "x"))

private theorem rebindProgramTyped : Typed rebindEnv rebindProgram .intTy := by
  have hΓ : rebindEnv "x" = some .intTy := by
    unfold rebindEnv TyEnv.extend
    simp
  exact Typed.ret _ _ _ (Typed.assignSeqSame rebindEnv "x" (.lit .intTy none) (.var "x")
    .intTy .intTy hΓ (Typed.lit rebindEnv .intTy none) (Typed.var rebindEnv "x" .intTy hΓ))

example : lower rebindProgram = .ret (.letE "x" (.lit .intTy none) (.var "x")) := rfl

/-- An opaque call carries its recorded result type; its typing needs no
hypothesis, and its runtime step carries the state-preservation hypothesis the
emitter records. -/
example : Typed emptyTyEnv (.effect "call:Int32#+" .intTy) .intTy :=
  Typed.effect emptyTyEnv "call:Int32#+" .intTy

example : lower (.effect "call:Int32#+" .intTy) = .effect "call:Int32#+" .intTy := rfl

example : Subtype intValue.ty .intTy ∧ State.WellFormed emptyTyEnv State.empty :=
  evalM_preserves_type_ir (Compiles.effect "call:Int32#+" .intTy)
    (EvalM.effect 0 "call:Int32#+" .intTy State.empty intValue State.empty
      (Subtype.intTy) (by intro Γ hwf; exact hwf))
    (Typed.effect emptyTyEnv "call:Int32#+" .intTy) emptyWellFormed

end Tartan.Tests.IRSemantics
