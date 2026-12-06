# Semantics model

`Tartan.Semantics` is the v0.0.3 model for the pure fragment of the ANF core. It keeps the heap and environment explicit and proves type preservation without `sorry` or custom axioms.

## State

A `State` has three fields:

- `heap : Addr -> Option Value` stores typed values.
- `env : String -> Option Addr` maps variables to heap addresses.
- `next : Addr` is the next unused address.

`State.alloc` writes a value at `next`, binds the name to that address, and increments the watermark.

## Well-formedness

A state is well formed for a typing context `Γ` when both hold:

- `EnvMatches Γ s`: every variable in `Γ` resolves to a heap value whose type is a subtype of the declared type.
- `Fresh s`: every address at or above `next` is unused.

The freshness invariant keeps allocations from overwriting values that the old environment still references.

## Expressions

The pure fragment has five forms:

- `lit` with a static type and an optional boolean payload.
- `var` for a heap read.
- `letE` for a fresh binding.
- `ite` for a two-way branch.
- `ret` for a returned value.

Opaque calls are outside this fragment. They will enter as contract hypotheses once call signatures are available.

## Typing

`HasType Γ e T` is the static judgment. A `letE` binding must use a name that is fresh in `Γ`, so the new binding does not shadow an older one. Branch arms must have the same type. The condition has type `boolTy`.

## Evaluation

`EvalM fuel e s v s'` is a fuel-indexed big-step relation:

- literals return their payload without changing the state.
- variables read the heap through the environment.
- `letE` evaluates the value, allocates it, and evaluates the body in the extended state.
- `ite` evaluates the condition and then one branch, selected by the boolean payload.
- `ret` returns the value of its subexpression.

The relation is not an executable interpreter. It is a proof object that records one evaluation step. The fuel index documents the intended cost model.

## Preservation

`evalM_preserves_type` states:

> If a pure expression has type `T`, the starting state is well formed for `Γ`, and `EvalM` returns a value `v` and state `s'`, then `Subtype v.ty T` holds and `s'` is well formed for `Γ`.

The proof is by induction on the evaluation derivation. The `letE` case uses the freshness invariant to show that allocation does not disturb older bindings.

## Limits

- No opaque calls, exceptions, loops, or recursion yet.
- The heap is append-only. There is no field mutation or aliasing model.
- The model is single-threaded and has no fibers or concurrency.
- `EvalM` is a relation, not an executable function. A later card can add an interpreter and connect it to the relation.
