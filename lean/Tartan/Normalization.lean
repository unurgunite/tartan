/-
  TARTAN — Normalization metatheory.

  This module proves that the canonical normal form is equivalent to the
  source type and that subtyping is transitive and closed under pointwise
  list subtyping.
-/
import Tartan.Subtyping

namespace Tartan

/-! ### Canonical list helpers -/

/-- Membership in a union list after dropping `bot`. -/
theorem mem_filterBots {xs : List Ty} {x : Ty} :
    x ∈ Ty.filterBots xs ↔ x ∈ xs ∧ x ≠ Ty.bot := by
  simp [Ty.filterBots, List.mem_filter, bne_iff_ne]

/-- Membership in an intersection list after dropping `top`. -/
theorem mem_filterTops {xs : List Ty} {x : Ty} :
    x ∈ Ty.filterTops xs ↔ x ∈ xs ∧ x ≠ Ty.top := by
  simp [Ty.filterTops, List.mem_filter, bne_iff_ne]

/-- Membership is preserved by sorting and deduplication. -/
theorem mem_sortDedup {xs : List Ty} {x : Ty} :
    x ∈ Ty.sortDedup xs ↔ x ∈ xs := by
  simp [Ty.sortDedup, List.mem_mergeSort, List.mem_eraseDups]

/-- A non-union type flattens to its singleton list. -/
theorem flattenUnionOne_eq_self {t : Ty} (h : ¬ ∃ inner : List Ty, t = .union inner) :
    Ty.flattenUnionOne t = [t] := by
  cases t with
  | union inner => exact False.elim (h ⟨inner, rfl⟩)
  | _ => rfl

/-- A non-intersection type flattens to its singleton list. -/
theorem flattenInterOne_eq_self {t : Ty} (h : ¬ ∃ inner : List Ty, t = .inter inner) :
    Ty.flattenInterOne t = [t] := by
  cases t with
  | inter inner => exact False.elim (h ⟨inner, rfl⟩)
  | _ => rfl

/-- An element of a flattened union is below the original union. -/
theorem subtype_flattenUnionOne {x y : Ty} (h : x ∈ Ty.flattenUnionOne y) :
    Subtype x y := by
  by_cases hy : ∃ inner : List Ty, y = .union inner
  · rcases hy with ⟨inner, rfl⟩
    exact Subtype.union_sup h
  · have hsingle := flattenUnionOne_eq_self hy
    have hxy : x = y := by simpa [hsingle] using h
    rw [hxy]
    exact Subtype.refl y

/-- An intersection is below every element of its flattened form. -/
theorem subtype_flattenInterOne {x y : Ty} (h : x ∈ Ty.flattenInterOne y) :
    Subtype y x := by
  by_cases hy : ∃ inner : List Ty, y = .inter inner
  · rcases hy with ⟨inner, rfl⟩
    exact Subtype.inter_elim h
  · have hsingle := flattenInterOne_eq_self hy
    have hxy : x = y := by simpa [hsingle] using h
    rw [hxy]
    exact Subtype.refl y

/-! ### Canonical union and intersection -/

