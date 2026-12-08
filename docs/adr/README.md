# Architecture Decision Records

This directory records the foundational architectural decisions for TARTAN (Type Analysis, Reasoning, Theorems,
Annotations, and Normalization).

An ADR here is a decision, not a plan. Anything that contradicts one of these documents is a defect in the code or in
the newer decision, and the conflict has to be resolved openly.

| ADR | Title | Status | Milestone |
| :-- | :---- | :----- | :-------- |
| [0001](0001-tcb-and-certificate-bundle.md) | Trusted computing base and deterministic certificate bundles | Accepted | M2 |
| [0002](0002-hypotheses-and-verdict-taxonomy.md) | Explicit hypotheses as `Prop` parameters and a four-valued verdict | Accepted | M2 |
| [0003](0003-cutoff-taxonomy-and-coverage.md) | Closed cutoff taxonomy and diffable coverage metrics | Accepted | M2 |
| [0004](0004-layered-type-algebras-and-refinement.md) | Layered type algebras (`Ty` and `LowTy`) and the binary `Refines` relation | Accepted | M2 / M6 |
| [0005](0005-records-self-and-type-variables.md) | Records, `selfTy` and `typeVar` in `Ty` | Accepted | M2 / M3 |

## Why these five

TARTAN is a verifier that issues checkable certificates, not a faster type checker. That claim only holds if four things
are true, and each of these ADRs pins one of them down:

- the trusted computing base is small, explicit and free of heuristics (0001);
- nothing is smuggled in silently: what cannot be proved becomes a named premise, never an axiom and never `Top` (0002);
- what was not checked is measured and reported, so coverage is a number and not a feeling (0003);
- the algebra for source types stays separate from the algebra for machine representations, with a proved relation
  between them (0004);
- the shape of the source algebra is decided once, including what it deliberately does not contain (0005).
