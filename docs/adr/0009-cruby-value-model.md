# 0009 — CRuby VALUE model as a Lean vertical slice

## Context

TARTAN's roadmap includes C-routines that inspect CRuby values, and those
routines rely on `RB_TYPE_P`, `Check_Type`, `RBasic` flags such as the frozen
bit, and the shape identity stored on heap objects. The kernel already has a
source-level algebra (`Ty`) and a low-level algebra (`LowTy`) connected by
`Refines`. The missing piece is a small, proof-friendly model of the runtime
value families that a C frontend can use without axiomatizing the garbage
collector or the concrete `VALUE` bit layout.

## Decision

Add `Tartan.CRuby` with an abstract `VALUE` (immediates plus a `heap` family),
`RBasic` (`klass`, `shapeId`, `frozen`), and the three heap object families
`RObject`, `RArray` and `RString`. `RB_TYPE_P` and `Check_Type` are modelled as
decisions over `valueType`, and array/string length accessors only expose a
payload for the corresponding heap family.

Heap invariants are represented by `HeapInvariant`, a structure that records
that every live object's `(shapeId, klass)` pair is present in a shape table.
This is a runtime hypothesis about a snapshot, not a theorem about CRuby's
allocator or mark/sweep implementation. The model proves that a live-set filter
and freezing every live object preserve the hypothesis, and that freezing and
reshaping preserve the observable header properties. A value also maps to
`LowTy`, and heap values and immediates are proved to refine their source
contracts through `Refines`.

## Consequences

The C-value layer can be stated and proved without `sorry` or custom axioms,
and `RB_TYPE_P`/`Check_Type` obligations can be checked against a modular tag
model. The abstraction deliberately omits the concrete bit encoding, ivar and
buffer memory, method lookup, exceptions, allocation and reachability, and
treats the shape table as a hypothesis. Those remain outside this slice and are
the runtime assumptions a future C frontend has to record explicitly.
