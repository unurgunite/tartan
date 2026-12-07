/-
  TARTAN — Domain tactics.

  `tartan_solve` closes small subtyping goals by applying the constructors of
  `Tartan.Subtype` and simplifying finite list membership.  `tartan_narrow`
  adds a local intersection hypothesis for a branch-local type refinement.

  The module imports `Lean`, so it is deliberately kept out of the `Tartan`
  library root.  Import `Tartan.Tactics` from tests or generated proof
  scripts that need the tactics.
-/
import Lean
import Tartan.Subtyping

namespace Tartan

/-- Combine two upper bounds of the same type into their intersection. -/
theorem Subtype.narrow {a T U : Ty} (hT : Subtype a T) (hU : Subtype a U) :
    Subtype a (.inter [T, U]) :=
  .inter_intro (fun member hmem => by
    simp at hmem
    rcases hmem with rfl | rfl
    · exact hT
    · exact hU)

end Tartan

/-- Solve a small `Tartan.Subtype` goal.

The tactic repeatedly applies, in order: an assumption, reflexivity, the
lattice bounds, union/intersection introduction and elimination,
nominal/tuple/proc congruence, transitivity through two assumptions,
pointwise list subtyping, and `omega` for arithmetic side goals.  It handles
up to four members in a finite union/intersection membership split and only
succeeds when every generated goal is closed. -/
macro "tartan_solve" : tactic =>
  `(tactic| (
    repeat' first
    | assumption
    | exact Tartan.Subtype.refl _
    | exact Tartan.subtype_bot _
    | exact Tartan.subtype_top _
    | (apply Tartan.Subtype.union_sup; assumption; done)
    | (apply Tartan.Subtype.union_sup; simp; done)
    | (apply Tartan.Subtype.inter_elim; assumption; done)
    | (apply Tartan.Subtype.inter_elim; simp; done)
    | (apply Tartan.Subtype.union_elim
       intro member hmem
       simp at hmem
       rcases hmem with h1 | h2 | h3 | h4 <;> try subst member <;>
         first | exact Tartan.Subtype.union_sup (by simp) | done)
    | (apply Tartan.Subtype.inter_intro
       intro member hmem
       simp at hmem
       rcases hmem with h1 | h2 | h3 | h4 <;> try subst member <;>
         first | exact Tartan.Subtype.inter_elim (by simp) | done)
    | apply Tartan.Subtype.nominal
    | apply Tartan.Subtype.tuple
    | apply Tartan.Subtype.proc
    | (apply Tartan.Subtype.trans <;> assumption)
    | exact Tartan.SubtypeList.nil
    | apply Tartan.SubtypeList.cons
    | omega
    done))

/-- Add a branch-local narrowing hypothesis.

`tartan_narrow h U as h'` reads `h : Subtype a T`, proves `Subtype a U` with
`tartan_solve`, and introduces `h' : Subtype a (inter [T, U])`.  The
hypothesis is local, so it is discarded when the branch ends. -/
macro "tartan_narrow" h:ident U:term "as" name:ident : tactic =>
  `(tactic| have $name := Tartan.Subtype.narrow $h (by
    show Tartan.Subtype _ $U
    tartan_solve))