/-- Every member of a flattened union list is below the canonical union. -/
theorem canonicalUnion_subtype_of_mem {xs : List Ty} {x : Ty} (hx : x ∈ xs) :
    Subtype x (Ty.canonicalUnion xs) := by
  unfold Ty.canonicalUnion
  by_cases htop : xs.any (fun t => t == .top) = true
  · rw [ite_eq_left (by simpa using htop)]
    exact Subtype.top_r x
  · rw [ite_eq_right (by simpa using htop)]
    match hfinal : Ty.sortDedup (Ty.filterBots xs) with
    | [] =>
        by_cases hxbot : x = .bot
        · subst hxbot
          exact Subtype.bot_l .bot
        · exfalso
          have hxfiltered : x ∈ Ty.filterBots xs := (mem_filterBots).2 ⟨hx, hxbot⟩
          have hxfinal : x ∈ Ty.sortDedup (Ty.filterBots xs) := (mem_sortDedup).2 hxfiltered
          simp [hfinal] at hxfinal
    | [u] =>
        by_cases hxbot : x = .bot
        · subst hxbot
          exact Subtype.bot_l u
        · have hxfiltered : x ∈ Ty.filterBots xs := (mem_filterBots).2 ⟨hx, hxbot⟩
          have hxfinal : x ∈ Ty.sortDedup (Ty.filterBots xs) := (mem_sortDedup).2 hxfiltered
          have hxu : x = u := by simpa [hfinal] using hxfinal
          rw [hxu]
          exact Subtype.refl u
    | u :: v :: rest =>
        by_cases hxbot : x = .bot
        · subst hxbot
          exact Subtype.bot_l _
        · have hxfiltered : x ∈ Ty.filterBots xs := (mem_filterBots).2 ⟨hx, hxbot⟩
          have hxfinal : x ∈ Ty.sortDedup (Ty.filterBots xs) := (mem_sortDedup).2 hxfiltered
          have hxmem : x ∈ u :: v :: rest := by simpa [hfinal] using hxfinal
          exact Subtype.union_sup hxmem

/-- A canonical union is below any common upper bound of its members. -/
theorem canonicalUnion_subtype {xs : List Ty} {u : Ty}
    (h : ∀ x : Ty, x ∈ xs → Subtype x u) : Subtype (Ty.canonicalUnion xs) u := by
  unfold Ty.canonicalUnion
  by_cases htop : xs.any (fun t => t == .top) = true
  · rw [ite_eq_left (by simpa using htop)]
    rcases List.any_eq_true.mp htop with ⟨x, hx, hxbeq⟩
    have hxeq : x = .top := by simpa using hxbeq
    subst hxeq
    exact h .top hx
  · rw [ite_eq_right (by simpa using htop)]
    match hfinal : Ty.sortDedup (Ty.filterBots xs) with
    | [] => exact Subtype.bot_l u
    | [x] =>
        have hxfinal : x ∈ Ty.sortDedup (Ty.filterBots xs) := by simp [hfinal]
        have hxfiltered : x ∈ Ty.filterBots xs := (mem_sortDedup).1 hxfinal
        have hxmem : x ∈ xs := ((mem_filterBots).1 hxfiltered).1
        exact h x hxmem
    | x :: y :: rest =>
        exact Subtype.union_elim (fun z hz => by
          have hzfinal : z ∈ Ty.sortDedup (Ty.filterBots xs) := by simpa [hfinal] using hz
          have hzfiltered : z ∈ Ty.filterBots xs := (mem_sortDedup).1 hzfinal
          have hzmem : z ∈ xs := ((mem_filterBots).1 hzfiltered).1
          exact h z hzmem)

/-- A canonical intersection is below every member of its flattened list. -/
theorem canonicalInter_subtype_of_mem {xs : List Ty} {x : Ty} (hx : x ∈ xs) :
    Subtype (Ty.canonicalInter xs) x := by
  unfold Ty.canonicalInter
  by_cases hbot : xs.any (fun t => t == .bot) = true
  · rw [ite_eq_left (by simpa using hbot)]
    exact Subtype.bot_l x
  · rw [ite_eq_right (by simpa using hbot)]
    match hfinal : Ty.sortDedup (Ty.filterTops xs) with
    | [] =>
        by_cases hxtop : x = .top
        · subst hxtop
          exact Subtype.top_r .top
        · exfalso
          have hxfiltered : x ∈ Ty.filterTops xs := (mem_filterTops).2 ⟨hx, hxtop⟩
          have hxfinal : x ∈ Ty.sortDedup (Ty.filterTops xs) := (mem_sortDedup).2 hxfiltered
          simp [hfinal] at hxfinal
    | [u] =>
        by_cases hxtop : x = .top
        · subst hxtop
          exact Subtype.top_r u
        · have hxfiltered : x ∈ Ty.filterTops xs := (mem_filterTops).2 ⟨hx, hxtop⟩
          have hxfinal : x ∈ Ty.sortDedup (Ty.filterTops xs) := (mem_sortDedup).2 hxfiltered
          have hxu : x = u := by simpa [hfinal] using hxfinal
          rw [hxu]
          exact Subtype.refl u
    | u :: v :: rest =>
        by_cases hxtop : x = .top
        · subst hxtop
          exact Subtype.top_r _
        · have hxfiltered : x ∈ Ty.filterTops xs := (mem_filterTops).2 ⟨hx, hxtop⟩
          have hxfinal : x ∈ Ty.sortDedup (Ty.filterTops xs) := (mem_sortDedup).2 hxfiltered
          have hxmem : x ∈ u :: v :: rest := by simpa [hfinal] using hxfinal
          exact Subtype.inter_elim hxmem

