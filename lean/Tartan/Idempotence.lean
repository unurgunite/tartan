/-
  TARTAN — Canonicalization idempotence infrastructure.

  This module collects the list-level facts used to prove
  `Ty.normalize (Ty.normalize t) = Ty.normalize t`.  The pointwise theorem and
  the recursive canonical-form invariant live in `Tartan.Canonical`.
-/
import Tartan.Normalization
open Tartan

theorem eraseDups_nodup {α : Type} [BEq α] [LawfulBEq α] : ∀ (xs : List α),
    xs.eraseDups.Nodup
| [] => by simp
| a :: as => by
    rw [List.eraseDups_cons]
    rw [List.nodup_cons]
    constructor
    · intro h
      have hmem : a ∈ as.filter (fun b => !b == a) := (List.mem_eraseDups.mp h)
      simp at hmem
    · exact eraseDups_nodup (as.filter (fun b => !b == a))
termination_by xs => xs.length
decreasing_by
  simp_wf
  have hle := List.length_filter_le (fun b => !b == a) as
  omega

theorem eraseDups_sublist {α : Type} [BEq α] : ∀ (xs : List α), List.Sublist xs.eraseDups xs
| [] => by simp
| a :: as => by
    rw [List.eraseDups_cons]
    apply List.Sublist.cons_cons
    exact List.Sublist.trans (eraseDups_sublist (as.filter (fun b => !b == a))) (List.filter_sublist)
termination_by xs => xs.length
decreasing_by
  simp_wf
  have hle := List.length_filter_le (fun b => !b == a) as
  omega

theorem eraseDups_eq_self_of_nodup {α : Type} [BEq α] [LawfulBEq α] :
    ∀ {xs : List α}, xs.Nodup → xs.eraseDups = xs
| [], _ => by simp
| a :: as, h => by
    rw [List.eraseDups_cons]
    have h' := List.nodup_cons.mp h
    have ha : a ∉ as := h'.1
    have has : as.Nodup := h'.2
    have hfilter : as.filter (fun b => !b == a) = as := by
      rw [List.filter_eq_self]
      intro b hb
      have hne : b ≠ a := fun hba => ha (hba ▸ hb)
      simp [hne]
    rw [hfilter, eraseDups_eq_self_of_nodup has]

namespace Tartan
namespace Ty

theorem cmp_le_iff (a b : Ty) : (cmp a b != .gt) = true ↔ a.key ≤ b.key := by
  unfold cmp
  rw [show (compare a.key b.key != .gt) = (compare a.key b.key).isLE from by cases compare a.key b.key <;> rfl]
  exact Std.isLE_compare

theorem cmp_le_trans (a b c : Ty) : (cmp a b != .gt) → (cmp b c != .gt) → (cmp a c != .gt) := by
  intro hab hbc
  have hab' : a.key ≤ b.key := (cmp_le_iff a b).mp hab
  have hbc' : b.key ≤ c.key := (cmp_le_iff b c).mp hbc
  exact (cmp_le_iff a c).mpr (Std.le_trans hab' hbc')

theorem cmp_le_total (a b : Ty) : ((cmp a b != .gt) || (cmp b a != .gt)) = true := by
  rcases Std.le_total (a := a.key) (b := b.key) with h | h
  · simp [(cmp_le_iff a b).mpr h]
  · simp [(cmp_le_iff b a).mpr h]

theorem sortDedup_sorted (xs : List Ty) :
    (sortDedup xs).Pairwise (fun a b => cmp a b != .gt) := by
  unfold sortDedup
  exact List.Pairwise.sublist (eraseDups_sublist (xs.mergeSort (fun a b => cmp a b != .gt)))
    (List.pairwise_mergeSort cmp_le_trans cmp_le_total xs)

theorem sortDedup_nodup (xs : List Ty) : (sortDedup xs).Nodup := by
  unfold sortDedup
  exact eraseDups_nodup _

theorem sortDedup_eq_self {xs : List Ty}
    (hs : xs.Pairwise (fun a b => cmp a b != .gt)) (hn : xs.Nodup) :
    sortDedup xs = xs := by
  unfold sortDedup
  rw [List.mergeSort_of_pairwise hs]
  exact eraseDups_eq_self_of_nodup hn

