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
    | record : ∀ {fields fields'},
        RecordSubtype fields fields' →
        Subtype (.record fields) (.record fields')
    | trans : ∀ {a b c}, Subtype a b → Subtype b c → Subtype a c

  /-- Pointwise subtyping for type-argument / tuple-element / parameter lists. -/
  inductive SubtypeList : List Ty → List Ty → Prop where
    | nil : SubtypeList [] []
    | cons : ∀ {head head' tail tail'},
        Subtype head head' →
        SubtypeList tail tail' →
        SubtypeList (head :: tail) (head' :: tail')

  /-- Record subtyping: every field of the target record is present in the source record with a
  subtype. This is width (the source may carry extra fields) and depth (field types are covariant) in
  one rule. -/
  inductive RecordSubtype : List (String × Ty) → List (String × Ty) → Prop where
    | nil : ∀ fields, RecordSubtype fields []
    | cons : ∀ {name t t' rest fields},
        (name, t) ∈ fields →
        Subtype t t' →
        RecordSubtype fields rest →
        RecordSubtype fields ((name, t') :: rest)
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
    | .record fields => .record (reflFields fields)

  /-- Pointwise list subtyping is reflexive. -/
  theorem reflList : ∀ xs : List Ty, SubtypeList xs xs
    | [] => .nil
    | x :: xs => .cons (refl x) (reflList xs)

  /-- A record subtype whose fields are all present in the source with reflexive field types. -/
  theorem reflFieldsAux : ∀ {fs gs : List (String × Ty)}, (∀ f ∈ gs, f ∈ fs) →
      RecordSubtype fs gs
    | fs, [], _ => .nil fs
    | fs, (name, t) :: rest, h =>
        .cons (h _ (by simp)) (refl t)
          (reflFieldsAux (fs := fs) (fun f hf => h f (by simp [hf])))

  /-- Record subtyping is reflexive: every field of a record is present in it. -/
  theorem reflFields (fs : List (String × Ty)) : RecordSubtype fs fs :=
    reflFieldsAux (fun _ hf => hf)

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

/-- Subtyping relative to a caller supplied inheritance relation.

The relation is not hardcoded: the rule for nominal types reads whatever `inherits` the caller passes,
so the frontend can supply the class hierarchy it parsed. Everything structural still comes from
`Subtype` through `lift`. -/
inductive SubtypeWith (inherits : String → String → Prop) : Ty → Ty → Prop where
  /-- Every structural subtype is a subtype for any inheritance relation. -/
  | lift : ∀ {a b : Ty}, Subtype a b → SubtypeWith inherits a b
  /-- A declared inheritance edge makes the child's nominal type a subtype of the parent's. -/
  | inherits : ∀ {name name' args}, inherits name name' →
      SubtypeWith inherits (.nominal name args) (.nominal name' args)
  /-- `SubtypeWith` is closed under transitivity. -/
  | trans : ∀ {a b c : Ty}, SubtypeWith inherits a b → SubtypeWith inherits b c →
      SubtypeWith inherits a c

/-- Every structural subtype is a subtype for any inheritance relation. -/
theorem subtypeWith_of_subtype {inherits : String → String → Prop} {a b : Ty}
    (h : Subtype a b) : SubtypeWith inherits a b :=
  .lift h

/-- Subtyping relative to an inheritance relation is reflexive. -/
theorem subtypeWith_refl (inherits : String → String → Prop) (t : Ty) :
    SubtypeWith inherits t t :=
  .lift (subtype_refl t)

/-- Subtyping relative to an inheritance relation is transitive. -/
theorem subtypeWith_trans {inherits : String → String → Prop} {a b c : Ty}
    (h1 : SubtypeWith inherits a b) (h2 : SubtypeWith inherits b c) :
    SubtypeWith inherits a c :=
  .trans h1 h2

end Tartan
