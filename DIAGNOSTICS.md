# Diagnostics schema

`tartan verify` compiles an emitted Lean module with `lake env lean` and reports what Lean says as a versioned report.
This document is the contract for that report. The schema version is `3`; a breaking change bumps it.

## Report

The report is a single JSON object with its fields written in this order:

```json
{
  "version": 3,
  "verdict": "proven",
  "diagnostics": [],
  "hypotheses": [],
  "assumptions": [
    {
      "source": "annotation",
      "reference": "Calc#answer param value"
    }
  ]
}
```

`version` is the schema version. `verdict` is the four-valued outcome described below. `diagnostics` is an array of
diagnostic objects, in the order Lean printed them. `hypotheses` lists the premises the run could not discharge, in the
order the frontend recorded them. `assumptions` lists every type fact the proof stands on, in traversal order. A sixth
field, `declarations`, is present only when the run was given a declarations document:

```json
"declarations":{
  "unused": 12,
  "missing": [
    "Calc#gone"
  ],
  "declined": [
    "Calc#label"
  ]
}
```

`unused` counts the signatures in the whole document that this file did not use. `missing` names declarations whose
owner is defined in this file but whose method is not, and `declined` names declarations this file's methods matched
but could not bind. Only `missing` and `declined` are reported on stderr for a single file; the rest of a project-wide
document is summarized by `unused` instead of flooding the warning stream.

When the input is a `.cr` or `.rb` source file rather than one method payload, `tartan verify` checks every method and
writes one report per method on its own line. A declaration in `missing` adds one `<file>` warning report carrying the
`tartan.declaration_missing` diagnostic. The object shape is unchanged, so a reader parses lines rather than inventing a
second schema.

## Verdict

| Verdict       | Meaning                                                                                                                                                                            | Exit code                   |
|---------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|-----------------------------|
| `proven`      | Every obligation holds and nothing was assumed.                                                                                                                                    | 0                           |
| `conditional` | The obligations hold under the listed premises.                                                                                                                                    | 0, or 3 under a strict flag |
| `refuted`     | The obligation is false: the inferred and declared types are different primitives, or Lean rejected an emitted proof for such a pair.                                              | 1                           |
| `cutoff`      | TARTAN could not run the check: parse, toolchain, IO, internal, an emitter limitation, a Lean rejection of a module that was expected to hold, or a goal that says nothing at all. | 2                           |

A method with at least one open premise is `conditional`. The premise is a `Prop` parameter of the generated theorem
(`Tartan.CallTyping`), so the assumption is visible in the statement rather than hidden in the trusted base. The
type-level proof does not consume the premise yet, which makes `conditional` conservative: the verdict never claims
more than the certificate can show.

## Hypothesis object

Fields are always present, in this order:

| Field       | Type   | Notes                                                                                  |
|-------------|--------|----------------------------------------------------------------------------------------|
| `id`        | string | `hyp:sha256:<hex>` over the semantic fields only, so moving a file keeps the identity. |
| `provider`  | string | Frontend that produced the premise, for example `crystal`.                             |
| `symbol`    | string | Call the premise is about, for example `String#frobnicate`.                            |
| `contract`  | string | Human-readable claim the premise stands for.                                           |
| `lean_prop` | string | The `Prop` emitted as a theorem parameter.                                             |

Two runs over the same source produce the same ids, so premises are diffable in CI.

## Assumption object

An assumption records a type fact the report relied on without proving it. Fields are always present, in this order:

| Field       | Type   | Notes                                                                                              |
|-------------|--------|----------------------------------------------------------------------------------------------------|
| `source`    | string | `declaration`, `annotation`, `contract`, `hypothesis` or `inference`.                              |
| `reference` | string | What was assumed: a parameter, a contract entry, a hypothesis id, an ivar or a local.             |

Declared parameters come from a declarations document (`declaration`) or a source annotation (`annotation`).
Every contract entry the translator used is recorded as `contract` with its `Receiver#method/arity` key, and every
`CallTyping` or `ConstantValue` premise appears as `hypothesis` with its stable id. Types learned from ivar writes or
local inference are `inference`. Under `--strict` or `--deny-assumptions`, any assumption makes the run exit `3`; a
proven method with no parameters and no external calls has an empty list.

`tartan verify --format text` renders the same diagnostics as text:

