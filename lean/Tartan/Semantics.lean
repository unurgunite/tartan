/-
  TARTAN — Semantics.

  A small-step model for the pure fragment of the ANF core.  The model keeps
  the heap and environment explicit, tracks a fresh-address watermark, and
  proves type preservation for literal, variable, let, branch, and return
  expressions.

  Opaque calls are deliberately outside `Expr`.  They will enter as contract
  hypotheses once the frontend can supply their signatures.
-/
import Tartan.Subtyping

namespace Tartan

/-- A heap address. -/
abbrev Addr := Nat

/-- A runtime value with its static type and an optional boolean payload. -/
structure Value where
  /-- The static type of the value. -/
  ty : Ty
  /-- The payload used by branch conditions. -/
  boolValue : Option Bool := none
  deriving Repr

namespace Value

/-- Interpret a value as a branch condition. -/
def isTrue (v : Value) : Bool :=
  match v.boolValue with
  | some true => true
  | _ => false

end Value

/-- The heap maps addresses to values. -/
abbrev Heap := Addr → Option Value

/-- The runtime environment maps variable names to addresses. -/
abbrev Env := String → Option Addr

/-- The static typing environment maps variable names to types. -/
abbrev TyEnv := String → Option Ty

namespace TyEnv

/-- Extend a typing environment with a fresh binding. -/
def extend (Γ : TyEnv) (name : String) (T : Ty) : TyEnv :=
  fun n => if n = name then some T else Γ n

/-- Rebinding an existing name at its current type leaves the environment
unchanged. -/
theorem extend_same {Γ : TyEnv} {name : String} {T : Ty} (h : Γ name = some T) :
    Γ.extend name T = Γ := by
  funext n
  by_cases hn : n = name
  · subst hn
    simp [extend, h]
  · simp [extend, hn]

end TyEnv

/-- A machine state with a heap, a runtime environment, and a fresh-address watermark. -/
structure State where
  /-- The current heap. -/
  heap : Heap
  /-- The current runtime environment. -/
  env : Env
  /-- The next unused address. -/
  next : Addr := 0

/-- The empty state. -/
def State.empty : State :=
  { heap := fun _ => none, env := fun _ => none, next := 0 }

/-- Insert a value into the heap, replacing any existing cell at the address. -/
def Heap.insert (h : Heap) (a : Addr) (v : Value) : Heap :=
  fun a' => if a' = a then some v else h a'

/-- Extend the runtime environment with a fresh binding. -/
def Env.extend (e : Env) (name : String) (a : Addr) : Env :=
  fun n => if n = name then some a else e n

namespace State

/-- Allocate a value, bind it to a name, and advance the watermark. -/
def alloc (s : State) (name : String) (v : Value) : State :=
  { heap := Heap.insert s.heap s.next v
    env := Env.extend s.env name s.next
    next := s.next + 1 }

/-- Every address at or above `next` is unused. -/
def Fresh (s : State) : Prop :=
  ∀ a : Addr, s.next ≤ a → s.heap a = none

/-- Every typed variable in `Γ` resolves to a heap value of a subtype. -/
def EnvMatches (Γ : TyEnv) (s : State) : Prop :=
  ∀ name T, Γ name = some T →
    ∃ addr v, s.env name = some addr ∧ s.heap addr = some v ∧ Subtype v.ty T

/-- A state is well formed when its environment matches the typing context and its
watermark is fresh. -/
def WellFormed (Γ : TyEnv) (s : State) : Prop :=
  EnvMatches Γ s ∧ Fresh s

end State

/-- Runtime predicates whose truth selects a narrowed branch. -/
inductive NarrowKind where
  /-- A runtime `is_a?` check against a test type. -/
  | isA
  /-- A runtime `nil?` check. -/
  | isNil
  deriving Repr

