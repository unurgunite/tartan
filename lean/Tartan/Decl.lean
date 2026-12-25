/-
# `Tartan.Decl` — a Lean model for the declaration type language

Declarations arrive as JSON strings whose `type` fields are parsed by a permissive
Crystal parser (`Tartan::Contracts::TypeParser`) and produced from RBS and Sorbet by
a text converter (`Tartan::Contracts::Converter`). Nothing in the kernel says what a
declaration type *means*, so `Array(String | nil)` is only a string that the parser
happens to accept.

This module gives the supported type language a meaning in the kernel type algebra
(`Tartan.Ty`) and proves the properties the declaration layer relies on:

* `Meaning d t` says which kernel types a declaration type accepts.
* `meaning_sound` shows that an accepted type is a subtype of the declaration's
  translation into `Tartan.Ty`, so the declaration layer is connected to `Subtype`.
* `meaning_union_perm` and `meaning_flatten` show that the meaning does not depend on
  union member order or on nested unions, which is exactly what the IR normalizer
  relies on when it flattens, sorts and deduplicates union members.
* `nilable_argument_changes_the_set` is the negative example: widening a generic
  argument to nullable accepts a value the original declaration rejects, so a
  conversion that drops `nil` is not meaning-preserving.

What is *not* modelled: the text itself. `render`/`parse` round-tripping is not
proved here, and the Crystal parser and converter stay in the trusted base. See
`docs/adr/0013-declaration-type-language.md`.
-/
import Tartan.Types
import Tartan.Subtyping

namespace Tartan.Decl

/-- The type language accepted in a declarations document: primitives, nominal types
with type arguments, unions and tuples. Intersections, procedure types and block
types are outside the language and are diagnosed by the converter instead. -/
inductive DeclTy where
  /-- The empty type: no value is accepted. -/
  | bot
  /-- The top type: every value is accepted (`untyped`, `void`). -/
  | top
  | nilTy
  | boolTy
  | intTy
  | floatTy
  | stringTy
  | symbolTy
  /-- `self`, resolved to the owning type by the frontend. -/
  | selfTy
  /-- A nominal type with type arguments, for example `Array(String)`. -/
  | nominal (name : String) (args : List DeclTy)
  /-- A union of member types, for example `String | nil`. -/
  | union (members : List DeclTy)
  /-- A tuple type, for example `(Integer, String)`. -/
  | tuple (elems : List DeclTy)
  deriving BEq, Repr, Inhabited

mutual
/-- A kernel type is accepted by a declaration type. Nested type arguments and tuple
elements are related pointwise by `MeaningList`. -/
inductive Meaning : DeclTy → Ty → Prop where
  /-- `top` accepts every type. -/
  | top {t : Ty} : Meaning .top t
  /-- `bot` accepts no type, so it has no introduction rule. -/
  | nilTy : Meaning .nilTy .nilTy
  | boolTy : Meaning .boolTy .boolTy
  | intTy : Meaning .intTy .intTy
  | floatTy : Meaning .floatTy .floatTy
  | stringTy : Meaning .stringTy .stringTy
  | symbolTy : Meaning .symbolTy .symbolTy
  /-- `self` is resolved by the frontend, so the model accepts any type for it. -/
  | selfTy {t : Ty} : Meaning .selfTy t
  /-- A union accepts a type when one of its members does. -/
  | union {member : DeclTy} {members : List DeclTy} {t : Ty} :
      member ∈ members → Meaning member t → Meaning (.union members) t
  /-- A nominal type accepts a nominal type of the same name whose arguments match. -/
  | nominal {name : String} {args : List DeclTy} {args' : List Ty} :
      MeaningList args args' → Meaning (.nominal name args) (.nominal name args')
  /-- A tuple type accepts a tuple whose elements match pointwise. -/
  | tuple {elems : List DeclTy} {elems' : List Ty} :
      MeaningList elems elems' → Meaning (.tuple elems) (.tuple elems')

/-- Pointwise acceptance for type arguments and tuple elements. -/
inductive MeaningList : List DeclTy → List Ty → Prop where
  | nil : MeaningList [] []
  | cons {head : DeclTy} {t : Ty} {tail : List DeclTy} {ts : List Ty} :
      Meaning head t → MeaningList tail ts → MeaningList (head :: tail) (t :: ts)
