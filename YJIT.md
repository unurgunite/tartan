# YJIT abstract types and guards

YJIT has no HIR. Its type assumptions live in `yjit/src/core.rs` (`Type`, `Type::diff`), guards emitted by
`yjit/src/codegen.rs` and block versions with invalidation. This document records the small slice modelled in
`lean/Tartan/YJIT.lean` and separates what is proved from what remains a runtime hypothesis.

The live differential harness stays in `scripts/jit_diff_pilot.rb`:

```shell
ruby scripts/jit_diff_pilot.rb --ruby34 "$(command -v ruby)" --corpus-dir corpus/jit
ruby scripts/jit_diff_pilot.rb --ruby40 ~/.rbenv/versions/4.0.3/bin/ruby --corpus-dir corpus/jit
```

## Modelled subset

The Lean model in `Tartan.YJIT` keeps YJIT's vocabulary rather than translating it into HIR:

- `YType` covers `unknown`, `unknownImm`, `unknownHeap`, the Ruby tags (`qNil`, `qFalse`, `qTrue`), immediates
  (`fixnum`, `flonum`, `immSymbol`) and heap families (`tString`/`cString`, `tArray`/`cArray`, `tHash`/`cHash`).
- `YType.compatible expected current` mirrors the direction of YJIT's `Type::diff(expected, current)`: a class-exact
  type is compatible with its family type, an immediate or heap type is compatible with the corresponding unknown
  class, and anything is compatible with `unknown`.
- `lowTy` maps each YJIT type into `Tartan.LowTy`, and `RefinesType y t` means `Refines (lowTy y) t` using the existing
  refinement relation from ADR 0004.
- `guard expected current` returns either the narrowed type or a side exit.
- `State` carries a monotone block version and an optional installed `Entry`; `Step` covers a compatible guard, an
  incompatible guard side exit, invalidation and a fresh install.

## What is proved

`guard_preserves` proves that a compatible guard never loses the source contract: if the previous YJIT type refined
`t`, the narrowed type still refines `t`. `step_preserves` lifts that to the block lifecycle: a guard keeps the
invariant, a side exit leaves the block assumption untouched, invalidation clears the assumption and advances the
version, and a recompiled block installs a new assumption only when it refines its contract. `invalidate_version`
records that invalidation strictly advances the block version.

The examples in `lean/Tartan/Tests.lean` exercise these cases with shapes taken from the runtime corpus:
`nil_after_warm_arithmetic.rb` and `fixnum_overflow_guard.rb` (Fixnum guards), `case_class_transition.rb` and
`hash_shape_migration.rb` (family and exact heap guards), `constant_string_then_int.rb` (a guard that must side exit)
and `ic_invalidation_prepend.rb`/`super_redefinition_after_warm.rb` (invalidation and reinstall). The proofs use no
`sorry` and no custom axioms.

## What remains a runtime hypothesis

Proving the Lean step does not prove YJIT correct. The following stay outside the model:

- the actual runtime type of a `VALUE` and whether a guard's machine-code test matches `Type::diff`;
- code generation, register allocation, stack maps and side-exit reconstruction;
- object shape transitions, inline caches and polymorphic call sites;
- which events invalidate a block version and whether every affected block is reached;
- the differential fixtures themselves, which observe YARV, YJIT and ZJIT behaviour rather than the Lean model.

A mismatch reported by the differential harness is a candidate with a Ruby repro to triage, not a Lean theorem about
YJIT. Extending the model means adding the missing guard, transition or invalidation rule first and then replaying the
fixture against it.