theorem fieldCmp_le_iff (a b : String × Ty) :
    (fieldCmp a b != .gt) = true ↔ fieldKey a ≤ fieldKey b := by
  unfold fieldCmp
  rw [show (compare (fieldKey a) (fieldKey b) != .gt) =
      (compare (fieldKey a) (fieldKey b)).isLE from by
    cases compare (fieldKey a) (fieldKey b) <;> rfl]
  exact Std.isLE_compare

theorem fieldCmp_le_trans (a b c : String × Ty) :
    (fieldCmp a b != .gt) → (fieldCmp b c != .gt) → (fieldCmp a c != .gt) := by
  intro hab hbc
  have hab' : fieldKey a ≤ fieldKey b := (fieldCmp_le_iff a b).mp hab
  have hbc' : fieldKey b ≤ fieldKey c := (fieldCmp_le_iff b c).mp hbc
  exact (fieldCmp_le_iff a c).mpr (Std.le_trans hab' hbc')

theorem fieldCmp_le_total (a b : String × Ty) :
    ((fieldCmp a b != .gt) || (fieldCmp b a != .gt)) = true := by
  rcases Std.le_total (a := fieldKey a) (b := fieldKey b) with h | h
  · simp [(fieldCmp_le_iff a b).mpr h]
  · simp [(fieldCmp_le_iff b a).mpr h]

theorem sortFields_sorted (fs : List (String × Ty)) :
    (sortFields fs).Pairwise (fun a b => fieldCmp a b != .gt) := by
  unfold sortFields
  exact List.pairwise_mergeSort fieldCmp_le_trans fieldCmp_le_total fs

theorem sortFields_eq_self {fs : List (String × Ty)}
    (hs : fs.Pairwise (fun a b => fieldCmp a b != .gt)) : sortFields fs = fs := by
  unfold sortFields
  exact List.mergeSort_of_pairwise hs

theorem normalizeFields_eq_self {fs : List (String × Ty)}
    (h : ∀ f ∈ fs, normalize f.2 = f.2) : normalizeFields fs = fs := by
  induction fs with
  | nil => simp [normalizeFields]
  | cons f rest ih =>
      obtain ⟨name, t⟩ := f
      have ht : normalize t = t := h (name, t) (by simp)
      have hrest : ∀ g ∈ rest, normalize g.2 = g.2 := fun g hg => h g (by simp [hg])
      simp [normalizeFields, ht, ih hrest]

end Ty
end Tartan

namespace Tartan

/-- A union member list is canonical when every member is normalized, no member
is a nested union, `bot` is absent, and the list is sorted and duplicate-free. -/
structure UnionCanon (xs : List Ty) : Prop where
  normal : ∀ t ∈ xs, Ty.normalize t = t
  noUnion : ∀ t ∈ xs, ∀ inner, t ≠ .union inner
  noBot : ∀ t ∈ xs, t ≠ .bot
  sorted : xs.Pairwise (fun a b => Ty.cmp a b != .gt)
  nodup : xs.Nodup

/-- An intersection member list is canonical when every member is normalized, no
member is a nested intersection, `top` is absent, and the list is sorted and
duplicate-free. -/
structure InterCanon (xs : List Ty) : Prop where
  normal : ∀ t ∈ xs, Ty.normalize t = t
  noInter : ∀ t ∈ xs, ∀ inner, t ≠ .inter inner
  noTop : ∀ t ∈ xs, t ≠ .top
  sorted : xs.Pairwise (fun a b => Ty.cmp a b != .gt)
  nodup : xs.Nodup

/-- A record field list is canonical when every field type is normalized and the fields are sorted
by the canonical field comparison. -/
structure RecordCanon (fs : List (String × Ty)) : Prop where
  normal : ∀ f ∈ fs, Ty.normalize f.2 = f.2
  sorted : fs.Pairwise (fun a b => Ty.fieldCmp a b != .gt)