end

mutual
  /-- The declaration type as a kernel type. Primitives map to themselves, `self`
  resolves to `top` because the frontend resolves it to the owning type, and unions,
  nominals and tuples keep their shape. -/
  def toTy : DeclTy → Ty
    | .bot => .bot
    | .top => .top
    | .selfTy => .top
    | .nilTy => .nilTy
    | .boolTy => .boolTy
    | .intTy => .intTy
    | .floatTy => .floatTy
    | .stringTy => .stringTy
    | .symbolTy => .symbolTy
    | .nominal name args => .nominal name (toTyList args)
    | .union members => .union (toTyList members)
    | .tuple elems => .tuple (toTyList elems)

  /-- `toTy` over a list of declaration types, in order. -/
  def toTyList : List DeclTy → List Ty
    | [] => []
    | d :: ds => toTy d :: toTyList ds
end

/-! ## Basic lemmas -/

/-- A union accepts a type exactly when one of its members does. -/
theorem meaning_union_iff {members : List DeclTy} {t : Ty} :
    Meaning (.union members) t ↔ ∃ member, member ∈ members ∧ Meaning member t :=
  Iff.intro (fun h => by cases h with | union hmem h => exact ⟨_, hmem, h⟩)
    (fun ⟨_, hmem, h⟩ => Meaning.union hmem h)

/-- A union of two concatenated member lists accepts a type exactly when one of the two
parts does. -/
theorem meaning_union_append {a b : List DeclTy} {t : Ty} :
    Meaning (.union (a ++ b)) t ↔ Meaning (.union a) t ∨ Meaning (.union b) t := by
  rw [meaning_union_iff, meaning_union_iff, meaning_union_iff]
  constructor
  · rintro ⟨m, hmem, h⟩
    rcases List.mem_append.mp hmem with hmem | hmem
    · exact Or.inl ⟨m, hmem, h⟩
    · exact Or.inr ⟨m, hmem, h⟩
  · rintro (⟨m, hmem, h⟩ | ⟨m, hmem, h⟩)
    · exact ⟨m, List.mem_append_left _ hmem, h⟩
    · exact ⟨m, List.mem_append_right _ hmem, h⟩

/-- The meaning of a union does not depend on the order of its members: the IR
normalizer sorts union members, and that must not change what a declaration accepts. -/
theorem meaning_union_perm {a b : List DeclTy} (h : List.Perm a b) {t : Ty} :
    Meaning (.union a) t ↔ Meaning (.union b) t := by
  rw [meaning_union_iff, meaning_union_iff]
  constructor
  · rintro ⟨m, hmem, hm⟩
    exact ⟨m, (List.Perm.mem_iff h).mp hmem, hm⟩
  · rintro ⟨m, hmem, hm⟩
    exact ⟨m, (List.Perm.mem_iff h).mpr hmem, hm⟩

/-- The members a declaration contributes to a flattened union: a nested union
contributes its own members and any other type contributes itself. -/
def membersOf : DeclTy → List DeclTy
  | .union inner => inner
  | other => [other]

/-- Splice the members of nested unions into one list, leaving other members alone. -/
def flattenMembers : List DeclTy → List DeclTy
  | [] => []
  | member :: rest => membersOf member ++ flattenMembers rest

/-- A union with a single member accepts exactly what that member accepts. -/
theorem meaning_union_singleton {m : DeclTy} {t : Ty} :
    Meaning (.union [m]) t ↔ Meaning m t := by
  rw [meaning_union_iff]
  constructor
  · rintro ⟨x, hx, h⟩
    rcases List.mem_singleton.mp hx with rfl
    exact h
  · intro h
    exact ⟨m, List.mem_singleton_self _, h⟩

/-- A union splits into its first member and the rest. -/
theorem meaning_union_cons {m : DeclTy} {rest : List DeclTy} {t : Ty} :
    Meaning (.union (m :: rest)) t ↔ Meaning m t ∨ Meaning (.union rest) t := by
  rw [meaning_union_iff, meaning_union_iff]
  constructor
  · rintro ⟨x, hx, h⟩
    rcases List.mem_cons.mp hx with rfl | hx
    · exact Or.inl h
    · exact Or.inr ⟨x, hx, h⟩
  · rintro (h | ⟨x, hx, h⟩)
    · exact ⟨m, List.mem_cons_self, h⟩
    · exact ⟨x, List.mem_cons_of_mem _ hx, h⟩

