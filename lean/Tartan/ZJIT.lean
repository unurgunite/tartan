/-
  TARTAN — ZJIT HIR type soundness slice.

  ZJIT's HIR is a typed SSA form: every print instruction declares a type and
  guards refine it before specialised operations run. This module models a
  straight-line subset of that type discipline and proves that a well-typed
  instruction either side-exits or preserves the register-type invariant.
  Guards, Fixnum operations, CBooleans, and returns are modelled; control-flow
  merges, object-shape guards, invalidation, and side-exit snapshots stay
  outside this slice.

  See `docs/adr/0010-zjit-hir-type-soundness.md` and `ZJIT.md`.
-/
import Tartan.LowTypes

namespace Tartan
namespace ZJIT

/-- A machine value as ZJIT's type lattice sees it. -/
inductive Value where
  /-- An immediate integer with a known payload. -/
  | fixnum (n : Int) : Value
  /-- An immediate float, payload abstracted. -/
  | flonum : Value
  /-- A heap string with a known payload, abstracted by the string value. -/
  | string (s : String) : Value
  /-- A heap object whose exact class is the given name. -/
  | heap (className : String) : Value
  /-- The `nil` immediate. -/
  | nilVal : Value
  /-- The `true` immediate. -/
  | trueVal : Value
  /-- The `false` immediate. -/
  | falseVal : Value
  /-- A C-level boolean. -/
  | cBool (b : Bool) : Value
  /-- A C-level 64-bit integer. -/
  | cInt64 (n : Int) : Value
  /-- A value outside the modelled atoms. -/
  | other : Value
  deriving Repr

/-- The atomic type bits of the modelled ZJIT type lattice. -/
inductive Atom where
  /-- An immediate integer. -/
  | fixnum : Atom
  /-- An immediate float. -/
  | flonum : Atom
  /-- Exactly a `String` instance. -/
  | stringExact : Atom
  /-- The `true` class. -/
  | trueClass : Atom
  /-- The `false` class. -/
  | falseClass : Atom
  /-- A C boolean. -/
  | cBool : Atom
  /-- A C 64-bit integer. -/
  | cInt64 : Atom
  /-- The `nil` class. -/
  | nilClass : Atom
  /-- A heap object of exactly the named class. -/
  | heapExact (className : String) : Atom
  /-- Any heap object. -/
  | heapObject : Atom
  deriving DecidableEq, Repr

/-- A ZJIT type: empty, any, an atom set, a union, or an intersection. -/
inductive Ty where
  /-- The empty type. -/
  | bot : Ty
  /-- The top type, accepting every value. -/
  | any : Ty
  /-- A set of atomic type bits. -/
  | atoms (atoms : List Atom) : Ty
  /-- The union of two types. -/
  | union (left right : Ty) : Ty
  /-- The intersection of two types. -/
  | inter (left right : Ty) : Ty
  deriving Repr

namespace Ty

/-- The ZJIT `Fixnum` type. -/
def fixnum : Ty := .atoms [.fixnum]

/-- The ZJIT `BoolExact` type, a union of `TrueClass` and `FalseClass`. -/
def boolExact : Ty := .union (.atoms [.trueClass]) (.atoms [.falseClass])

/-- The ZJIT `CBool` type. -/
def cBool : Ty := .atoms [.cBool]

/-- The ZJIT `StringExact` type. -/
def stringExact : Ty := .atoms [.stringExact]

/-- The ZJIT `CInt64` type. -/
def cInt64 : Ty := .atoms [.cInt64]

end Ty

/-- Whether a value carries one atomic type bit. -/
def hasAtom (v : Value) : Atom → Prop
  | .fixnum => ∃ n, v = .fixnum n
  | .flonum => v = .flonum
  | .stringExact => ∃ s, v = .string s
  | .trueClass => v = .trueVal
  | .falseClass => v = .falseVal
  | .cBool => ∃ b, v = .cBool b
  | .cInt64 => ∃ n, v = .cInt64 n
  | .nilClass => v = .nilVal
  | .heapExact name => v = .heap name
  | .heapObject => ∃ name, v = .heap name

/-- Membership of a value in a ZJIT type. -/
def HasType (v : Value) : Ty → Prop
  | .bot => False
  | .any => True
  | .atoms atoms => ∃ atom ∈ atoms, hasAtom v atom
  | .union left right => HasType v left ∨ HasType v right
  | .inter left right => HasType v left ∧ HasType v right

/-- Type subtyping, defined by preservation of membership. -/
def Subtype (left right : Ty) : Prop :=
  ∀ v, HasType v left → HasType v right

/-- A register file mapping HIR register names to values. -/
abbrev Env := String → Value

/-- A static type assignment for HIR registers. -/
abbrev TyEnv := String → Ty