theorem normalizeList_eq_self {xs : List Ty} (h : ∀ t ∈ xs, Ty.normalize t = t) :
    Ty.normalizeList xs = xs := by
  induction xs with
  | nil => simp [Ty.normalizeList]
  | cons x xs ih =>
      have hx : Ty.normalize x = x := h x (by simp)
      have hxs : ∀ t ∈ xs, Ty.normalize t = t := fun t ht => h t (by simp [ht])
      simp [Ty.normalizeList, hx, ih hxs]

theorem flattenUnions_eq_self {xs : List Ty}
    (h : ∀ t ∈ xs, ∀ inner, t ≠ .union inner) : Ty.flattenUnions xs = xs := by
  induction xs with
  | nil => simp [Ty.flattenUnions]
  | cons x xs ih =>
      have hx : Ty.flattenUnionOne x = [x] :=
        flattenUnionOne_eq_self (fun ⟨inner, hEq⟩ => h x (by simp) inner hEq)
      have hxs : ∀ t ∈ xs, ∀ inner, t ≠ .union inner :=
        fun t ht => h t (by simp [ht])
      rw [Ty.flattenUnions]
      simp [hx]
      exact ih hxs

theorem flattenIntersections_eq_self {xs : List Ty}
    (h : ∀ t ∈ xs, ∀ inner, t ≠ .inter inner) : Ty.flattenIntersections xs = xs := by
  induction xs with
  | nil => simp [Ty.flattenIntersections]
  | cons x xs ih =>
      have hx : Ty.flattenInterOne x = [x] :=
        flattenInterOne_eq_self (fun ⟨inner, hEq⟩ => h x (by simp) inner hEq)
      have hxs : ∀ t ∈ xs, ∀ inner, t ≠ .inter inner :=
        fun t ht => h t (by simp [ht])
      rw [Ty.flattenIntersections]
      simp [hx]
      exact ih hxs

theorem filterBots_eq_self {xs : List Ty} (h : ∀ t ∈ xs, t ≠ .bot) :
    Ty.filterBots xs = xs := by
  rw [Ty.filterBots, List.filter_eq_self]
  intro t ht
  simp [h t ht]

theorem filterTops_eq_self {xs : List Ty} (h : ∀ t ∈ xs, t ≠ .top) :
    Ty.filterTops xs = xs := by
  rw [Ty.filterTops, List.filter_eq_self]
  intro t ht
  simp [h t ht]

theorem unionCanon_filterBots_sortDedup {xs : List Ty} (h : UnionCanon xs) :
    UnionCanon (Ty.sortDedup (Ty.filterBots xs)) where
  normal t ht := h.normal t ((mem_filterBots.1 ((mem_sortDedup.1 ht))).1)
  noUnion t ht inner hEq :=
    h.noUnion t ((mem_filterBots.1 ((mem_sortDedup.1 ht))).1) inner hEq
  noBot _t ht := (mem_filterBots.1 ((mem_sortDedup.1 ht))).2
  sorted := Ty.sortDedup_sorted _
  nodup := Ty.sortDedup_nodup _

theorem interCanon_filterTops_sortDedup {xs : List Ty} (h : InterCanon xs) :
    InterCanon (Ty.sortDedup (Ty.filterTops xs)) where
  normal t ht := h.normal t ((mem_filterTops.1 ((mem_sortDedup.1 ht))).1)
  noInter t ht inner hEq :=
    h.noInter t ((mem_filterTops.1 ((mem_sortDedup.1 ht))).1) inner hEq
  noTop _t ht := (mem_filterTops.1 ((mem_sortDedup.1 ht))).2
  sorted := Ty.sortDedup_sorted _
  nodup := Ty.sortDedup_nodup _

theorem canonicalUnion_any_top_false {xs : List Ty} (h : ∀ t ∈ xs, t ≠ .top) :
    xs.any (fun t => t == .top) = false := by
  rw [List.any_eq_false]
  intro t ht hbeq
  exact h t ht (by simpa [beq_iff_eq] using hbeq)