/-- The members a declaration contributes carry the same meaning as the declaration. -/
theorem meaning_membersOf {m : DeclTy} {t : Ty} :
    Meaning (.union (membersOf m)) t ↔ Meaning m t := by
  cases m with
  | union inner => simp [membersOf]
  | bot => simp [membersOf, meaning_union_singleton]
  | top => simp [membersOf, meaning_union_singleton]
  | nilTy => simp [membersOf, meaning_union_singleton]
  | boolTy => simp [membersOf, meaning_union_singleton]
  | intTy => simp [membersOf, meaning_union_singleton]
  | floatTy => simp [membersOf, meaning_union_singleton]
  | stringTy => simp [membersOf, meaning_union_singleton]
  | symbolTy => simp [membersOf, meaning_union_singleton]
  | selfTy => simp [membersOf, meaning_union_singleton]
  | nominal name args => simp [membersOf, meaning_union_singleton]
  | tuple elems => simp [membersOf, meaning_union_singleton]

/-- The translated argument list is the pointwise map of the declaration list. -/
theorem toTyList_eq_map : ∀ (ds : List DeclTy), toTyList ds = ds.map toTy
  | [] => rfl
  | d :: ds => by simp [toTyList, toTyList_eq_map ds]

/-- Flattening nested unions does not change what a declaration accepts. The IR
normalizer flattens nested unions, and this is the property that makes that safe for
declaration meaning. -/
theorem meaning_flatten (members : List DeclTy) {t : Ty} :
    Meaning (.union (flattenMembers members)) t ↔ Meaning (.union members) t := by
  induction members generalizing t with
  | nil => exact Iff.rfl
  | cons member rest ih =>
    rw [flattenMembers, meaning_union_append, meaning_membersOf, ih, meaning_union_cons]

/-! ## Executable decision and rejection witnesses -/

/-- Why a concrete kernel type is rejected by a declaration type. Every rejected
branch names the declaration shape and the concrete type or list index that
disagreed, so a caller can report a counterexample instead of a bare `false`. -/
inductive RejectReason where
  /-- `bot` accepts no type. -/
  | bot (actual : Ty)
  /-- A primitive, nominal or tuple shape did not match. -/
  | mismatch (expected : DeclTy) (actual : Ty)
  /-- Two nominal types had different names. -/
  | nominalName (expected actual : String)
  /-- Two nominal types had different argument counts. -/
  | nominalArity (expected actual : Nat)
  /-- Two tuples had different element counts. -/
  | tupleArity (expected actual : Nat)
  /-- A type argument or tuple element at `index` was rejected. -/
  | element (index : Nat) (reason : RejectReason)
  /-- Every member of a union rejected the type. -/
  | unionAll (reasons : List RejectReason)
  deriving BEq, Repr, Inhabited

mutual
/-- Check a declaration argument list against a kernel type list, carrying the
index of the first rejected element. -/
def checkListFrom (index : Nat) : List DeclTy → List Ty → Option RejectReason
  | [], [] => none
  | [], _ :: _ => some (.element index (.mismatch .top .top))
  | _ :: _, [] => some (.element index (.mismatch .bot .bot))
  | d :: ds, t :: ts =>
      match check d t with
      | some reason => some (.element index reason)
      | none => checkListFrom (index + 1) ds ts

/-- Check every union member, collecting the reasons when all of them reject. -/
def checkUnion : List DeclTy → Ty → Option (List RejectReason)
  | [], _ => some []
  | member :: rest, t =>
      match check member t with
      | none => none
      | some reason =>
          match checkUnion rest t with
          | none => none
          | some reasons => some (reason :: reasons)

