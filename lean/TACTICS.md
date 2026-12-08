# TARTAN tactics

`lean/Tartan/Tactics.lean` defines two tactics for small subtyping goals. The
module imports Lean, so it stays out of the `Tartan` library root.
`TartanTests` imports it, which keeps the nanoda and axiom-audit export scoped
to the core library.

## `tartan_solve`

`tartan_solve` closes a goal by repeatedly applying the first rule that works:

- an assumption
- `Subtype.refl`
- `subtype_bot` or `subtype_top`
- `union_sup` or `inter_elim` when the membership side closes
- `union_elim` or `inter_intro` with a finite membership split, closing each
  remaining goal with the element rule that matches the shape
- `nominal`, `tuple`, or `proc` congruence
- transitivity through two assumptions
- `SubtypeList.nil` or `SubtypeList.cons`
- `omega` for arithmetic side goals

Every branch ends with `done`, so the tactic only succeeds when it closes all
goals. A branch that leaves a goal fails, and `repeat' first` backtracks to the
next rule.

```lean
example : Subtype (Ty.union [Ty.intTy, Ty.stringTy])
    (Ty.union [Ty.intTy, Ty.stringTy, Ty.floatTy]) := by
  tartan_solve
```

## `tartan_narrow`

`tartan_narrow h U as h'` reads `h : Subtype a T`, proves `Subtype a U` with
`tartan_solve`, and adds `h' : Subtype a (Ty.inter [T, U])`. The new
hypothesis is local, so Lean drops it at the end of the branch. That is the
rollback: no global context mutation.

```lean
example (h : Subtype Ty.intTy (Ty.union [Ty.intTy, Ty.stringTy])) :
    Subtype Ty.intTy (Ty.inter [Ty.union [Ty.intTy, Ty.stringTy], Ty.top]) := by
  tartan_narrow h Ty.top as narrowed
  exact narrowed
```

`tartan_narrow` takes the test type as an explicit argument because
`Tartan.Semantics` does not model `IsA` or `IsNil` yet. When the semantics
gains those predicates, the branch rule can call the same lemma with the
predicate's type.

## Emitter interplay

The Lean emitter builds proof terms rather than tactic scripts, so a generated
module compiles without importing this file. `tartan_solve` remains the tool
for hand-written obligations and for the regression corpus in
`lean/Tartan/Tests.lean`.

## Limits

- A union or intersection split handles up to four members. A larger finite
  list stops the tactic instead of guessing.
- `tartan_solve` uses transitivity only when two assumptions already provide
  the middle type. It does not search for a chain.
- The tactic does not use `tauto`. It does not prove goals that need a
  semantic argument outside the subtyping rules.
- There is no `record` rule: `Subtype.record` exists in the kernel, but
  `tartan_solve` cannot pick the field witness for it, so a record goal is
  left for an explicit proof term.
- `omega` handles arithmetic side goals. It does not replace a missing
  subtyping step.
- The module imports Lean. Keep it out of the `Tartan` library root so nanoda
  and axiom-audit keep checking the small core.

## Tests

`lean/Tartan/Tests.lean` holds positive examples for every rule and two
negative examples guarded with `#guard_msgs`. A false goal must produce an
error. A tactic that closes it fails the build. Run the tests with:

```shell
cd lean
lake build
lake build TartanTests
```
