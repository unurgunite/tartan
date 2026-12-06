/-
  TARTAN — Subtyping.

  A constructive subtyping relation over `Tartan.Ty`, together with the
  reflexivity/bottom/top meta-theorems.  The relation is intentionally
  rule-based: generated verification obligations are discharged by applying
  these constructors, and the kernel remains free of `sorry`/`axiom`.
-/
import Tartan.Types

namespace Tartan

mutual
  /-- Structural subtyping for `Tartan.Ty`.

  * `bot_l` / `top_r` give the lattice bounds.
  * `union_sup` embeds a member into a union.
  * `union_elim` proves a union below a target by proving every member below it.
  * `inter_elim` projects an intersection to a member.
  * `inter_intro` proves a target above an intersection by proving it above
    every member.
  * `tuple` is covariant.
  * `proc` is contravariant in parameters and covariant in the result.
  * `trans` closes the relation under transitivity.  The other rules alone
    are not transitive: `intTy <: inter [intTy] <: union [inter [intTy]]`
    has no direct derivation without this rule. -/
  inductive Subtype : Ty → Ty → Prop where
    | bot_l : ∀ t, Subtype .bot t
    | top_r : ∀ t, Subtype t .top
    | nilTy : Subtype .nilTy .nilTy
    | boolTy : Subtype .boolTy .boolTy
    | intTy : Subtype .intTy .intTy
    | floatTy : Subtype .floatTy .floatTy
    | stringTy : Subtype .stringTy .stringTy
    | symbolTy : Subtype .symbolTy .symbolTy
    | nominal : ∀ {name args args'},
        SubtypeList args args' →
        Subtype (.nominal name args) (.nominal name args')
    | union_sup : ∀ {member members},
        member ∈ members →
        Subtype member (.union members)
    | union_elim : ∀ {members target},
        (∀ member, member ∈ members → Subtype member target) →
        Subtype (.union members) target
    | inter_elim : ∀ {members member},
        member ∈ members →
        Subtype (.inter members) member
    | inter_intro : ∀ {members target},
        (∀ member, member ∈ members → Subtype target member) →
        Subtype target (.inter members)
    | tuple : ∀ {elems elems'},
        SubtypeList elems elems' →
        Subtype (.tuple elems) (.tuple elems')
    | proc : ∀ {params params' ret ret'},
        SubtypeList params' params →
        Subtype ret ret' →
        Subtype (.proc params ret) (.proc params' ret')
    | trans : ∀ {a b c}, Subtype a b → Subtype b c → Subtype a c

  /-- Pointwise subtyping for type-argument / tuple-element / parameter lists. -/
  inductive SubtypeList : List Ty → List Ty → Prop where
    | nil : SubtypeList [] []
    | cons : ∀ {head head' tail tail'},
        Subtype head head' →
        SubtypeList tail tail' →
        SubtypeList (head :: tail) (head' :: tail')
end

namespace Subtype

mutual
  /-- Subtyping is reflexive. -/
  theorem refl : ∀ t : Ty, Subtype t t
    | .bot => .bot_l .bot
    | .top => .top_r .top
    | .nilTy => .nilTy
    | .boolTy => .boolTy
    | .intTy => .intTy
    | .floatTy => .floatTy
    | .stringTy => .stringTy
    | .symbolTy => .symbolTy
    | .nominal _ args => .nominal (reflList args)
    | .union _ => .union_elim (fun _ hm => .union_sup hm)
    | .inter _ => .inter_intro (fun _ hm => .inter_elim hm)
    | .tuple elems => .tuple (reflList elems)
    | .proc params ret => .proc (reflList params) (refl ret)

  /-- Pointwise list subtyping is reflexive. -/
  theorem reflList : ∀ xs : List Ty, SubtypeList xs xs
    | [] => .nil
    | x :: xs => .cons (refl x) (reflList xs)

  /-- Pointwise list subtyping is transitive. -/
  theorem transList {xs ys zs : List Ty} :
      SubtypeList xs ys → SubtypeList ys zs → SubtypeList xs zs
    | .nil, h2 => by cases h2; exact .nil
    | .cons hhead htail, h2 => by
        cases h2 with
        | cons hhead' htail' =>
            exact .cons (.trans hhead hhead') (transList htail htail')
end

end Subtype

/-- Reflexivity of `Subtype`, exposed at the `Tartan` namespace. -/
theorem subtype_refl : ∀ t : Ty, Subtype t t :=
  Subtype.refl

/-- `bot` is below every type. -/
theorem subtype_bot : ∀ t : Ty, Subtype .bot t :=
  fun t => .bot_l t

/-- Every type is below `top`. -/
theorem subtype_top : ∀ t : Ty, Subtype t .top :=
  fun t => .top_r t

/-- Subtyping is transitive. -/
theorem subtype_trans {a b c : Ty} (h1 : Subtype a b) (h2 : Subtype b c) :
    Subtype a c :=
  .trans h1 h2

/-- Pointwise list subtyping is transitive. -/
theorem subtypeList_trans {xs ys zs : List Ty}
    (h1 : SubtypeList xs ys) (h2 : SubtypeList ys zs) : SubtypeList xs zs :=
  Subtype.transList h1 h2

end Tartan