/-- Decide a declaration type against a kernel type. `none` means accepted; `some r`
is a concrete rejection reason. -/
def check : DeclTy → Ty → Option RejectReason
  | .bot, t => some (.bot t)
  | .top, _ => none
  | .selfTy, _ => none
  | .nilTy, .nilTy => none
  | .nilTy, t => some (.mismatch .nilTy t)
  | .boolTy, .boolTy => none
  | .boolTy, t => some (.mismatch .boolTy t)
  | .intTy, .intTy => none
  | .intTy, t => some (.mismatch .intTy t)
  | .floatTy, .floatTy => none
  | .floatTy, t => some (.mismatch .floatTy t)
  | .stringTy, .stringTy => none
  | .stringTy, t => some (.mismatch .stringTy t)
  | .symbolTy, .symbolTy => none
  | .symbolTy, t => some (.mismatch .symbolTy t)
  | .nominal name args, .nominal name' args' =>
      if name = name' then
        if args.length = args'.length then
          checkListFrom 0 args args'
        else
          some (.nominalArity args.length args'.length)
      else
        some (.nominalName name name')
  | .nominal name args, t => some (.mismatch (.nominal name args) t)
  | .union members, t =>
      match checkUnion members t with
      | none => none
      | some reasons => some (.unionAll reasons)
  | .tuple elems, .tuple elems' =>
      if elems.length = elems'.length then
        checkListFrom 0 elems elems'
      else
        some (.tupleArity elems.length elems'.length)
  | .tuple elems, t => some (.mismatch (.tuple elems) t)
end

/-- `MeaningList` preserves the length of the type list. -/
private theorem meaningList_length : ∀ {ds : List DeclTy} {ts : List Ty},
    MeaningList ds ts → ds.length = ts.length
  | [], [], .nil => rfl
  | _ :: _, _ :: _, .cons _ hrest => by
      simp [meaningList_length hrest]

mutual
/-- `checkListFrom` returns `none` exactly when the declaration arguments accept the
kernel types pointwise. -/
theorem checkListFrom_none_iff (index : Nat) : ∀ (ds : List DeclTy) (ts : List Ty),
    ds.length = ts.length → (checkListFrom index ds ts = none ↔ MeaningList ds ts)
  | [], [] => by
      intro _
      constructor
      · intro _; exact MeaningList.nil
      · intro _; rfl
  | [], _ :: _ => by intro h; simp at h
  | _ :: _, [] => by intro h; simp at h
  | d :: ds, t :: ts => by
      intro h
      simp only [List.length_cons, Nat.succ.injEq] at h
      cases hc : check d t with
      | none =>
          have hd : Meaning d t := (check_none_iff d t).mp hc
          have htail := checkListFrom_none_iff (index + 1) ds ts h
          have hstep : checkListFrom index (d :: ds) (t :: ts) = checkListFrom (index + 1) ds ts := by
            simp [checkListFrom, hc]
          rw [hstep]
          constructor
          · intro hnone
            exact MeaningList.cons hd (htail.mp hnone)
          · intro hml
            cases hml with
            | cons _ hrest => exact htail.mpr hrest
      | some reason =>
          have hd : ¬ Meaning d t := by
            intro hm
            have : check d t = none := (check_none_iff d t).mpr hm
            rw [hc] at this
            contradiction
          have hstep : checkListFrom index (d :: ds) (t :: ts) =
              some (.element index reason) := by
            simp [checkListFrom, hc]
          rw [hstep]
          constructor
          · intro hsome
            simp at hsome
          · intro hml
            cases hml with
            | cons hhead _ => exact (hd hhead).elim

/-- Every union member failing means the union rejects the type. -/
theorem checkUnion_none_iff (members : List DeclTy) (t : Ty) :
    checkUnion members t = none ↔ ∃ member ∈ members, check member t = none := by
  induction members with
  | nil =>
      constructor
      · intro h; simp [checkUnion] at h
      · intro hex
        rcases hex with ⟨m, hm, _⟩
        simp at hm
  | cons member rest ih =>
      cases h : check member t with
      | none =>
          have hnone : checkUnion (member :: rest) t = none := by
            simp [checkUnion, h]
          constructor
          · intro _; exact ⟨member, by simp, h⟩
          · intro _; exact hnone
      | some reason =>
          cases hr : checkUnion rest t with
          | none =>
              have hnone : checkUnion (member :: rest) t = none := by
                simp [checkUnion, h, hr]
              constructor
              · intro _
                rcases ih.mp hr with ⟨m, hm, hmc⟩
                exact ⟨m, List.mem_cons_of_mem _ hm, hmc⟩
              · intro _
                exact hnone
          | some reasons =>
              have hsome : checkUnion (member :: rest) t = some (reason :: reasons) := by
                simp [checkUnion, h, hr]
              constructor
              · intro hnone
                rw [hsome] at hnone
                contradiction
              · intro hex
                rcases hex with ⟨m, hm, hmc⟩
                rcases List.mem_cons.mp hm with rfl | hm'
                · rw [h] at hmc
                  contradiction
                · have hrest : checkUnion rest t = none := ih.mpr ⟨m, hm', hmc⟩
                  rw [hr] at hrest
                  contradiction

/-- The checker accepts exactly the kernel types the declaration means. -/
theorem check_none_iff (d : DeclTy) (t : Ty) : check d t = none ↔ Meaning d t :=
  match d, t with
  | .bot, t => by
      constructor
      · intro h; simp [check] at h
      · intro h; cases h
  | .top, t => by simp [check, Meaning.top]
  | .selfTy, t => by simp [check, Meaning.selfTy]
  | .nilTy, t => by
      cases t with
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro _; exact Meaning.nilTy
          · intro _; rfl
      | boolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nominal _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
  | .boolTy, t => by
      cases t with
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro _; exact Meaning.boolTy
          · intro _; rfl
      | intTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nominal _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
  | .intTy, t => by
      cases t with
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro _; exact Meaning.intTy
          · intro _; rfl
      | floatTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nominal _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
  | .floatTy, t => by
      cases t with
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro _; exact Meaning.floatTy
          · intro _; rfl
      | stringTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nominal _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
  | .stringTy, t => by
      cases t with
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro _; exact Meaning.stringTy
          · intro _; rfl
      | symbolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nominal _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
  | .symbolTy, t => by
      cases t with
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro _; exact Meaning.symbolTy
          · intro _; rfl
      | nominal _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
  | .nominal name args, t => by
      cases t with
      | nominal name' args' =>
          by_cases hname : name = name'
          · subst hname
            by_cases harity : args.length = args'.length
            · have hlist := checkListFrom_none_iff 0 args args' harity
              have hcheck : check (.nominal name args) (.nominal name args') =
                  checkListFrom 0 args args' := by
                simp [check, harity]
              rw [hcheck, hlist]
              constructor
              · intro hml; exact Meaning.nominal hml
              · intro hm; cases hm with | nominal hml => exact hml
            · have hne : args.length ≠ args'.length := harity
              have hlen : ¬ MeaningList args args' := by
                intro hml
                exact hne (meaningList_length hml)
              have hcheck : check (.nominal name args) (.nominal name args') =
                  some (.nominalArity args.length args'.length) := by
                simp [check, harity]
              rw [hcheck]
              constructor
              · intro h; simp at h
              · intro hm
                cases hm with
                | nominal hml => exact (hlen hml).elim
          · have hcheck : check (.nominal name args) (.nominal name' args') =
                some (.nominalName name name') := by
              simp [check, hname]
            rw [hcheck]
            constructor
            · intro h; simp at h
            · intro hm
              cases hm with
              | nominal _ => exact (hname rfl).elim
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
  | .union members, t => by
      have hcheck : (check (.union members) t = none) ↔ (checkUnion members t = none) := by
        cases hx : checkUnion members t with
        | none => simp [check, hx]
        | some reasons => simp [check, hx]
      rw [hcheck, checkUnion_none_iff, meaning_union_iff]
      constructor
      · rintro ⟨m, hm, h⟩
        exact ⟨m, hm, (check_none_iff m t).mp h⟩
      · rintro ⟨m, hm, h⟩
        exact ⟨m, hm, (check_none_iff m t).mpr h⟩
  | .tuple elems, t => by
      cases t with
      | tuple elems' =>
          by_cases harity : elems.length = elems'.length
          · have hlist := checkListFrom_none_iff 0 elems elems' harity
            have hcheck : check (.tuple elems) (.tuple elems') = checkListFrom 0 elems elems' := by
              simp [check, harity]
            rw [hcheck, hlist]
            constructor
            · intro hml; exact Meaning.tuple hml
            · intro hm; cases hm with | tuple hml => exact hml
          · have hlen : ¬ MeaningList elems elems' := by
              intro hml
              exact harity (meaningList_length hml)
            have hcheck : check (.tuple elems) (.tuple elems') =
                some (.tupleArity elems.length elems'.length) := by
              simp [check, harity]
            rw [hcheck]
            constructor
            · intro h; simp at h
            · intro hm
              cases hm with
              | tuple hml => exact (hlen hml).elim
      | bot =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | top =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | union _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | inter _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
end

/-- A proof-carrying decision result: acceptance carries its `Meaning` proof,
rejection carries the concrete reason. -/
inductive CheckResult (d : DeclTy) (t : Ty) where
  | accepted (proof : Meaning d t)
  | rejected (reason : RejectReason)

/-- Run the executable checker and attach the matching proof or witness. -/
def decide (d : DeclTy) (t : Ty) : CheckResult d t :=
  if h : check d t = none then
    .accepted ((check_none_iff d t).mp h)
  else
    match hs : check d t with
    | none => absurd hs h
    | some reason => .rejected reason

/-- A rejection reason is sound: the checker never rejects a type the declaration
accepts. -/
theorem check_some_not_meaning {d : DeclTy} {t : Ty} {reason : RejectReason}
    (h : check d t = some reason) : ¬ Meaning d t := by
  intro hm
  have hn : check d t = none := (check_none_iff d t).mpr hm
  rw [h] at hn
  contradiction

/-! ## Soundness against the kernel subtyping relation -/

mutual
/-- Pointwise acceptance implies pointwise subtyping of the translated arguments. -/
theorem meaningList_subtypeList {xs : List DeclTy} {ts : List Ty} (h : MeaningList xs ts) :
    SubtypeList ts (toTyList xs) :=
  match h with
  | .nil => SubtypeList.nil
  | .cons hhead htail => SubtypeList.cons (meaning_sound hhead) (meaningList_subtypeList htail)

/-- An accepted type is a subtype of the declaration's kernel type, so the declaration
layer is connected to `Subtype` rather than to a parser's opinion. -/
theorem meaning_sound {d : DeclTy} {t : Ty} (h : Meaning d t) : Subtype t (toTy d) :=
  match h with
  | .top => Subtype.top_r t
  | .selfTy => Subtype.top_r t
  | .nilTy => Subtype.nilTy
  | .boolTy => Subtype.boolTy
  | .intTy => Subtype.intTy
  | .floatTy => Subtype.floatTy
  | .stringTy => Subtype.stringTy
  | .symbolTy => Subtype.symbolTy
  | .union hmem h =>
    have hmem' : toTy _ ∈ toTyList _ := by
      rw [toTyList_eq_map]
      exact List.mem_map_of_mem (f := toTy) hmem
    Subtype.trans (meaning_sound h) (Subtype.union_sup hmem')
  | .nominal hlist => Subtype.nominal (meaningList_subtypeList hlist)
  | .tuple hlist => Subtype.tuple (meaningList_subtypeList hlist)
end

/-! ## A conversion that changes the accepted set -/

/-- Dropping `nil` from a generic argument narrows what the declaration accepts:
`Array(String | nil)` accepts an array of nils, while `Array(String)` does not. A
converter that widens `Array(String)` to `Array(String | nil)` is not
meaning-preserving. -/
theorem nilable_argument_changes_the_set :
    Meaning (.nominal "Array" [.union [.stringTy, .nilTy]]) (.nominal "Array" [.nilTy]) ∧
      ¬ Meaning (.nominal "Array" [.stringTy]) (.nominal "Array" [.nilTy]) := by
  constructor
  · exact Meaning.nominal
      (MeaningList.cons
        (Meaning.union (List.mem_cons_of_mem _ List.mem_cons_self) Meaning.nilTy)
        MeaningList.nil)
  · intro h
    cases h with
    | nominal hlist =>
      cases hlist with
      | cons hhead _ => cases hhead

end Tartan.Decl
