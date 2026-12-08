# Diagnostics schema

`tartan verify` compiles an emitted Lean module with `lake env lean` and reports what Lean says as a versioned report.
This document is the contract for that report. The schema version is `2`; a breaking change bumps it.

## Report

The report is a single JSON object with four fields, written in this order:

```json
{"version":2,"verdict":"proven","diagnostics":[],"hypotheses":[]}
```

`version` is the schema version. `verdict` is the four-valued outcome described below. `diagnostics` is an array of
diagnostic objects, in the order Lean printed them. `hypotheses` lists the premises the run could not discharge, in the
order the frontend recorded them.

## Verdict

| Verdict | Meaning | Exit code |
| --- | --- | --- |
| `proven` | Every obligation holds and nothing was assumed. | 0 |
| `conditional` | The obligations hold under the listed premises. | 0, or 3 under a strict flag |
| `refuted` | The obligation is false: the inferred and declared types are different primitives, or Lean rejected an emitted proof for such a pair. | 1 |
| `cutoff` | TARTAN could not run the check: parse, toolchain, IO, internal, an emitter limitation, or a Lean rejection of a module that was expected to hold. | 2 |

A method with at least one open premise is `conditional`. The premise is a `Prop` parameter of the generated theorem
(`Tartan.CallTyping`), so the assumption is visible in the statement rather than hidden in the trusted base. The
type-level proof does not consume the premise yet, which makes `conditional` conservative: the verdict never claims
more than the certificate can show.

## Hypothesis object

Fields are always present, in this order:

| Field | Type | Notes |
| --- | --- | --- |
| `id` | string | `hyp:sha256:<hex>` over the semantic fields only, so moving a file keeps the identity. |
| `provider` | string | Frontend that produced the premise, for example `crystal`. |
| `symbol` | string | Call the premise is about, for example `String#frobnicate`. |
| `contract` | string | Human-readable claim the premise stands for. |
| `lean_prop` | string | The `Prop` emitted as a theorem parameter. |

Two runs over the same source produce the same ids, so premises are diffable in CI.

`tartan verify --format text` renders the same diagnostics as text:

```
src/example.cr:10:2: error [lean.tactic_error] Tactic `apply` failed: ...
  ⊢ Tartan.Subtype Tartan.Ty.intTy Tartan.Ty.stringTy
  trace:
    return Tartan.Ty.intTy
```

A clean run prints `No diagnostics.` followed by the verdict line. The report goes to stdout; usage errors
(`tartan verify: ...`) go to stderr.

```
Verdict: conditional (1 open premise).
  assumes String#frobnicate : Tartan.CallTyping "String#frobnicate" Tartan.Ty.stringTy
```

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
| `lean.unsolved_goals` | Lean left one or more goals unsolved. | 1, or 2 when the obligation is not refutable |
| `lean.tactic_error` | A tactic failed to apply. | 1 |
| `lean.type_mismatch` | A term has the wrong type. | 1 |
| `lean.timeout` | Lean exceeded its heartbeat limit. | 1 |
| `lean.error` | Any other Lean error. | 1 |
| `lean.warning` | A Lean warning. | unchanged |
| `tartan.unsupported_subtyping` | The emitter has no proof rule for the pair of types. | 2 |
| `tartan.search_limit_exceeded` | Lean rejected a module TARTAN expected to hold, so the emitter, a premise or the toolchain fell short. | 2 |
| `tartan.refuted_obligation` | The inferred and declared types are different primitives, so the obligation is false. | 1 |
| `tartan.parse_error` | The payload is not canonical IR JSON, or its id does not match. | 2 |
| `tartan.toolchain_error` | Lean or Lake is missing, or the module could not be loaded. | 2 |
| `tartan.io_error` | The input path could not be read. | 2 |
| `tartan.internal_error` | An unexpected failure. | 2 |

## Exit codes

- `0`: `proven`, or `conditional` without a strict flag.
- `1`: the obligation is refuted: two different primitive types, which no `Tartan.Subtype` rule relates.
- `2`: TARTAN could not run the check at all: parse, toolchain, IO, internal, emitter limitation, or a rejected module
  whose obligation is not refutable.
- `3`: premises were left open and a strict flag asked for a failure.
- `4`: a coverage gate failed. `tartan coverage` owns this code; the verdict codes above are unchanged.

`--strict` and `--deny-assumptions` turn any open premise into exit code `3`. `--max-hypotheses N` exits `3` when more
than `N` premises stay open, so a project can ratchet the number down as contracts are filled in.

`tartan.unsupported_subtyping` is exit code `2`, not `1`. The emitter cannot build a proof for that pair of types, which
says nothing about whether the obligation holds, so it is an execution limit rather than a refutation.

`tartan.refuted_obligation` is exit code `1`. It is raised when the inferred and the declared type are different
primitives: no `Tartan.Subtype` rule relates two distinct primitives, so the obligation is false and the run does not
need Lean to say so.

`tartan.search_limit_exceeded` is exit code `2`, and it is the counterpart of the rule above. When Lean rejects a module
TARTAN emitted for an obligation that is *not* refutable, the tool was wrong somewhere: the proof rule, a premise, or the
toolchain. That is a limitation of the run, not a judgement about the code, so the diagnostics carry both this code and
the Lean messages behind it. `tartan verify`, `tartan corpus` and `tartan coverage` all classify a rejection this way.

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

`tartan coverage` emits a separate version `2` document described here; its full contract lives in
[COVERAGE.md](COVERAGE.md). The coverage document and the verify report share the version number but not the shape:
the verify report has `verdict` and `hypotheses`, the coverage document has `coverage`. Version `2` adds a `coverage` object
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

## Certificates

A diagnostics report answers "did this obligation hold in this run". A certificate bundle answers "can someone else
check that it held without trusting the run": the manifest pins the toolchain, the contract set, the premises and the
axioms under a `cert_id` hashed from semantic inputs only. See [CERTIFICATES.md](CERTIFICATES.md).
