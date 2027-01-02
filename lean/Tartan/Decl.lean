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
with type arguments, unions, tuples and procedure types. Intersections and records are
outside the language and are diagnosed by the converter instead. -/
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
  /-- A procedure type, for example `Proc(Integer, String)`. -/
  | proc (params : List DeclTy) (ret : DeclTy)
  deriving BEq, Repr, Inhabited

/-- Only a non-union declaration uses the target-shape rules of `Below`; a union
declaration is below a type exactly when each of its members is. -/
def NotUnion : DeclTy → Prop
  | .union _ => False
  | _ => True

mutual
/-- A kernel type is accepted by a declaration type. Nested type arguments and tuple
elements are related pointwise by `MeaningList`; a procedure accepts a procedure whose
parameters are above the declared parameters (contravariant, declared parameters below the
accepted procedure's parameters) and whose result the declared result accepts. -/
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
  /-- A procedure accepts a procedure whose parameters are above the declared parameters
  (contravariant, declared parameters below the accepted procedure's parameters) and whose
  result the declared result accepts. -/
  | proc {params : List DeclTy} {ret : DeclTy} {params' : List Ty} {ret' : Ty} :
      BelowList params params' → Meaning ret ret' →
        Meaning (.proc params ret) (.proc params' ret')

/-- Pointwise acceptance for type arguments and tuple elements. -/
inductive MeaningList : List DeclTy → List Ty → Prop where
  | nil : MeaningList [] []
  | cons {head : DeclTy} {t : Ty} {tail : List DeclTy} {ts : List Ty} :
      Meaning head t → MeaningList tail ts → MeaningList (head :: tail) (t :: ts)

/-- A declaration type is below a kernel type: its translation is a subtype of the kernel
type. Procedure parameters use `MeaningList` in the contravariant direction. -/
inductive Below : DeclTy → Ty → Prop where
  | bot {t : Ty} : Below .bot t
  | union {members : List DeclTy} {t : Ty} :
      BelowAll members t → Below (.union members) t
  | topR {d : DeclTy} : NotUnion d → Below d .top
  | unionR {d : DeclTy} {members : List Ty} :
      NotUnion d → BelowAny d members → Below d (.union members)
  | interR {d : DeclTy} {members : List Ty} :
      NotUnion d → BelowEvery d members → Below d (.inter members)
  | nilTy : Below .nilTy .nilTy
  | boolTy : Below .boolTy .boolTy
  | intTy : Below .intTy .intTy
  | floatTy : Below .floatTy .floatTy
  | stringTy : Below .stringTy .stringTy
  | symbolTy : Below .symbolTy .symbolTy
  | nominal {name : String} {args : List DeclTy} {args' : List Ty} :
      BelowList args args' → Below (.nominal name args) (.nominal name args')
  | tuple {elems : List DeclTy} {elems' : List Ty} :
      BelowList elems elems' → Below (.tuple elems) (.tuple elems')
  | proc {params : List DeclTy} {ret : DeclTy} {params' : List Ty} {ret' : Ty} :
      MeaningList params params' → Below ret ret' →
        Below (.proc params ret) (.proc params' ret')

/-- Pointwise `Below` for argument and element lists. -/
inductive BelowList : List DeclTy → List Ty → Prop where
  | nil : BelowList [] []
  | cons {head : DeclTy} {t : Ty} {tail : List DeclTy} {ts : List Ty} :
      Below head t → BelowList tail ts → BelowList (head :: tail) (t :: ts)

/-- Every member of a declaration union is below one kernel type. -/
inductive BelowAll : List DeclTy → Ty → Prop where
  | nil {t : Ty} : BelowAll [] t
  | cons {head : DeclTy} {rest : List DeclTy} {t : Ty} :
      Below head t → BelowAll rest t → BelowAll (head :: rest) t

/-- One member of a kernel union is above a declaration type. -/
inductive BelowAny : DeclTy → List Ty → Prop where
  | here {d : DeclTy} {member : Ty} {rest : List Ty} :
      Below d member → BelowAny d (member :: rest)
  | there {d : DeclTy} {member : Ty} {rest : List Ty} :
      BelowAny d rest → BelowAny d (member :: rest)

/-- Every member of a kernel intersection is above a declaration type. -/
inductive BelowEvery : DeclTy → List Ty → Prop where
  | nil {d : DeclTy} : BelowEvery d []
  | cons {d : DeclTy} {member : Ty} {rest : List Ty} :
      Below d member → BelowEvery d rest → BelowEvery d (member :: rest)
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
    | .proc params ret => .proc (toTyList params) (toTy ret)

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
  | proc params ret => simp [membersOf, meaning_union_singleton]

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
  /-- Two procedures had different parameter counts. -/
  | procArity (expected actual : Nat)
  /-- A type argument or tuple element at `index` was rejected. -/
  | element (index : Nat) (reason : RejectReason)
  /-- Every member of a union rejected the type. -/
  | unionAll (reasons : List RejectReason)
  deriving BEq, Repr, Inhabited

mutual
/-- Check a declaration argument list against a kernel type list, carrying the
index of the first rejected element. -/
def checkListFrom (index : Nat) (ds : List DeclTy) (ts : List Ty) : Option RejectReason :=
  match ds, ts with
  | [], [] => none
  | [], _ :: _ => some (.element index (.mismatch .top .top))
  | _ :: _, [] => some (.element index (.mismatch .bot .bot))
  | d :: ds, t :: ts =>
      match check d t with
      | some reason => some (.element index reason)
      | none => checkListFrom (index + 1) ds ts
termination_by sizeOf ds + sizeOf ts

/-- Check every union member, collecting the reasons when all of them reject. -/
def checkUnion (members : List DeclTy) (t : Ty) : Option (List RejectReason) :=
  match members with
  | [] => some []
  | member :: rest =>
      match check member t with
      | none => none
      | some reason =>
          match checkUnion rest t with
          | none => none
          | some reasons => some (reason :: reasons)
termination_by sizeOf members + sizeOf t

/-- Check a declaration argument list against a kernel type list using `checkBelow`,
carrying the index of the first rejected element. -/
def checkBelowListFrom (index : Nat) (ds : List DeclTy) (ts : List Ty) : Option RejectReason :=
  match ds, ts with
  | [], [] => none
  | [], _ :: _ => some (.element index (.mismatch .top .top))
  | _ :: _, [] => some (.element index (.mismatch .bot .bot))
  | d :: ds, t :: ts =>
      match checkBelow d t with
      | some reason => some (.element index reason)
      | none => checkBelowListFrom (index + 1) ds ts
termination_by sizeOf ds + sizeOf ts

/-- Check that every member of a declaration union is below one kernel type. -/
def checkBelowAll (index : Nat) (ds : List DeclTy) (t : Ty) : Option RejectReason :=
  match ds with
  | [] => none
  | member :: rest =>
      match checkBelow member t with
      | some reason => some (.element index reason)
      | none => checkBelowAll (index + 1) rest t
termination_by sizeOf ds + sizeOf t

/-- Check whether one member of a kernel union is above a declaration type. -/
def checkBelowAny (d : DeclTy) (ts : List Ty) : Option (List RejectReason) :=
  match ts with
  | [] => some []
  | member :: rest =>
      match checkBelow d member with
      | none => none
      | some reason =>
          match checkBelowAny d rest with
          | none => none
          | some reasons => some (reason :: reasons)
termination_by sizeOf d + sizeOf ts

/-- Check that every member of a kernel intersection is above a declaration type. -/
def checkBelowEvery (d : DeclTy) (ts : List Ty) : Option RejectReason :=
  match ts with
  | [] => none
  | member :: rest =>
      match checkBelow d member with
      | some reason => some reason
      | none => checkBelowEvery d rest
termination_by sizeOf d + sizeOf ts

/-- Decide whether a declaration type is below a kernel type. `none` means the
translation of the declaration is a subtype of the kernel type. -/
def checkBelow (d : DeclTy) (t : Ty) : Option RejectReason :=
  match d, t with
  | .bot, _ => none
  | .union members, t => checkBelowAll 0 members t
  | _, .top => none
  | d, .union members =>
      match checkBelowAny d members with
      | none => none
      | some reasons => some (.unionAll reasons)
  | d, .inter members => checkBelowEvery d members
  | .selfTy, t => some (.mismatch .selfTy t)
  | .top, t => some (.mismatch .top t)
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
          checkBelowListFrom 0 args args'
        else
          some (.nominalArity args.length args'.length)
      else
        some (.nominalName name name')
  | .nominal name args, t => some (.mismatch (.nominal name args) t)
  | .tuple elems, .tuple elems' =>
      if elems.length = elems'.length then
        checkBelowListFrom 0 elems elems'
      else
        some (.tupleArity elems.length elems'.length)
  | .tuple elems, t => some (.mismatch (.tuple elems) t)
  | .proc params ret, .proc params' ret' =>
      if params.length = params'.length then
        match checkListFrom 0 params params' with
        | some reason => some reason
        | none => checkBelow ret ret'
      else
        some (.procArity params.length params'.length)
  | .proc params ret, t => some (.mismatch (.proc params ret) t)
termination_by sizeOf d + sizeOf t

/-- Decide a declaration type against a kernel type. `none` means accepted; `some r`
is a concrete rejection reason. -/
def check (d : DeclTy) (t : Ty) : Option RejectReason :=
  match d, t with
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
  | .proc params ret, .proc params' ret' =>
      if params.length = params'.length then
        match checkBelowListFrom 0 params params' with
        | some reason => some reason
        | none => check ret ret'
      else
        some (.procArity params.length params'.length)
  | .proc params ret, t => some (.mismatch (.proc params ret) t)
termination_by sizeOf d + sizeOf t
end

/-- `MeaningList` preserves the length of the type list. -/
private theorem meaningList_length : ∀ {ds : List DeclTy} {ts : List Ty},
    MeaningList ds ts → ds.length = ts.length
  | [], [], .nil => rfl
  | _ :: _, _ :: _, .cons _ hrest => by
      simp [meaningList_length hrest]

/-- `BelowList` preserves the length of the type list. -/
private theorem belowList_length : ∀ {ds : List DeclTy} {ts : List Ty},
    BelowList ds ts → ds.length = ts.length
  | [], [], .nil => rfl
  | _ :: _, _ :: _, .cons _ hrest => by
      simp [belowList_length hrest]

/-- A union declaration is below a kernel type exactly when each member is. -/
private theorem below_union_iff {members : List DeclTy} {t : Ty} :
    Below (.union members) t ↔ BelowAll members t := by
  constructor
  · intro h
    cases h with
    | union hall => exact hall
    | topR hnu => exact False.elim hnu
    | unionR hnu _ => exact False.elim hnu
    | interR hnu _ => exact False.elim hnu
  · intro hall; exact Below.union hall

mutual
/-- `checkListFrom` returns `none` exactly when the declaration arguments accept the
kernel types pointwise. -/
theorem checkListFrom_none_iff (index : Nat) (ds : List DeclTy) (ts : List Ty)
    (h : ds.length = ts.length) :
    checkListFrom index ds ts = none ↔ MeaningList ds ts :=
  match ds, ts, h with
  | [], [], _ => by
      constructor
      · intro _; exact MeaningList.nil
      · intro _; simp [checkListFrom]
  | [], _ :: _, h => by simp at h
  | _ :: _, [], h => by simp at h
  | d :: ds, t :: ts, h => by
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

termination_by sizeOf ds + sizeOf ts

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

/-- `checkBelowListFrom` returns `none` exactly when the declaration arguments are
below the kernel types pointwise. -/
theorem checkBelowListFrom_none_iff (index : Nat) (ds : List DeclTy) (ts : List Ty)
    (h : ds.length = ts.length) :
    checkBelowListFrom index ds ts = none ↔ BelowList ds ts :=
  match ds, ts, h with
  | [], [], _ => by
      constructor
      · intro _; exact BelowList.nil
      · intro _; simp [checkBelowListFrom]
  | [], _ :: _, h => by simp at h
  | _ :: _, [], h => by simp at h
  | d :: ds, t :: ts, h => by
      simp only [List.length_cons, Nat.succ.injEq] at h
      cases hc : checkBelow d t with
      | none =>
          have hd : Below d t := (checkBelow_none_iff d t).mp hc
          have htail := checkBelowListFrom_none_iff (index + 1) ds ts h
          have hstep : checkBelowListFrom index (d :: ds) (t :: ts) =
              checkBelowListFrom (index + 1) ds ts := by
            simp [checkBelowListFrom, hc]
          rw [hstep]
          constructor
          · intro hnone; exact BelowList.cons hd (htail.mp hnone)
          · intro hbl; cases hbl with | cons _ hrest => exact htail.mpr hrest
      | some reason =>
          have hd : ¬ Below d t := by
            intro hb
            have hnone : checkBelow d t = none := (checkBelow_none_iff d t).mpr hb
            rw [hc] at hnone
            contradiction
          have hstep : checkBelowListFrom index (d :: ds) (t :: ts) =
              some (.element index reason) := by
            simp [checkBelowListFrom, hc]
          rw [hstep]
          constructor
          · intro hsome; simp at hsome
          · intro hbl; cases hbl with | cons hhead _ => exact (hd hhead).elim

termination_by sizeOf ds + sizeOf ts

/-- `checkBelowAll` returns `none` exactly when every union member is below the type. -/
theorem checkBelowAll_none_iff (index : Nat) (ds : List DeclTy) (t : Ty) :
    checkBelowAll index ds t = none ↔ BelowAll ds t :=
  match ds with
  | [] => by
      constructor
      · intro _; exact BelowAll.nil
      · intro _; simp [checkBelowAll]
  | d :: ds => by
      cases hc : checkBelow d t with
      | none =>
          have hd : Below d t := (checkBelow_none_iff d t).mp hc
          have htail := checkBelowAll_none_iff (index + 1) ds t
          have hstep : checkBelowAll index (d :: ds) t = checkBelowAll (index + 1) ds t := by
            simp [checkBelowAll, hc]
          rw [hstep]
          constructor
          · intro hnone; exact BelowAll.cons hd (htail.mp hnone)
          · intro hall; cases hall with | cons _ hrest => exact htail.mpr hrest
      | some reason =>
          have hd : ¬ Below d t := by
            intro hb
            have hnone : checkBelow d t = none := (checkBelow_none_iff d t).mpr hb
            rw [hc] at hnone
            contradiction
          have hstep : checkBelowAll index (d :: ds) t = some (.element index reason) := by
            simp [checkBelowAll, hc]
          rw [hstep]
          constructor
          · intro hsome; simp at hsome
          · intro hall; cases hall with | cons hhead _ => exact (hd hhead).elim

termination_by sizeOf ds + sizeOf t

/-- `checkBelowAny` returns `none` exactly when one kernel union member is above the type. -/
theorem checkBelowAny_none_iff (d : DeclTy) (ts : List Ty) :
    checkBelowAny d ts = none ↔ BelowAny d ts :=
  match ts with
  | [] => by
      constructor
      · intro h; simp [checkBelowAny] at h
      · intro h; cases h
  | member :: rest => by
      cases h : checkBelow d member with
      | none =>
          have hhere : BelowAny d (member :: rest) :=
            BelowAny.here ((checkBelow_none_iff d member).mp h)
          have hnone : checkBelowAny d (member :: rest) = none := by
            simp [checkBelowAny, h]
          constructor
          · intro _; exact hhere
          · intro _; exact hnone
      | some reason =>
          cases hr : checkBelowAny d rest with
          | none =>
              have hnone : checkBelowAny d (member :: rest) = none := by
                simp [checkBelowAny, h, hr]
              constructor
              · intro _
                have htail : BelowAny d rest := (checkBelowAny_none_iff d rest).mp hr
                exact BelowAny.there htail
              · intro _; exact hnone
          | some reasons =>
              have hsome : checkBelowAny d (member :: rest) = some (reason :: reasons) := by
                simp [checkBelowAny, h, hr]
              constructor
              · intro hnone; rw [hsome] at hnone; contradiction
              · intro hany
                cases hany with
                | here hbelow =>
                    have hnone : checkBelow d member = none :=
                      (checkBelow_none_iff d member).mpr hbelow
                    rw [h] at hnone
                    contradiction
                | there hrest =>
                    have hnone : checkBelowAny d rest = none :=
                      (checkBelowAny_none_iff d rest).mpr hrest
                    rw [hr] at hnone
                    contradiction

termination_by sizeOf d + sizeOf ts

/-- `checkBelowEvery` returns `none` exactly when every intersection member is above the type. -/
theorem checkBelowEvery_none_iff (d : DeclTy) (ts : List Ty) :
    checkBelowEvery d ts = none ↔ BelowEvery d ts :=
  match ts with
  | [] => by
      constructor
      · intro _; exact BelowEvery.nil
      · intro _; simp [checkBelowEvery]
  | member :: rest => by
      cases h : checkBelow d member with
      | none =>
          have hd : Below d member := (checkBelow_none_iff d member).mp h
          have htail := checkBelowEvery_none_iff d rest
          have hstep : checkBelowEvery d (member :: rest) = checkBelowEvery d rest := by
            simp [checkBelowEvery, h]
          rw [hstep]
          constructor
          · intro hnone; exact BelowEvery.cons hd (htail.mp hnone)
          · intro he; cases he with | cons _ hrest => exact htail.mpr hrest
      | some reason =>
          have hd : ¬ Below d member := by
            intro hb
            have hnone : checkBelow d member = none := (checkBelow_none_iff d member).mpr hb
            rw [h] at hnone
            contradiction
          have hstep : checkBelowEvery d (member :: rest) = some reason := by
            simp [checkBelowEvery, h]
          rw [hstep]
          constructor
          · intro hsome; simp at hsome
          · intro he; cases he with | cons hhead _ => exact (hd hhead).elim

termination_by sizeOf d + sizeOf ts

/-- `checkBelow` accepts exactly the kernel types above the declaration translation. -/
theorem checkBelow_none_iff (d : DeclTy) (t : Ty) :
    checkBelow d t = none ↔ Below d t :=
  match d, t with
  | .bot, t => by
      constructor
      · intro _; exact Below.bot
      · intro _; simp [checkBelow]
  | .union members, t => by
      have hcheck : checkBelow (.union members) t = checkBelowAll 0 members t := by
        simp [checkBelow]
      rw [hcheck, checkBelowAll_none_iff]
      exact below_union_iff.symm
  | .top, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .top (.union members) = none) ↔
              (checkBelowAny .top members = none) := by
            cases hany : checkBelowAny .top members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .top (.inter members) = checkBelowEvery .top members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
  | .selfTy, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .selfTy (.union members) = none) ↔
              (checkBelowAny .selfTy members = none) := by
            cases hany : checkBelowAny .selfTy members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .selfTy (.inter members) = checkBelowEvery .selfTy members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
  | .nilTy, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .nilTy (.union members) = none) ↔
              (checkBelowAny .nilTy members = none) := by
            cases hany : checkBelowAny .nilTy members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .nilTy (.inter members) = checkBelowEvery .nilTy members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | nilTy =>
          constructor
          · intro _; exact Below.nilTy
          · intro _; simp [checkBelow]
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .boolTy, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .boolTy (.union members) = none) ↔
              (checkBelowAny .boolTy members = none) := by
            cases hany : checkBelowAny .boolTy members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .boolTy (.inter members) = checkBelowEvery .boolTy members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | boolTy =>
          constructor
          · intro _; exact Below.boolTy
          · intro _; simp [checkBelow]
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .intTy, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .intTy (.union members) = none) ↔
              (checkBelowAny .intTy members = none) := by
            cases hany : checkBelowAny .intTy members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .intTy (.inter members) = checkBelowEvery .intTy members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | intTy =>
          constructor
          · intro _; exact Below.intTy
          · intro _; simp [checkBelow]
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .floatTy, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .floatTy (.union members) = none) ↔
              (checkBelowAny .floatTy members = none) := by
            cases hany : checkBelowAny .floatTy members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .floatTy (.inter members) = checkBelowEvery .floatTy members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | floatTy =>
          constructor
          · intro _; exact Below.floatTy
          · intro _; simp [checkBelow]
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .stringTy, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .stringTy (.union members) = none) ↔
              (checkBelowAny .stringTy members = none) := by
            cases hany : checkBelowAny .stringTy members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .stringTy (.inter members) = checkBelowEvery .stringTy members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | stringTy =>
          constructor
          · intro _; exact Below.stringTy
          · intro _; simp [checkBelow]
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .symbolTy, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow .symbolTy (.union members) = none) ↔
              (checkBelowAny .symbolTy members = none) := by
            cases hany : checkBelowAny .symbolTy members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow .symbolTy (.inter members) = checkBelowEvery .symbolTy members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | symbolTy =>
          constructor
          · intro _; exact Below.symbolTy
          · intro _; simp [checkBelow]
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .nominal name args, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow (.nominal name args) (.union members) = none) ↔
              (checkBelowAny (.nominal name args) members = none) := by
            cases hany : checkBelowAny (.nominal name args) members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow (.nominal name args) (.inter members) = checkBelowEvery (.nominal name args) members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | nominal name' args' =>
          by_cases hname : name = name'
          · subst hname
            by_cases harity : args.length = args'.length
            · have hlist := checkBelowListFrom_none_iff 0 args args' harity
              have hcheck : checkBelow (.nominal name args) (.nominal name args') =
                  checkBelowListFrom 0 args args' := by
                simp [checkBelow, harity]
              rw [hcheck, hlist]
              constructor
              · intro hbl; exact Below.nominal hbl
              · intro hb; cases hb with | nominal hbl => exact hbl
            · have hlen : ¬ BelowList args args' := by
                intro hbl; exact harity (belowList_length hbl)
              have hcheck : checkBelow (.nominal name args) (.nominal name args') =
                  some (.nominalArity args.length args'.length) := by
                simp [checkBelow, harity]
              rw [hcheck]
              constructor
              · intro h; simp at h
              · intro hb
                cases hb with | nominal hbl => exact (hlen hbl).elim
          · have hcheck : checkBelow (.nominal name args) (.nominal name' args') =
                some (.nominalName name name') := by
              simp [checkBelow, hname]
            rw [hcheck]
            constructor
            · intro h; simp at h
            · intro hb
              cases hb with
              | nominal _ => exact (hname rfl).elim
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .tuple elems, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow (.tuple elems) (.union members) = none) ↔
              (checkBelowAny (.tuple elems) members = none) := by
            cases hany : checkBelowAny (.tuple elems) members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow (.tuple elems) (.inter members) = checkBelowEvery (.tuple elems) members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | tuple elems' =>
          by_cases harity : elems.length = elems'.length
          · have hlist := checkBelowListFrom_none_iff 0 elems elems' harity
            have hcheck : checkBelow (.tuple elems) (.tuple elems') =
                checkBelowListFrom 0 elems elems' := by
              simp [checkBelow, harity]
            rw [hcheck, hlist]
            constructor
            · intro hbl; exact Below.tuple hbl
            · intro hb; cases hb with | tuple hbl => exact hbl
          · have hlen : ¬ BelowList elems elems' := by
              intro hbl; exact harity (belowList_length hbl)
            have hcheck : checkBelow (.tuple elems) (.tuple elems') =
                some (.tupleArity elems.length elems'.length) := by
              simp [checkBelow, harity]
            rw [hcheck]
            constructor
            · intro h; simp at h
            · intro hb
              cases hb with | tuple hbl => exact (hlen hbl).elim
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | proc _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

  | .proc params ret, t => by
      cases t with
      | top =>
          constructor
          · intro _; exact Below.topR (by simp [NotUnion])
          · intro _; simp [checkBelow]
      | union members =>
          have hcheck : (checkBelow (.proc params ret) (.union members) = none) ↔
              (checkBelowAny (.proc params ret) members = none) := by
            cases hany : checkBelowAny (.proc params ret) members with
            | none => simp [checkBelow, hany]
            | some reasons => simp [checkBelow, hany]
          rw [hcheck, checkBelowAny_none_iff]
          constructor
          · intro h; exact Below.unionR (by simp [NotUnion]) h
          · intro h; cases h with
            | unionR _ hany => exact hany
      | inter members =>
          have hcheck : checkBelow (.proc params ret) (.inter members) = checkBelowEvery (.proc params ret) members := by
            simp [checkBelow]
          rw [hcheck, checkBelowEvery_none_iff]
          constructor
          · intro h; exact Below.interR (by simp [NotUnion]) h
          · intro h; cases h with
            | interR _ hevery => exact hevery
      | proc params' ret' =>
          by_cases harity : params.length = params'.length
          · have hparams := checkListFrom_none_iff 0 params params' harity
            have hret := checkBelow_none_iff ret ret'
            have hcheck : checkBelow (.proc params ret) (.proc params' ret') =
                (match checkListFrom 0 params params' with
                 | some reason => some reason
                 | none => checkBelow ret ret') := by
              simp [checkBelow, harity]
            rw [hcheck]
            cases hp : checkListFrom 0 params params' with
            | none =>
                have hml : MeaningList params params' := hparams.mp hp
                simp
                constructor
                · intro hnone; exact Below.proc hml (hret.mp hnone)
                · intro hb; cases hb with | proc _ hbelow => exact hret.mpr hbelow
            | some reason =>
                have hnot : ¬ MeaningList params params' := by
                  intro hml
                  have hnone : checkListFrom 0 params params' = none := hparams.mpr hml
                  rw [hp] at hnone
                  contradiction
                simp
                intro hb
                cases hb with | proc hml _ => exact (hnot hml).elim
          · have hlen : ¬ MeaningList params params' := by
              intro hml; exact harity (meaningList_length hml)
            have hcheck : checkBelow (.proc params ret) (.proc params' ret') =
                some (.procArity params.length params'.length) := by
              simp [checkBelow, harity]
            rw [hcheck]
            constructor
            · intro h; simp at h
            · intro hb
              cases hb with | proc hml _ => exact (hlen hml).elim
      | bot =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nilTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | boolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | intTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | floatTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | stringTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | symbolTy =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | nominal _ _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | tuple _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [checkBelow] at h
          · intro h; cases h

termination_by sizeOf d + sizeOf t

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
          · intro _; simp [check]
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
          · intro _; simp [check]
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
          · intro _; simp [check]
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
          · intro _; simp [check]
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
          · intro _; simp [check]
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
          · intro _; simp [check]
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
  | .proc params ret, t => by
      cases t with
      | proc params' ret' =>
          by_cases harity : params.length = params'.length
          · have hparams := checkBelowListFrom_none_iff 0 params params' harity
            have hret := check_none_iff ret ret'
            have hcheck : check (.proc params ret) (.proc params' ret') =
                (match checkBelowListFrom 0 params params' with
                 | some reason => some reason
                 | none => check ret ret') := by
              simp [check, harity]
            rw [hcheck]
            cases hp : checkBelowListFrom 0 params params' with
            | none =>
                have hbl : BelowList params params' := hparams.mp hp
                simp
                constructor
                · intro hnone; exact Meaning.proc hbl (hret.mp hnone)
                · intro hm; cases hm with | proc _ hrm => exact hret.mpr hrm
            | some reason =>
                have hnot : ¬ BelowList params params' := by
                  intro hbl
                  have hnone : checkBelowListFrom 0 params params' = none := hparams.mpr hbl
                  rw [hp] at hnone
                  contradiction
                simp
                intro hm
                cases hm with | proc hbl _ => exact (hnot hbl).elim
          · have hlen : ¬ BelowList params params' := by
              intro hbl; exact harity (belowList_length hbl)
            have hcheck : check (.proc params ret) (.proc params' ret') =
                some (.procArity params.length params'.length) := by
              simp [check, harity]
            rw [hcheck]
            constructor
            · intro h; simp at h
            · intro hm
              cases hm with | proc hbl _ => exact (hlen hbl).elim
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
      | tuple _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
      | record _ =>
          constructor
          · intro h; simp [check] at h
          · intro h; cases h
termination_by sizeOf d + sizeOf t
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

termination_by sizeOf xs + sizeOf ts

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
  | .proc hlist hret =>
    Subtype.proc (belowList_subtypeList hlist) (meaning_sound hret)

termination_by sizeOf d + sizeOf t

/-- Pointwise `Below` implies pointwise subtyping of the translated arguments. -/
theorem belowList_subtypeList {ds : List DeclTy} {ts : List Ty} (h : BelowList ds ts) :
    SubtypeList (toTyList ds) ts :=
  match h with
  | .nil => SubtypeList.nil
  | .cons hhead htail =>
    SubtypeList.cons (below_sound hhead) (belowList_subtypeList htail)

termination_by sizeOf ds + sizeOf ts

/-- A type below a kernel type means its translation is a subtype of that kernel type. -/
theorem below_sound {d : DeclTy} {t : Ty} (h : Below d t) : Subtype (toTy d) t :=
  match h with
  | .bot => Subtype.bot_l t
  | .union hall =>
    Subtype.union_elim (fun member hmem => by
      rw [toTyList_eq_map] at hmem
      rcases List.mem_map.mp hmem with ⟨d, hd, rfl⟩
      exact belowAll_sound hall d hd)
  | .topR _ => Subtype.top_r (toTy d)
  | .unionR _ hany => by
    rcases belowAny_exists hany with ⟨member, hmem, hsub⟩
    exact Subtype.trans hsub (Subtype.union_sup hmem)
  | .interR _ hevery =>
    Subtype.inter_intro (belowEvery_forall hevery)
  | .nilTy => Subtype.nilTy
  | .boolTy => Subtype.boolTy
  | .intTy => Subtype.intTy
  | .floatTy => Subtype.floatTy
  | .stringTy => Subtype.stringTy
  | .symbolTy => Subtype.symbolTy
  | .nominal hlist => Subtype.nominal (belowList_subtypeList hlist)
  | .tuple hlist => Subtype.tuple (belowList_subtypeList hlist)
  | .proc hlist hret =>
    Subtype.proc (meaningList_subtypeList hlist) (below_sound hret)

termination_by sizeOf d + sizeOf t

/-- Every member of a declaration union is below a type. -/
theorem belowAll_sound {ds : List DeclTy} {t : Ty} (h : BelowAll ds t) :
    ∀ d ∈ ds, Subtype (toTy d) t :=
  match h with
  | .nil => by intro d hd; simp at hd
  | .cons hhead hrest => by
      intro d hd
      rcases List.mem_cons.mp hd with rfl | hd'
      · exact below_sound hhead
      · exact belowAll_sound hrest d hd'

termination_by sizeOf ds + sizeOf t
decreasing_by all_goals (simp_all; simp_wf; omega)

/-- One member of a kernel union is above the declaration translation. -/
theorem belowAny_exists {d : DeclTy} {ts : List Ty} (h : BelowAny d ts) :
    ∃ t ∈ ts, Subtype (toTy d) t :=
  match h with
  | .here hbelow => ⟨_, List.mem_cons_self, below_sound hbelow⟩
  | .there hrest => by
      rcases belowAny_exists hrest with ⟨t, ht, hsub⟩
      exact ⟨t, List.mem_cons_of_mem _ ht, hsub⟩

termination_by sizeOf d + sizeOf ts

/-- Every member of a kernel intersection is above the declaration translation. -/
theorem belowEvery_forall {d : DeclTy} {ts : List Ty} (h : BelowEvery d ts) :
    ∀ t ∈ ts, Subtype (toTy d) t :=
  match h with
  | .nil => by intro t ht; simp at ht
  | .cons hhead hrest => by
      intro t ht
      rcases List.mem_cons.mp ht with rfl | ht'
      · exact below_sound hhead
      · exact belowEvery_forall hrest t ht'
termination_by sizeOf d + sizeOf ts
decreasing_by all_goals (simp_all; simp_wf; omega)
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