/-- The pure ANF expression language. -/
inductive Expr where
  /-- A literal of a fixed type, with an optional boolean payload. -/
  | lit (ty : Ty) (boolValue : Option Bool)
  /-- A variable read. -/
  | var (name : String)
  /-- A let binding.  The name must be fresh in the surrounding typing context,
  or rebind an existing binding at the same type. -/
  | letE (name : String) (value : Expr) (body : Expr)
  /-- A two-way branch on a boolean condition. -/
  | ite (cond : Expr) (thenB : Expr) (elseB : Expr)
  /-- A narrowing branch: `isA` narrows the subject variable to the test type in
  its then arm; `isNil` narrows it to `nilTy`. -/
  | narrow (kind : NarrowKind) (subject : Expr) (testTy : Ty) (thenB : Expr) (elseB : Expr)
  /-- An opaque effectful node (call, read, write, equality test, or
  `respond_to?`).  Arguments are evaluated by surrounding `letE` bindings;
  the node's result type and state preservation are assumptions, not claims. -/
  | effect (tag : String) (ty : Ty)
  /-- A raise.  The expression never returns a value of its static type, so
  every raise is typed `bot`; a `rescue` observes the exceptional outcome.
  The raised value itself is outside the fragment and enters as a hypothesis. -/
  | raiseException (value : Expr)
  /-- A rescue: the body runs, and the handler runs when the body raised.  Both
  arms must be below the node's type, which is the union the frontend records. -/
  | rescue (body : Expr) (handler : Expr)
  /-- A loop: the condition is checked before every body step, and the loop
  evaluates to `nil` when the condition is false.  Fuel bounds the number of
  steps, so a derivation is always finite. -/
  | loop (cond : Expr) (body : Expr)
  /-- A return of a value. -/
  | ret (value : Expr)
  deriving Repr

/-- The pure fragment used by the preservation theorem. -/
inductive Pure : Expr → Prop where
  | lit (ty : Ty) (boolValue : Option Bool) : Pure (.lit ty boolValue)
  | var (name : String) : Pure (.var name)
  | letE {name : String} {value body : Expr} :
      Pure value → Pure body → Pure (.letE name value body)
  | ite {cond thenB elseB : Expr} :
      Pure cond → Pure thenB → Pure elseB → Pure (.ite cond thenB elseB)
  | narrow {kind : NarrowKind} {subject thenB elseB : Expr} {testTy : Ty} :
      Pure subject → Pure thenB → Pure elseB → Pure (.narrow kind subject testTy thenB elseB)
  | effect (tag : String) (ty : Ty) : Pure (.effect tag ty)
  | raiseException {value : Expr} : Pure value → Pure (.raiseException value)
  | rescue {body handler : Expr} :
      Pure body → Pure handler → Pure (.rescue body handler)
  | loop {cond body : Expr} :
      Pure cond → Pure body → Pure (.loop cond body)
  | ret {value : Expr} : Pure value → Pure (.ret value)

