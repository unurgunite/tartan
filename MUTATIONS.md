# Mutation self-tests

The mutation corpus proves that TARTAN can fail on known-bad input instead of only accepting correct input. `spec/tartan/mutation_spec.cr` runs every case without requiring Lean, so the checks also run in the Crystal CI job.

## Covered failure modes

- `verify`: a wrong declared return is refuted with exit code 1, a declaration whose parameter or return type disagrees with the body is refuted, and a corrupted IR payload with a mismatched id is rejected.
- `fidelity`: removing a branch or dropping a call is caught because the expected outline line disappears.
- `certificate`: editing `Module.lean` after the bundle was written is rejected with a digest mismatch.
- `c-audit`: removing a guard, negating a guard, and moving an access outside its guarded branch each produce one finding with the exact function and source line.
- `zjit-audit`: deleting a `GuardType` from a consistent dump produces one candidate at the affected instruction.
- `declarations`: an unsupported RBS intersection is reported as a diagnostic and is never widened to `untyped`.
- Self-comparison: repeating verification and translation on the same input gives the same verdict and outline.

## Known blind spots

- The corpus checks the checker, not the semantics of the Ruby or C programs; a rule that is wrong in the same way on both sides of a comparison would not be caught.
- The Lean-only failure modes still need a machine with `lake`; the Crystal job uses the refutable primitive-type path and the certificate digest path, while the full proof suite runs in the Lean and corpus jobs.
- `c-audit` mutation cases cover the sequential guard rules in the fixture subset; interprocedural facts, constructor types and switch dispatch remain outside the audit.
- A new verification rule needs a mutation case before it is considered complete; the current list is the baseline, not an automatic generator.

Run it with `./scripts/with_prism.sh crystal spec spec/tartan/mutation_spec.cr`.
