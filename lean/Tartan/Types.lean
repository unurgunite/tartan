/-
  TARTAN — Type Analysis, Reasoning, Theorems, Annotations, and Normalization.

  `Tartan.Types` defines the canonical type algebra used by the Lean 4
  verification kernel.  Every type constructor mirrors the Crystal-side
  `Tartan::IR::Type` hierarchy; the deterministic `Ty.key` encoding is used
  only to obtain a total order for canonical union/intersection members.
-/
import Init

namespace Tartan

/-- The TARTAN type algebra. -/
inductive Ty where
  /-- Bottom / `NoReturn`. -/
  | bot
  /-- Top / `Object`. -/
  | top
  | nilTy
  | boolTy
  | intTy
  | floatTy
  | stringTy
  | symbolTy
  /-- A nominal type such as `Array(Int32)`. -/
  | nominal (name : String) (args : List Ty)
  /-- A union of member types. -/
  | union (members : List Ty)
  /-- An intersection of member types. -/
  | inter (members : List Ty)
  /-- A fixed-length tuple. -/
  | tuple (elems : List Ty)
  /-- A callable procedure. -/
  | proc (params : List Ty) (ret : Ty)
  /-- A structural record: named fields with their types. -/
  | record (fields : List (String × Ty))
  deriving Repr

namespace Ty

/- Structural equality on types. -/
mutual
  /-- Structural equality on types. -/
  def beq : Ty → Ty → Bool
    | .bot, .bot => true
    | .top, .top => true
    | .nilTy, .nilTy => true
    | .boolTy, .boolTy => true
    | .intTy, .intTy => true
    | .floatTy, .floatTy => true
    | .stringTy, .stringTy => true
    | .symbolTy, .symbolTy => true
    | .nominal name args, .nominal name' args' => name == name' && beqList args args'
    | .union members, .union members' => beqList members members'
    | .inter members, .inter members' => beqList members members'
    | .tuple elems, .tuple elems' => beqList elems elems'
    | .proc params ret, .proc params' ret' => beqList params params' && beq ret ret'
    | .record fields, .record fields' => beqFields fields fields'
    | _, _ => false

  /-- Structural equality on type lists. -/
  def beqList : List Ty → List Ty → Bool
    | [], [] => true
    | a :: as, b :: bs => beq a b && beqList as bs
    | _, _ => false

  /-- Structural equality on record field lists. -/
  def beqFields : List (String × Ty) → List (String × Ty) → Bool
    | [], [] => true
    | (name, t) :: fs, (name', t') :: fs' => name == name' && beq t t' && beqFields fs fs'
    | _, _ => false
end

instance : BEq Ty := ⟨beq⟩

/- Structural equality is reflexive. -/
mutual
  theorem beq_refl : ∀ a : Ty, beq a a = true
    | .bot => rfl
    | .top => rfl
    | .nilTy => rfl
    | .boolTy => rfl
    | .intTy => rfl
    | .floatTy => rfl
    | .stringTy => rfl
    | .symbolTy => rfl
    | .nominal name args => by
        simp [beq, beqList_refl args]
    | .union members => by
        simp [beq, beqList_refl members]
    | .inter members => by
        simp [beq, beqList_refl members]
    | .tuple elems => by
        simp [beq, beqList_refl elems]
    | .proc params ret => by
        simp [beq, beqList_refl params, beq_refl ret]
    | .record fields => by
        simp [beq, beqFields_refl fields]

  theorem beqList_refl : ∀ xs : List Ty, beqList xs xs = true
    | [] => rfl
    | x :: xs => by
        simp [beqList, beq_refl x, beqList_refl xs]

  theorem beqFields_refl : ∀ fs : List (String × Ty), beqFields fs fs = true
    | [] => rfl
    | (name, t) :: fs => by
        simp [beqFields, beq_refl t, beqFields_refl fs]
end