/-- Static typing for the pure fragment. -/
inductive HasType : TyEnv → Expr → Ty → Prop where
  | lit (Γ : TyEnv) (ty : Ty) (boolValue : Option Bool) :
      HasType Γ (.lit ty boolValue) ty
  | var (Γ : TyEnv) (name : String) (T : Ty) :
      Γ name = some T → HasType Γ (.var name) T
  | letE (Γ : TyEnv) (name : String) (value body : Expr) (T U : Ty) :
      Γ name = none →
      HasType Γ value T →
      HasType (TyEnv.extend Γ name T) body U →
      HasType Γ (.letE name value body) U
  | letESame (Γ : TyEnv) (name : String) (value body : Expr) (T U : Ty) :
      Γ name = some T →
      HasType Γ value T →
      HasType Γ body U →
      HasType Γ (.letE name value body) U
  | ite (Γ : TyEnv) (cond thenB elseB : Expr) (T : Ty) :
      HasType Γ cond .boolTy →
      HasType Γ thenB T →
      HasType Γ elseB T →
      HasType Γ (.ite cond thenB elseB) T
  | narrowVar (Γ : TyEnv) (kind : NarrowKind) (name : String) (testTy T subjectTy : Ty)
      (thenB elseB : Expr) :
      Γ name = some subjectTy →
      Subtype testTy subjectTy →
      HasType (TyEnv.extend Γ name testTy) thenB T →
      HasType Γ elseB T →
      HasType Γ (.narrow kind (.var name) testTy thenB elseB) T
  | narrow (Γ : TyEnv) (kind : NarrowKind) (subject thenB elseB : Expr) (testTy T U : Ty) :
      HasType Γ subject U →
      HasType Γ thenB T →
      HasType Γ elseB T →
      HasType Γ (.narrow kind subject testTy thenB elseB) T
  | effect (Γ : TyEnv) (tag : String) (ty : Ty) :
      HasType Γ (.effect tag ty) ty
  | raiseException (Γ : TyEnv) (value : Expr) (U T : Ty) :
      HasType Γ value U → HasType Γ (.raiseException value) T
  | rescue (Γ : TyEnv) (body handler : Expr) (U V T : Ty) :
      HasType Γ body U →
      HasType Γ handler V →
      Subtype U T →
      Subtype V T →
      HasType Γ (.rescue body handler) T
  | loop (Γ : TyEnv) (cond body : Expr) (U T : Ty) :
      HasType Γ cond .boolTy →
      HasType Γ body U →
      Subtype U T →
      Subtype .nilTy T →
      HasType Γ (.loop cond body) T
  | ret (Γ : TyEnv) (value : Expr) (T : Ty) :
      HasType Γ value T → HasType Γ (.ret value) T

/-- The runtime predicate outcome assumed by a narrowing branch.  A true
`isA` or `isNil` match carries the subtype witness that justifies narrowing;
the false case carries the complementary negative fact. -/
inductive NarrowMatch : NarrowKind → Ty → Value → Bool → Prop where
  | isA_true (v : Value) (testTy : Ty) :
      Subtype v.ty testTy → NarrowMatch .isA testTy v true
  | isA_false (v : Value) (testTy : Ty) :
      ¬ Subtype v.ty testTy → NarrowMatch .isA testTy v false
  | isNil_true (v : Value) (testTy : Ty) :
      testTy = .nilTy → Subtype v.ty testTy → NarrowMatch .isNil testTy v true
  | isNil_false (v : Value) (testTy : Ty) :
      ¬ Subtype v.ty .nilTy → NarrowMatch .isNil testTy v false

