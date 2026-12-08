/-
  TARTAN — Pointwise normalization idempotence.

  `Ty.normalize` is proved idempotent by a canonical-form invariant.  The
  invariant `GoodTy` is produced by structural recursion on `Ty`, and
  `GoodTy.normalize_eq_self` turns it into a fixed-point equation.
-/
import Tartan.Idempotence

namespace Tartan

/-- A type is in canonical form: every recursive component is canonical and
    every union or intersection member list satisfies the matching canonical
    list predicate.  The invariant is produced by recursion on `Ty`, so it can
    be used to prove that `Ty.normalize` is a fixed point. -/
inductive GoodTy : Ty → Prop where
  | bot : GoodTy .bot
  | top : GoodTy .top
  | nilTy : GoodTy .nilTy
  | boolTy : GoodTy .boolTy
  | intTy : GoodTy .intTy
  | floatTy : GoodTy .floatTy
  | stringTy : GoodTy .stringTy
  | symbolTy : GoodTy .symbolTy
  | nominal {name args} : (∀ t ∈ args, GoodTy t) → GoodTy (.nominal name args)
  | union {members} : (∀ t ∈ members, GoodTy t) → UnionCanon members →
      (∀ t ∈ members, t ≠ .top) → (∃ a b rest, members = a :: b :: rest) → GoodTy (.union members)
  | inter {members} : (∀ t ∈ members, GoodTy t) → InterCanon members →
      (∀ t ∈ members, t ≠ .bot) → (∃ a b rest, members = a :: b :: rest) → GoodTy (.inter members)
  | tuple {elems} : (∀ t ∈ elems, GoodTy t) → GoodTy (.tuple elems)
  | proc {params ret} : (∀ t ∈ params, GoodTy t) → GoodTy ret → GoodTy (.proc params ret)
  | record {fields} : (∀ f ∈ fields, GoodTy f.2) →
      (∀ f ∈ fields, Ty.normalize f.2 = f.2) →
      fields.Pairwise (fun a b => Ty.fieldCmp a b != .gt) → GoodTy (.record fields)

/-- A canonical type is unchanged by `Ty.normalize`. -/
theorem GoodTy.normalize_eq_self : ∀ (t : Ty), GoodTy t → Ty.normalize t = t
| .bot, .bot => by simp [Ty.normalize]
| .top, .top => by simp [Ty.normalize]
| .nilTy, .nilTy => by simp [Ty.normalize]
| .boolTy, .boolTy => by simp [Ty.normalize]
| .intTy, .intTy => by simp [Ty.normalize]
| .floatTy, .floatTy => by simp [Ty.normalize]
| .stringTy, .stringTy => by simp [Ty.normalize]
| .symbolTy, .symbolTy => by simp [Ty.normalize]
| .nominal name args, .nominal hall => by
    have hargs : Ty.normalizeList args = args :=
      normalizeList_eq_self (fun t ht =>
        have hmem : sizeOf t < sizeOf args := List.sizeOf_lt_of_mem ht
        GoodTy.normalize_eq_self t (hall t ht))
    simp [Ty.normalize, hargs]
| .union members, .union hall hcanon hnoTop hshape => by
    rcases hshape with ⟨a, b, rest, rfl⟩
    have hnormList : Ty.normalizeList (a :: b :: rest) = a :: b :: rest :=
      normalizeList_eq_self hcanon.normal
    have hflat : Ty.flattenUnions (a :: b :: rest) = a :: b :: rest :=
      flattenUnions_eq_self hcanon.noUnion
    have hunion : Ty.canonicalUnion (a :: b :: rest) = .union (a :: b :: rest) :=
      canonicalUnion_eq_union hcanon hnoTop a b rest rfl
    simp [Ty.normalize, Ty.normalizeUnion, hnormList, hflat, hunion]