/- Structural equality implies propositional equality. -/
mutual
  theorem eq_of_beq : ∀ {a b : Ty}, beq a b = true → a = b
    | .bot, .bot, _ => rfl
    | .top, .top, _ => rfl
    | .nilTy, .nilTy, _ => rfl
    | .boolTy, .boolTy, _ => rfl
    | .intTy, .intTy, _ => rfl
    | .floatTy, .floatTy, _ => rfl
    | .stringTy, .stringTy, _ => rfl
    | .symbolTy, .symbolTy, _ => rfl
    | .nominal name args, .nominal name' args', h => by
        simp [beq, Bool.and_eq_true] at h
        have hn : name = name' := h.1
        have ha : args = args' := eq_of_beqList h.2
        subst hn
        subst ha
        rfl
    | .union members, .union members', h => by
        simp [beq] at h
        have hm : members = members' := eq_of_beqList h
        subst hm
        rfl
    | .inter members, .inter members', h => by
        simp [beq] at h
        have hm : members = members' := eq_of_beqList h
        subst hm
        rfl
    | .tuple elems, .tuple elems', h => by
        simp [beq] at h
        have he : elems = elems' := eq_of_beqList h
        subst he
        rfl
    | .proc params ret, .proc params' ret', h => by
        simp [beq, Bool.and_eq_true] at h
        have hp : params = params' := eq_of_beqList h.1
        have hr : ret = ret' := eq_of_beq h.2
        subst hp
        subst hr
        rfl
    | .record fields, .record fields', h => by
        simp [beq] at h
        have hf : fields = fields' := eq_of_beqFields h
        subst hf
        rfl
    | .bot, .top, h => by simp [beq] at h
    | .bot, .nilTy, h => by simp [beq] at h
    | .bot, .boolTy, h => by simp [beq] at h
    | .bot, .intTy, h => by simp [beq] at h
    | .bot, .floatTy, h => by simp [beq] at h
    | .bot, .stringTy, h => by simp [beq] at h
    | .bot, .symbolTy, h => by simp [beq] at h
    | .bot, .nominal _ _, h => by simp [beq] at h
    | .bot, .union _, h => by simp [beq] at h
    | .bot, .inter _, h => by simp [beq] at h
    | .bot, .tuple _, h => by simp [beq] at h
    | .bot, .proc _ _, h => by simp [beq] at h
    | .bot, .record _, h => by simp [beq] at h
    | .top, .bot, h => by simp [beq] at h
    | .top, .nilTy, h => by simp [beq] at h
    | .top, .boolTy, h => by simp [beq] at h
    | .top, .intTy, h => by simp [beq] at h
    | .top, .floatTy, h => by simp [beq] at h
    | .top, .stringTy, h => by simp [beq] at h
    | .top, .symbolTy, h => by simp [beq] at h
    | .top, .nominal _ _, h => by simp [beq] at h
    | .top, .union _, h => by simp [beq] at h
    | .top, .inter _, h => by simp [beq] at h
    | .top, .tuple _, h => by simp [beq] at h
    | .top, .proc _ _, h => by simp [beq] at h
    | .top, .record _, h => by simp [beq] at h
    | .nilTy, .bot, h => by simp [beq] at h
    | .nilTy, .top, h => by simp [beq] at h
    | .nilTy, .boolTy, h => by simp [beq] at h
    | .nilTy, .intTy, h => by simp [beq] at h
    | .nilTy, .floatTy, h => by simp [beq] at h
    | .nilTy, .stringTy, h => by simp [beq] at h
    | .nilTy, .symbolTy, h => by simp [beq] at h
    | .nilTy, .nominal _ _, h => by simp [beq] at h
    | .nilTy, .union _, h => by simp [beq] at h
    | .nilTy, .inter _, h => by simp [beq] at h
    | .nilTy, .tuple _, h => by simp [beq] at h
    | .nilTy, .proc _ _, h => by simp [beq] at h
    | .nilTy, .record _, h => by simp [beq] at h
    | .boolTy, .bot, h => by simp [beq] at h
    | .boolTy, .top, h => by simp [beq] at h
    | .boolTy, .nilTy, h => by simp [beq] at h
    | .boolTy, .intTy, h => by simp [beq] at h
    | .boolTy, .floatTy, h => by simp [beq] at h
    | .boolTy, .stringTy, h => by simp [beq] at h
    | .boolTy, .symbolTy, h => by simp [beq] at h
    | .boolTy, .nominal _ _, h => by simp [beq] at h
    | .boolTy, .union _, h => by simp [beq] at h
    | .boolTy, .inter _, h => by simp [beq] at h
    | .boolTy, .tuple _, h => by simp [beq] at h
    | .boolTy, .proc _ _, h => by simp [beq] at h
    | .boolTy, .record _, h => by simp [beq] at h
    | .intTy, .bot, h => by simp [beq] at h
    | .intTy, .top, h => by simp [beq] at h
    | .intTy, .nilTy, h => by simp [beq] at h
    | .intTy, .boolTy, h => by simp [beq] at h
    | .intTy, .floatTy, h => by simp [beq] at h
    | .intTy, .stringTy, h => by simp [beq] at h
    | .intTy, .symbolTy, h => by simp [beq] at h
    | .intTy, .nominal _ _, h => by simp [beq] at h
    | .intTy, .union _, h => by simp [beq] at h
    | .intTy, .inter _, h => by simp [beq] at h
    | .intTy, .tuple _, h => by simp [beq] at h
    | .intTy, .proc _ _, h => by simp [beq] at h
    | .intTy, .record _, h => by simp [beq] at h
    | .floatTy, .bot, h => by simp [beq] at h
    | .floatTy, .top, h => by simp [beq] at h
    | .floatTy, .nilTy, h => by simp [beq] at h
    | .floatTy, .boolTy, h => by simp [beq] at h
    | .floatTy, .intTy, h => by simp [beq] at h
    | .floatTy, .stringTy, h => by simp [beq] at h
    | .floatTy, .symbolTy, h => by simp [beq] at h
    | .floatTy, .nominal _ _, h => by simp [beq] at h
    | .floatTy, .union _, h => by simp [beq] at h
    | .floatTy, .inter _, h => by simp [beq] at h
    | .floatTy, .tuple _, h => by simp [beq] at h
    | .floatTy, .proc _ _, h => by simp [beq] at h
    | .floatTy, .record _, h => by simp [beq] at h
    | .stringTy, .bot, h => by simp [beq] at h
    | .stringTy, .top, h => by simp [beq] at h
    | .stringTy, .nilTy, h => by simp [beq] at h
    | .stringTy, .boolTy, h => by simp [beq] at h
    | .stringTy, .intTy, h => by simp [beq] at h
    | .stringTy, .floatTy, h => by simp [beq] at h
    | .stringTy, .symbolTy, h => by simp [beq] at h
    | .stringTy, .nominal _ _, h => by simp [beq] at h
    | .stringTy, .union _, h => by simp [beq] at h
    | .stringTy, .inter _, h => by simp [beq] at h
    | .stringTy, .tuple _, h => by simp [beq] at h
    | .stringTy, .proc _ _, h => by simp [beq] at h
    | .stringTy, .record _, h => by simp [beq] at h
    | .symbolTy, .bot, h => by simp [beq] at h
    | .symbolTy, .top, h => by simp [beq] at h
    | .symbolTy, .nilTy, h => by simp [beq] at h
    | .symbolTy, .boolTy, h => by simp [beq] at h
    | .symbolTy, .intTy, h => by simp [beq] at h
    | .symbolTy, .floatTy, h => by simp [beq] at h
    | .symbolTy, .stringTy, h => by simp [beq] at h
    | .symbolTy, .nominal _ _, h => by simp [beq] at h
    | .symbolTy, .union _, h => by simp [beq] at h
    | .symbolTy, .inter _, h => by simp [beq] at h
    | .symbolTy, .tuple _, h => by simp [beq] at h
    | .symbolTy, .proc _ _, h => by simp [beq] at h
    | .symbolTy, .record _, h => by simp [beq] at h
    | .nominal _ _, .bot, h => by simp [beq] at h
    | .nominal _ _, .top, h => by simp [beq] at h
    | .nominal _ _, .nilTy, h => by simp [beq] at h
    | .nominal _ _, .boolTy, h => by simp [beq] at h
    | .nominal _ _, .intTy, h => by simp [beq] at h
    | .nominal _ _, .floatTy, h => by simp [beq] at h
    | .nominal _ _, .stringTy, h => by simp [beq] at h
    | .nominal _ _, .symbolTy, h => by simp [beq] at h
    | .nominal _ _, .union _, h => by simp [beq] at h
    | .nominal _ _, .inter _, h => by simp [beq] at h
    | .nominal _ _, .tuple _, h => by simp [beq] at h
    | .nominal _ _, .proc _ _, h => by simp [beq] at h
    | .nominal _ _, .record _, h => by simp [beq] at h
    | .union _, .bot, h => by simp [beq] at h
    | .union _, .top, h => by simp [beq] at h
    | .union _, .nilTy, h => by simp [beq] at h
    | .union _, .boolTy, h => by simp [beq] at h
    | .union _, .intTy, h => by simp [beq] at h
    | .union _, .floatTy, h => by simp [beq] at h
    | .union _, .stringTy, h => by simp [beq] at h
    | .union _, .symbolTy, h => by simp [beq] at h
    | .union _, .nominal _ _, h => by simp [beq] at h
    | .union _, .inter _, h => by simp [beq] at h
    | .union _, .tuple _, h => by simp [beq] at h
    | .union _, .proc _ _, h => by simp [beq] at h
    | .union _, .record _, h => by simp [beq] at h
    | .inter _, .bot, h => by simp [beq] at h
    | .inter _, .top, h => by simp [beq] at h
    | .inter _, .nilTy, h => by simp [beq] at h
    | .inter _, .boolTy, h => by simp [beq] at h
    | .inter _, .intTy, h => by simp [beq] at h
    | .inter _, .floatTy, h => by simp [beq] at h
    | .inter _, .stringTy, h => by simp [beq] at h
    | .inter _, .symbolTy, h => by simp [beq] at h
    | .inter _, .nominal _ _, h => by simp [beq] at h
    | .inter _, .union _, h => by simp [beq] at h
    | .inter _, .tuple _, h => by simp [beq] at h
    | .inter _, .proc _ _, h => by simp [beq] at h
    | .inter _, .record _, h => by simp [beq] at h
    | .tuple _, .bot, h => by simp [beq] at h
    | .tuple _, .top, h => by simp [beq] at h
    | .tuple _, .nilTy, h => by simp [beq] at h
    | .tuple _, .boolTy, h => by simp [beq] at h
    | .tuple _, .intTy, h => by simp [beq] at h
    | .tuple _, .floatTy, h => by simp [beq] at h
    | .tuple _, .stringTy, h => by simp [beq] at h
    | .tuple _, .symbolTy, h => by simp [beq] at h
    | .tuple _, .nominal _ _, h => by simp [beq] at h
    | .tuple _, .union _, h => by simp [beq] at h
    | .tuple _, .inter _, h => by simp [beq] at h
    | .tuple _, .proc _ _, h => by simp [beq] at h
    | .tuple _, .record _, h => by simp [beq] at h
    | .proc _ _, .bot, h => by simp [beq] at h
    | .proc _ _, .top, h => by simp [beq] at h
    | .proc _ _, .nilTy, h => by simp [beq] at h
    | .proc _ _, .boolTy, h => by simp [beq] at h
    | .proc _ _, .intTy, h => by simp [beq] at h
    | .proc _ _, .floatTy, h => by simp [beq] at h
    | .proc _ _, .stringTy, h => by simp [beq] at h
    | .proc _ _, .symbolTy, h => by simp [beq] at h
    | .proc _ _, .nominal _ _, h => by simp [beq] at h
    | .proc _ _, .union _, h => by simp [beq] at h
    | .proc _ _, .inter _, h => by simp [beq] at h
    | .proc _ _, .tuple _, h => by simp [beq] at h
    | .proc _ _, .record _, h => by simp [beq] at h
    | .record _, .bot, h => by simp [beq] at h
    | .record _, .top, h => by simp [beq] at h
    | .record _, .nilTy, h => by simp [beq] at h
    | .record _, .boolTy, h => by simp [beq] at h
    | .record _, .intTy, h => by simp [beq] at h
    | .record _, .floatTy, h => by simp [beq] at h
    | .record _, .stringTy, h => by simp [beq] at h
    | .record _, .symbolTy, h => by simp [beq] at h
    | .record _, .nominal _ _, h => by simp [beq] at h
    | .record _, .union _, h => by simp [beq] at h
    | .record _, .inter _, h => by simp [beq] at h
    | .record _, .tuple _, h => by simp [beq] at h
    | .record _, .proc _ _, h => by simp [beq] at h

  theorem eq_of_beqList : ∀ {xs ys : List Ty}, beqList xs ys = true → xs = ys
    | [], [], _ => rfl
    | [], _ :: _, h => by simp [beqList] at h
    | _ :: _, [], h => by simp [beqList] at h
    | x :: xs, y :: ys, h => by
        simp [beqList, Bool.and_eq_true] at h
        have hx : x = y := eq_of_beq h.1
        have hxs : xs = ys := eq_of_beqList h.2
        subst hx
        subst hxs
        rfl

  theorem eq_of_beqFields : ∀ {fs gs : List (String × Ty)},
      beqFields fs gs = true → fs = gs
    | [], [], _ => rfl
    | [], _ :: _, h => by simp [beqFields] at h
    | _ :: _, [], h => by simp [beqFields] at h
    | (name, t) :: fs, (name', t') :: gs, h => by
        simp [beqFields, Bool.and_eq_true] at h
        have hn : name = name' := h.1.1
        have ht : t = t' := eq_of_beq h.1.2
        have hfs : fs = gs := eq_of_beqFields h.2
        subst hn
        subst ht
        subst hfs
        rfl