/-- A type below every member of a flattened list is below the canonical intersection. -/
theorem canonicalInter_subtype {xs : List Ty} {u : Ty}
    (h : ∀ x : Ty, x ∈ xs → Subtype u x) : Subtype u (Ty.canonicalInter xs) := by
  unfold Ty.canonicalInter
  by_cases hbot : xs.any (fun t => t == .bot) = true
  · rw [ite_eq_left (by simpa using hbot)]
    rcases List.any_eq_true.mp hbot with ⟨x, hx, hxbeq⟩
    have hxeq : x = .bot := by simpa using hxbeq
    subst hxeq
    exact h .bot hx
  · rw [ite_eq_right (by simpa using hbot)]
    match hfinal : Ty.sortDedup (Ty.filterTops xs) with
    | [] => exact Subtype.top_r u
    | [x] =>
        have hxfinal : x ∈ Ty.sortDedup (Ty.filterTops xs) := by simp [hfinal]
        have hxfiltered : x ∈ Ty.filterTops xs := (mem_sortDedup).1 hxfinal
        have hxmem : x ∈ xs := ((mem_filterTops).1 hxfiltered).1
        exact h x hxmem
    | x :: y :: rest =>
        exact Subtype.inter_intro (fun z hz => by
          have hzfinal : z ∈ Ty.sortDedup (Ty.filterTops xs) := by simpa [hfinal] using hz
          have hzfiltered : z ∈ Ty.filterTops xs := (mem_sortDedup).1 hzfinal
          have hzmem : z ∈ xs := ((mem_filterTops).1 hzfiltered).1
          exact h z hzmem)

/-! ### List normalization -/

/-- A normalized list contains exactly the normal forms of the source members. -/
theorem mem_normalizeList {x : Ty} {xs : List Ty} (h : x ∈ Ty.normalizeList xs) :
    ∃ y : Ty, y ∈ xs ∧ x = Ty.normalize y := by
  induction xs with
  | nil => simp [Ty.normalizeList] at h
  | cons y ys ih =>
      simp [Ty.normalizeList] at h
      rcases h with rfl | h
      · exact ⟨y, by simp, rfl⟩
      · rcases ih h with ⟨z, hz, rfl⟩
        exact ⟨z, by simp [hz], rfl⟩

/-- Normalization maps every member of a list into the normalized list. -/
theorem normalizeList_mem {x : Ty} {xs : List Ty} (h : x ∈ xs) :
    Ty.normalize x ∈ Ty.normalizeList xs := by
  induction xs with
  | nil => simp at h
  | cons y ys ih =>
      simp [Ty.normalizeList] at h ⊢
      rcases h with rfl | h
      · exact Or.inl rfl
      · exact Or.inr (ih h)

/-! ### Pointwise list subtyping -/

