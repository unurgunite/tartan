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
  /-- The YJIT abstract type the block assumes. -/
  ty : YType
  /-- The source contract the assumed type refines. -/
  contract : Ty

/-- The active block version and, when a block is installed, its tracked assumption. -/
structure State where
  /-- Monotone block version counter. -/
  version : Nat
  /-- The active assumption, if a compiled block is installed. -/
  active : Option Entry

/-- Every installed assumption belongs to the current block version and refines its contract. -/
def Invariant (s : State) : Prop :=
  match s.active with
  | none => True
  | some e => e.version = s.version ∧ RefinesType e.ty e.contract

/-- One step of the modelled YJIT block lifecycle. -/
inductive Step : State → State → Prop where
  /-- A compatible guard narrows the active assumption. -/
  | narrow (s : State) (e : Entry) (h : s.active = some e) (expected : YType)
      (hc : YType.compatible expected e.ty = true) :
      Step s { version := s.version, active := some { e with ty := expected } }
  /-- An incompatible guard side-exits and leaves the block assumption untouched. -/
  | sideExit (s : State) (e : Entry) (h : s.active = some e) (expected : YType)
      (hc : YType.compatible expected e.ty = false) :
      Step s s
  /-- Invalidation bumps the block version and discards compiled assumptions. -/
  | invalidate (s : State) :
      Step s { version := s.version + 1, active := none }
  /-- A fresh block installs an assumption that refines its source contract. -/
  | install (s : State) (ty : YType) (contract : Ty) (hr : RefinesType ty contract) :
      Step s { version := s.version, active := some { version := s.version, ty, contract } }

/-- Every lifecycle step preserves the state invariant. -/
theorem step_preserves {s s' : State} (hinv : Invariant s) (hs : Step s s') : Invariant s' := by
  cases hs with
  | narrow e hactive expected hc =>
      simp only [Invariant] at hinv ⊢
      rw [hactive] at hinv
      obtain ⟨hver, hr⟩ := hinv
      exact ⟨hver, guard_preserves hc hr⟩
  | sideExit e hactive expected hc =>
      exact hinv
  | invalidate =>
      simp [Invariant]
  | install ty contract hr =>
      simp [Invariant, hr]

/-- Invalidation strictly advances the block version. -/
theorem invalidate_version (s : State) :
    ({ version := s.version + 1, active := none : State }).version > s.version :=
  Nat.lt_succ_self s.version

end YJIT
end Tartan
