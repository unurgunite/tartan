/-
  TARTAN — YJIT abstract types and guard preservation.

  YJIT has no HIR. Its type assumptions are the `Type` values in `yjit/src/core.rs`,
  guards emitted by `codegen.rs`, and block-version invalidation. This file models a
  small slice of those assumptions and states the preservation result: a passing guard
  narrows a value without losing the source contract it refines, and invalidation drops
  the assumption until a fresh block installs one under a newer block version.

  See `docs/adr/0011-yjit-abstract-types-and-guards.md`.
-/
import Tartan.Types
import Tartan.LowTypes
import Tartan.Refinement

namespace Tartan
namespace YJIT

/-- A subset of YJIT's abstract value types. -/
inductive YType where
  /-- Any `VALUE`, type unknown. -/
  | unknown : YType
  /-- Any immediate value. -/
  | unknownImm : YType
  /-- Any heap object. -/
  | unknownHeap : YType
  /-- The `nil` tag. -/
  | qNil : YType
  /-- The `false` tag. -/
  | qFalse : YType
  /-- The `true` tag. -/
  | qTrue : YType
  /-- An immediate integer. -/
  | fixnum : YType
  /-- An immediate float. -/
  | flonum : YType
  /-- A static symbol. -/
  | immSymbol : YType
  /-- A String, including subclasses. -/
  | tString : YType
  /-- A String of exactly class String. -/
  | cString : YType
  /-- An Array, including subclasses. -/
  | tArray : YType
  /-- An Array of exactly class Array. -/
  | cArray : YType
  /-- A Hash, including subclasses. -/
  | tHash : YType
  /-- A Hash of exactly class Hash. -/
  | cHash : YType
  deriving DecidableEq, Repr

namespace YType

/-- Whether a type is an immediate value. -/
def isImm : YType → Bool
  | .unknownImm | .qNil | .qFalse | .qTrue | .fixnum | .flonum | .immSymbol => true
  | _ => false

/-- Whether a type is a heap object. -/
def isHeap : YType → Bool
  | .unknownHeap | .tString | .cString | .tArray | .cArray | .tHash | .cHash => true
  | _ => false

/-- Compatibility in the direction of `Type::diff(expected, current)`: the learned
    `expected` type is consistent with the type `current` the block already assumes. -/
def compatible (expected current : YType) : Bool :=
  if expected = current then true
  else if current = .unknown then true
  else if expected = .cArray && current = .tArray then true
  else if expected = .cString && current = .tString then true
  else if expected = .cHash && current = .tHash then true
  else if expected.isImm && current = .unknownImm then true
  else if expected.isHeap && current = .unknownHeap then true
  else false

end YType

/-- Map a YJIT abstract type into TARTAN's machine-level algebra. -/
def lowTy : YType → LowTy
  | .unknown | .unknownImm | .unknownHeap => .unknown
  | .qNil => .qNil
  | .qFalse => .qFalse
  | .qTrue => .qTrue
  | .fixnum => .fixnum
  | .flonum => .flonum
  | .immSymbol => .staticSymbol
  | .tString | .cString => .heapBasic "String"
  | .tArray | .cArray => .heapBasic "Array"
  | .tHash | .cHash => .heapBasic "Hash"

/-- A YJIT type refines a source contract when its machine representation does. -/
def RefinesType (y : YType) (t : Ty) : Prop := Refines (lowTy y) t

/-- A compatible guard narrows the machine representation. -/
theorem compatible_low_subtype {expected current : YType}
    (h : YType.compatible expected current = true) :
    LowSubtype (lowTy expected) (lowTy current) := by
  cases expected <;> cases current <;> simp [YType.compatible, lowTy, YType.isImm, YType.isHeap] at h ⊢
  all_goals first
    | exact .unknown _
    | exact .refl _
    | contradiction

/-- A passing guard keeps the source contract the previous type refined. -/
theorem guard_preserves {expected current : YType} {t : Ty}
    (h : YType.compatible expected current = true) (hr : RefinesType current t) :
    RefinesType expected t :=
  refines_low_weaken (compatible_low_subtype h) hr

/-- The result of a guard emitted by a compiled block. -/
inductive GuardOutcome where
  /-- The guard passed and the value is now known at the expected type. -/
  | passed (ty : YType) : GuardOutcome
  /-- The guard failed and control leaves the block through a side exit. -/
  | sideExit : GuardOutcome

/-- Apply a YJIT guard expecting `expected` to a value currently typed `current`. -/
def guard (expected current : YType) : GuardOutcome :=
  if YType.compatible expected current then .passed expected else .sideExit

theorem guard_pass_of_compatible {expected current : YType}
    (h : YType.compatible expected current = true) :
    guard expected current = .passed expected := by
  simp [guard, h]

theorem guard_side_exit_of_incompatible {expected current : YType}
    (h : YType.compatible expected current = false) :
    guard expected current = .sideExit := by
  simp [guard, h]

/-- An assumption recorded by one compiled block version. -/
structure Entry where
  /-- The block version that compiled this assumption. -/
  version : Nat
  /-- The encoded type context the block version was compiled for (`Block::ctx` in
      `yjit/src/core.rs`); distinct contexts get distinct block versions. -/
  ctx : Nat := 0
  /-- The YJIT abstract type the block assumes. -/
  ty : YType
  /-- The source contract the assumed type refines. -/
  contract : Ty