/-- Member projection for pointwise list subtyping. -/
theorem subtypeList_mem : ∀ {xs ys : List Ty}, SubtypeList xs ys →
    (∀ x : Ty, x ∈ xs → ∃ y : Ty, y ∈ ys ∧ Subtype x y) ∧
    (∀ y : Ty, y ∈ ys → ∃ x : Ty, x ∈ xs ∧ Subtype x y)
  | _, _, .nil => by
      constructor <;> simp
  | _, _, .cons hhead htail => by
      have ih := subtypeList_mem htail
      constructor
      · intro x hx
        rcases List.mem_cons.mp hx with rfl | hx
        · exact ⟨_, List.mem_cons_self, hhead⟩
        · rcases ih.1 x hx with ⟨y, hy, hxy⟩
          exact ⟨y, List.mem_cons_of_mem _ hy, hxy⟩
      · intro y hy
        rcases List.mem_cons.mp hy with rfl | hy
        · exact ⟨_, List.mem_cons_self, hhead⟩
        · rcases ih.2 y hy with ⟨x, hx, hxy⟩
          exact ⟨x, List.mem_cons_of_mem _ hx, hxy⟩

/-! ### Union and intersection soundness -/

/-- A union is equivalent to its canonical form. -/
theorem normalizeUnion_sound (members : List Ty)
    (hlist : SubtypeList members (Ty.normalizeList members) ∧
      SubtypeList (Ty.normalizeList members) members) :
    Subtype (.union members) (Ty.normalizeUnion members) ∧
    Subtype (Ty.normalizeUnion members) (.union members) := by
  let flat := Ty.flattenUnions (Ty.normalizeList members)
  have hflat_canon : ∀ x : Ty, x ∈ Ty.normalizeList members →
      Subtype x (Ty.canonicalUnion flat) := by
    intro x hx
    by_cases hxunion : ∃ inner : List Ty, x = .union inner
    · rcases hxunion with ⟨inner, rfl⟩
      exact Subtype.union_elim (fun t ht =>
        canonicalUnion_subtype_of_mem (List.mem_flatMap_of_mem hx ht))
    · have hsingle := flattenUnionOne_eq_self hxunion
      have hxflat : x ∈ flat := List.mem_flatMap_of_mem hx (by simp [hsingle])
      exact canonicalUnion_subtype_of_mem hxflat
  have hforward : Subtype (.union members) (Ty.canonicalUnion flat) :=
    Subtype.union_elim (fun m hm => by
      rcases (subtypeList_mem hlist.1).1 m hm with ⟨x, hx, hmx⟩
      exact Subtype.trans hmx (hflat_canon x hx))
  have hreverse : Subtype (Ty.canonicalUnion flat) (.union members) := by
    apply canonicalUnion_subtype
    intro x hx
    rcases List.mem_flatMap.mp hx with ⟨y, hy, hxy⟩
    have hxy' : Subtype x y := subtype_flattenUnionOne hxy
    rcases (subtypeList_mem hlist.2).1 y hy with ⟨m, hm, hym⟩
    exact Subtype.trans hxy' (Subtype.trans hym (Subtype.union_sup hm))
  exact ⟨by simpa [Ty.normalizeUnion, flat] using hforward,
    by simpa [Ty.normalizeUnion, flat] using hreverse⟩

/-- An intersection is equivalent to its canonical form. -/
theorem normalizeInter_sound (members : List Ty)
    (hlist : SubtypeList members (Ty.normalizeList members) ∧
      SubtypeList (Ty.normalizeList members) members) :
    Subtype (.inter members) (Ty.normalizeInter members) ∧
    Subtype (Ty.normalizeInter members) (.inter members) := by
  let flat := Ty.flattenIntersections (Ty.normalizeList members)
  have hflat_canon : ∀ x : Ty, x ∈ flat → Subtype (.inter members) x := by
    intro x hx
    rcases List.mem_flatMap.mp hx with ⟨y, hy, hxy⟩
    rcases (subtypeList_mem hlist.1).2 y hy with ⟨m, hm, hmy⟩
    have hyx : Subtype y x := subtype_flattenInterOne hxy
    exact Subtype.trans (Subtype.inter_elim hm) (Subtype.trans hmy hyx)
  have hforward : Subtype (.inter members) (Ty.canonicalInter flat) :=
    canonicalInter_subtype hflat_canon
  have hreverse : Subtype (Ty.canonicalInter flat) (.inter members) := by
    apply Subtype.inter_intro
    intro m hm
    rcases (subtypeList_mem hlist.2).2 m hm with ⟨y, hy, hym⟩
    have hcanon_y : Subtype (Ty.canonicalInter flat) y := by
      by_cases hyinter : ∃ inner : List Ty, y = .inter inner
      · rcases hyinter with ⟨inner, rfl⟩
        exact Subtype.inter_intro (fun t ht =>
          canonicalInter_subtype_of_mem (List.mem_flatMap_of_mem hy ht))
      · have hsingle := flattenInterOne_eq_self hyinter
        have hyflat : y ∈ flat := List.mem_flatMap_of_mem hy (by simp [hsingle])
        exact canonicalInter_subtype_of_mem hyflat
    exact Subtype.trans hcanon_y hym
  exact ⟨by simpa [Ty.normalizeInter, flat] using hforward,
    by simpa [Ty.normalizeInter, flat] using hreverse⟩

