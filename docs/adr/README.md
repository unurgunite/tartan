# Architecture Decision Records

This directory records the foundational architectural decisions for TARTAN (Type Analysis, Reasoning, Theorems,
Annotations, and Normalization).

An ADR here is a decision, not a plan. Anything that contradicts one of these documents is a defect in the code or in
the newer decision, and the conflict has to be resolved openly.

| ADR                                                  | Title                                                                      | Status   | Milestone |
|:-----------------------------------------------------|:---------------------------------------------------------------------------|:---------|:----------|
| [0001](0001-tcb-and-certificate-bundle.md)           | Trusted computing base and deterministic certificate bundles               | Accepted | M2        |
| [0002](0002-hypotheses-and-verdict-taxonomy.md)      | Explicit hypotheses as `Prop` parameters and a four-valued verdict         | Accepted | M2        |
| [0003](0003-cutoff-taxonomy-and-coverage.md)         | Closed cutoff taxonomy and diffable coverage metrics                       | Accepted | M2        |
| [0004](0004-layered-type-algebras-and-refinement.md) | Layered type algebras (`Ty` and `LowTy`) and the binary `Refines` relation | Accepted | M2 / M6   |
| [0005](0005-records-self-and-type-variables.md)      | Records, `selfTy` and `typeVar` in `Ty`                                    | Accepted | M2 / M3   |
| [0006](0006-imported-declarations.md)                | Imported declarations instead of a built-in type checker                   | Accepted | M3        |
| [0007](0007-translated-subset-map.md)                | The translated subset is an explicit map                                   | Accepted | M3        |
| [0008](0008-canonical-ir-and-determinism.md)         | Canonical IR and deterministic output                                      | Accepted | M3        |
| [0009](0009-cruby-value-model.md)                    | CRuby VALUE model as a Lean vertical slice                                 | Accepted | M6        |
| [0010](0010-zjit-hir-type-soundness.md)              | ZJIT HIR parser and straight-line type-soundness slice                     | Accepted | M7        |
| [0011](0011-yjit-abstract-types-and-guards.md)       | YJIT abstract types, guards and block-version preservation slice           | Accepted | M7        |
| [0012](0012-ir-evalm-soundness.md)                   | Typed IR bridge to EvalM                                                    | Accepted | M5        |
| [0013](0013-declaration-type-language.md)            | Declaration type language as a Lean model                                   | Accepted | M3        |
| [0014](0014-fixnum-range-and-rb-len-t.md)            | Fixnum range and `rb_len_t` platform width                                  | Accepted | M6        |

## Why these fourteen

TARTAN is a verifier that issues checkable certificates, not a faster type checker. That claim only holds if a handful
of things are true, and each of these ADRs pins one of them down:

- the trusted computing base is small, explicit and free of heuristics (0001);
- nothing is smuggled in silently: what cannot be proved becomes a named premise, never an axiom and never `Top` (0002);
- what was not checked is measured and reported, so coverage is a number and not a feeling (0003);
- the algebra for source types stays separate from the algebra for machine representations, with a proved relation
  between them (0004);
- the shape of the source algebra is decided once, including what it deliberately does not contain (0005);
- the declared types a proof is graded against come from the checkers that already exist, arriving as data, so the
  trusted base stays a reader rather than a second type checker (0006);
- what the frontend does not translate is an enumerated decision rather than a class name in a log line, so the
  remainder can be ranked and a new parser release cannot shrink the subset quietly (0007);
- what is cached or certified compares bytes, so the IR normalization, ids and emitted modules are canonical and
  free of insertion-order or environment dependence (0008);
- the CRuby runtime model starts as a small, axiom-free slice whose GC and shape-table assumptions stay explicit
  hypotheses rather than smuggled invariants (0009);
- the ZJIT HIR audit separates a parsed text dump and bug-candidate triage from a small, proved straight-line
  transfer model, so the unmodelled optimiser surface is named rather than assumed sound (0010);
- YJIT is modelled through its own abstract types, guards and block versions rather than forced into HIR, and its
  preservation slice keeps the same machine-to-source refinement relation (0011).
- the canonical IR gets a typed statement and a checked lowering into the pure `EvalM` semantics, so a
  `typing_contract` certificate names the fragment it actually proves and leaves the rest explicit (0012).
- the type language a declaration is written in gets a meaning the kernel's own subtyping order agrees with,
  so a declared goal is traceable to `Subtype` rather than to whatever the loader parsed, and a conversion that
  would change the accepted set has a proved counterexample against it (0013).
- the CRuby value model states its numeric range and `rb_len_t` width as explicit invariants and platform families
  instead of letting an unbounded `Int` or a 64-bit `Int64` stand in for them (0014).