/-- Fuel-indexed big-step evaluation for the pure fragment. -/
inductive EvalM : Nat → Expr → State → Value → State → Prop where
  | lit (fuel : Nat) (ty : Ty) (boolValue : Option Bool) (s : State) :
      EvalM fuel (.lit ty boolValue) s ⟨ty, boolValue⟩ s
  | var (fuel : Nat) (name : String) (s : State) (addr : Addr) (v : Value) :
      s.env name = some addr →
      s.heap addr = some v →
      EvalM fuel (.var name) s v s
  | letE (fuel : Nat) (name : String) (value body : Expr)
      (s : State) (v : Value) (s1 : State) (v2 : Value) (s2 : State) :
      EvalM fuel value s v s1 →
      EvalM fuel body (s1.alloc name v) v2 s2 →
      EvalM (fuel + 1) (.letE name value body) s v2 s2
  | ite (fuel : Nat) (cond thenB elseB : Expr)
      (s : State) (vc : Value) (s1 : State) (v : Value) (s2 : State) :
      EvalM fuel cond s vc s1 →
      EvalM fuel (bif vc.isTrue then thenB else elseB) s1 v s2 →
      EvalM (fuel + 1) (.ite cond thenB elseB) s v s2
  | narrow (fuel : Nat) (kind : NarrowKind) (subject thenB elseB : Expr)
      (testTy : Ty) (s : State) (vc : Value) (s1 : State) (b : Bool)
      (v : Value) (s2 : State) :
      EvalM fuel subject s vc s1 →
      NarrowMatch kind testTy vc b →
      EvalM fuel (bif b then thenB else elseB) s1 v s2 →
      EvalM (fuel + 1) (.narrow kind subject testTy thenB elseB) s v s2
  | effect (fuel : Nat) (tag : String) (ty : Ty)
      (s : State) (v : Value) (s' : State) :
      Subtype v.ty ty →
      (∀ Γ : TyEnv, State.WellFormed Γ s → State.WellFormed Γ s') →
      EvalM fuel (.effect tag ty) s v s'
  | ret (fuel : Nat) (value : Expr) (s : State) (v : Value) (s1 : State) :
      EvalM fuel value s v s1 →
      EvalM (fuel + 1) (.ret value) s v s1
  | raiseException (fuel : Nat) (value : Expr) (s : State) (v : Value) (s1 : State) :
      EvalM fuel value s v s1 →
      EvalM (fuel + 1) (.raiseException value) s ⟨.bot, none⟩ s1
  | rescueBody (fuel : Nat) (body handler : Expr)
      (s : State) (v : Value) (s1 : State) :
      EvalM fuel body s v s1 →
      v.ty ≠ .bot →
      EvalM fuel (.rescue body handler) s v s1
  | rescueException (fuel : Nat) (body handler : Expr)
      (s : State) (v : Value) (s1 : State) (v2 : Value) (s2 : State) :
      EvalM fuel body s v s1 →
      v.ty = .bot →
      EvalM fuel handler s1 v2 s2 →
      EvalM fuel (.rescue body handler) s v2 s2
  | loopStop (fuel : Nat) (cond body : Expr)
      (s : State) (vc : Value) (s1 : State) :
      EvalM fuel cond s vc s1 →
      vc.isTrue = false →
      EvalM (fuel + 1) (.loop cond body) s ⟨.nilTy, none⟩ s1
  | loopStep (fuel : Nat) (cond body : Expr)
      (s : State) (vc : Value) (s1 : State) (v : Value) (s2 : State)
      (v' : Value) (s3 : State) :
      EvalM fuel cond s vc s1 →
      vc.isTrue = true →
      EvalM fuel body s1 v s2 →
      EvalM fuel (.loop cond body) s2 v' s3 →
      EvalM (fuel + 1) (.loop cond body) s v' s3

namespace State

private theorem EnvMatches.alloc {Γ : TyEnv} {s : State} {name : String} {T : Ty} {v : Value}
    (hm : EnvMatches Γ s) (hsub : Subtype v.ty T) (hf : Fresh s) :
    EnvMatches (TyEnv.extend Γ name T) (s.alloc name v) := by
  intro n U hn
  by_cases h : n = name
  · subst h
    have hTU : T = U := by
      simpa [TyEnv.extend] using hn
    subst U
    exact ⟨s.next, v, by
      unfold State.alloc
      simp [Env.extend], by
      unfold State.alloc
      simp [Heap.insert], hsub⟩
  · have hn' : Γ n = some U := by
      simpa [TyEnv.extend, h] using hn
    rcases hm n U hn' with ⟨addr, v', henv, hheap, hsub'⟩
    have hlt : addr < s.next := by
      by_cases hlt : addr < s.next
      · exact hlt
      · have hle : s.next ≤ addr := Nat.le_of_not_lt hlt
        have hnone := hf addr hle
        rw [hheap] at hnone
        cases hnone
    have hne : addr ≠ s.next := by
      intro hEq
      rw [hEq] at hlt
      exact Nat.lt_irrefl s.next hlt
    refine ⟨addr, v', ?_, ?_, hsub'⟩
    · unfold State.alloc
      simpa [Env.extend, h] using henv
    · unfold State.alloc
      simpa [Heap.insert, hne] using hheap

private theorem Fresh.alloc {s : State} {name : String} {v : Value}
    (hf : Fresh s) : Fresh (s.alloc name v) := by
  intro a ha
  by_cases h : a = s.next
  · subst h
    exact False.elim (Nat.not_succ_le_self s.next ha)
  · have hle : s.next ≤ a := Nat.le_trans (Nat.le_succ s.next) ha
    unfold State.alloc
    simp [Heap.insert, h, hf a hle]

private theorem WellFormed.alloc {Γ : TyEnv} {s : State} {name : String} {T : Ty} {v : Value}
    (hwf : WellFormed Γ s) (hsub : Subtype v.ty T) :
    WellFormed (TyEnv.extend Γ name T) (s.alloc name v) :=
  ⟨EnvMatches.alloc hwf.1 hsub hwf.2, Fresh.alloc hwf.2⟩

private theorem EnvMatches.extend_narrow {Γ : TyEnv} {s : State} {name : String}
    {testTy : Ty} {addr : Addr} {v : Value}
    (hm : EnvMatches Γ s) (henv : s.env name = some addr)
    (hheap : s.heap addr = some v) (hsub : Subtype v.ty testTy) :
    EnvMatches (TyEnv.extend Γ name testTy) s := by
  intro n U hn
  by_cases h : n = name
  · subst h
    have hU : testTy = U := by simpa [TyEnv.extend] using hn
    subst U
    exact ⟨addr, v, henv, hheap, hsub⟩
  · have hn' : Γ n = some U := by simpa [TyEnv.extend, h] using hn
    exact hm n U hn'

private theorem EnvMatches.drop_narrow {Γ : TyEnv} {s : State} {name : String}
    {testTy subjectTy : Ty}
    (hm : EnvMatches (TyEnv.extend Γ name testTy) s)
    (hΓ : Γ name = some subjectTy) (hsub : Subtype testTy subjectTy) :
    EnvMatches Γ s := by
  intro n U hn
  by_cases h : n = name
  · subst n
    have hU : subjectTy = U := by simpa [hΓ] using hn
    subst U
    rcases hm name testTy (by simp [TyEnv.extend]) with
      ⟨addr, v, henv, hheap, hvsub⟩
    exact ⟨addr, v, henv, hheap, Subtype.trans hvsub hsub⟩
  · have hn' : TyEnv.extend Γ name testTy n = some U := by
      simpa [TyEnv.extend, h] using hn
    exact hm n U hn'

private theorem EnvMatches.drop_extend {Γ : TyEnv} {s : State} {name : String} {T : Ty}
    (hm : EnvMatches (TyEnv.extend Γ name T) s) (hfresh : Γ name = none) :
    EnvMatches Γ s := by
  intro n U hn
  by_cases h : n = name
  · subst h
    rw [hfresh] at hn
    cases hn
  · have hx : TyEnv.extend Γ name T n = some U := by
      simpa [TyEnv.extend, h] using hn
    exact hm n U hx

private theorem WellFormed.drop_extend {Γ : TyEnv} {s : State} {name : String} {T : Ty}
    (hwf : WellFormed (TyEnv.extend Γ name T) s) (hfresh : Γ name = none) :
    WellFormed Γ s :=
  ⟨EnvMatches.drop_extend hwf.1 hfresh, hwf.2⟩

end State

/-- Pure evaluation preserves typing and state well-formedness. -/
theorem evalM_preserves_type
    {fuel : Nat} {e : Expr} {s s' : State} {v : Value}
    (hev : EvalM fuel e s v s') :
    ∀ {Γ : TyEnv} {T : Ty},
      Pure e → HasType Γ e T → State.WellFormed Γ s →
      Subtype v.ty T ∧ State.WellFormed Γ s' := by
  induction hev with
  | lit fuel ty boolValue s =>
      intro Γ T hp hty hwf
      cases hp
      cases hty
      exact ⟨Subtype.refl ty, hwf⟩
  | var fuel name s addr v henv hheap =>
      intro Γ T hp hty hwf
      cases hp
      cases hty
      have hΓ : Γ name = some T := by assumption
      rcases hwf.1 name T hΓ with ⟨addr', v', henv', hheap', hsub'⟩
      have haddr : addr = addr' := by
        exact Option.some.inj (henv.symm.trans henv')
      subst addr'
      have hv : v = v' := by
        exact Option.some.inj (hheap.symm.trans hheap')
      subst v'
      exact ⟨hsub', hwf⟩
  | letE fuel name value body s v s1 v2 s2 hevValue hevBody ihValue ihBody =>
      intro Γ T hp hty hwf
      cases hp with
      | letE hpv hpb =>
        cases hty with
        | letE =>
          rename_i Tval hfresh hval hbody
          rcases ihValue hpv hval hwf with ⟨hsubv, hwf1⟩
          have hwfAlloc : State.WellFormed (TyEnv.extend Γ name Tval) (s1.alloc name v) :=
            State.WellFormed.alloc hwf1 hsubv
          rcases ihBody hpb hbody hwfAlloc with ⟨hsubBody, hwf2⟩
          exact ⟨hsubBody, State.WellFormed.drop_extend hwf2 hfresh⟩
        | letESame =>
          rename_i Tval hsame hval hbody
          rcases ihValue hpv hval hwf with ⟨hsubv, hwf1⟩
          have hwfAlloc : State.WellFormed (TyEnv.extend Γ name Tval) (s1.alloc name v) :=
            State.WellFormed.alloc hwf1 hsubv
          rw [TyEnv.extend_same hsame] at hwfAlloc
          rcases ihBody hpb hbody hwfAlloc with ⟨hsubBody, hwf2⟩
          exact ⟨hsubBody, hwf2⟩
  | ite fuel cond thenB elseB s vc s1 v s2 hevCond hevBranch ihCond ihBranch =>
      intro Γ T hp hty hwf
      cases hp
      cases hty
      have hpc : Pure cond := by assumption
      have hpt : Pure thenB := by assumption
      have hpe : Pure elseB := by assumption
      have htc : HasType Γ cond .boolTy := by assumption
      have htt : HasType Γ thenB T := by assumption
      have hte : HasType Γ elseB T := by assumption
      rcases ihCond hpc htc hwf with ⟨_, hwf1⟩
      have hpBranch : Pure (bif vc.isTrue then thenB else elseB) := by
        cases h : vc.isTrue
        · simpa [h] using hpe
        · simpa [h] using hpt
      have htBranch : HasType Γ (bif vc.isTrue then thenB else elseB) T := by
        cases h : vc.isTrue
        · simpa [h] using hte
        · simpa [h] using htt
      exact ihBranch hpBranch htBranch hwf1
  | narrow fuel kind subject thenB elseB testTy s vc s1 b v s2 hevSubject hmatch hevBranch ihSubject ihBranch =>
      intro Γ T hp hty hwf
      cases hp with
      | narrow hpSubject hpThen hpElse =>
        cases hty with
        | narrowVar _ _ name _ _ subjectTy _ _ hΓ hsubTy hThen hElse =>
            cases hevSubject with
            | var _ _ _ addr vc henv hheap =>
              cases hmatch with
              | isA_true vc' testTy' hsub =>
                  have hwfN : State.WellFormed (TyEnv.extend Γ name testTy) s :=
                    ⟨State.EnvMatches.extend_narrow hwf.1 henv hheap hsub, hwf.2⟩
                  obtain ⟨hvt, hwf2⟩ := ihBranch hpThen hThen hwfN
                  exact ⟨hvt, ⟨State.EnvMatches.drop_narrow hwf2.1 hΓ hsubTy, hwf2.2⟩⟩
              | isNil_true vc' testTy' hnil hsub =>
                  have hwfN : State.WellFormed (TyEnv.extend Γ name testTy) s :=
                    ⟨State.EnvMatches.extend_narrow hwf.1 henv hheap hsub, hwf.2⟩
                  obtain ⟨hvt, hwf2⟩ := ihBranch hpThen hThen hwfN
                  exact ⟨hvt, ⟨State.EnvMatches.drop_narrow hwf2.1 hΓ hsubTy, hwf2.2⟩⟩
              | isA_false vc' _ _ => simpa using ihBranch hpElse hElse hwf
              | isNil_false vc' _ _ => simpa using ihBranch hpElse hElse hwf
        | narrow Γ kind subject thenB elseB testTy T U hSubject hThen hElse =>
            have hpv : Pure subject := by assumption
            obtain ⟨_, hwf1⟩ := ihSubject hpv hSubject hwf
            cases hmatch with
            | isA_true vc' _ _ => simpa using ihBranch hpThen hThen hwf1
            | isNil_true vc' _ _ => simpa using ihBranch hpThen hThen hwf1
            | isA_false vc' _ _ => simpa using ihBranch hpElse hElse hwf1
            | isNil_false vc' _ _ => simpa using ihBranch hpElse hElse hwf1
  | effect fuel tag ty s v s' hsub hstate =>
      intro Γ T hp hty hwf
      cases hp
      cases hty
      exact ⟨hsub, hstate Γ hwf⟩
  | ret fuel value s v s1 hevValue ihValue =>
      intro Γ T hp hty hwf
      cases hp
      cases hty
      have hpv : Pure value := by assumption
      exact ihValue hpv (by assumption) hwf
  | raiseException fuel value s v s1 hevValue ihValue =>
      intro Γ T hp hty hwf
      cases hp
      cases hty
      have hpv : Pure value := by assumption
      obtain ⟨_, hwf1⟩ := ihValue hpv (by assumption) hwf
      exact ⟨by simpa using Subtype.bot_l T, hwf1⟩
  | rescueBody fuel body handler s v s1 hevBody hnotBot ihBody =>
      intro Γ T hp hty hwf
      cases hp with
      | rescue hpBody _ =>
        cases hty with
        | rescue _ _ _ _ _ _ hBody _ hSubBody _ =>
          obtain ⟨hsub, hwf1⟩ := ihBody hpBody hBody hwf
          exact ⟨Subtype.trans hsub hSubBody, hwf1⟩
  | rescueException fuel body handler s v s1 v2 s2 hevBody hbot hevHandler ihBody ihHandler =>
      intro Γ T hp hty hwf
      cases hp with
      | rescue hpBody hpHandler =>
        cases hty with
        | rescue _ _ _ _ _ _ hBody hHandler _ hSubHandler =>
          obtain ⟨_, hwf1⟩ := ihBody hpBody hBody hwf
          obtain ⟨hsub, hwf2⟩ := ihHandler hpHandler hHandler hwf1
          exact ⟨Subtype.trans hsub hSubHandler, hwf2⟩
  | loopStop fuel cond body s vc s1 hevCond hfalse ihCond =>
      intro Γ T hp hty hwf
      cases hp with
      | loop hpCond _ =>
        cases hty with
        | loop _ _ _ _ _ hCond _ _ hSubNil =>
          obtain ⟨_, hwf1⟩ := ihCond hpCond hCond hwf
          exact ⟨by simpa using hSubNil, hwf1⟩
  | loopStep fuel cond body s vc s1 v s2 v' s3 hevCond hTrue hevBody hevLoop ihCond ihBody ihLoop =>
      intro Γ T hp hty hwf
      cases hp with
      | loop hpCond hpBody =>
        cases hty with
        | loop _ _ _ U T hCond hBody hSubBody hSubNil =>
          obtain ⟨_, hwf1⟩ := ihCond hpCond hCond hwf
          obtain ⟨_, hwf2⟩ := ihBody hpBody hBody hwf1
          exact ihLoop (Pure.loop hpCond hpBody)
            (HasType.loop Γ cond body U T hCond hBody hSubBody hSubNil) hwf2

end Tartan
