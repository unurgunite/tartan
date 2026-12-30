/-
  TARTAN — a mini-model of `Mutex#synchronize`.

  This is a prototype, not part of the IR.  A machine has one lock with an
  owner and a shared counter.  A `synchronize` block acquires the lock, runs
  its body (here: adds `n` to the counter) and releases the lock.  The theorems
  show that the lock invariant is preserved, that a held lock rejects another
  acquire, and that a completed block increments the counter exactly once.

  The model says nothing about fairness, scheduling or re-entrancy: Ruby's
  `Mutex` is not re-entrant, and this model does not track blocked waiters.
-/
namespace Tartan.Concurrency

/-- The lock is either free or held by one owner. -/
inductive Lock where
  | free
  | held
  deriving DecidableEq, Repr

/-- A mutex plus a shared counter. -/
structure Machine where
  /-- The lock state: free or held. -/
  lock : Lock
  /-- The thread id holding the lock, if any. -/
  owner : Option Nat
  /-- The shared counter protected by the lock. -/
  counter : Nat
  deriving DecidableEq, Repr

/-- The lock state and the owner field agree: either the lock is free and has
no owner, or it is held by someone. -/
def Invariant (m : Machine) : Prop :=
  (m.lock = Lock.free ∧ m.owner = none) ∨ (m.lock = Lock.held ∧ m.owner.isSome = true)

/-- Take the lock for `pid`, or fail when it is held. -/
def acquire (pid : Nat) (m : Machine) : Option Machine :=
  match m.lock with
  | .free => some { m with lock := .held, owner := some pid }
  | .held => none

/-- Release the lock only when `pid` owns it. -/
def release (pid : Nat) (m : Machine) : Option Machine :=
  match m.owner with
  | some owner => if owner = pid then some { m with lock := .free, owner := none } else none
  | none => none

/-- The body of a critical section: add `n` to the shared counter. -/
def increment (n : Nat) (m : Machine) : Machine :=
  { m with counter := m.counter + n }

/-- One `synchronize` block: acquire, run the body, release. -/
def synchronize (pid n : Nat) (m : Machine) : Option Machine :=
  match acquire pid m with
  | none => none
  | some held => release pid (increment n held)

theorem acquire_preserves_invariant {pid : Nat} {m m' : Machine}
    (h : acquire pid m = some m') : Invariant m' := by
  unfold acquire at h
  split at h
  · simp at h
    subst h
    exact Or.inr ⟨rfl, rfl⟩
  · simp at h

theorem acquire_rejects_second_owner {p q : Nat} {m m' : Machine}
    (h : acquire p m = some m') : acquire q m' = none := by
  unfold acquire at h ⊢
  split at h
  · simp at h
    subst h
    simp
  · simp at h

theorem release_preserves_invariant {pid : Nat} {m m' : Machine}
    (h : release pid m = some m') : Invariant m' := by
  unfold release at h
  split at h
  · split at h
    · simp at h
      subst h
      exact Or.inl ⟨rfl, rfl⟩
    · simp at h
  · simp at h

theorem synchronize_preserves_invariant {pid n : Nat} {m m' : Machine}
    (h : synchronize pid n m = some m') : Invariant m' := by
  unfold synchronize at h
  split at h
  · simp at h
  · rename_i held heq
    have hstep : release pid (increment n held) = some m' := by simpa using h
    exact release_preserves_invariant hstep

theorem synchronize_increments {pid n : Nat} {m m' : Machine}
    (h : synchronize pid n m = some m') :
    m'.counter = m.counter + n ∧ m'.lock = Lock.free ∧ m'.owner = none := by
  unfold synchronize at h
  split at h
  · simp at h
  · rename_i held heq
    unfold acquire at heq
    split at heq
    · simp at heq
      subst heq
      have hrelease : release pid (increment n { m with lock := Lock.held, owner := some pid }) = some m' := by
        simpa using h
      simp [increment, release] at hrelease
      subst hrelease
      simp
    · simp at heq

end Tartan.Concurrency