```
src/example.cr:10:2: error [tartan.refuted_obligation] Tartan.Ty.intTy is not below Tartan.Ty.stringTy
  witness: 1 : Tartan.Ty.intTy is not a Tartan.Ty.stringTy
```

A clean run prints `No diagnostics.` followed by the verdict line. The report goes to stdout; usage errors
(`tartan verify: ...`) go to stderr.

```
Verdict: conditional (1 open premise).
  assumes String#frobnicate : Tartan.CallTyping "String#frobnicate" Tartan.Ty.stringTy
  assuming: hypothesis hyp:sha256:...
```

## SARIF

`tartan verify --format sarif` (and `tartan ir --format sarif`, `tartan coverage --format sarif`,
`tartan premises --format sarif`)
writes one SARIF 2.1.0 log with `$schema` set to `https://json.schemastore.org/sarif-2.1.0.json`. The log has one run
whose
`tool.driver` is `tartan` with the tool version and the rules that the results reference. The mapping is fixed:

| Source           | `ruleId`                                                | `level`                                                        | Location                                | Properties                                        |
|------------------|---------------------------------------------------------|----------------------------------------------------------------|-----------------------------------------|---------------------------------------------------|
| Diagnostic       | `code`, unchanged                                       | `error` for `error`, `warning` for `warning`, `note` otherwise | `file` and `line`/`column` when present | `symbol`, `goal`, `trace`, `witness`              |
| Open premise     | `tartan.open_premise`                                   | `note`                                                         | none                                    | `id`, `symbol`, `contract`, `lean_prop`, `method` |
| Cutoff event     | the cutoff token, for example `cutoff.missing_contract` | `warning`                                                      | span start line and column when present | `symbol`, `hint`                                  |
| Coverage entry   | `tartan.refuted_obligation` or the cutoff token         | `error` for refuted, `warning` for cutoff                      | method `file`                           | `symbol`, `verdict`, `hint` for cutoffs           |
| Violated premise | `tartan.premise_violated`                               | `error`                                                        | the checked source file                 | `symbol`, `premise`                               |

Rule short descriptions come from the code table below and from the cutoff hints. The run's `properties` carry the run
context: `file`, `exit_code` and `verdict` for verify, `file` for ir and premises, and the summary counters for
coverage.
The diagnostic codes are the same as in `--format json`; SARIF changes only how they are presented. A log with no
results
is still a valid SARIF document with an empty `rules` and `results` array.

## Cutoff reasons and hints

Cutoffs are not diagnostics of the program: they say the check did not run. The token is the rule id in SARIF, and the
hint is printed under the cutoff on stderr and included in SARIF rule and result properties.

| Token                          | Meaning                                                                 | Hint                                                                                |
|--------------------------------|-------------------------------------------------------------------------|-------------------------------------------------------------------------------------|
| `cutoff.declared_shape`        | A write widens a collection whose declared shape forbids the new value. | write a value the declared shape allows, or declare the wider shape                 |
| `cutoff.dynamic_dispatch`      | The receiver type is not statically known.                              | make the receiver's type explicit with an annotation or a declaration               |
| `cutoff.external_dependency`   | The call leaves the analyzed sources.                                   | add a declaration for the external call with `--declarations`                       |
| `cutoff.metaprogramming`       | The method is generated at runtime.                                     | write the generated method out explicitly                                           |
| `cutoff.missing_contract`      | A call has no declared signature.                                       | declare the callee with `--declarations`, or narrow the call to a type TARTAN knows |
| `cutoff.search_limit_exceeded` | The proof search or Lean run hit its limit.                             | simplify the method or narrow the recursive and union types                         |
| `cutoff.unsupported_syntax`    | The construct is outside the supported subset.                          | rewrite the construct in the supported subset, or report it as a frontend gap       |

## Diagnostic object

Fields are always present, in this order:

| Field      | Type            | Notes                                                                                 |
|------------|-----------------|---------------------------------------------------------------------------------------|
| `code`     | string          | Stable identifier from the table below.                                               |
| `severity` | string          | `error`, `warning`, or `info`.                                                        |
| `message`  | string          | Lean's message header, without the position prefix.                                   |
| `file`     | string or null  | Method source file when the method has a span, otherwise the generated module path.   |
| `line`     | integer or null | 1-based line. Null when Lean reported no position.                                    |
| `column`   | integer or null | 1-based column. Null when Lean reported no position.                                  |
| `goal`     | string or null  | Lean's context and goal, including hypotheses. Null when the message carries no goal. |
| `trace`    | array of string | Branch trace of the method body, empty when there is none.                            |
| `witness`  | string or null  | Finite counterexample value for a refuted obligation, null for every other verdict.  |