/-- Set one register to a value. -/
def setValue (env : Env) (name : String) (value : Value) : Env :=
  fun key => if key = name then value else env key

/-- Set one register's static type. -/
def setTy (types : TyEnv) (name : String) (ty : Ty) : TyEnv :=
  fun key => if key = name then ty else types key

/-- Every value in a runtime environment satisfies its static type. -/
def EnvMatches (env : Env) (types : TyEnv) : Prop :=
  ∀ key, HasType (env key) (types key)

/-- The ZJIT HIR instruction subset modelled by this module. -/
inductive Insn where
  /-- A guard that refines a register to the given type. -/
  | guardType (dst src : String) (ty : Ty) : Insn
  /-- Immediate integer addition. -/
  | fixnumAdd (dst left right : String) : Insn
  /-- Immediate integer greater-than comparison. -/
  | fixnumGt (dst left right : String) : Insn
  /-- Ruby truthiness test, producing a C boolean. -/
  | test (dst src : String) : Insn
  /-- Return the value in a register. -/
  | ret (src : String) : Insn

/-- Truthiness as ZJIT distinguishes it from C booleans. -/
def truthy : Value → Bool
  | .nilVal => false
  | .falseVal => false
  | _ => true

/-- The result of one instruction step. -/
inductive StepResult where
  /-- Continue with the updated environment. -/
  | next (env : Env) : StepResult
  /-- Leave compiled code through a side exit. -/
  | sideExit : StepResult
  /-- Return a value from the function. -/
  | returned (value : Value) : StepResult

/-- The small-step relation of the modelled HIR instructions. -/
inductive Step (env : Env) : Insn → StepResult → Prop where
  /-- A guard passes and refines its result register. -/
  | guardNext {dst src : String} {ty : Ty} (h : HasType (env src) ty) :
      Step env (.guardType dst src ty) (.next (setValue env dst (env src)))
  /-- A guard fails and takes a side exit. -/
  | guardExit {dst src : String} {ty : Ty} (h : ¬ HasType (env src) ty) :
      Step env (.guardType dst src ty) .sideExit
  /-- Adding two immediate integers produces an immediate integer. -/
  | fixnumAddNext {dst left right : String} {n m : Int}
      (hl : env left = .fixnum n) (hr : env right = .fixnum m) :
      Step env (.fixnumAdd dst left right) (.next (setValue env dst (.fixnum (n + m))))
  /-- Comparing two immediate integers produces `true`. -/
  | fixnumGtTrue {dst left right : String} {n m : Int}
      (hl : env left = .fixnum n) (hr : env right = .fixnum m) (hgt : n > m) :
      Step env (.fixnumGt dst left right) (.next (setValue env dst .trueVal))
  /-- Comparing two immediate integers produces `false`. -/
  | fixnumGtFalse {dst left right : String} {n m : Int}
      (hl : env left = .fixnum n) (hr : env right = .fixnum m) (hge : ¬ n > m) :
      Step env (.fixnumGt dst left right) (.next (setValue env dst .falseVal))
  /-- A truthiness test always produces a C boolean. -/
  | testNext {dst src : String} :
      Step env (.test dst src) (.next (setValue env dst (.cBool (truthy (env src)))))
  /-- Return hands back the current register value. -/
  | retStep {src : String} :
      Step env (.ret src) (.returned (env src))

/-- The static typing conditions an instruction places on its operands. -/
def WellTyped (types : TyEnv) : Insn → Prop
  | .guardType _ _ _ => True
  | .fixnumAdd _ left right => Subtype (types left) Ty.fixnum ∧ Subtype (types right) Ty.fixnum
  | .fixnumGt _ left right => Subtype (types left) Ty.fixnum ∧ Subtype (types right) Ty.fixnum
  | .test _ _ => True
  | .ret _ => True

/-- The static type assignment after an instruction runs to completion. -/
def resultTypes (types : TyEnv) : Insn → TyEnv
  | .guardType dst _ ty => setTy types dst ty
  | .fixnumAdd dst _ _ => setTy types dst Ty.fixnum
  | .fixnumGt dst _ _ => setTy types dst Ty.boolExact
  | .test dst _ => setTy types dst Ty.cBool
  | .ret _ => types

/-- An instruction result preserves the register-type invariant. -/
def StepSound (types : TyEnv) (insn : Insn) (result : StepResult) : Prop :=
  match result with
  | .next env' => EnvMatches env' (resultTypes types insn)
  | .sideExit => True
  | .returned _ => True

/-- A `Fixnum` membership is an immediate integer. -/
theorem hasType_fixnum {v : Value} :
    HasType v Ty.fixnum ↔ ∃ n : Int, v = .fixnum n := by
  simp [Ty.fixnum, HasType, hasAtom]

