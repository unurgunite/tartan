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
  deriving Repr

deriving instance BEq for Ty

namespace Ty

/-- Length-prefixed encoding of a nominal name.

The prefix makes the structural `key` encoding injective even when names
contain separators such as `,`, `(`, or `]`. -/
def encodeName (name : String) : String :=
  toString name.length ++ ":" ++ name

/-- A total, deterministic structural key.

This is deliberately not a semantic order: it is only a canonical sort key
for union/intersection members.  The encoding is injective, so distinct
types never compare equal. -/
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

/-- Total comparison induced by `Ty.key`. -/
def cmp (a b : Ty) : Ordering :=
  compare a.key b.key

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
    let members := normalizeList members
    let members := members.flatMap (fun t =>
      match t with
      | .union inner => inner
      | _ => [t])
    if members.any (fun t => t == .top) then
      .top
    else
      let members := members.filter (fun t => t != .bot)
      match (members.mergeSort (fun a b => cmp a b != .gt)).eraseDups with
      | [] => .bot
      | [t] => t
      | members => .union members

  /-- Canonicalize an intersection, dual to `normalizeUnion`.

  Nested intersections are flattened, `top` members are dropped, `bot`
  collapses the whole intersection, and the remaining members are sorted and
  deduplicated.  An empty intersection is `top`; a singleton intersection is
  its member. -/
  def normalizeInter (members : List Ty) : Ty :=
    let members := normalizeList members
    let members := members.flatMap (fun t =>
      match t with
      | .inter inner => inner
      | _ => [t])
    if members.any (fun t => t == .bot) then
      .bot
    else
      let members := members.filter (fun t => t != .top)
      match (members.mergeSort (fun a b => cmp a b != .gt)).eraseDups with
      | [] => .top
      | [t] => t
      | members => .inter members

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

  /-- Normalize a list of types elementwise. -/
  def normalizeList : List Ty → List Ty
    | [] => []
    | t :: ts => normalize t :: normalizeList ts
end


end Ty

end Tartan
