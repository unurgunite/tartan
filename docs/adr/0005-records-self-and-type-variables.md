# ADR 0005: Records, `selfTy` and `typeVar` in `Ty`

- Status: Accepted
- Date: 2026-12-08

## Context

`Tartan.Ty` today holds `bot`, `top`, the primitives, `nominal(name, args)`, `union`, `inter`, `tuple` and `proc`.
Three things the Ruby and Crystal frontends need cannot be written with that algebra:

- a structural interface: a set of named fields with their types;
- a nominal hierarchy: `nominal "Child" []` is not below `nominal "Parent" []` because no rule relates them;
- a type variable: a generic signature such as `Array#map<U>` mentions a type that is bound by the caller.

The question for this ADR is which of those enter `Ty`, in what shape, and where the rest of the decision lives.

## Decision

### 1. `record` is a constructor

`Ty` gains `record (fields : List (String × Ty))`. Fields are named; a positional tuple stays `tuple`.

- Canonical order: fields are sorted by `Ty.fieldKey`, which is the length-prefixed field name and the type key. The
  encoding is injective, so two records with the same fields in a different order normalize to the same term.
- Duplicate field names are a frontend error, not a Lean one: Lean keeps them, because a record that never reaches the
  emitter cannot break a proof, and a validator rule is cheaper than a partial canonical form. The check belongs to the
  IR validator and lands with the IR record type; the Lean side is the only part implemented so far.
- Subtyping is one rule, `RecordSubtype`: every field of the target record must be present in the source record with a
  covariant type. That single rule carries both width (the source may have extra fields) and depth (field types may
  narrow).

### 2. Inheritance is a parameter, not a table

`Subtype` keeps its signature. A second relation carries the hierarchy:

```lean
inductive SubtypeWith (inherits : String → String → Prop) : Ty → Ty → Prop where
  | lift : Subtype a b → SubtypeWith inherits a b
  | inherits : inherits name name' → SubtypeWith inherits (.nominal name args) (.nominal name' args)
  | trans : SubtypeWith inherits a b → SubtypeWith inherits b c → SubtypeWith inherits a c
```

Parameterizing `Subtype` itself was rejected. It would change every emitted module, every golden file, every tactic and
every existing lemma, and it would put a class table inside the trusted computing base. `SubtypeWith` keeps the
structural rules where they are and lets the frontend supply the hierarchy it parsed. The rule is exercised in
`lean/Tartan/Tests.lean` with an explicitly written relation.

### 3. `selfTy` is resolved before the kernel

There is no `selfTy` constructor. `self` is a source-level name: the frontend resolves it to the enclosing nominal type,
or to the type variable of the enclosing generic, and the kernel only sees the resolved type. A constructor for `self`
would need a context to mean anything, and a `Ty` term that depends on an ambient context breaks the canonical key,
the serializer and the certificate digest.

### 4. `typeVar` is deferred

No `typeVar` constructor in this release. A type variable is only meaningful under a binder, and the emitter has no
binder for it: an obligation mentioning an unbound `typeVar` would let a proof assume anything about that variable.
The shape for M3, once RBS generic signatures exist, is `typeVar (name : String)` plus an explicit substitution carried
by the obligation, so the same canonical key rules apply. Deferring is the decision; the alternative is a constructor
that is unsound by construction.

## Consequences

Positive:

- the emitter, the golden modules and the tactics are unchanged by records and inheritance;
- a record proof is one rule deep, and its canonical form is decided by the same sort key machinery as unions;
- the class hierarchy stays outside the kernel, so a wrong hierarchy is a frontend bug, not a kernel assumption.

Negative:

- `RecordSubtype` is a separate relation, so a proof that mixes records and unions has to go through `trans`;
- field names are compared through a string encoding rather than a structural relation, so a reader of a generated
  module sees sorted names, not source order;
- `typeVar` will force an obligation shape change in M3, and that change will touch the certificate schema.
