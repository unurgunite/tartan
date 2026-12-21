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

/-- A raise is typed at any type because it never returns a value, and it
lowers structurally. -/
example : Typed emptyTyEnv (.raiseException (.lit .intTy none)) .stringTy :=
  Typed.raiseException emptyTyEnv (.lit .intTy none) .intTy .stringTy
    (Typed.lit emptyTyEnv .intTy none)

example : lower (.raiseException (.lit .intTy none)) = .raiseException (.lit .intTy none) := rfl

/-- A rescue types both arms below the node type; the raised branch is below
every type because a raise is typed `bot`. -/
private def rescueProgram : Tartan.IR.Expr :=
  .rescue (.raiseException (.lit .intTy none)) (.lit .stringTy none)

private theorem rescueProgramTyped : Typed emptyTyEnv rescueProgram .stringTy :=
  Typed.rescue emptyTyEnv _ _ .bot .stringTy .stringTy
    (Typed.raiseException emptyTyEnv _ .intTy .bot (Typed.lit emptyTyEnv .intTy none))
    (Typed.lit emptyTyEnv .stringTy none)
    (Subtype.bot_l .stringTy)
    (Subtype.stringTy)

/-- A raising body hands control to the handler, and the handler's type is the
type the rescue preserves. -/
example :
    Subtype (Value.mk .stringTy none).ty .stringTy ∧ State.WellFormed emptyTyEnv State.empty :=
  evalM_preserves_type_ir (Compiles.rescue _ _ _ _ (by
      exact Compiles.raiseException _ _ (Compiles.lit _ _))
      (Compiles.lit _ _))
    (EvalM.rescueException 1 (.raiseException (.lit .intTy none)) (.lit .stringTy none)
      State.empty (Value.mk .bot none) State.empty (Value.mk .stringTy none) State.empty
      (EvalM.raiseException 0 (.lit .intTy none) State.empty (Value.mk .intTy none) State.empty
        (EvalM.lit 0 .intTy none State.empty))
      rfl
      (EvalM.lit 1 .stringTy none State.empty))
    rescueProgramTyped emptyWellFormed

/-- A loop whose condition is false evaluates to `nil`, so a node typed above
both the body and `nil` is preserved. -/
private def loopProgram : Tartan.IR.Expr :=
  .loop (.lit .boolTy (some false)) (.lit .intTy none)

private theorem loopProgramTyped : Typed emptyTyEnv loopProgram .top :=
  Typed.loop emptyTyEnv _ _ .intTy .top
    (Typed.lit emptyTyEnv .boolTy (some false))
    (Typed.lit emptyTyEnv .intTy none)
    (Subtype.top_r .intTy)
    (Subtype.top_r .nilTy)

example : lower loopProgram = .loop (.lit .boolTy (some false)) (.lit .intTy none) := rfl

example :
    Subtype (Value.mk .nilTy none).ty .top ∧ State.WellFormed emptyTyEnv State.empty :=
  evalM_preserves_type_ir (Compiles.loop _ _ _ _ (Compiles.lit _ _) (Compiles.lit _ _))
    (EvalM.loopStop 0 (.lit .boolTy (some false)) (.lit .intTy none) State.empty
      (Value.mk .boolTy (some false)) State.empty
      (EvalM.lit 0 .boolTy (some false) State.empty) rfl)
    loopProgramTyped emptyWellFormed

/-- A phi is typed by the common supertype of its incoming bindings and lowers
to an opaque effect node, because the model does not carry per-predecessor
environments. -/
private def phiEnv : TyEnv := TyEnv.extend emptyTyEnv "left" .intTy

example :
    Typed phiEnv (.phi ["left"] .top) .top :=
  Typed.phi phiEnv ["left"] .top (by
    intro name U hmem hΓ
    simp at hmem
    subst hmem
    exact Subtype.top_r U)

example : lower (.phi ["left"] .top) = .effect "phi" .top := rfl

end Tartan.Tests.IRSemantics