| .inter members, .inter hall hcanon hnoBot hshape => by
    rcases hshape with ⟨a, b, rest, rfl⟩
    have hnormList : Ty.normalizeList (a :: b :: rest) = a :: b :: rest :=
      normalizeList_eq_self hcanon.normal
    have hflat : Ty.flattenIntersections (a :: b :: rest) = a :: b :: rest :=
      flattenIntersections_eq_self hcanon.noInter
    have hinter : Ty.canonicalInter (a :: b :: rest) = .inter (a :: b :: rest) :=
      canonicalInter_eq_inter hcanon hnoBot a b rest rfl
    simp [Ty.normalize, Ty.normalizeInter, hnormList, hflat, hinter]
| .record fields, .record hall hnormal hsorted => by
    have hnorm : Ty.normalizeFields fields = fields :=
      Ty.normalizeFields_eq_self hnormal
    have hsort : Ty.sortFields fields = fields :=
      Ty.sortFields_eq_self hsorted
    simp [Ty.normalize, hnorm, hsort]
| .tuple elems, .tuple hall => by
    have heles : Ty.normalizeList elems = elems :=
      normalizeList_eq_self (fun t ht =>
        have hmem : sizeOf t < sizeOf elems := List.sizeOf_lt_of_mem ht
        GoodTy.normalize_eq_self t (hall t ht))
    simp [Ty.normalize, heles]
