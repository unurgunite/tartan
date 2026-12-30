/-
  TARTAN — claim statements.

  Every headline theorem is restated here as a named `Prop`, and each claim is
  proved by the theorem itself.  That makes the statement part of the build:
  if a theorem's type changes, the claim no longer elaborates, so a weakened
  statement cannot slip in while the old name still exists.

  The `#audit_axioms` command at the bottom checks the axiom closure of every
  audited theorem.  It allows only `propext`, `Classical.choice` and
  `Quot.sound`; `sorryAx` and any custom axiom fail the build.
-/
import Lean
import Tartan

open Lean Elab Command

namespace Tartan.Tests.Claims

/-- The preservation theorem for the pure expression semantics. -/
def evalMPreservesTypeClaim : Prop :=
  ∀ {fuel : Nat} {e : Tartan.Expr} {s s' : Tartan.State} {v : Tartan.Value},
    Tartan.EvalM fuel e s v s' →
      ∀ {Γ : Tartan.TyEnv} {T : Tartan.Ty},
        Tartan.Pure e →
          Tartan.HasType Γ e T →
            Tartan.State.WellFormed Γ s → Tartan.Subtype v.ty T ∧ Tartan.State.WellFormed Γ s'

/-- The preservation theorem for a compiled IR expression. -/
def evalMPreservesTypeIrClaim : Prop :=
  ∀ {fuel : Nat} {e : Tartan.IR.Expr} {e' : Tartan.Expr} {s s' : Tartan.State}
    {v : Tartan.Value},
    Tartan.IR.Compiles e e' →
      Tartan.EvalM fuel e' s v s' →
        ∀ {Γ : Tartan.TyEnv} {T : Tartan.Ty},
          Tartan.IR.Typed Γ e T →
            Tartan.State.WellFormed Γ s → Tartan.Subtype v.ty T ∧ Tartan.State.WellFormed Γ s'

/-- The reference lowering agrees with every compilation. -/
def lowerSpecClaim : Prop :=
  ∀ {e : Tartan.IR.Expr} {e' : Tartan.Expr}, Tartan.IR.Compiles e e' → Tartan.IR.lower e = e'

/-- A compiled IR expression is pure. -/
def compilesPureClaim : Prop :=
  ∀ {e : Tartan.IR.Expr} {e' : Tartan.Expr}, Tartan.IR.Compiles e e' → Tartan.Pure e'

/-- A typed IR expression compiles to a well-typed semantic expression. -/
def compilesTypedClaim : Prop :=
  ∀ {Γ : Tartan.TyEnv} {e : Tartan.IR.Expr} {T : Tartan.Ty} {e' : Tartan.Expr},
    Tartan.IR.Compiles e e' → Tartan.IR.Typed Γ e T → Tartan.HasType Γ e' T

/-- A single ZJIT instruction preserves the environment contract. -/
def stepSoundClaim : Prop :=
  ∀ {types : Tartan.ZJIT.TyEnv} {env : Tartan.ZJIT.Env} {insn : Tartan.ZJIT.Insn}
    {result : Tartan.ZJIT.StepResult},
    Tartan.ZJIT.EnvMatches env types →
      Tartan.ZJIT.WellTyped types insn →
        Tartan.ZJIT.Step env insn result → Tartan.ZJIT.StepSound types insn result

/-- A ZJIT program keeps the environment contract after every step. -/
def programSoundClaim : Prop :=
  ∀ {types : Tartan.ZJIT.TyEnv} {env : Tartan.ZJIT.Env} {program : List Tartan.ZJIT.Insn}
    {result : Tartan.ZJIT.StepResult},
    Tartan.ZJIT.EnvMatches env types →
      Tartan.ZJIT.WellTypedProgram types program →
        Tartan.ZJIT.ProgramStep env program result → Tartan.ZJIT.ProgramSound types program result

/-- A passing YJIT guard preserves refinement. -/
def guardPreservesClaim : Prop :=
  ∀ {expected current : Tartan.YJIT.YType} {t : Tartan.Ty},
    expected.compatible current = true → Tartan.YJIT.RefinesType current t → Tartan.YJIT.RefinesType expected t

/-- A compatible YJIT guard is reported as passed. -/
def guardPassOfCompatibleClaim : Prop :=
  ∀ {expected current : Tartan.YJIT.YType},
    expected.compatible current = true → Tartan.YJIT.guard expected current = Tartan.YJIT.GuardOutcome.passed expected

/-- An incompatible YJIT guard is reported as a side exit. -/
def guardSideExitOfIncompatibleClaim : Prop :=
  ∀ {expected current : Tartan.YJIT.YType},
    expected.compatible current = false → Tartan.YJIT.guard expected current = Tartan.YJIT.GuardOutcome.sideExit

/-- Every YJIT step preserves the block-version invariant. -/
def stepPreservesClaim : Prop :=
  ∀ {s s' : Tartan.YJIT.State},
    Tartan.YJIT.Invariant s → Tartan.YJIT.Step s s' → Tartan.YJIT.Invariant s'

/-- Invalidating a YJIT block version moves the version forward. -/
def invalidateVersionClaim : Prop :=
  ∀ (s : Tartan.YJIT.State),
    ({ version := s.version + 1, versions := [] } : Tartan.YJIT.State).version > s.version

/-- The truthy filter only drops members, so the narrowed union is a subtype of the original. -/
def truthyFilterSubtypeClaim : Prop :=
  ∀ (t : Tartan.Ty), Tartan.Subtype (Tartan.TruthyNarrow.truthyFilter t) t

/-- A declaration type is accepted by its computed kernel subtype. -/
def meaningSoundClaim : Prop :=
  ∀ {d : Tartan.Decl.DeclTy} {t : Tartan.Ty},
    Tartan.Decl.Meaning d t → Tartan.Subtype t (Tartan.Decl.toTy d)

/-- The executable declaration checker accepts exactly the types `Meaning` accepts. -/
def checkNoneIffClaim : Prop :=
  ∀ (d : Tartan.Decl.DeclTy) (t : Tartan.Ty),
    Tartan.Decl.check d t = none ↔ Tartan.Decl.Meaning d t

/-- A rejection reason is sound against `Meaning`. -/
def checkSomeNotMeaningClaim : Prop :=
  ∀ {d : Tartan.Decl.DeclTy} {t : Tartan.Ty} {reason : Tartan.Decl.RejectReason},
    Tartan.Decl.check d t = some reason → ¬ Tartan.Decl.Meaning d t

/-- A CRuby type check succeeds exactly on the expected tag. -/
def checkTypeSomeClaim : Prop :=
  ∀ {v : Tartan.CRuby.VALUE} {expected : Tartan.CRuby.RubyType},
    v.checkType expected = some v ↔ v.valueType = expected

/-- Freezing every live CRuby object preserves the heap invariant. -/
def freezePreservesInvariantClaim : Prop :=
  ∀ (h : Tartan.CRuby.Heap),
    Tartan.CRuby.HeapInvariant h → Tartan.CRuby.HeapInvariant h.freeze

/-- Keeping a subset of live CRuby objects preserves the heap invariant. -/
def liveSubsetPreservesInvariantClaim : Prop :=
  ∀ (h : Tartan.CRuby.Heap) (keep : Tartan.CRuby.HeapObject → Bool),
    Tartan.CRuby.HeapInvariant h → Tartan.CRuby.HeapInvariant (h.liveSubset keep)

/-- A CRuby heap value refines the nominal type of its class. -/
def heapRefinesNominalClaim : Prop :=
  ∀ (o : Tartan.CRuby.HeapObject),
    Tartan.Refines (Tartan.CRuby.VALUE.heap o).toLowTy (Tartan.Ty.nominal o.klass [])

/-- The subtraction clamp keeps a length inside the remaining capacity. -/
def clampBoundClaim : Prop :=
  ∀ (orig pos len : Int64), Tartan.CRuby.Length.clamp orig pos len ≤ orig - pos

/-- The subtraction clamp of a non-negative range never returns a negative length. -/
def clampNonnegClaim : Prop :=
  ∀ (orig pos len : Int64), 0 ≤ pos → pos ≤ orig → 0 ≤ len →
    0 ≤ Tartan.CRuby.Length.clamp orig pos len

/-- The pre-fix additive check lets a wrapped sum through. -/
def clampLegacyUnsafeClaim : Prop :=
  ∃ orig pos len : Int64,
    Tartan.CRuby.Length.clampLegacy orig pos len > orig - pos

/-- An in-range index has an element. -/
def arefSomeOfLtClaim : Prop :=
  ∀ (b : Tartan.CRuby.Buffer), Tartan.CRuby.BufferInvariant b →
    ∀ {i : Nat}, i < b.length → (Tartan.CRuby.Bounds.aref? b i).isSome

/-- A returned element always came from an in-range index. -/
def arefSomeLengthClaim : Prop :=
  ∀ (b : Tartan.CRuby.Buffer), Tartan.CRuby.BufferInvariant b →
    ∀ {i : Nat} {v : Tartan.CRuby.VALUE},
      Tartan.CRuby.Bounds.aref? b i = some v → i < b.length

/-- Two fixnum operands either return a fixnum refining `Int` or promote to a bignum. -/
def intAddContractClaim : Prop :=
  ∀ (a b : Tartan.CRuby.VALUE),
    a.valueType = Tartan.CRuby.RubyType.fixnum →
    b.valueType = Tartan.CRuby.RubyType.fixnum →
    (∃ v, Tartan.CRuby.Primitives.intAdd a b = Tartan.CRuby.Primitives.Outcome.value v ∧
      v.valueType = Tartan.CRuby.RubyType.fixnum ∧ Tartan.Refines v.toLowTy Tartan.Ty.intTy) ∨
      Tartan.CRuby.Primitives.intAdd a b = Tartan.CRuby.Primitives.Outcome.bignum

/-- Comparing two fixnums returns a boolean refining `Bool`, faithfully ordered. -/
def intLtContractClaim : Prop :=
  ∀ (a b : Tartan.CRuby.VALUE),
    a.valueType = Tartan.CRuby.RubyType.fixnum →
    b.valueType = Tartan.CRuby.RubyType.fixnum →
    ∃ n m, a = Tartan.CRuby.VALUE.fixnum n ∧ b = Tartan.CRuby.VALUE.fixnum m ∧
      (Tartan.CRuby.Primitives.intLt a b =
          Tartan.CRuby.Primitives.Outcome.value Tartan.CRuby.VALUE.qTrue ↔ n < m) ∧
      (Tartan.CRuby.Primitives.intLt a b =
          Tartan.CRuby.Primitives.Outcome.value Tartan.CRuby.VALUE.qFalse ↔ ¬ n < m) ∧
      ∃ v, Tartan.CRuby.Primitives.intLt a b =
          Tartan.CRuby.Primitives.Outcome.value v ∧ Tartan.Refines v.toLowTy Tartan.Ty.boolTy

/-- A string's size is its byte length as a fixnum refining `Int`. -/
def stringSizeContractClaim : Prop :=
  ∀ (v : Tartan.CRuby.VALUE), v.valueType = Tartan.CRuby.RubyType.string →
    ∃ s : Tartan.CRuby.RString, v = Tartan.CRuby.VALUE.heap (Tartan.CRuby.HeapObject.string s) ∧
      Tartan.CRuby.Primitives.stringSize v =
        Tartan.CRuby.Primitives.Outcome.value
          (Tartan.CRuby.VALUE.fixnum (Int.ofNat s.length)) ∧
      ∃ r, Tartan.CRuby.Primitives.stringSize v =
          Tartan.CRuby.Primitives.Outcome.value r ∧
        r.valueType = Tartan.CRuby.RubyType.fixnum ∧ Tartan.Refines r.toLowTy Tartan.Ty.intTy

/-- The documented overflow outcome: the largest fixnum plus one promotes to a bignum. -/
def intAddOverflowWitnessClaim : Prop :=
  Tartan.CRuby.Primitives.intAdd
    (Tartan.CRuby.VALUE.fixnum Tartan.CRuby.Primitives.fixnumMax)
    (Tartan.CRuby.VALUE.fixnum 1) = Tartan.CRuby.Primitives.Outcome.bignum

/-- The fixnum immediate range has the expected endpoints and excludes one past them. -/
def fixnumRangeBoundsClaim : Prop :=
  Tartan.CRuby.Primitives.inFixnumRange Tartan.CRuby.Primitives.fixnumMin = true ∧
    Tartan.CRuby.Primitives.inFixnumRange Tartan.CRuby.Primitives.fixnumMax = true ∧
    Tartan.CRuby.Primitives.inFixnumRange (Tartan.CRuby.Primitives.fixnumMax + 1) = false ∧
    Tartan.CRuby.Primitives.inFixnumRange (Tartan.CRuby.Primitives.fixnumMin - 1) = false ∧
    Tartan.CRuby.Primitives.inFixnumRange 0 = true

/-- `Integer#+` returns a well-formed fixnum, a bignum or a raise. -/
def intAddWellFormedClaim : Prop :=
  ∀ (a b : Tartan.CRuby.VALUE),
    (∃ v, Tartan.CRuby.Primitives.intAdd a b =
        Tartan.CRuby.Primitives.Outcome.value v ∧
      Tartan.CRuby.Primitives.WellFormed v) ∨
      Tartan.CRuby.Primitives.intAdd a b = Tartan.CRuby.Primitives.Outcome.bignum ∨
      ∃ kind, Tartan.CRuby.Primitives.intAdd a b =
        Tartan.CRuby.Primitives.Outcome.raise kind

/-- `String#size` of a well-formed string returns a well-formed fixnum. -/
def stringSizeWellFormedClaim : Prop :=
  ∀ (v : Tartan.CRuby.VALUE),
    Tartan.CRuby.Primitives.WellFormed v →
    v.valueType = Tartan.CRuby.RubyType.string →
    ∃ r, Tartan.CRuby.Primitives.stringSize v =
        Tartan.CRuby.Primitives.Outcome.value r ∧
      Tartan.CRuby.Primitives.WellFormed r

/-- The fixed clamp is safe at 32-bit `rb_len_t` width. -/
def clamp32BoundClaim : Prop :=
  ∀ (orig pos len : Int32), Tartan.CRuby.Length.clamp32 orig pos len ≤ orig - pos

/-- The pre-fix check wraps at 32-bit `rb_len_t` width. -/
def clampLegacy32UnsafeClaim : Prop :=
  ∃ orig pos len : Int32,
    Tartan.CRuby.Length.clampLegacy32 orig pos len > orig - pos

/-- Acquiring the lock keeps the lock invariant. -/
def mutexAcquirePreservesInvariantClaim : Prop :=
  ∀ {pid : Nat} {m m' : Tartan.Concurrency.Machine},
    Tartan.Concurrency.acquire pid m = some m' → Tartan.Concurrency.Invariant m'

/-- A held lock rejects a second acquire. -/
def mutexAcquireRejectsSecondOwnerClaim : Prop :=
  ∀ {p q : Nat} {m m' : Tartan.Concurrency.Machine},
    Tartan.Concurrency.acquire p m = some m' → Tartan.Concurrency.acquire q m' = none

/-- A synchronize block keeps the lock invariant. -/
def mutexSynchronizePreservesInvariantClaim : Prop :=
  ∀ {pid n : Nat} {m m' : Tartan.Concurrency.Machine},
    Tartan.Concurrency.synchronize pid n m = some m' → Tartan.Concurrency.Invariant m'

/-- A synchronize block increments the counter once and releases the lock. -/
def mutexSynchronizeIncrementsClaim : Prop :=
  ∀ {pid n : Nat} {m m' : Tartan.Concurrency.Machine},
    Tartan.Concurrency.synchronize pid n m = some m' →
      m'.counter = m.counter + n ∧ m'.lock = Tartan.Concurrency.Lock.free ∧ m'.owner = none

/-! ## The claims hold, by the theorems themselves -/

theorem evalMPreservesTypeClaim_holds : evalMPreservesTypeClaim :=
  Tartan.evalM_preserves_type

theorem evalMPreservesTypeIrClaim_holds : evalMPreservesTypeIrClaim :=
  Tartan.IR.evalM_preserves_type_ir

theorem lowerSpecClaim_holds : lowerSpecClaim :=
  Tartan.IR.lower_spec

theorem compilesPureClaim_holds : compilesPureClaim :=
  Tartan.IR.compiles_pure

theorem compilesTypedClaim_holds : compilesTypedClaim :=
  Tartan.IR.compiles_typed

theorem stepSoundClaim_holds : stepSoundClaim :=
  Tartan.ZJIT.step_sound

theorem programSoundClaim_holds : programSoundClaim :=
  Tartan.ZJIT.program_sound

theorem guardPreservesClaim_holds : guardPreservesClaim :=
  Tartan.YJIT.guard_preserves

theorem guardPassOfCompatibleClaim_holds : guardPassOfCompatibleClaim :=
  Tartan.YJIT.guard_pass_of_compatible

theorem guardSideExitOfIncompatibleClaim_holds : guardSideExitOfIncompatibleClaim :=
  Tartan.YJIT.guard_side_exit_of_incompatible

theorem stepPreservesClaim_holds : stepPreservesClaim :=
  Tartan.YJIT.step_preserves

theorem invalidateVersionClaim_holds : invalidateVersionClaim :=
  Tartan.YJIT.invalidate_version

theorem truthyFilterSubtypeClaim_holds : truthyFilterSubtypeClaim :=
  Tartan.TruthyNarrow.truthy_filter_subtype

theorem meaningSoundClaim_holds : meaningSoundClaim :=
  Tartan.Decl.meaning_sound

theorem checkNoneIffClaim_holds : checkNoneIffClaim :=
  Tartan.Decl.check_none_iff

theorem checkSomeNotMeaningClaim_holds : checkSomeNotMeaningClaim :=
  Tartan.Decl.check_some_not_meaning

theorem checkTypeSomeClaim_holds : checkTypeSomeClaim :=
  Tartan.CRuby.VALUE.checkType_some

theorem freezePreservesInvariantClaim_holds : freezePreservesInvariantClaim :=
  Tartan.CRuby.Heap.freeze_preserves_invariant

theorem liveSubsetPreservesInvariantClaim_holds : liveSubsetPreservesInvariantClaim :=
  Tartan.CRuby.Heap.liveSubset_preserves_invariant

theorem heapRefinesNominalClaim_holds : heapRefinesNominalClaim :=
  Tartan.CRuby.heap_refines_nominal

theorem clampBoundClaim_holds : clampBoundClaim :=
  Tartan.CRuby.Length.clamp_bound

theorem clampNonnegClaim_holds : clampNonnegClaim :=
  Tartan.CRuby.Length.clamp_nonneg

theorem clampLegacyUnsafeClaim_holds : clampLegacyUnsafeClaim :=
  Tartan.CRuby.Length.clampLegacy_unsafe

theorem arefSomeOfLtClaim_holds : arefSomeOfLtClaim :=
  Tartan.CRuby.Bounds.aref?_some_of_lt

theorem arefSomeLengthClaim_holds : arefSomeLengthClaim :=
  Tartan.CRuby.Bounds.aref?_some_length

theorem intAddContractClaim_holds : intAddContractClaim :=
  Tartan.CRuby.Primitives.int_add_contract

theorem intLtContractClaim_holds : intLtContractClaim :=
  Tartan.CRuby.Primitives.int_lt_contract

theorem stringSizeContractClaim_holds : stringSizeContractClaim :=
  Tartan.CRuby.Primitives.string_size_contract

theorem intAddOverflowWitnessClaim_holds : intAddOverflowWitnessClaim :=
  Tartan.CRuby.Primitives.int_add_overflow_witness

theorem fixnumRangeBoundsClaim_holds : fixnumRangeBoundsClaim :=
  Tartan.CRuby.Primitives.fixnum_range_bounds

theorem intAddWellFormedClaim_holds : intAddWellFormedClaim :=
  Tartan.CRuby.Primitives.int_add_wellFormed

theorem stringSizeWellFormedClaim_holds : stringSizeWellFormedClaim :=
  Tartan.CRuby.Primitives.string_size_wellFormed

theorem clamp32BoundClaim_holds : clamp32BoundClaim :=
  Tartan.CRuby.Length.clamp32_bound

theorem clampLegacy32UnsafeClaim_holds : clampLegacy32UnsafeClaim :=
  Tartan.CRuby.Length.clampLegacy32_unsafe

theorem mutexAcquirePreservesInvariantClaim_holds :
    mutexAcquirePreservesInvariantClaim :=
  @Tartan.Concurrency.acquire_preserves_invariant

theorem mutexAcquireRejectsSecondOwnerClaim_holds :
    mutexAcquireRejectsSecondOwnerClaim :=
  @Tartan.Concurrency.acquire_rejects_second_owner

theorem mutexSynchronizePreservesInvariantClaim_holds :
    mutexSynchronizePreservesInvariantClaim :=
  @Tartan.Concurrency.synchronize_preserves_invariant

theorem mutexSynchronizeIncrementsClaim_holds :
    mutexSynchronizeIncrementsClaim :=
  @Tartan.Concurrency.synchronize_increments

/-- Collect the axiom closure of each audited theorem and reject anything outside
the three standard Lean axioms.  `sorryAx` and custom axioms fail here. -/
elab "#audit_axioms" names:ident* : command => do
  let allowed : NameSet :=
    {``propext, ``Classical.choice, ``Quot.sound}
  for name in names do
    let constName ← liftCoreM <| realizeGlobalConstNoOverloadWithInfo name
    let axioms ← collectAxioms constName
    for ax in axioms do
      unless allowed.contains ax do
        throwError "unexpected axiom {ax} in {constName}"
    logInfo m!"{constName}: {axioms.toList}"

#audit_axioms
  Tartan.evalM_preserves_type
  Tartan.IR.evalM_preserves_type_ir
  Tartan.IR.lower_spec
  Tartan.IR.compiles_pure
  Tartan.IR.compiles_typed
  Tartan.ZJIT.step_sound
  Tartan.ZJIT.program_sound
  Tartan.YJIT.guard_preserves
  Tartan.YJIT.guard_pass_of_compatible
  Tartan.YJIT.guard_side_exit_of_incompatible
  Tartan.YJIT.step_preserves
  Tartan.YJIT.invalidate_version
  Tartan.Decl.meaning_sound
  Tartan.Decl.check_none_iff
  Tartan.Decl.check_some_not_meaning
  Tartan.CRuby.VALUE.checkType_some
  Tartan.CRuby.Heap.freeze_preserves_invariant
  Tartan.CRuby.Heap.liveSubset_preserves_invariant
  Tartan.CRuby.heap_refines_nominal
  Tartan.CRuby.Length.clamp_bound
  Tartan.CRuby.Length.clamp_nonneg
  Tartan.CRuby.Length.clampLegacy_unsafe
  Tartan.CRuby.Bounds.aref?_some_of_lt
  Tartan.CRuby.Bounds.aref?_some_length
  Tartan.CRuby.Primitives.int_add_contract
  Tartan.CRuby.Primitives.int_lt_contract
  Tartan.CRuby.Primitives.string_size_contract
  Tartan.CRuby.Primitives.int_add_overflow_witness
  Tartan.CRuby.Primitives.fixnum_range_bounds
  Tartan.CRuby.Primitives.int_add_wellFormed
  Tartan.CRuby.Primitives.string_size_wellFormed
  Tartan.CRuby.Length.clamp32_bound
  Tartan.CRuby.Length.clampLegacy32_unsafe

  Tartan.Concurrency.acquire_preserves_invariant
  Tartan.Concurrency.acquire_rejects_second_owner
  Tartan.Concurrency.synchronize_preserves_invariant
  Tartan.Concurrency.synchronize_increments

end Tartan.Tests.Claims