end

instance : LawfulBEq Ty where
  rfl := beq_refl _
  eq_of_beq := eq_of_beq

/-- Length-prefixed encoding of a nominal name.

The prefix makes the structural `key` encoding injective even when names
contain separators such as `,`, `(`, or `]`. -/
def encodeName (name : String) : String :=
  toString name.length ++ ":" ++ name

/- A total, deterministic structural key.

This is deliberately not a semantic order: it is only a canonical sort key
for union/intersection members.  The encoding is injective, so distinct
types never compare equal. -/
mutual
  /-- The canonical sort key of a type. -/
  def key : Ty → String
    | .bot => "0"
    | .top => "1"
    | .nilTy => "2"
    | .boolTy => "3"
    | .intTy => "4"
    | .floatTy => "5"
    | .stringTy => "6"
    | .symbolTy => "7"
    | .nominal name args =>
        "8" ++ encodeName name ++ "(" ++
          String.intercalate "," (args.map key) ++ ")"
    | .union members =>
        "9[" ++ String.intercalate "," (members.map key) ++ "]"
    | .inter members =>
        "a[" ++ String.intercalate "," (members.map key) ++ "]"
    | .tuple elems =>
        "b[" ++ String.intercalate "," (elems.map key) ++ "]"
    | .proc params ret =>
        "c[" ++ String.intercalate "," (params.map key) ++ "]->" ++ key ret
    | .record fields =>
        "d[" ++ String.intercalate "," (keyFields fields) ++ "]"

  /-- The canonical sort key of every record field, in list order. -/
  def keyFields : List (String × Ty) → List String
    | [] => []
    | (name, t) :: rest => (encodeName name ++ ":" ++ key t) :: keyFields rest
