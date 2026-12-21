/-
  TARTAN — IR bridge.

  `Tartan.IR` models the ANF-shaped expression forms that the Crystal frontend
  produces for the pure fragment, and connects them to `Tartan.Expr` from
  `Tartan.Semantics`.  The fragment covers literals, variables, assignment
  sequencing (`let`), boolean branches (`ite`), and returns.  Calls, exceptions,
  loops, and instance-variable operations are deliberately outside this
  fragment; they enter as hypotheses under ADR 0002.
-/
import Tartan.Semantics

namespace Tartan
namespace IR

/-- An IR-shaped expression for the pure fragment.  `assign` is meaningful as
the first expression of a `seq`, matching the frontend's assignment node. -/
inductive Expr where
  /-- A literal of a fixed type, with an optional boolean payload. -/
  | lit (ty : Ty) (boolValue : Option Bool)
  /-- A variable read. -/
  | var (name : String)
  /-- An assignment.  It is lowered together with its continuation. -/
  | assign (name : String) (value : Expr)
  /-- Sequence of two expressions.  An assignment followed by a body lowers to
  a `letE`. -/
  | seq (first : Expr) (second : Expr)
  /-- A two-way branch on a boolean condition. -/
  | ite (cond : Expr) (thenB : Expr) (elseB : Expr)
  /-- A branch on a runtime `is_a?` or `nil?` check.  The subject variable is
  narrowed to `testTy` in the then arm. -/
  | narrow (kind : NarrowKind) (subject : Expr) (testTy : Ty) (thenB : Expr) (elseB : Expr)
  /-- An opaque effectful node carrying a tag, arguments and its recorded result
  type.  It is discharged by an explicit hypothesis, never by execution. -/
  | effect (tag : String) (ty : Ty)
  /-- A return of a value. -/
  | ret (value : Expr)
  deriving Repr

/-- The pure fragment as an IR typing judgment. -/
inductive Typed : TyEnv → Expr → Ty → Prop where
  | lit (Γ : TyEnv) (ty : Ty) (boolValue : Option Bool) :
      Typed Γ (.lit ty boolValue) ty
  | var (Γ : TyEnv) (name : String) (T : Ty) :
      Γ name = some T → Typed Γ (.var name) T
  | assignSeq (Γ : TyEnv) (name : String) (value body : Expr) (T U : Ty) :
      Γ name = none →
      Typed Γ value T →
      Typed (TyEnv.extend Γ name T) body U →
      Typed Γ (.seq (.assign name value) body) U
  | assignSeqSame (Γ : TyEnv) (name : String) (value body : Expr) (T U : Ty) :
      Γ name = some T →
      Typed Γ value T →
      Typed Γ body U →
      Typed Γ (.seq (.assign name value) body) U
  | ite (Γ : TyEnv) (cond thenB elseB : Expr) (T : Ty) :
      Typed Γ cond .boolTy →
      Typed Γ thenB T →
      Typed Γ elseB T →
      Typed Γ (.ite cond thenB elseB) T
  | narrowVar (Γ : TyEnv) (kind : NarrowKind) (name : String)
      (testTy T subjectTy : Ty) (thenB elseB : Expr) :
      Γ name = some subjectTy →
      Subtype testTy subjectTy →
      Typed (TyEnv.extend Γ name testTy) thenB T →
      Typed Γ elseB T →
      Typed Γ (.narrow kind (.var name) testTy thenB elseB) T
  | narrow (Γ : TyEnv) (kind : NarrowKind) (subject thenB elseB : Expr)
      (testTy T U : Ty) :
      Typed Γ subject U →
      Typed Γ thenB T →
      Typed Γ elseB T →
      Typed Γ (.narrow kind subject testTy thenB elseB) T
  | effect (Γ : TyEnv) (tag : String) (ty : Ty) :
      Typed Γ (.effect tag ty) ty
  | ret (Γ : TyEnv) (value : Expr) (T : Ty) :
      Typed Γ value T → Typed Γ (.ret value) T

/-- Reference lowering from the IR-shaped expression to the pure semantics
expression.  This is the single definition the Crystal emitter must agree
with; the emitter writes both the IR term and the semantic term, and the
kernel checks them with `rfl`. -/
def lower : Expr → Tartan.Expr
  | .lit ty boolValue => .lit ty boolValue
  | .var name => .var name
  | .seq (.assign name value) body => .letE name (lower value) (lower body)
  | .ite cond thenB elseB => .ite (lower cond) (lower thenB) (lower elseB)
  | .narrow kind subject testTy thenB elseB =>
      .narrow kind (lower subject) testTy (lower thenB) (lower elseB)
  | .effect tag ty => .effect tag ty
  | .ret value => .ret (lower value)
  | _ => .lit .top none