theorem canonicalInter_any_bot_false {xs : List Ty} (h : ∀ t ∈ xs, t ≠ .bot) :
    xs.any (fun t => t == .bot) = false := by
  rw [List.any_eq_false]
  intro t ht hbeq
  exact h t ht (by simpa [beq_iff_eq] using hbeq)

theorem canonicalUnion_eq_union {xs : List Ty} (h : UnionCanon xs)
    (htop : ∀ t ∈ xs, t ≠ .top) (x y : Ty) (ys : List Ty) (hxs : xs = x :: y :: ys) :
    Ty.canonicalUnion xs = .union xs := by
  subst hxs
  unfold Ty.canonicalUnion
  rw [ite_eq_right (by simp [canonicalUnion_any_top_false htop])]
  rw [filterBots_eq_self h.noBot, Ty.sortDedup_eq_self h.sorted h.nodup]

theorem canonicalInter_eq_inter {xs : List Ty} (h : InterCanon xs)
    (hbot : ∀ t ∈ xs, t ≠ .bot) (x y : Ty) (ys : List Ty) (hxs : xs = x :: y :: ys) :
    Ty.canonicalInter xs = .inter xs := by
  subst hxs
  unfold Ty.canonicalInter
  rw [ite_eq_right (by simp [canonicalInter_any_bot_false hbot])]
  rw [filterTops_eq_self h.noTop, Ty.sortDedup_eq_self h.sorted h.nodup]

theorem normalize_canonicalUnion {xs : List Ty} (h : UnionCanon xs) :
    Ty.normalize (Ty.canonicalUnion xs) = Ty.canonicalUnion xs := by
  by_cases htop : ∃ t ∈ xs, t = .top
  · rcases htop with ⟨t, ht, hEq⟩
    have hany : xs.any (fun t => t == .top) = true :=
      List.any_eq_true.mpr ⟨t, ht, by simp [hEq]⟩
    unfold Ty.canonicalUnion
    rw [ite_eq_left (by simpa using hany)]
    simp [Ty.normalize]
  · have hnotop : ∀ t ∈ xs, t ≠ .top := by
      intro t ht hEq
      exact htop ⟨t, ht, hEq⟩
    cases xs with
    | nil =>
        simp [Ty.canonicalUnion, Ty.normalize, Ty.filterBots, Ty.sortDedup, canonicalUnion_any_top_false hnotop]
    | cons x xs =>
        cases xs with
        | nil =>
            have hx : Ty.normalize x = x := h.normal x (by simp)
            unfold Ty.canonicalUnion
            rw [ite_eq_right (by simp [canonicalUnion_any_top_false hnotop])]
            rw [filterBots_eq_self h.noBot, Ty.sortDedup_eq_self h.sorted h.nodup]
            simp [hx]
        | cons y ys =>
            have hcanon : Ty.canonicalUnion (x :: y :: ys) = .union (x :: y :: ys) :=
              canonicalUnion_eq_union h hnotop x y ys rfl
            have hnorm : Ty.normalizeList (x :: y :: ys) = x :: y :: ys :=
              normalizeList_eq_self h.normal
            have hflat : Ty.flattenUnions (x :: y :: ys) = x :: y :: ys :=
              flattenUnions_eq_self h.noUnion
            rw [hcanon]
            simp [Ty.normalize, Ty.normalizeUnion, hnorm, hflat, hcanon]

