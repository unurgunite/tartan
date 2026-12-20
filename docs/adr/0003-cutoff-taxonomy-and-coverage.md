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

| Code                           | Meaning                                                                                                  |
|:-------------------------------|:---------------------------------------------------------------------------------------------------------|
| `cutoff.declared_shape`        | A write widens a collection whose shape came from an annotation or declaration.                          |
| `cutoff.missing_contract`      | A required signature or annotation is absent.                                                            |
| `cutoff.dynamic_dispatch`      | Dynamic `send`, or dispatch on a receiver that cannot be resolved to a contract.                         |
| `cutoff.metaprogramming`       | `define_method`, `method_missing`, `eval`, `class_eval`, `instance_eval`.                                |
| `cutoff.unsupported_syntax`    | An AST construct that is not lowered to canonical IR yet.                                                |
| `cutoff.external_dependency`   | A C extension, FFI call or unmodeled runtime primitive with no declared contract.                        |
| `cutoff.search_limit_exceeded` | A Lean heartbeat, depth or timeout limit was reached, or Lean rejected a module TARTAN expected to hold. |

A cutoff event carries the reason code, the symbol, an optional source position and a human detail string. The detail
is prose for a human; the reason code is what tooling reads.

### Cutoffs are per method, never fatal

A frontend must not abandon a file because one construct is unsupported. At the time of this decision `Unsupported`
propagated out of the file translation, so a file that held one method with an untyped parameter produced no methods at
all and no coverage. That is incompatible with a denominator over every `def`.

Therefore a cutoff is an event attached to one method, it names that method, and the method counts as exactly one cutoff
with exactly one reason. Only a parse failure is fatal for the file, because without a syntax tree there is nothing to
count.

The six reasons classify causes, not symptoms. A construct that the language would dispatch dynamically is reported as
`cutoff.dynamic_dispatch` even though from the adapter's point of view it is only an unsupported node, and a construct
that only exists at compile time is reported as `cutoff.metaprogramming`. If a site cannot be assigned to one of the six
without inventing a reason, that is a signal that the taxonomy is wrong, not that the site needs a seventh string.

### Coverage is its own versioned document

`tartan coverage` produces one deterministic document, report schema version 3, and the baseline stored in the repo is
the same document:

```json
{
  "schema_version": 4,
  "summary": {
    "total_methods": 42,
    "proven": 31,
    "conditional": 6,
    "refuted": 1,
    "cutoff": 4,
    "unproven_hypotheses_total": 9,
    "proven_ratio": 0.7381,
    "effective_proven_ratio": 0.8810,
    "cutoffs_by_reason": {
      "cutoff.declared_shape": 0,
      "cutoff.dynamic_dispatch": 0,
      "cutoff.external_dependency": 0,
      "cutoff.metaprogramming": 1,
      "cutoff.missing_contract": 1,
      "cutoff.search_limit_exceeded": 0,
      "cutoff.unsupported_syntax": 2
    }
  },
  "methods": [
    {
      "file": "src/a.cr",
      "symbol": "A#f",
      "verdict": "proven",
      "unproven_hypotheses": 0,
      "cutoff_reason": null
    }
  ]
}
```

The `methods` list is the reason the format earns its keep: a diff shows which method moved from proven to conditional,
not just that a number changed. `symbol` carries the owner, so two classes that define the same method name cannot
collapse into one entry.

Two ratios, because they answer different questions:

- `proven_ratio` is `proven / total_methods`, the strict floor;
- `effective_proven_ratio` is `(proven + conditional) / total_methods`, the share of methods that are verified under
  named assumptions.

`total_methods` counts every `def` in scope, including private methods and methods without any contract. Counting
unannotated methods in the denominator is deliberate: a method with no contract shows up as
`cutoff.missing_contract`, so the absence of annotations is visible in the ratio instead of quietly shrinking the
sample.

`cutoffs_by_reason` always prints all six keys, including zeros, so a line-by-line diff shows only real movement.

A goal that is `Top` counts as a cutoff with reason `cutoff.missing_contract`, not as a proof. `Subtype x top` holds for
every `x`, so such a theorem is true however wrong the method is; counting it would let a run claim coverage it never
checked. The taxonomy stays closed because the missing piece really is a type.

A file is proved with one Lean run: every method sits in its own namespace inside one module. If that run fails, the
file is re-run method by method, so a single broken method cannot take its neighbours' diagnostics with it. The verdicts
are identical either way, which is what makes the fast path optional rather than a second semantics.

### CI treats coverage as a gate, over the shared methods

A run compares itself with a checked-in baseline and fails on a confidence drop for an existing method, on a proven
method that disappeared, on a new refuted method, and on a rise in `unproven_hypotheses_total`.

The ratios are compared **over the methods both runs have**. A project-wide ratio punishes new work: adding a file of
cutoffs lowers `proven_ratio` even though nothing regressed, and a gate that fails on new code teaches people to stop
adding code. A new method is held only to the rules a single method can fail on: it may be cut off, it may not be
refuted.

A coverage-gate failure exits `4`, not `1`. `1` means a refuted obligation; a coverage regression is a different
statement about a different thing.

## Consequences

Positive:

- the cutoff distribution tells us which frontend work buys the most coverage, so prioritisation stops being guesswork;
- reports are diffable in CI, which makes coverage regressions visible in review;
- the enum forces every new unsupported construct to be classified and specified.

Negative:

- report schema version moved from 1 to 2 and then to 3, so consumers of the older reports need a migration note;
- the denominator includes unannotated and private methods, so early numbers on real codebases will look low until the
  contract manifests and the frontend cover more ground;
- every cutoff site in the frontend has to name a reason, which is a real edit across the translator;
- ratios must be computed over a stable definition of "method", otherwise totals shift between runs and diffs lie.