| .proc params ret, .proc hall hret => by
    have hparams : Ty.normalizeList params = params :=
      normalizeList_eq_self (fun t ht =>
        have hmem : sizeOf t < sizeOf params := List.sizeOf_lt_of_mem ht
        GoodTy.normalize_eq_self t (hall t ht))
    have hret' : Ty.normalize ret = ret := GoodTy.normalize_eq_self ret hret
    simp [Ty.normalize, hparams, hret']
termination_by t => sizeOf t
decreasing_by
  all_goals
    simp_wf
    omega

/-- Flattening a canonical non-union type yields its singleton list, which is
    canonical and contains no union. -/
theorem GoodTy.flattenUnionOne_good_of_not_union {u : Ty} (h : GoodTy u)
    (hnot : ¬ ∃ inner : List Ty, u = .union inner) :
    (∀ t ∈ Ty.flattenUnionOne u, GoodTy t) ∧
    (∀ t ∈ Ty.flattenUnionOne u, ∀ inner, t ≠ .union inner) := by
  have hsingle : Ty.flattenUnionOne u = [u] := flattenUnionOne_eq_self hnot
  constructor
  · intro t ht
    rw [hsingle] at ht
    rcases List.mem_singleton.mp ht with rfl
    exact h
  · intro t ht inner hEq
    rw [hsingle] at ht
    rcases List.mem_singleton.mp ht with rfl
    exact hnot ⟨inner, hEq⟩

/-- Flattening one canonical type yields canonical members and no nested
    unions. -/
theorem GoodTy.flattenUnionOne_good {u : Ty} (h : GoodTy u) :
    (∀ t ∈ Ty.flattenUnionOne u, GoodTy t) ∧
    (∀ t ∈ Ty.flattenUnionOne u, ∀ inner, t ≠ .union inner) := by
  cases h with
  | union hall hcanon hnoTop hshape =>
      exact ⟨fun t ht => hall t ht, fun t ht inner hEq => hcanon.noUnion t ht inner hEq⟩
  | bot => exact GoodTy.flattenUnionOne_good_of_not_union .bot (by rintro ⟨inner, hEq⟩; simp at hEq)
  | top => exact GoodTy.flattenUnionOne_good_of_not_union .top (by rintro ⟨inner, hEq⟩; simp at hEq)
  | nilTy => exact GoodTy.flattenUnionOne_good_of_not_union .nilTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | boolTy => exact GoodTy.flattenUnionOne_good_of_not_union .boolTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | intTy => exact GoodTy.flattenUnionOne_good_of_not_union .intTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | floatTy => exact GoodTy.flattenUnionOne_good_of_not_union .floatTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | stringTy => exact GoodTy.flattenUnionOne_good_of_not_union .stringTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | symbolTy => exact GoodTy.flattenUnionOne_good_of_not_union .symbolTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | nominal hall => exact GoodTy.flattenUnionOne_good_of_not_union (.nominal hall) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | record hall hnormal hsorted => exact GoodTy.flattenUnionOne_good_of_not_union (.record hall hnormal hsorted) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | inter hall hcanon hnoBot hshape => exact GoodTy.flattenUnionOne_good_of_not_union (.inter hall hcanon hnoBot hshape) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | tuple hall => exact GoodTy.flattenUnionOne_good_of_not_union (.tuple hall) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | proc hall hret => exact GoodTy.flattenUnionOne_good_of_not_union (.proc hall hret) (by rintro ⟨inner, hEq⟩; simp at hEq)

/-- Flattening a canonical non-intersection type yields its singleton list,
    which is canonical and contains no intersection. -/
theorem GoodTy.flattenInterOne_good_of_not_inter {u : Ty} (h : GoodTy u)
    (hnot : ¬ ∃ inner : List Ty, u = .inter inner) :
    (∀ t ∈ Ty.flattenInterOne u, GoodTy t) ∧
    (∀ t ∈ Ty.flattenInterOne u, ∀ inner, t ≠ .inter inner) := by
  have hsingle : Ty.flattenInterOne u = [u] := flattenInterOne_eq_self hnot
  constructor
  · intro t ht
    rw [hsingle] at ht
    rcases List.mem_singleton.mp ht with rfl
    exact h
  · intro t ht inner hEq
    rw [hsingle] at ht
    rcases List.mem_singleton.mp ht with rfl
    exact hnot ⟨inner, hEq⟩

/-- Flattening one canonical type yields canonical members and no nested
    intersections. -/
theorem GoodTy.flattenInterOne_good {u : Ty} (h : GoodTy u) :
    (∀ t ∈ Ty.flattenInterOne u, GoodTy t) ∧
    (∀ t ∈ Ty.flattenInterOne u, ∀ inner, t ≠ .inter inner) := by
  cases h with
  | inter hall hcanon hnoBot hshape =>
      exact ⟨fun t ht => hall t ht, fun t ht inner hEq => hcanon.noInter t ht inner hEq⟩
  | bot => exact GoodTy.flattenInterOne_good_of_not_inter .bot (by rintro ⟨inner, hEq⟩; simp at hEq)
  | top => exact GoodTy.flattenInterOne_good_of_not_inter .top (by rintro ⟨inner, hEq⟩; simp at hEq)
  | nilTy => exact GoodTy.flattenInterOne_good_of_not_inter .nilTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | boolTy => exact GoodTy.flattenInterOne_good_of_not_inter .boolTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | intTy => exact GoodTy.flattenInterOne_good_of_not_inter .intTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | floatTy => exact GoodTy.flattenInterOne_good_of_not_inter .floatTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | stringTy => exact GoodTy.flattenInterOne_good_of_not_inter .stringTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | symbolTy => exact GoodTy.flattenInterOne_good_of_not_inter .symbolTy (by rintro ⟨inner, hEq⟩; simp at hEq)
  | nominal hall => exact GoodTy.flattenInterOne_good_of_not_inter (.nominal hall) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | record hall hnormal hsorted => exact GoodTy.flattenInterOne_good_of_not_inter (.record hall hnormal hsorted) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | union hall hcanon hnoTop hshape => exact GoodTy.flattenInterOne_good_of_not_inter (.union hall hcanon hnoTop hshape) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | tuple hall => exact GoodTy.flattenInterOne_good_of_not_inter (.tuple hall) (by rintro ⟨inner, hEq⟩; simp at hEq)
  | proc hall hret => exact GoodTy.flattenInterOne_good_of_not_inter (.proc hall hret) (by rintro ⟨inner, hEq⟩; simp at hEq)

/-- Flattening a canonical union member list preserves canonicality and leaves
    no nested unions. -/
theorem GoodTy.flattenUnions_good {xs : List Ty} (h : ∀ t ∈ xs, GoodTy t) :
    (∀ t ∈ Ty.flattenUnions xs, GoodTy t) ∧
    (∀ t ∈ Ty.flattenUnions xs, ∀ inner, t ≠ .union inner) := by
  constructor
  · intro t ht
    rw [Ty.flattenUnions] at ht
    rcases List.mem_flatMap.1 ht with ⟨u, hu, htu⟩
    exact (GoodTy.flattenUnionOne_good (h u hu)).1 t htu
  · intro t ht inner hEq
    rw [Ty.flattenUnions] at ht
    rcases List.mem_flatMap.1 ht with ⟨u, hu, htu⟩
    exact (GoodTy.flattenUnionOne_good (h u hu)).2 t htu inner hEq

/-- Flattening a canonical intersection member list preserves canonicality and
    leaves no nested intersections. -/
theorem GoodTy.flattenIntersections_good {xs : List Ty} (h : ∀ t ∈ xs, GoodTy t) :
    (∀ t ∈ Ty.flattenIntersections xs, GoodTy t) ∧
    (∀ t ∈ Ty.flattenIntersections xs, ∀ inner, t ≠ .inter inner) := by
  constructor
  · intro t ht
    rw [Ty.flattenIntersections] at ht
    rcases List.mem_flatMap.1 ht with ⟨u, hu, htu⟩
    exact (GoodTy.flattenInterOne_good (h u hu)).1 t htu
  · intro t ht inner hEq
    rw [Ty.flattenIntersections] at ht
    rcases List.mem_flatMap.1 ht with ⟨u, hu, htu⟩
    exact (GoodTy.flattenInterOne_good (h u hu)).2 t htu inner hEq

/-- `Ty.canonicalUnion` of a canonical union member list is canonical. -/
theorem GoodTy_canonicalUnion {xs : List Ty}
    (hgood : ∀ t ∈ xs, GoodTy t)
    (hnoUnion : ∀ t ∈ xs, ∀ inner, t ≠ .union inner) :
    GoodTy (Ty.canonicalUnion xs) := by
  unfold Ty.canonicalUnion
  by_cases htop : xs.any (fun t => t == .top) = true
  · rw [ite_eq_left htop]
    exact .top
  · rw [ite_eq_right htop]
    have htop' : ¬ Ty.top ∈ xs := by simpa using htop
    have hnoTop : ∀ t ∈ xs, t ≠ .top := by
      intro t ht hEq
      exact htop' (by simpa [hEq] using ht)
    match hfinal : Ty.sortDedup (Ty.filterBots xs) with
    | [] => exact .bot
    | [t] =>
        have ht : t ∈ xs := (mem_filterBots.1 ((mem_sortDedup.1 (by simp [hfinal])))).1
        exact hgood t ht
    | u :: v :: rest =>
        apply GoodTy.union
        · intro t ht
          have ht' : t ∈ Ty.sortDedup (Ty.filterBots xs) := by rw [hfinal]; exact ht
          exact hgood t ((mem_filterBots.1 (mem_sortDedup.1 ht')).1)
        · refine ⟨?normal, ?noUnion, ?noBot, ?sorted, ?nodup⟩
          · intro t ht
            have ht' : t ∈ Ty.sortDedup (Ty.filterBots xs) := by rw [hfinal]; exact ht
            exact GoodTy.normalize_eq_self t (hgood t ((mem_filterBots.1 (mem_sortDedup.1 ht')).1))
          · intro t ht inner hEq
            have ht' : t ∈ Ty.sortDedup (Ty.filterBots xs) := by rw [hfinal]; exact ht
            exact hnoUnion t ((mem_filterBots.1 (mem_sortDedup.1 ht')).1) inner hEq
          · intro t ht
            have ht' : t ∈ Ty.sortDedup (Ty.filterBots xs) := by rw [hfinal]; exact ht
            exact (mem_filterBots.1 (mem_sortDedup.1 ht')).2
          · have hs := Ty.sortDedup_sorted (Ty.filterBots xs)
            simpa [hfinal] using hs
          · have hn := Ty.sortDedup_nodup (Ty.filterBots xs)
            simpa [hfinal] using hn
        · intro t ht
          have ht' : t ∈ Ty.sortDedup (Ty.filterBots xs) := by rw [hfinal]; exact ht
          exact hnoTop t ((mem_filterBots.1 (mem_sortDedup.1 ht')).1)
        · exact ⟨u, v, rest, rfl⟩

/-- `Ty.canonicalInter` of a canonical intersection member list is canonical. -/
theorem GoodTy_canonicalInter {xs : List Ty}
    (hgood : ∀ t ∈ xs, GoodTy t)
    (hnoInter : ∀ t ∈ xs, ∀ inner, t ≠ .inter inner) :
    GoodTy (Ty.canonicalInter xs) := by
  unfold Ty.canonicalInter
  by_cases hbot : xs.any (fun t => t == .bot) = true
  · rw [ite_eq_left hbot]
    exact .bot
  · rw [ite_eq_right hbot]
    have hbot' : ¬ Ty.bot ∈ xs := by simpa using hbot
    have hnoBot : ∀ t ∈ xs, t ≠ .bot := by
      intro t ht hEq
      exact hbot' (by simpa [hEq] using ht)
    match hfinal : Ty.sortDedup (Ty.filterTops xs) with
    | [] => exact .top
    | [t] =>
        have ht : t ∈ xs := (mem_filterTops.1 ((mem_sortDedup.1 (by simp [hfinal])))).1
        exact hgood t ht
    | u :: v :: rest =>
        apply GoodTy.inter
        · intro t ht
          have ht' : t ∈ Ty.sortDedup (Ty.filterTops xs) := by rw [hfinal]; exact ht
          exact hgood t ((mem_filterTops.1 (mem_sortDedup.1 ht')).1)
        · refine ⟨?normal, ?noInter, ?noTop, ?sorted, ?nodup⟩
          · intro t ht
            have ht' : t ∈ Ty.sortDedup (Ty.filterTops xs) := by rw [hfinal]; exact ht
            exact GoodTy.normalize_eq_self t (hgood t ((mem_filterTops.1 (mem_sortDedup.1 ht')).1))
          · intro t ht inner hEq
            have ht' : t ∈ Ty.sortDedup (Ty.filterTops xs) := by rw [hfinal]; exact ht
            exact hnoInter t ((mem_filterTops.1 (mem_sortDedup.1 ht')).1) inner hEq
          · intro t ht
            have ht' : t ∈ Ty.sortDedup (Ty.filterTops xs) := by rw [hfinal]; exact ht
            exact (mem_filterTops.1 (mem_sortDedup.1 ht')).2
          · have hs := Ty.sortDedup_sorted (Ty.filterTops xs)
            simpa [hfinal] using hs
          · have hn := Ty.sortDedup_nodup (Ty.filterTops xs)
            simpa [hfinal] using hn
        · intro t ht
          have ht' : t ∈ Ty.sortDedup (Ty.filterTops xs) := by rw [hfinal]; exact ht
          exact hnoBot t ((mem_filterTops.1 (mem_sortDedup.1 ht')).1)
        · exact ⟨u, v, rest, rfl⟩

/- Normalizing any type produces a canonical type. -/
mutual
  theorem GoodTy.normalize : ∀ (t : Ty), GoodTy (Ty.normalize t)
| .bot => by simp [Ty.normalize]; exact .bot
| .top => by simp [Ty.normalize]; exact .top
| .nilTy => by simp [Ty.normalize]; exact .nilTy
| .boolTy => by simp [Ty.normalize]; exact .boolTy
| .intTy => by simp [Ty.normalize]; exact .intTy
| .floatTy => by simp [Ty.normalize]; exact .floatTy
| .stringTy => by simp [Ty.normalize]; exact .stringTy
| .symbolTy => by simp [Ty.normalize]; exact .symbolTy
| .nominal name args => by
    simp [Ty.normalize]
    exact .nominal (fun t ht => by
      rcases mem_normalizeList ht with ⟨u, hu, rfl⟩
      have hmem : sizeOf u < sizeOf args := List.sizeOf_lt_of_mem hu
      exact GoodTy.normalize u)
| .union members => by
    simp [Ty.normalize, Ty.normalizeUnion]
    have hnorm : ∀ t ∈ Ty.normalizeList members, GoodTy t := by
      intro t ht
      rcases mem_normalizeList ht with ⟨u, hu, rfl⟩
      have hmem : sizeOf u < sizeOf members := List.sizeOf_lt_of_mem hu
      exact GoodTy.normalize u
    have hflat := GoodTy.flattenUnions_good hnorm
    exact GoodTy_canonicalUnion hflat.1 hflat.2
| .inter members => by
    simp [Ty.normalize, Ty.normalizeInter]
    have hnorm : ∀ t ∈ Ty.normalizeList members, GoodTy t := by
      intro t ht
      rcases mem_normalizeList ht with ⟨u, hu, rfl⟩
      have hmem : sizeOf u < sizeOf members := List.sizeOf_lt_of_mem hu
      exact GoodTy.normalize u
    have hflat := GoodTy.flattenIntersections_good hnorm
    exact GoodTy_canonicalInter hflat.1 hflat.2
| .tuple elems => by
    simp [Ty.normalize]
    exact .tuple (fun t ht => by
      rcases mem_normalizeList ht with ⟨u, hu, rfl⟩
      have hmem : sizeOf u < sizeOf elems := List.sizeOf_lt_of_mem hu
      exact GoodTy.normalize u)
| .proc params ret => by
    simp [Ty.normalize]
    refine .proc ?_ (GoodTy.normalize ret)
    intro t ht
    rcases mem_normalizeList ht with ⟨u, hu, rfl⟩
    have hmem : sizeOf u < sizeOf params := List.sizeOf_lt_of_mem hu
    exact GoodTy.normalize u
| .record fields => by
    simp [Ty.normalize]
    have h := GoodTy.normalizeFields fields
    have hperm : (Ty.sortFields (Ty.normalizeFields fields)).Perm
        (Ty.normalizeFields fields) := by
      unfold Ty.sortFields
      exact List.mergeSort_perm _ _
    refine .record ?_ ?_ (Ty.sortFields_sorted _)
    · intro f hf
      exact h.1 f (hperm.mem_iff.mp hf)
    · intro f hf
      exact h.2 f (hperm.mem_iff.mp hf)
  termination_by t => sizeOf t
  decreasing_by
    all_goals
      simp_wf <;> omega

  /-- Normalizing a record field list keeps every field type canonical and leaves the list canonical. -/
  theorem GoodTy.normalizeFields : ∀ fs : List (String × Ty),
      (∀ f ∈ Ty.normalizeFields fs, GoodTy f.2) ∧
      (∀ f ∈ Ty.normalizeFields fs, Ty.normalize f.2 = f.2)
    | [] => by
        exact ⟨by simp [Ty.normalizeFields], by simp [Ty.normalizeFields]⟩
    | (name, t) :: rest => by
        have ht := GoodTy.normalize t
        have hr := GoodTy.normalizeFields rest
        constructor
        · intro f hf
          simp only [Ty.normalizeFields, List.mem_cons] at hf
          rcases hf with hf | hf
          · rw [hf]; exact ht
          · exact hr.1 f hf
        · intro f hf
          simp only [Ty.normalizeFields, List.mem_cons] at hf
          rcases hf with hf | hf
          · rw [hf]
            exact @GoodTy.normalize_eq_self (Ty.normalize t) ht
          · exact hr.2 f hf
  termination_by fs => sizeOf fs
  decreasing_by
    all_goals
      simp_wf <;> omega
end

/-- `Ty.normalize` is pointwise idempotent. -/
theorem normalize_idempotent (t : Ty) : Ty.normalize (Ty.normalize t) = Ty.normalize t :=
  GoodTy.normalize_eq_self (Ty.normalize t) (GoodTy.normalize t)

/-- `Ty.normalizeList` is idempotent. -/
theorem normalizeList_idempotent (xs : List Ty) :
    Ty.normalizeList (Ty.normalizeList xs) = Ty.normalizeList xs := by
  induction xs with
  | nil => simp [Ty.normalizeList]
  | cons x xs ih =>
      have hx := normalize_idempotent x
      simp [Ty.normalizeList, hx, ih]

end Tartan