theorem normalize_canonicalInter {xs : List Ty} (h : InterCanon xs) :
    Ty.normalize (Ty.canonicalInter xs) = Ty.canonicalInter xs := by
  by_cases hbot : ∃ t ∈ xs, t = .bot
  · rcases hbot with ⟨t, ht, hEq⟩
    have hany : xs.any (fun t => t == .bot) = true :=
      List.any_eq_true.mpr ⟨t, ht, by simp [hEq]⟩
    unfold Ty.canonicalInter
    rw [ite_eq_left (by simpa using hany)]
    simp [Ty.normalize]
  · have hnotbot : ∀ t ∈ xs, t ≠ .bot := by
      intro t ht hEq
      exact hbot ⟨t, ht, hEq⟩
    cases xs with
    | nil =>
        simp [Ty.canonicalInter, Ty.normalize, Ty.filterTops, Ty.sortDedup, canonicalInter_any_bot_false hnotbot]
    | cons x xs =>
        cases xs with
        | nil =>
            have hx : Ty.normalize x = x := h.normal x (by simp)
            unfold Ty.canonicalInter
            rw [ite_eq_right (by simp [canonicalInter_any_bot_false hnotbot])]
            rw [filterTops_eq_self h.noTop, Ty.sortDedup_eq_self h.sorted h.nodup]
            simp [hx]
        | cons y ys =>
            have hcanon : Ty.canonicalInter (x :: y :: ys) = .inter (x :: y :: ys) :=
              canonicalInter_eq_inter h hnotbot x y ys rfl
            have hnorm : Ty.normalizeList (x :: y :: ys) = x :: y :: ys :=
              normalizeList_eq_self h.normal
            have hflat : Ty.flattenIntersections (x :: y :: ys) = x :: y :: ys :=
              flattenIntersections_eq_self h.noInter
            rw [hcanon]
            simp [Ty.normalize, Ty.normalizeInter, hnorm, hflat, hcanon]

end Tartan

namespace Tartan

/-- A flattened union list whose members are already normalized and not nested unions. -/
structure UnionFlat (xs : List Ty) : Prop where
  normal : ∀ t ∈ xs, Ty.normalize t = t
  noUnion : ∀ t ∈ xs, ∀ inner, t ≠ .union inner

/-- A flattened intersection list whose members are already normalized and not nested intersections. -/
structure InterFlat (xs : List Ty) : Prop where
  normal : ∀ t ∈ xs, Ty.normalize t = t
  noInter : ∀ t ∈ xs, ∀ inner, t ≠ .inter inner

theorem unionFlat_filterBots_sortDedup {xs : List Ty} (h : UnionFlat xs) :
    UnionCanon (Ty.sortDedup (Ty.filterBots xs)) where
  normal t ht := h.normal t ((mem_filterBots.1 ((mem_sortDedup.1 ht))).1)
  noUnion t ht inner hEq :=
    h.noUnion t ((mem_filterBots.1 ((mem_sortDedup.1 ht))).1) inner hEq
  noBot _t ht := (mem_filterBots.1 ((mem_sortDedup.1 ht))).2
  sorted := Ty.sortDedup_sorted _
  nodup := Ty.sortDedup_nodup _

theorem interFlat_filterTops_sortDedup {xs : List Ty} (h : InterFlat xs) :
    InterCanon (Ty.sortDedup (Ty.filterTops xs)) where
  normal t ht := h.normal t ((mem_filterTops.1 ((mem_sortDedup.1 ht))).1)
  noInter t ht inner hEq :=
    h.noInter t ((mem_filterTops.1 ((mem_sortDedup.1 ht))).1) inner hEq
  noTop _t ht := (mem_filterTops.1 ((mem_sortDedup.1 ht))).2
  sorted := Ty.sortDedup_sorted _
  nodup := Ty.sortDedup_nodup _

theorem canonicalUnion_eq_canonicalUnion_filter {xs : List Ty} (h : UnionFlat xs) :
    Ty.canonicalUnion xs = Ty.canonicalUnion (Ty.sortDedup (Ty.filterBots xs)) := by
  let ys := Ty.sortDedup (Ty.filterBots xs)
  have hys : UnionCanon ys := unionFlat_filterBots_sortDedup h
  by_cases htop : xs.any (fun t => t == .top) = true
  · have hys_top : ys.any (fun t => t == .top) = true := by
      rcases List.any_eq_true.mp htop with ⟨t, ht, hbeq⟩
      have hteq : t = .top := by simpa [beq_iff_eq] using hbeq
      have htys : t ∈ ys := (mem_sortDedup).2 ((mem_filterBots).2 ⟨ht, by simp [hteq]⟩)
      exact List.any_eq_true.mpr ⟨t, htys, by simp [hteq]⟩
    unfold Ty.canonicalUnion
    rw [ite_eq_left (by simpa using htop), ite_eq_left (by simpa using hys_top)]
  · have hys_top : ys.any (fun t => t == .top) = false := by
      rw [List.any_eq_false]
      intro t ht hbeq
      have hx : t ∈ xs := (mem_filterBots.1 ((mem_sortDedup.1 ht))).1
      exact htop (List.any_eq_true.mpr ⟨t, hx, hbeq⟩)
    unfold Ty.canonicalUnion
    rw [ite_eq_right htop]
    rw [hys_top]
    simp
    have hfilter : Ty.filterBots ys = ys := filterBots_eq_self hys.noBot
    have hsort : Ty.sortDedup ys = ys := Ty.sortDedup_eq_self hys.sorted hys.nodup
    rw [hfilter, hsort]