/-! ### Records -/

/-- A field of the normalized field list comes from a field of the original list. -/
theorem mem_normalizeFields {fs : List (String × Ty)} {f : String × Ty}
    (h : f ∈ Ty.normalizeFields fs) : ∃ g ∈ fs, f = (g.1, Ty.normalize g.2) := by
  induction fs with
  | nil => simp [Ty.normalizeFields] at h
  | cons g rest ih =>
      obtain ⟨name, t⟩ := g
      simp [Ty.normalizeFields] at h
      rcases h with h | h
      · exact ⟨(name, t), by simp, by simp [h]⟩
      · obtain ⟨g', hg', rfl⟩ := ih h
        exact ⟨g', by simp [hg'], rfl⟩

/-- Every field of the original list appears, normalized, in the normalized field list. -/
theorem mem_normalizeFields_of_mem {fs : List (String × Ty)} {name : String} {t : Ty}
    (h : (name, t) ∈ fs) : (name, Ty.normalize t) ∈ Ty.normalizeFields fs := by
  induction fs with
  | nil => simp at h
  | cons g rest ih =>
      obtain ⟨name', t'⟩ := g
      simp at h ⊢
      rcases h with ⟨rfl, rfl⟩ | h
      · simp [Ty.normalizeFields]
      · simp [Ty.normalizeFields, ih h]

/-- Sorting a field list preserves membership. -/
theorem mem_sortFields_iff {fs : List (String × Ty)} {f : String × Ty} :
    f ∈ Ty.sortFields fs ↔ f ∈ fs := by
  unfold Ty.sortFields
  exact List.mem_mergeSort

/-- A record subtype from a pointwise witness. -/
theorem recordSubtype_of_forall {fs gs : List (String × Ty)}
    (h : ∀ name t', (name, t') ∈ gs → ∃ t, (name, t) ∈ fs ∧ Subtype t t') :
    RecordSubtype fs gs := by
  induction gs with
  | nil => exact .nil fs
  | cons g rest ih =>
      obtain ⟨name, t'⟩ := g
      obtain ⟨t, hmem, hsub⟩ := h name t' (by simp)
      exact .cons hmem hsub (ih (fun n u hu => h n u (by simp [hu])))

/-- Pointwise characterization of record subtyping. -/
theorem recordSubtype_iff {fs gs : List (String × Ty)} :
    RecordSubtype fs gs ↔
      ∀ name t', (name, t') ∈ gs → ∃ t, (name, t) ∈ fs ∧ Subtype t t' := by
  constructor
  · intro h
    revert h
    induction gs with
    | nil =>
        intro h name t' ht'
        simp at ht'
    | cons g rest ih =>
        obtain ⟨name', t'⟩ := g
        intro h name t ht
        simp only [List.mem_cons, Prod.mk.injEq] at ht
        cases h with
        | cons hmem hsub hrest =>
            rcases ht with ⟨rfl, rfl⟩ | ht
            · exact ⟨_, hmem, hsub⟩
            · exact ih hrest name t ht
  · intro h
    induction gs with
    | nil => exact .nil fs
    | cons g rest ih =>
        obtain ⟨name, t'⟩ := g
        obtain ⟨t, hmem, hsub⟩ := h name t' (by simp)
        exact .cons hmem hsub (ih (fun n u hu => h n u (by simp [hu])))

