# 0008 — Canonical IR and deterministic output

## Context

The proof cache, certificate ids and golden modules all compare bytes.  A type
that prints differently for the same structure, a method id that changes with
insertion order or a serialized field whose order depends on a hash would turn
a cache hit into a miss and make two builds disagree about a proof that is
identical.

## Decision

- `IR::Type` normalization is canonical.  Unions and intersections flatten
  nested members of the same kind, drop `Bot` from unions and `Top` from
  intersections, collapse to a single member when one remains, sort members by
  their Lean serialization and deduplicate.  Generic, tuple and proc arguments
  normalize recursively while keeping their own order, because argument
  position is part of the type.
- Normalization is idempotent: `normalize(normalize(t)) == normalize(t)` for
  every type, and the result does not depend on the order the members were
  written in.
- `IR::Serializer` writes fields in a fixed order with no insignificant
  whitespace.  A method's id is the SHA-256 of its canonical payload, so equal
  methods have equal ids in every process.
- The Lean backend escapes identifiers and string literals from the method
  payload only.  It reads no clock, no random source and no environment, so the
  same method emits byte-identical modules and a batch module depends only on
  the method order.
- Core IR structures hold typed values.  `JSON::Any` appears only at the
  serializer boundary where untrusted JSON is read, never in `IR::Type`,
  `IR::Expr` or `IR::Method`.
- The property is covered by tests: normalization idempotence and permutation
  invariance in `spec/tartan/ir/type_properties_spec.cr`, and repeated
  translation, emission and id stability in `spec/tartan/determinism_spec.cr`.

## Consequences

- Changing the sort key or the field order is a cache-key change: the schema
  constant in `Cache` or the emitter digest moves with it.
- Declaration order inside a method is preserved where it carries meaning
  (parameters, expressions, hypotheses); only unordered sets such as union
  members are sorted.
- Anything that needs randomness belongs outside the IR; a caller that wants a
  unique id derives it from the canonical payload instead.
