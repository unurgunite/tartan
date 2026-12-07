# Diagnostics schema

`tartan verify` compiles an emitted Lean module with `lake env lean` and reports what Lean says as a versioned report.
This document is the contract for that report. The schema version is `1`; a breaking change bumps it.

## Report

The report is a single JSON object with two fields, written in this order:

```json
{"version":1,"diagnostics":[]}
```

`version` is the schema version. `diagnostics` is an array of diagnostic objects, in the order Lean printed them.

`tartan verify --format text` renders the same diagnostics as text:

```
src/example.cr:10:2: error [lean.tactic_error] Tactic `apply` failed: ...
  ⊢ Tartan.Subtype Tartan.Ty.intTy Tartan.Ty.stringTy
  trace:
    return Tartan.Ty.intTy
```

A clean run prints `No diagnostics.` The report goes to stdout; usage errors (`tartan verify: ...`) go to stderr.

## Diagnostic object

Fields are always present, in this order:

| Field | Type | Notes |
| --- | --- | --- |
| `code` | string | Stable identifier from the table below. |
| `severity` | string | `error`, `warning`, or `info`. |
| `message` | string | Lean's message header, without the position prefix. |
| `file` | string or null | Method source file when the method has a span, otherwise the generated module path. |
| `line` | integer or null | 1-based line. Null when Lean reported no position. |
| `column` | integer or null | 1-based column. Null when Lean reported no position. |
| `goal` | string or null | Lean's context and goal, including hypotheses. Null when the message carries no goal. |
| `trace` | array of string | Branch trace of the method body, empty when there is none. |

`file`, `line`, and `column` point at the method's source span whenever the IR method has one, because Lean reports
positions in the generated module, not in the original source. Errors that come from the toolchain itself keep the
generated path or no position at all.

`trace` walks the IR body and records branches, calls, and returns with their static types, for example
`branch IsA Tartan.Ty.intTy at src/example.cr:10:2`, `subject: Tartan.Ty.intTy`, `then:`, `else:`. It answers "which
branch produced this obligation" when Lean only names a line of generated code.

## Codes

| Code | Meaning | Exit code |
| --- | --- | --- |
| `lean.unsolved_goals` | Lean left one or more goals unsolved. | 1 |
| `lean.tactic_error` | A tactic failed to apply. | 1 |
| `lean.type_mismatch` | A term has the wrong type. | 1 |
| `lean.timeout` | Lean exceeded its heartbeat limit. | 1 |
| `lean.error` | Any other Lean error. | 1 |
| `lean.warning` | A Lean warning. | unchanged |
| `tartan.unsupported_subtyping` | The emitter has no proof rule for the pair of types. | 2 |
| `tartan.parse_error` | The payload is not canonical IR JSON, or its id does not match. | 2 |
| `tartan.toolchain_error` | Lean or Lake is missing, or the module could not be loaded. | 2 |
| `tartan.io_error` | The input path could not be read. | 2 |
| `tartan.internal_error` | An unexpected failure. | 2 |

## Exit codes

- `0`: no error diagnostics.
- `1`: Lean rejected the emitted proof, so the obligation is refuted.
- `2`: TARTAN could not run the check at all: parse, toolchain, IO, internal, or emitter limitation.

`tartan.unsupported_subtyping` is exit code `2`, not `1`. The emitter cannot build a proof for that pair of types, which
says nothing about whether the obligation holds, so it is an execution limit rather than a refutation.

## Determinism

The same payload and the same Lean output always produce byte-identical JSON: no timestamps, no absolute temporary
paths when the method has a span, no map iteration order. This keeps reports diffable in CI.

## Certificate bundles

A verification that succeeds also produces a certificate bundle. A bundle is a directory named by `cert_id` with
three files: `manifest.json` (hashes and metadata only), `ir.json` (the canonical IR that was proved) and `Module.lean`
(the emitted Lean module). The bundle is byte-reproducible and keyed by `cert_id`, which is a content hash of the
semantic inputs only (schema version, judgment, IR hash, core hash, contracts hash, hypothesis ids). Tool version,
source path and timestamps are recorded in the manifest but excluded from `cert_id`, so a patch release does not
invalidate a valid proof. A third party checks the bundle with `lake env leanchecker` and does not have to trust TARTAN.

Bundles are written to `$XDG_CACHE_HOME/tartan/certs` (or `~/.cache/tartan/certs`) by default, or to an explicit
`--cert-dir PATH` for CI and audits. `refuted` certificates are always kept: a refuted bundle is a reproducible
counterexample and part of the counterexample corpus.

The manifest carries `judgment` (`typing_contract`, `vm_assumption` or `refinement`), `verdict`
(`proven`, `conditional`, `refuted` or `cutoff`), the list of open `hypotheses`, and the `axioms` the proof depends on.
The full schema and its rationale are in `docs/adr/0001-tcb-and-certificate-bundle.md`.

## Schema version 2: coverage

Report schema version `1` is current for `tartan verify`. `tartan coverage` already emits the version `2` coverage
document described here; its full contract lives in [COVERAGE.md](COVERAGE.md). Version `2` adds a `coverage` object
next to `diagnostics`:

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

`proven_ratio` is `proven / total_methods`; `effective_proven_ratio` is `(proven + conditional) / total_methods`,
because a conditional result is still a true statement about the program under its named assumptions.

`total_methods` counts every `def` in scope, including private methods and methods without a contract, minus what
`--exclude` and `--exclude-file` remove. An unannotated method lands in `cutoff.missing_contract`, so missing
annotations stay visible instead of shrinking the denominator. `contracted_methods` is informational.
`cutoffs_by_reason` always emits all six keys in alphabetical order, including zeros, so reports diff line by line.

Exit code `3` is added for conditional results under `--strict` or `--deny-assumptions`, or when open hypotheses exceed
`--max-hypotheses N`. It never replaces `1` (refuted) or `2` (could not run).

The cutoff vocabulary is closed to six reasons (`cutoff.missing_contract`, `cutoff.dynamic_dispatch`,
`cutoff.metaprogramming`, `cutoff.unsupported_syntax`, `cutoff.external_dependency`, `cutoff.search_limit_exceeded`).
Adding a reason requires changing `docs/adr/0003-cutoff-taxonomy-and-coverage.md`, this document and the specs.
