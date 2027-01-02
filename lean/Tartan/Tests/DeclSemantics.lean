/-
# Declaration type language examples

Checks the `Tartan.Decl` model on concrete declaration types: union order and nested
unions do not change what a declaration accepts, `meaning_sound` connects acceptance
to `Subtype`, and the negative example shows a conversion that changes the accepted
set.
-/
import Tartan.Decl

namespace Tartan.Tests.DeclSemantics

open Tartan
open Tartan.Decl

/-- `Array(String | nil)` accepts an array of nils. -/
theorem nilable_array_accepts_nil :
    Meaning (.nominal "Array" [.union [.stringTy, .nilTy]]) (.nominal "Array" [.nilTy]) :=
  Meaning.nominal
    (MeaningList.cons
      (Meaning.union (List.mem_cons_of_mem _ List.mem_cons_self) Meaning.nilTy)
      MeaningList.nil)

/-- Acceptance implies subtyping of the translated type. -/
theorem nilable_array_sound :
    Subtype (.nominal "Array" [.nilTy]) (.nominal "Array" [.union [.stringTy, .nilTy]]) :=
  meaning_sound nilable_array_accepts_nil

/-- `String | nil` and `nil | String` accept the same types. -/
theorem union_order_does_not_matter :
    Meaning (.union [.nilTy, .stringTy]) .stringTy ↔ Meaning (.union [.stringTy, .nilTy]) .stringTy :=
  meaning_union_perm (List.Perm.swap .stringTy .nilTy [])

/-- A nested union contributes its members to the flattened union. -/
theorem nested_union_flattens :
    Meaning (.union (flattenMembers [.union [.stringTy, .nilTy], .intTy])) .intTy ↔
      Meaning (.union [.union [.stringTy, .nilTy], .intTy]) .intTy :=
  meaning_flatten [.union [.stringTy, .nilTy], .intTy]

/-- The translation of a tuple keeps its element order. -/
theorem tuple_translation :
    toTy (.tuple [.intTy, .stringTy]) = .tuple [.intTy, .stringTy] := rfl

/-- A value accepted by the union is accepted by the union's translation. -/
theorem string_member_is_accepted :
    Subtype .stringTy (toTy (.union [.intTy, .stringTy])) :=
  meaning_sound (Meaning.union (List.mem_cons_of_mem _ List.mem_cons_self) Meaning.stringTy)

/-- Dropping `nil` from a generic argument rejects a value the original accepted. -/
theorem dropping_nil_changes_the_set :
    ¬ Meaning (.nominal "Array" [.stringTy]) (.nominal "Array" [.nilTy]) :=
  nilable_argument_changes_the_set.2


/-- The executable checker accepts a union member. -/
theorem check_accepts_union_member :
    check (.union [.intTy, .stringTy]) .stringTy = none := by simp [check, checkUnion]

/-- The executable checker returns the concrete mismatch reason. -/
theorem check_rejects_primitive_mismatch :
    check .stringTy .intTy = some (.mismatch .stringTy .intTy) := by simp [check]

/-- A nominal argument mismatch points at the rejected argument index. -/
theorem check_rejects_nominal_argument :
    check (.nominal "Array" [.stringTy]) (.nominal "Array" [.intTy]) =
      some (.element 0 (.mismatch .stringTy .intTy)) := by simp [check, checkListFrom]

/-- Nominal names are compared before arguments. -/
theorem check_rejects_nominal_name :
    check (.nominal "Array" [.stringTy]) (.nominal "Set" [.stringTy]) =
      some (.nominalName "Array" "Set") := by simp [check]

/-- Tuple arity is checked before elements. -/
theorem check_rejects_tuple_arity :
    check (.tuple [.intTy]) (.tuple [.intTy, .stringTy]) =
      some (.tupleArity 1 2) := by simp [check]

/-- A rejection reason proves the type is not accepted. -/
theorem check_rejects_nominal_sound :
    ¬ Meaning (.nominal "Array" [.stringTy]) (.nominal "Array" [.intTy]) :=
  check_some_not_meaning check_rejects_nominal_argument

/-- The proof-carrying decision returns the rejection reason. -/
theorem decide_returns_rejection :
    Tartan.Decl.decide (.stringTy) (.intTy) = .rejected (.mismatch .stringTy .intTy) := by
  have hc : check .stringTy .intTy = some (.mismatch .stringTy .intTy) := by simp [check]
  simp [Tartan.Decl.decide]
  split
  · rename_i h; simp [hc] at h
  · rename_i h
    split
    · rename_i hs; simp [hc] at hs
    · rename_i reason hs
      simp [hc] at hs
      subst hs
      rfl

/-- The proof-carrying decision accepts with a `Meaning` proof. -/
theorem decide_accepts_union :
    ∃ h : Meaning (.union [.intTy, .stringTy]) .stringTy,
      Tartan.Decl.decide (.union [.intTy, .stringTy]) .stringTy = .accepted h := by
  have h : check (.union [.intTy, .stringTy]) .stringTy = none := by simp [check, checkUnion]
  refine ⟨(check_none_iff _ _).mp h, ?_⟩
  simp [Tartan.Decl.decide, h]

/-- A procedure type is accepted when parameters are contravariantly below and the
result is accepted. -/
theorem check_accepts_proc :
    check (.proc [.intTy] .top) (.proc [.top] .intTy) = none := by
  simp [check, checkBelowListFrom, checkBelow]

/-- Procedure parameter mismatches are rejected. -/
theorem check_rejects_proc_parameter :
    check (.proc [.intTy] .top) (.proc [.stringTy] .top) =
      some (.element 0 (.mismatch .intTy .stringTy)) := by
  simp [check, checkBelowListFrom, checkBelow]

/-- Procedure parameter arity is checked before parameters. -/
theorem check_rejects_proc_arity :
    check (.proc [.intTy] .top) (.proc [] .top) = some (.procArity 1 0) := by
  simp [check]

/-- A procedure result is covariant. -/
theorem check_rejects_proc_return :
    check (.proc [] .intTy) (.proc [] .stringTy) = some (.mismatch .intTy .stringTy) := by
  simp [check, checkBelowListFrom]

/-- Acceptance of a procedure implies subtyping of the translated procedure. -/
theorem proc_acceptance_sound :
    Subtype (.proc [.top] .intTy) (toTy (.proc [.intTy] .top)) :=
  meaning_sound ((check_none_iff _ _).mp check_accepts_proc)

end Tartan.Tests.DeclSemantics