end

/-- Total comparison induced by `Ty.key`. -/
def cmp (a b : Ty) : Ordering :=
  compare a.key b.key

/-- The canonical sort key of a record field: its length-prefixed name and its type key, so the
encoding stays injective even when names contain separators. -/
def fieldKey (f : String × Ty) : String :=
  encodeName f.1 ++ ":" ++ key f.2

/-- Total comparison on record fields, induced by `Ty.fieldKey`. -/
def fieldCmp (a b : String × Ty) : Ordering :=
  compare (fieldKey a) (fieldKey b)

/-- Sort record fields into canonical order.  Duplicate names are kept: the IR
validator rejects them before a record reaches Lean. -/
def sortFields (fields : List (String × Ty)) : List (String × Ty) :=
  fields.mergeSort (fun a b => fieldCmp a b != .gt)

/-- Replace a union by its members and leave other types as singletons. -/
def flattenUnionOne (t : Ty) : List Ty :=
  match t with
  | .union inner => inner
  | _ => [t]

/-- Flatten nested union members. -/
def flattenUnions (members : List Ty) : List Ty :=
  members.flatMap flattenUnionOne

/-- Drop `bot` members from a union list. -/
def filterBots (members : List Ty) : List Ty :=
  members.filter (fun t => t != .bot)