/-! ### Normalization is sound -/

/- Every type is equivalent to its canonical normal form. -/
mutual
  theorem normalize_sound : ∀ t : Ty,
      Subtype t (Ty.normalize t) ∧ Subtype (Ty.normalize t) t
    | .bot => by
        simpa [Ty.normalize] using
          (show Subtype .bot .bot ∧ Subtype .bot .bot from
            ⟨Subtype.refl .bot, Subtype.refl .bot⟩)
    | .top => by
        simpa [Ty.normalize] using
          (show Subtype .top .top ∧ Subtype .top .top from
            ⟨Subtype.refl .top, Subtype.refl .top⟩)
    | .nilTy => by
        simpa [Ty.normalize] using
          (show Subtype .nilTy .nilTy ∧ Subtype .nilTy .nilTy from
            ⟨Subtype.refl .nilTy, Subtype.refl .nilTy⟩)
    | .boolTy => by
        simpa [Ty.normalize] using
          (show Subtype .boolTy .boolTy ∧ Subtype .boolTy .boolTy from
            ⟨Subtype.refl .boolTy, Subtype.refl .boolTy⟩)
    | .intTy => by
        simpa [Ty.normalize] using
          (show Subtype .intTy .intTy ∧ Subtype .intTy .intTy from
            ⟨Subtype.refl .intTy, Subtype.refl .intTy⟩)
    | .floatTy => by
        simpa [Ty.normalize] using
          (show Subtype .floatTy .floatTy ∧ Subtype .floatTy .floatTy from
            ⟨Subtype.refl .floatTy, Subtype.refl .floatTy⟩)
    | .stringTy => by
        simpa [Ty.normalize] using
          (show Subtype .stringTy .stringTy ∧ Subtype .stringTy .stringTy from
            ⟨Subtype.refl .stringTy, Subtype.refl .stringTy⟩)
    | .symbolTy => by
        simpa [Ty.normalize] using
          (show Subtype .symbolTy .symbolTy ∧ Subtype .symbolTy .symbolTy from
            ⟨Subtype.refl .symbolTy, Subtype.refl .symbolTy⟩)
    | .nominal name args => by
        have h := normalizeList_sound args
        simpa [Ty.normalize] using
          (show Subtype (.nominal name args) (.nominal name (Ty.normalizeList args)) ∧
            Subtype (.nominal name (Ty.normalizeList args)) (.nominal name args) from
            ⟨Subtype.nominal h.1, Subtype.nominal h.2⟩)
    | .union members => by
        simpa [Ty.normalize] using normalizeUnion_sound members (normalizeList_sound members)
    | .inter members => by
        simpa [Ty.normalize] using normalizeInter_sound members (normalizeList_sound members)
    | .tuple elems => by
        have h := normalizeList_sound elems
        simpa [Ty.normalize] using
          (show Subtype (.tuple elems) (.tuple (Ty.normalizeList elems)) ∧
            Subtype (.tuple (Ty.normalizeList elems)) (.tuple elems) from
            ⟨Subtype.tuple h.1, Subtype.tuple h.2⟩)
    | .proc params ret => by
        have hp := normalizeList_sound params
        have hr := normalize_sound ret
        simpa [Ty.normalize] using
          (show Subtype (.proc params ret)
              (.proc (Ty.normalizeList params) (Ty.normalize ret)) ∧
            Subtype (.proc (Ty.normalizeList params) (Ty.normalize ret))
              (.proc params ret) from
            ⟨Subtype.proc hp.2 hr.1, Subtype.proc hp.1 hr.2⟩)
    | .record fields => by
        have hfields := normalizeFieldsSound fields
        have hperm : (Ty.sortFields (Ty.normalizeFields fields)).Perm
            (Ty.normalizeFields fields) := by
          unfold Ty.sortFields
          exact List.mergeSort_perm _ _
        have hfwd_p := (recordSubtype_iff).1 hfields.1
        have hrev_p := (recordSubtype_iff).1 hfields.2
        have hfwd : RecordSubtype fields
            (Ty.sortFields (Ty.normalizeFields fields)) := by
          rw [recordSubtype_iff]
          intro name t' ht'
          exact hfwd_p name t' (hperm.mem_iff.mp ht')
        have hrev : RecordSubtype (Ty.sortFields (Ty.normalizeFields fields))
            fields := by
          rw [recordSubtype_iff]
          intro name t ht
          obtain ⟨w, hw, hsub⟩ := hrev_p name t ht
          exact ⟨w, hperm.mem_iff.mpr hw, hsub⟩
        simpa [Ty.normalize] using
          (show Subtype (.record fields)
              (.record (Ty.sortFields (Ty.normalizeFields fields))) ∧
            Subtype (.record (Ty.sortFields (Ty.normalizeFields fields)))
              (.record fields) from
            ⟨Subtype.record hfwd, Subtype.record hrev⟩)

  termination_by t => sizeOf t

  theorem normalizeFieldsSound : ∀ fs : List (String × Ty),
      RecordSubtype fs (Ty.normalizeFields fs) ∧
      RecordSubtype (Ty.normalizeFields fs) fs
    | [] => by
        simpa [Ty.normalizeFields] using
          (show RecordSubtype [] [] ∧ RecordSubtype [] [] from
            ⟨.nil [], .nil []⟩)
    | (name, t) :: rest => by
        have ht := normalize_sound t
        have hr := normalizeFieldsSound rest
        have hrp := (recordSubtype_iff).1 hr.1
        have hrq := (recordSubtype_iff).1 hr.2
        constructor
        · rw [recordSubtype_iff]
          intro n u hu
          simp only [Ty.normalizeFields, List.mem_cons, Prod.mk.injEq] at hu
          rcases hu with ⟨rfl, rfl⟩ | hu
          · exact ⟨t, List.mem_cons_self, ht.1⟩
          · obtain ⟨w, hw, hsub⟩ := hrp n u hu
            exact ⟨w, List.mem_cons_of_mem _ hw, hsub⟩
        · rw [recordSubtype_iff]
          intro n u hu
          simp only [List.mem_cons, Prod.mk.injEq] at hu
          rcases hu with ⟨rfl, rfl⟩ | hu
          · exact ⟨Ty.normalize u, by unfold Ty.normalizeFields; exact List.mem_cons_self, ht.2⟩
          · obtain ⟨w, hw, hsub⟩ := hrq n u hu
            exact ⟨w, by unfold Ty.normalizeFields; exact List.mem_cons_of_mem _ hw, hsub⟩
  termination_by fs => sizeOf fs
  decreasing_by
    all_goals
      simp_wf
      omega

  theorem normalizeList_sound : ∀ xs : List Ty,
      SubtypeList xs (Ty.normalizeList xs) ∧
      SubtypeList (Ty.normalizeList xs) xs
    | [] => by
        simpa [Ty.normalizeList] using
          (show SubtypeList [] [] ∧ SubtypeList [] [] from
            ⟨SubtypeList.nil, SubtypeList.nil⟩)
    | x :: xs => by
        have hx := normalize_sound x
        have hxs := normalizeList_sound xs
        simpa [Ty.normalizeList] using
          (show SubtypeList (x :: xs) (Ty.normalize x :: Ty.normalizeList xs) ∧
            SubtypeList (Ty.normalize x :: Ty.normalizeList xs) (x :: xs) from
            ⟨SubtypeList.cons hx.1 hxs.1, SubtypeList.cons hx.2 hxs.2⟩)
  termination_by xs => sizeOf xs
end

/- `normalize_idempotent` and the canonical-form invariant it needs live in
`Tartan.Canonical`. -/

end Tartan