theorem canonicalInter_eq_canonicalInter_filter {xs : List Ty} (h : InterFlat xs) :
    Ty.canonicalInter xs = Ty.canonicalInter (Ty.sortDedup (Ty.filterTops xs)) := by
  let ys := Ty.sortDedup (Ty.filterTops xs)
  have hys : InterCanon ys := interFlat_filterTops_sortDedup h
  by_cases hbot : xs.any (fun t => t == .bot) = true
  · have hys_bot : ys.any (fun t => t == .bot) = true := by
      rcases List.any_eq_true.mp hbot with ⟨t, ht, hbeq⟩
      have hteq : t = .bot := by simpa [beq_iff_eq] using hbeq
      have htys : t ∈ ys := (mem_sortDedup).2 ((mem_filterTops).2 ⟨ht, by simp [hteq]⟩)
      exact List.any_eq_true.mpr ⟨t, htys, by simp [hteq]⟩
    unfold Ty.canonicalInter
    rw [ite_eq_left (by simpa using hbot), ite_eq_left (by simpa using hys_bot)]
  · have hys_bot : ys.any (fun t => t == .bot) = false := by
      rw [List.any_eq_false]
      intro t ht hbeq
      have hx : t ∈ xs := (mem_filterTops.1 ((mem_sortDedup.1 ht))).1
      exact hbot (List.any_eq_true.mpr ⟨t, hx, hbeq⟩)
    unfold Ty.canonicalInter
    rw [ite_eq_right hbot]
    rw [hys_bot]
    simp
    have hfilter : Ty.filterTops ys = ys := filterTops_eq_self hys.noTop
    have hsort : Ty.sortDedup ys = ys := Ty.sortDedup_eq_self hys.sorted hys.nodup
    rw [hfilter, hsort]

theorem normalize_canonicalUnion_flat {xs : List Ty} (h : UnionFlat xs) :
    Ty.normalize (Ty.canonicalUnion xs) = Ty.canonicalUnion xs := by
  let ys := Ty.sortDedup (Ty.filterBots xs)
  have hys : UnionCanon ys := unionFlat_filterBots_sortDedup h
  rw [canonicalUnion_eq_canonicalUnion_filter h]
  exact normalize_canonicalUnion hys

theorem normalize_canonicalInter_flat {xs : List Ty} (h : InterFlat xs) :
    Ty.normalize (Ty.canonicalInter xs) = Ty.canonicalInter xs := by
  let ys := Ty.sortDedup (Ty.filterTops xs)
  have hys : InterCanon ys := interFlat_filterTops_sortDedup h
  rw [canonicalInter_eq_canonicalInter_filter h]
  exact normalize_canonicalInter hys

end Tartan

namespace Tartan