`file`, `line`, and `column` point at the method's source span whenever the IR method has one, because Lean reports
positions in the generated module, not in the original source. Errors that come from the toolchain itself keep the
generated path or no position at all.

`trace` walks the IR body and records branches, calls, and returns with their static types, for example
`branch IsA Tartan.Ty.intTy at src/example.cr:10:2`, `subject: Tartan.Ty.intTy`, `then:`, `else:`. It answers "which
branch produced this obligation" when Lean only names a line of generated code.

`witness` is present on every refuted obligation. It is a finite value of the inferred primitive type, taken from a
literal body when one exists and otherwise from a representative value (`0`, `true`, `nil`, `0.0`, `""` or
`:example`), followed by the inferred and declared types. A witness shows why the types cannot meet; it is not a claim
that a particular call returns that value.

## Codes

| Code                           | Meaning                                                                                                | Exit code                                    |
|--------------------------------|--------------------------------------------------------------------------------------------------------|----------------------------------------------|
| `lean.unsolved_goals`          | Lean left one or more goals unsolved.                                                                  | 1, or 2 when the obligation is not refutable |
| `lean.tactic_error`            | A tactic failed to apply.                                                                              | 1                                            |
| `lean.type_mismatch`           | A term has the wrong type.                                                                             | 1                                            |
| `lean.timeout`                 | Lean exceeded its heartbeat limit.                                                                     | 1                                            |
| `lean.error`                   | Any other Lean error.                                                                                  | 1                                            |
| `lean.warning`                 | A Lean warning.                                                                                        | unchanged                                    |
| `tartan.unsupported_subtyping` | The emitter has no proof rule for the pair of types.                                                   | 2                                            |
| `tartan.search_limit_exceeded` | Lean rejected a module TARTAN expected to hold, so the emitter, a premise or the toolchain fell short. | 2                                            |
| `tartan.refuted_obligation`    | The inferred and declared types are different primitives, so the obligation is false.                  | 1                                            |
| `tartan.vacuous_goal`          | The goal is `Top`, which every type satisfies, so the run proves nothing about the method.             | 2                                            |
| `tartan.tautological_premises` | Every premise only restates the goal, so the theorem assumes what it proves.                           | 2                                            |
| `tartan.parse_error`           | The payload is not canonical IR JSON, or its id does not match.                                        | 2                                            |
| `tartan.toolchain_error`       | Lean or Lake is missing, or the module could not be loaded.                                            | 2                                            |
| `tartan.io_error`              | The input path could not be read.                                                                      | 2                                            |
| `tartan.internal_error`        | An unexpected failure.                                                                                 | 2                                            |
| `tartan.declaration_missing`   | A declaration names a method whose owner is present in the source but whose method is not.             | unchanged (warning)                          |

`tartan.internal_error` is a bug in a frontend or the translator, not a property of the source. When it happens while
translating one method, that method becomes a cutoff whose message starts with `internal error:` and names the method;
the rest of the file still reaches the IR, and `tartan coverage` keeps the other files' verdicts. A failure that stops
the file before any method can be translated (a parse error or an undecodable tree) is reported as
`tartan.internal_error` or `tartan.parse_error` with exit code `2`; in `tartan coverage` such a file becomes one
`<file>` cutoff entry instead of ending the run.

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

`tartan.vacuous_goal` is exit code `2`. `Subtype x top` holds for every `x`, so a theorem with a `Top` goal is true
however wrong the method is. A method whose inferred and declared type are both `Top` used to be reported as `proven`;
that was a number without a check behind it. The verifier now recognises the goal and reports it without starting Lean,
and `tartan coverage` records such a method as a cutoff with reason `cutoff.missing_contract`, since the missing piece
is a type. `tartan cert` writes no bundle for it: a bundle whose theorem is `top <: top` is evidence of nothing.

`tartan.tautological_premises` is exit code `2`, for the same reason one level down. A premise that only restates the
method's own goal is true but empty, and a verdict of `conditional` on it reads as coverage. The frontend used to
produce them in bulk, by assuming the calling method's promised return type for *every* unresolved call; that is gone,
and a promise now answers only for the call the body itself is. A method whose every premise restates its goal is
reported as a cutoff with the reason `cutoff.missing_contract`, because a type for the callee is what is missing. A
premise that came from a declared signature or a contract keeps its claim, so one real assumption is enough for the
method to stay conditional.