/-- A `BoolExact` membership is one of Ruby's boolean tags. -/
theorem hasType_boolExact {v : Value} :
    HasType v Ty.boolExact ↔ v = .trueVal ∨ v = .falseVal := by
  simp [Ty.boolExact, HasType, hasAtom]

/-- One well-typed instruction either exits or keeps every register matching
its updated static type. -/
theorem step_sound {types : TyEnv} {env : Env} {insn : Insn} {result : StepResult}
    (hm : EnvMatches env types) (hw : WellTyped types insn) (hs : Step env insn result) :
    StepSound types insn result := by
  cases hs with
  | @guardNext dst src ty h =>
      unfold StepSound resultTypes
      intro key
      by_cases hk : key = dst
      · simpa [setValue, setTy, hk] using h
      · simpa [setValue, setTy, hk] using hm key
  | @guardExit dst src ty h =>
      trivial
  | @fixnumAddNext dst left right n m hl hr =>
      unfold StepSound resultTypes
      intro key
      by_cases hk : key = dst
      · simp [setValue, setTy, hk, Ty.fixnum, HasType, hasAtom]
      · simpa [setValue, setTy, hk] using hm key
  | @fixnumGtTrue dst left right n m hl hr hgt =>
      unfold StepSound resultTypes
      intro key
      by_cases hk : key = dst
      · simp [setValue, setTy, hk, Ty.boolExact, HasType, hasAtom]
      · simpa [setValue, setTy, hk] using hm key
  | @fixnumGtFalse dst left right n m hl hr hge =>
      unfold StepSound resultTypes
      intro key
      by_cases hk : key = dst
      · simp [setValue, setTy, hk, Ty.boolExact, HasType, hasAtom]
      · simpa [setValue, setTy, hk] using hm key
  | @testNext dst src =>
      unfold StepSound resultTypes
      intro key
      by_cases hk : key = dst
      · simp [setValue, setTy, hk, Ty.cBool, HasType, hasAtom]
      · simpa [setValue, setTy, hk] using hm key
  | @retStep src =>
      trivial

/-- A list of instructions is well typed when each step's operand types hold
under the static environment left by the previous step. -/
def WellTypedProgram (types : TyEnv) : List Insn → Prop
  | [] => True
  | insn :: rest => WellTyped types insn ∧ WellTypedProgram (resultTypes types insn) rest

/-- Static type assignment after a whole instruction list. -/
def typesAfter (types : TyEnv) : List Insn → TyEnv
  | [] => types
  | insn :: rest => typesAfter (resultTypes types insn) rest

/-- Execution of a list of modelled HIR instructions. -/
inductive ProgramStep : Env → List Insn → StepResult → Prop where
  /-- The empty program ends normally. -/
  | nil (env : Env) : ProgramStep env [] (.next env)
  /-- An instruction continues into the rest of the program. -/
  | cons {env env' : Env} {insn : Insn} {rest : List Insn} {result : StepResult} :
      Step env insn (.next env') → ProgramStep env' rest result →
      ProgramStep env (insn :: rest) result
  /-- An instruction taking a side exit ends the program. -/
  | exitStep {env : Env} {insn : Insn} {rest : List Insn} :
      Step env insn .sideExit → ProgramStep env (insn :: rest) .sideExit
  /-- A return ends the program with its value. -/
  | returnStep {env : Env} {insn : Insn} {rest : List Insn} {value : Value} :
      Step env insn (.returned value) → ProgramStep env (insn :: rest) (.returned value)

/-- The final register-type property after a program step. -/
def ProgramSound (types : TyEnv) (program : List Insn) : StepResult → Prop
  | .next env' => EnvMatches env' (typesAfter types program)
  | .sideExit => True
  | .returned _ => True

/-- A well-typed straight-line HIR program preserves the register-type
invariant at every normal step. -/
theorem program_sound {types : TyEnv} {env : Env} {program : List Insn}
    {result : StepResult} (hm : EnvMatches env types) (hw : WellTypedProgram types program)
    (hs : ProgramStep env program result) :
    ProgramSound types program result := by
  revert hm hw
  revert types
  induction hs with
  | nil env =>
      intro types hm hw
      exact hm
  | @cons env env' insn rest result hstep hrest ih =>
      intro types hm hw
      have hnext : EnvMatches env' (resultTypes types insn) := by
        have s := step_sound hm hw.1 hstep
        unfold StepSound at s
        exact s
      simpa [ProgramSound, typesAfter] using ih hnext hw.2
  | exitStep hstep =>
      intro types hm hw
      trivial
  | returnStep hstep =>
      intro types hm hw
      trivial

end ZJIT
end Tartan