/-- Lowering relation from an IR-shaped expression to the pure semantics
expression. -/
inductive Compiles : Expr → Tartan.Expr → Prop where
  | lit (ty : Ty) (boolValue : Option Bool) :
      Compiles (.lit ty boolValue) (.lit ty boolValue)
  | var (name : String) : Compiles (.var name) (.var name)
  | assignSeq (name : String) (value body : Expr) (value' body' : Tartan.Expr) :
      Compiles value value' →
      Compiles body body' →
      Compiles (.seq (.assign name value) body) (.letE name value' body')
  | ite (cond thenB elseB : Expr) (cond' thenB' elseB' : Tartan.Expr) :
      Compiles cond cond' →
      Compiles thenB thenB' →
      Compiles elseB elseB' →
      Compiles (.ite cond thenB elseB) (.ite cond' thenB' elseB')
  | narrow (kind : NarrowKind) (subject thenB elseB : Expr) (testTy : Ty)
      (subject' thenB' elseB' : Tartan.Expr) :
      Compiles subject subject' →
      Compiles thenB thenB' →
      Compiles elseB elseB' →
      Compiles (.narrow kind subject testTy thenB elseB)
        (.narrow kind subject' testTy thenB' elseB')
  | effect (tag : String) (ty : Ty) :
      Compiles (.effect tag ty) (.effect tag ty)
  | ret (value : Expr) (value' : Tartan.Expr) :
      Compiles value value' → Compiles (.ret value) (.ret value')

/-- The reference lowering is correct for every compiled expression. -/
theorem lower_spec {e : Expr} {e' : Tartan.Expr} (hc : Compiles e e') : lower e = e' := by
  induction hc with
  | lit ty boolValue => simp [lower]
  | var name => simp [lower]
  | assignSeq name value body value' body' _ _ ihValue ihBody =>
      simp [lower, ihValue, ihBody]
  | ite cond thenB elseB cond' thenB' elseB' _ _ _ ihCond ihThen ihElse =>
      simp [lower, ihCond, ihThen, ihElse]
  | narrow kind subject thenB elseB testTy subject' thenB' elseB' _ _ _ ihSubject ihThen ihElse =>
      simp [lower, ihSubject, ihThen, ihElse]
  | effect tag ty => simp [lower]
  | ret value value' _ ihValue =>
      simp [lower, ihValue]

/-- Every compiled IR expression is pure in the semantics. -/
theorem compiles_pure {e : Expr} {e' : Tartan.Expr} (hc : Compiles e e') :
    Pure e' := by
  induction hc with
  | lit ty boolValue => exact Pure.lit ty boolValue
  | var name => exact Pure.var name
  | assignSeq name value body value' body' _ _ ihValue ihBody =>
      exact Pure.letE ihValue ihBody
  | ite cond thenB elseB cond' thenB' elseB' _ _ _ ihCond ihThen ihElse =>
      exact Pure.ite ihCond ihThen ihElse
  | narrow kind subject thenB elseB testTy subject' thenB' elseB' _ _ _ ihSubject ihThen ihElse =>
      exact Pure.narrow ihSubject ihThen ihElse
  | effect tag ty => exact Pure.effect tag ty
  | ret value value' _ ihValue => exact Pure.ret ihValue

/-- The IR typing judgment transfers to the semantics typing judgment through
the lowering relation. -/
theorem compiles_typed {Γ : TyEnv} {e : Expr} {T : Ty} {e' : Tartan.Expr}
    (hc : Compiles e e') (ht : Typed Γ e T) : HasType Γ e' T := by
  induction ht generalizing e' with
  | lit Γ ty boolValue =>
      cases hc
      exact HasType.lit Γ ty boolValue
  | var Γ name T hΓ =>
      cases hc
      exact HasType.var Γ name T hΓ
  | assignSeq Γ name value body T U hfresh hvalue hbody ihValue ihBody =>
      cases hc with
      | assignSeq _ _ _ _ _ hcValue hcBody =>
          exact HasType.letE Γ name _ _ T U hfresh
            (ihValue hcValue) (ihBody hcBody)
  | assignSeqSame Γ name value body T U hsame hvalue hbody ihValue ihBody =>
      cases hc with
      | assignSeq _ _ _ _ _ hcValue hcBody =>
          exact HasType.letESame Γ name _ _ T U hsame
            (ihValue hcValue) (ihBody hcBody)
  | ite Γ cond thenB elseB T hcond hthen helse ihCond ihThen ihElse =>
      cases hc with
      | ite _ _ _ _ _ _ hcCond hcThen hcElse =>
          exact HasType.ite Γ _ _ _ T
            (ihCond hcCond) (ihThen hcThen) (ihElse hcElse)
  | narrowVar Γ kind name testTy T subjectTy thenB elseB hΓ hsub hthen helse ihThen ihElse =>
      cases hc with
      | narrow _ _ _ _ _ _ _ _ hcSubject hcThen hcElse =>
          cases hcSubject with
          | var _ =>
              apply HasType.narrowVar Γ kind name testTy T subjectTy
              · exact hΓ
              · exact hsub
              · exact ihThen hcThen
              · exact ihElse hcElse
  | narrow Γ kind subject thenB elseB testTy T U hsubject hthen helse ihSubject ihThen ihElse =>
      cases hc with
      | narrow _ _ _ _ _ _ _ _ hcSubject hcThen hcElse =>
          refine HasType.narrow Γ kind ?_ ?_ ?_ testTy T U ?_ ?_ ?_
          · exact ihSubject hcSubject
          · exact ihThen hcThen
          · exact ihElse hcElse
  | effect Γ tag ty =>
      cases hc with
      | effect _ _ => exact HasType.effect Γ tag ty
  | ret Γ value T hvalue ihValue =>
      cases hc with
      | ret _ _ hcValue => exact HasType.ret Γ _ T (ihValue hcValue)

/-- The IR preservation theorem: a typed IR expression that compiles to a
semantics expression preserves its type and the well-formedness of the state
under `EvalM`. -/
theorem evalM_preserves_type_ir
    {fuel : Nat} {e : Expr} {e' : Tartan.Expr} {s s' : State} {v : Value}
    (hc : Compiles e e')
    (hev : EvalM fuel e' s v s') :
    ∀ {Γ : TyEnv} {T : Ty},
      Typed Γ e T → State.WellFormed Γ s →
      Subtype v.ty T ∧ State.WellFormed Γ s' := by
  intro Γ T ht hwf
  exact evalM_preserves_type hev (compiles_pure hc) (compiles_typed hc ht) hwf

end IR
end Tartan