`tartan.search_limit_exceeded` is exit code `2`, and it is the counterpart of the rule above. When Lean rejects a module
TARTAN emitted for an obligation that is *not* refutable, the tool was wrong somewhere: the proof rule, a premise, or
the
toolchain. That is a limitation of the run, not a judgement about the code, so the diagnostics carry both this code and
the Lean messages behind it. `tartan verify`, `tartan corpus` and `tartan coverage` all classify a rejection this way.

## Determinism

The same payload and the same Lean output always produce byte-identical JSON: no timestamps, no absolute temporary
paths when the method has a span, no map iteration order. This keeps reports diffable in CI.

## Certificate bundles

`tartan verify` reports and stops; `tartan cert` turns the same run into a bundle you can keep. A bundle is a directory
named by `cert_id` with three files: `manifest.json` (hashes and metadata only), `ir.json` (the canonical IR that was
proved) and `Module.lean` (the emitted Lean module). The bundle is byte-reproducible and keyed by `cert_id`, which is a
content hash of the semantic inputs only (schema version, judgment, IR hash, core hash, contracts hash, hypothesis ids).
Tool version, source path and timestamps are recorded in the manifest but excluded from `cert_id`, so a patch release
does not invalidate a valid proof. A third party re-checks the bundle by recomputing the id, re-emitting the module from
the stored IR and compiling it with `lake env lean`, so no trust in TARTAN is needed.

Bundles are written to `$XDG_CACHE_HOME/tartan/certs` (or `~/.cache/tartan/certs`) by default, or to an explicit
`--cert-dir PATH` for CI and audits. `refuted` certificates are always kept: a refuted bundle is a reproducible
counterexample and part of the counterexample corpus.

The manifest carries `judgment` (`typing_contract`, `vm_assumption` or `refinement`), `verdict`
(`proven`, `conditional`, `refuted` or `cutoff`), the list of open `hypotheses`, and the `axioms` the proof depends on.
The full schema is in [CERTIFICATES.md](CERTIFICATES.md) and the rationale in
[docs/adr/0001-tcb-and-certificate-bundle.md](docs/adr/0001-tcb-and-certificate-bundle.md).

## Other versioned JSON documents

Every command that prints JSON carries a version field, so a consumer can reject a document it does not understand:

| Command              | Field                                                    | Version   | Document                                                                     |
|----------------------|----------------------------------------------------------|-----------|------------------------------------------------------------------------------|
| `tartan verify`      | `version`                                                | 3         | this report, one object per method                                           |
| `tartan server`      | protocol `1` in `ping`, same report as verify            | 2         | [SERVER.md](SERVER.md)                                                       |
| `tartan coverage`    | `schema_version`                                         | 4         | [COVERAGE.md](COVERAGE.md)                                                   |
| `tartan premises`    | `version`                                                | 1         | `file`, `violated`, `premises`                                               |
| `tartan corpus`      | `version`                                                | 1         | `total`, `matched`, `files` (`name`, `expected`, `observed`, `ok`, `detail`) |
| `tartan doctor`      | `version`                                                | 1         | `ok`, `crystal`, `executable`, `tools` (`name`, `version`, `path`)           |
| `tartan cache stats` | `version`                                                | 1         | `directory`, `entries`, `size`, `oldest`                                     |
| `tartan cache prune` | `version`                                                | 1         | `removed`, `freed`                                                           |
| `tartan lean`        | `version`                                                | 1         | `symbol`, `module`                                                           |
| `tartan cert`        | `schema_version` in the manifest, `version` in `--check` | 1         | [CERTIFICATES.md](CERTIFICATES.md)                                           |
| `tartan ir`          | per-method payload                                       | IR schema | `tartan ir` prints a JSON array of canonical method payloads                 |

## Coverage is a separate document

`tartan coverage` writes its own report, schema version 3, with a different shape: `summary` counters plus a `methods`
list, one entry per method, and no `verdict` or `hypotheses` field. It is versioned on its own so either document can
change without dragging the other along, and the baseline in the repository is the same document `--format json`
prints. `--format sarif` projects the same report to SARIF results (refuted and cutoff methods). The full contract, the
field meanings and the gate rules live in [COVERAGE.md](COVERAGE.md).