/-- The compiled block versions of one block id and the monotone invalidation epoch.

    YJIT keeps a version list per block id: `find_block_version` matches a version by its
    encoded type context and `limit_block_versions` stops appending once the list reaches
    the version limit. -/
structure State where
  /-- Monotone block version counter, advanced by invalidation. -/
  version : Nat
  /-- Installed block versions, one per compiled type context, oldest first. -/
  versions : List Entry := []

/-- Every installed block version belongs to the current epoch and refines its contract,
    and two versions of one block never share a type context. -/
def Invariant (s : State) : Prop :=
  (∀ e ∈ s.versions, e.version = s.version ∧ RefinesType e.ty e.contract) ∧
  (∀ e₁ ∈ s.versions, ∀ e₂ ∈ s.versions, e₁.ctx = e₂.ctx → e₁ = e₂)

/-- The block version compiled for a type context, if any. -/
def findVersion (s : State) (ctx : Nat) : Option Entry :=
  s.versions.find? (fun e => e.ctx == ctx)

/-- A fresh context still fits in the per-block version list. -/
def withinLimit (s : State) : Bool :=
  decide (s.versions.length < 4)

/-- One step of the modelled YJIT block lifecycle. -/
inductive Step : State → State → Prop where
  /-- A compatible guard narrows the version compiled for its context. -/
  | narrow (s : State) (e : Entry) (hmem : e ∈ s.versions) (expected : YType)
      (hc : YType.compatible expected e.ty = true) :
      Step s { s with versions := s.versions.map (fun v => if v.ctx == e.ctx then { v with ty := expected } else v) }
  /-- An incompatible guard side-exits and leaves every block version untouched. -/
  | sideExit (s : State) (e : Entry) (hmem : e ∈ s.versions) (expected : YType)
      (hc : YType.compatible expected e.ty = false) :
      Step s s
  /-- Invalidation advances the epoch and drops every compiled block version. -/
  | invalidate (s : State) :
      Step s { version := s.version + 1 }
  /-- A new type context installs another version of the same block id. -/
  | install (s : State) (ctx : Nat) (ty : YType) (contract : Ty)
      (hr : RefinesType ty contract)
      (hfresh : ∀ v ∈ s.versions, v.ctx ≠ ctx) (hlimit : withinLimit s = true) :
      Step s { s with versions := s.versions ++ [{ version := s.version, ctx, ty, contract }] }

/-- Every lifecycle step preserves the state invariant. -/
theorem step_preserves {s s' : State} (hinv : Invariant s) (hs : Step s s') :
    Invariant s' := by
  cases hs with
  | narrow e hmem expected hc =>
      obtain ⟨hpoint, hdistinct⟩ := hinv
      constructor
      · intro v hv
        simp only [List.mem_map] at hv
        obtain ⟨w, hw, rfl⟩ := hv
        obtain ⟨hver, hr⟩ := hpoint w hw
        by_cases hcase : w.ctx = e.ctx
        · simp only [hcase, beq_self_eq_true, ↓reduceIte]
          have hweq : w = e := hdistinct w hw e hmem hcase
          subst hweq
          exact ⟨hver, guard_preserves hc hr⟩
        · simp only [beq_eq_false_iff_ne.mpr hcase, Bool.false_eq_true, ↓reduceIte]
          exact ⟨hver, hr⟩
      · intro v₁ hv₁ v₂ hv₂ hctx
        simp only [List.mem_map] at hv₁ hv₂
        obtain ⟨w₁, hw₁, rfl⟩ := hv₁
        obtain ⟨w₂, hw₂, rfl⟩ := hv₂
        have ctx_same : ∀ w : Entry, (if (w.ctx == e.ctx) = true then { w with ty := expected } else w).ctx = w.ctx := by
          intro w
          by_cases h : w.ctx = e.ctx
          · simp [h]
          · simp [h]
        have hw : w₁.ctx = w₂.ctx := by
          rw [← ctx_same w₁, ← ctx_same w₂]
          exact hctx
        have hweq : w₁ = w₂ := hdistinct w₁ hw₁ w₂ hw₂ hw
        subst hweq
        by_cases h : w₁.ctx = e.ctx <;> simp [h]
  | sideExit e hmem expected hc => exact hinv
  | invalidate =>
      constructor
      · intro v hv; simp at hv
      · intro e₁ h₁; simp at h₁
  | install ctx ty contract hr hfresh hlimit =>
      obtain ⟨hpoint, hdistinct⟩ := hinv
      constructor
      · intro v hv
        simp only [List.mem_append, List.mem_singleton] at hv
        cases hv with
        | inl h => exact hpoint v h
        | inr h => subst h; exact ⟨rfl, hr⟩
      · intro e₁ h₁ e₂ h₂ hctx
        simp only [List.mem_append, List.mem_singleton] at h₁ h₂
        cases h₁ with
        | inl h₁' =>
          cases h₂ with
          | inl h₂' => exact hdistinct e₁ h₁' e₂ h₂' hctx
          | inr h₂' =>
            subst h₂'
            exact absurd hctx (hfresh e₁ h₁')
        | inr h₁' =>
          subst h₁'
          cases h₂ with
          | inl h₂' => exact absurd hctx.symm (hfresh e₂ h₂')
          | inr h₂' => subst h₂'; rfl

/-- Invalidation strictly advances the block version. -/
theorem invalidate_version (s : State) :
    ({ version := s.version + 1, versions := [] : State }).version > s.version :=
  Nat.lt_succ_self s.version

end YJIT
end Tartan
