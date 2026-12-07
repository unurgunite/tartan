# ADR 0003: Closed cutoff taxonomy and diffable coverage metrics

- Status: Accepted
- Date: 2026-12-07

## Context

A verifier that cannot say how much it verified is not auditable. If a large share of methods in a real codebase falls
into cutoffs and those cutoffs are free-form strings, then "sound" degrades into "silent about everything", and two
reports cannot be compared. Coverage has to be a first-class number with a closed vocabulary behind it.

## Decision

### One closed enum for cutoff reasons

`Tartan::IR::CutoffReason` has exactly six values. Adding a seventh requires changing this ADR, `DIAGNOSTICS.md` and
the exhaustive spec, which is the point: the vocabulary cannot drift.

| Code | Meaning |
| :--- | :------ |
| `cutoff.missing_contract` | A required signature or annotation is absent. |
| `cutoff.dynamic_dispatch` | Dynamic `send`, or dispatch on a receiver that cannot be resolved to a contract. |
| `cutoff.metaprogramming` | `define_method`, `method_missing`, `eval`, `class_eval`, `instance_eval`. |
| `cutoff.unsupported_syntax` | An AST construct that is not lowered to canonical IR yet. |
| `cutoff.external_dependency` | A C extension, FFI call or unmodeled runtime primitive with no declared contract. |
| `cutoff.search_limit_exceeded` | A Lean heartbeat, depth or timeout limit was reached. |

A cutoff event carries the reason code, the symbol, an optional source position and a human detail string. The detail
is prose for a human; the reason code is what tooling reads.

### Cutoffs are per method, never fatal

A frontend must not abandon a file because one construct is unsupported. Today `Unsupported` propagates out of the file
translation, so a file that holds one method with an untyped parameter produces no methods at all and no coverage. That
is incompatible with a denominator over every `def`.

Therefore a cutoff is an event attached to one method, it names that method, and the method counts as exactly one cutoff
with exactly one reason. Only a parse failure is fatal for the file, because without a syntax tree there is nothing to
count.

The six reasons classify causes, not symptoms. A construct that the language would dispatch dynamically is reported as
`cutoff.dynamic_dispatch` even though from the adapter's point of view it is only an unsupported node, and a construct
that only exists at compile time is reported as `cutoff.metaprogramming`. If a site cannot be assigned to one of the six
without inventing a reason, that is a signal that the taxonomy is wrong, not that the site needs a seventh string.

### Coverage is part of the verify report

`tartan verify --format json` gains a deterministic `coverage` object under report schema version 2:

```json
{
  "version": 2,
  "coverage": {
    "total_methods": 42,
    "contracted_methods": 36,
    "proven": 31,
    "conditional": 6,
    "refuted": 1,
    "cutoff": 4,
    "unproven_hypotheses_total": 9,
    "proven_ratio": 0.7381,
    "effective_proven_ratio": 0.8810,
    "cutoffs_by_reason": {
      "cutoff.dynamic_dispatch": 0,
      "cutoff.external_dependency": 0,
      "cutoff.metaprogramming": 1,
      "cutoff.missing_contract": 1,
      "cutoff.search_limit_exceeded": 0,
      "cutoff.unsupported_syntax": 2
    }
  },
  "diagnostics": []
}
```

Two ratios, because they answer different questions:

- `proven_ratio` is `proven / total_methods`, the strict floor;
- `effective_proven_ratio` is `(proven + conditional) / total_methods`, the share of methods that are verified under
  named assumptions.

`total_methods` counts every `def` in scope, including private methods and methods without any contract, minus whatever
`--exclude` and `--exclude-file` remove. Counting unannotated methods in the denominator is deliberate: a method with no
contract shows up as `cutoff.missing_contract`, so the absence of annotations is visible in the ratio instead of
quietly shrinking the sample. `contracted_methods` is reported for reference only and never replaces the denominator.

`cutoffs_by_reason` always prints all six keys in alphabetical order, including zeros, so a line-by-line diff between
two reports shows only real movement.

### CI treats coverage as a gate

Verification runs compare the current report with a baseline and fail on a drop in `proven` or `effective_proven_ratio`
and on a rise in `unproven_hypotheses_total`. A coverage regression is as serious as a failing proof, because it means
the tool quietly stopped checking something.

## Consequences

Positive:

- the cutoff distribution tells us which frontend work buys the most coverage, so prioritisation stops being guesswork;
- reports are diffable in CI, which makes coverage regressions visible in review;
- the enum forces every new unsupported construct to be classified and specified.

Negative:

- report schema version moves from 1 to 2, so consumers of the v1 report need a migration note;
- the denominator includes unannotated and private methods, so early numbers on real codebases will look low until the
  contract manifests and the frontend cover more ground;
- every cutoff site in the frontend has to name a reason, which is a real edit across the translator;
- ratios must be computed over a stable definition of "method", otherwise totals shift between runs and diffs lie.