theorem mem_flattenUnionOne_canonicalUnion {xs : List Ty} {t : Ty} (h : UnionFlat xs)
    (ht : t ∈ Ty.flattenUnionOne (Ty.canonicalUnion xs)) :
    t ∈ xs ∨ t = .top ∨ t = .bot := by
  unfold Ty.canonicalUnion at ht
  by_cases hany : xs.any (fun t => t == .top) = true
  · rw [ite_eq_left (by simpa using hany)] at ht
    have ht' : t = .top := by simpa [Ty.flattenUnionOne] using ht
    exact Or.inr (Or.inl ht')
  · rw [ite_eq_right hany] at ht
    match hfinal : Ty.sortDedup (Ty.filterBots xs) with
    | [] =>
        have ht' : t = .bot := by simpa [Ty.flattenUnionOne, hfinal] using ht
        exact Or.inr (Or.inr ht')
    | [u] =>
        have hu : u ∈ xs := (mem_filterBots.1 ((mem_sortDedup.1 (by simp [hfinal])))).1
        have hnot : ¬ ∃ inner : List Ty, u = .union inner :=
          fun ⟨inner, hEq⟩ => h.noUnion u hu inner hEq
        have hsingle : Ty.flattenUnionOne u = [u] := flattenUnionOne_eq_self hnot
        have htu : t = u := by simpa [hfinal, hsingle] using ht
        exact Or.inl (by simpa [htu] using hu)
    | u :: v :: rest =>
        have htu : t ∈ u :: v :: rest := by simpa [Ty.flattenUnionOne, hfinal] using ht
        have hu : t ∈ xs := (mem_filterBots.1 ((mem_sortDedup.1 (by simpa [hfinal] using htu)))).1
        exact Or.inl hu

theorem flattenUnionOne_canonicalUnion_flat {xs : List Ty} (h : UnionFlat xs) :
    UnionFlat (Ty.flattenUnionOne (Ty.canonicalUnion xs)) where
  normal t ht := by
    rcases mem_flattenUnionOne_canonicalUnion h ht with hx | rfl | rfl
    · exact h.normal t hx
    · simp [Ty.normalize]
    · simp [Ty.normalize]
  noUnion t ht inner hEq := by
    rcases mem_flattenUnionOne_canonicalUnion h ht with hx | rfl | rfl
    · exact h.noUnion t hx inner hEq
    · simp at hEq
    · simp at hEq

theorem mem_flattenInterOne_canonicalInter {xs : List Ty} {t : Ty} (h : InterFlat xs)
    (ht : t ∈ Ty.flattenInterOne (Ty.canonicalInter xs)) :
    t ∈ xs ∨ t = .top ∨ t = .bot := by
  unfold Ty.canonicalInter at ht
  by_cases hany : xs.any (fun t => t == .bot) = true
  · rw [ite_eq_left (by simpa using hany)] at ht
    have ht' : t = .bot := by simpa [Ty.flattenInterOne] using ht
    exact Or.inr (Or.inr ht')
  · rw [ite_eq_right hany] at ht
    match hfinal : Ty.sortDedup (Ty.filterTops xs) with
    | [] =>
        have ht' : t = .top := by simpa [Ty.flattenInterOne, hfinal] using ht
        exact Or.inr (Or.inl ht')
    | [u] =>
        have hu : u ∈ xs := (mem_filterTops.1 ((mem_sortDedup.1 (by simp [hfinal])))).1
        have hnot : ¬ ∃ inner : List Ty, u = .inter inner :=
          fun ⟨inner, hEq⟩ => h.noInter u hu inner hEq
        have hsingle : Ty.flattenInterOne u = [u] := flattenInterOne_eq_self hnot
        have htu : t = u := by simpa [hfinal, hsingle] using ht
        exact Or.inl (by simpa [htu] using hu)
    | u :: v :: rest =>
        have htu : t ∈ u :: v :: rest := by simpa [Ty.flattenInterOne, hfinal] using ht
        have hu : t ∈ xs := (mem_filterTops.1 ((mem_sortDedup.1 (by simpa [hfinal] using htu)))).1
        exact Or.inl hu

theorem flattenInterOne_canonicalInter_flat {xs : List Ty} (h : InterFlat xs) :
    InterFlat (Ty.flattenInterOne (Ty.canonicalInter xs)) where
  normal t ht := by
    rcases mem_flattenInterOne_canonicalInter h ht with hx | rfl | rfl
    · exact h.normal t hx
    · simp [Ty.normalize]
    · simp [Ty.normalize]
  noInter t ht inner hEq := by
    rcases mem_flattenInterOne_canonicalInter h ht with hx | rfl | rfl
    · exact h.noInter t hx inner hEq
    · simp at hEq
    · simp at hEq

end Tartan
