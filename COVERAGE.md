# Coverage report schema

`tartan coverage <file.cr>` translates a Crystal file and reports how its methods split between proven, conditional,
refuted and cut off. The report is versioned and deterministic, so two runs over the same source produce byte-identical
output and a coverage regression can fail CI the same way a proof regression does.

## Report

```json
{"version":2,"coverage":{"total_methods":4,"proven":0,"conditional":0,"refuted":0,"cutoff":2,"contracted_methods":4,"unproven_hypotheses_total":0,"proven_ratio":0.0,"effective_proven_ratio":0.0,"cutoffs_by_reason":{"cutoff.dynamic_dispatch":0,"cutoff.external_dependency":0,"cutoff.metaprogramming":0,"cutoff.missing_contract":2,"cutoff.search_limit_exceeded":0,"cutoff.unsupported_syntax":0}}}
```

Fields are always present in that order.

| Field | Meaning |
| --- | --- |
| `total_methods` | Every def in scope, including private and unannotated methods. |
| `proven` | Methods whose type obligation Lean proved. |
| `conditional` | Methods proven only under undischarged hypotheses. |
| `refuted` | Methods where Lean refuted the obligation. |
| `cutoff` | Methods the frontend could not translate, one reason each. |
| `contracted_methods` | Informational: methods that declare a return type. |
| `unproven_hypotheses_total` | Hypotheses still open across the run. |
| `proven_ratio` | `proven / total_methods`, rounded to four places. |
| `effective_proven_ratio` | `(proven + conditional) / (total_methods - cutoff)`, rounded to four places. |

## Cutoff reasons

A cutoff names one method and carries exactly one reason from a closed set. A site that needs a seventh reason means
the taxonomy is wrong, not that the site is special.

| Reason | Cause |
| --- | --- |
| `cutoff.missing_contract` | The method or a call lacks a declared type. |
| `cutoff.dynamic_dispatch` | The receiver type is unknown, so the call target cannot be resolved. |
| `cutoff.metaprogramming` | Macros, `{{ }}`, `{% %}`, and `method_missing`. |
| `cutoff.unsupported_syntax` | A construct with no IR shape yet, such as a block or `self`. |
| `cutoff.external_dependency` | `require`, `lib`, `fun`, and other code outside the file. |
| `cutoff.search_limit_exceeded` | The proof search hit its depth limit. |

Every reason key is emitted even when its count is zero, so a missing key never hides a regression.

## Status today

`tartan coverage` runs the frontend only, because `tartan verify` proves one method at a time. The `proven`,
`conditional` and `refuted` buckets stay zero until the report is built from verification results; the cutoff bucket
and `cutoffs_by_reason` are already meaningful.

## Exit codes

- `0`: the report was produced.
- `2`: parse, IO, or frontend internal error.

A cutoff does not fail the command, because the report is the answer. Use `tartan ir` when you want a nonzero exit for
each cutoff.