/-- Drop `top` members from an intersection list. -/
def filterTops (members : List Ty) : List Ty :=
  members.filter (fun t => t != .top)

/-- Sort by the canonical key and remove duplicates. -/
def sortDedup (members : List Ty) : List Ty :=
  (members.mergeSort (fun a b => cmp a b != .gt)).eraseDups

/-- Canonicalize a flattened union member list. -/
def canonicalUnion (members : List Ty) : Ty :=
  if members.any (fun t => t == .top) then
    .top
  else
    match sortDedup (filterBots members) with
    | [] => .bot
    | [t] => t
    | members => .union members

/-- Replace an intersection by its members and leave other types as singletons. -/
def flattenInterOne (t : Ty) : List Ty :=
  match t with
  | .inter inner => inner
  | _ => [t]

/-- Flatten nested intersection members. -/
def flattenIntersections (members : List Ty) : List Ty :=
  members.flatMap flattenInterOne

/-- Canonicalize a flattened intersection member list. -/
def canonicalInter (members : List Ty) : Ty :=
  if members.any (fun t => t == .bot) then
    .bot
  else
    match sortDedup (filterTops members) with
    | [] => .top
    | [t] => t
    | members => .inter members

/-
  Normalize a type into canonical form.

  The result is deterministic: it depends only on the structural content of
  the input, never on insertion order.
