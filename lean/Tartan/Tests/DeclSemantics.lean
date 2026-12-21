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

end Tartan.Tests.DeclSemantics
