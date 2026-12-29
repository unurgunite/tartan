/-
  TARTAN — Truthy narrowing and union emptiness.

  The Ruby/Crystal translator narrows a local on a truthy test: in the branch
  where the test holds it drops `nil` from a union, and in the other branch it
  keeps only the falsy members (`nil` and `bool`).  This file records the
  shape of that rule in the type algebra: the truthy filter is a subtyping
  justification (`truthy_filter_subtype`), so replacing a union by the filtered
  union is sound by transitivity regardless of the operational semantics of
  the test.  Whether a computation can actually produce a falsy value is the
  translator's rule, not a theorem here.

  No `sorry`, no custom axiom.
-/
import Tartan.Types
import Tartan.Subtyping

namespace Tartan
namespace TruthyNarrow

/-- `nil` is the only member removed by the truthy filter. -/
def isNil : Ty → Bool
  | .nilTy => true
  | _ => false

/-- Only `nil` and `bool` survive the falsy filter. -/
def isFalsy : Ty → Bool
  | .nilTy => true
  | .boolTy => true
  | _ => false

/-- The `truthy` filter drops `nil` from a union; other types are unchanged. -/
def truthyFilter : Ty → Ty
  | .union members => .union (members.filter (fun t => !(TruthyNarrow.isNil t)))
  | t => t

/-- The `falsy` filter keeps only `nil` and `bool` members of a union; a type with no
    falsy member filters to the empty union, the translator's signal to leave the
    local unchanged rather than invent `Bot`. -/
def falsyFilter : Ty → Ty
  | .union members => .union (members.filter (fun t => TruthyNarrow.isFalsy t))
  | .nilTy => .nilTy
  | .boolTy => .boolTy
  | _ => .union ([] : List Ty)

/-- A filtered union is a subtype of the original union: the filter only drops members. -/
theorem truthy_filter_subtype (t : Ty) : Subtype (truthyFilter t) t := by
  cases t with
  | union members =>
      simp [truthyFilter]
      apply Subtype.union_elim
      intro m hm
      apply Subtype.union_sup
      -- `member ∈ members.filter p` implies `member ∈ members`
      exact (List.mem_filter.mp hm).1
  | nilTy => exact Subtype.refl _
  | boolTy => exact Subtype.refl _
  | intTy => exact Subtype.refl _
  | floatTy => exact Subtype.refl _
  | stringTy => exact Subtype.refl _
  | symbolTy => exact Subtype.refl _
  | bot => exact Subtype.refl _
  | top => exact Subtype.refl _
  | nominal name args => exact Subtype.refl _
  | inter members => exact Subtype.refl _
  | tuple elems => exact Subtype.refl _
  | proc params ret => exact Subtype.refl _
  | record fields => exact Subtype.refl _

end TruthyNarrow
end Tartan

namespace Tartan
namespace TruthyNarrow

/-- A concrete check the emitted theorems can rely on: a `String | nil` union filters to `String`. -/
example : truthyFilter (.union [.stringTy, .nilTy]) = .union [.stringTy] := rfl

/-- And the falsy side keeps only `nil` and `bool`. -/
example : falsyFilter (.union [.stringTy, .nilTy, .boolTy]) = .union [.nilTy, .boolTy] := rfl

end TruthyNarrow
end Tartan