-/
mutual
  /-- Canonicalize a union.

  Nested unions are flattened, `bot` members are dropped, `top` collapses the
  whole union, and the remaining members are sorted and deduplicated.  An
  empty union is `bot`; a singleton union is its member. -/
  def normalizeUnion (members : List Ty) : Ty :=
    canonicalUnion (flattenUnions (normalizeList members))

  /-- Canonicalize an intersection, dual to `normalizeUnion`.

  Nested intersections are flattened, `top` members are dropped, `bot`
  collapses the whole intersection, and the remaining members are sorted and
  deduplicated.  An empty intersection is `top`; a singleton intersection is
  its member. -/
  def normalizeInter (members : List Ty) : Ty :=
    canonicalInter (flattenIntersections (normalizeList members))

  /-- Canonicalize a type by normalizing every recursive component. -/
  def normalize : Ty → Ty
    | .bot => .bot
    | .top => .top
    | .nilTy => .nilTy
    | .boolTy => .boolTy
    | .intTy => .intTy
    | .floatTy => .floatTy
    | .stringTy => .stringTy
    | .symbolTy => .symbolTy
    | .nominal name args => .nominal name (normalizeList args)
    | .union members => normalizeUnion members
    | .inter members => normalizeInter members
    | .tuple elems => .tuple (normalizeList elems)
    | .proc params ret => .proc (normalizeList params) (normalize ret)
    | .record fields => .record (sortFields (normalizeFields fields))

  /-- Normalize a list of types elementwise. -/
  def normalizeList : List Ty → List Ty
    | [] => []
    | t :: ts => normalize t :: normalizeList ts

  /-- Normalize every record field type and keep the names. -/
  def normalizeFields : List (String × Ty) → List (String × Ty)
    | [] => []
    | (name, t) :: rest => (name, normalize t) :: normalizeFields rest
end


end Ty

end Tartan
