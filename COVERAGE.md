# Coverage report schema

`tartan coverage <path>...` translates and proves every method under the given files or directories (`.cr` and `.rb`
alike), then reports how they split between proven, conditional, refuted and cut off. The report is versioned and
deterministic, so two runs over the same source produce byte-identical output.

`--write-baseline` stores the report unchanged, so the baseline in `.tartan/coverage-baseline.json` is the same document
that `--format json` prints. There is one format to keep honest, not two. `--format sarif` projects the same report to
SARIF results for refuted and cutoff methods.

## How a file is proved

A file is emitted as one Lean module with each method in its own namespace, and one `lake env lean` run checks all of
them, up to a 16 MiB byte budget (`TARTAN_MAX_BATCH_BYTES`). That is where the speed comes from: the cost is the Lean
startup, not the number of methods.

If that run fails for any reason, the batch is split in half recursively until each part passes or holds a single
method, which is verified on its own. The verdicts are identical either way; the split exists so a single broken method
cannot take the diagnostics of its neighbours with it. A hung run is killed after 120 seconds for a file and 60 seconds
for a single method; `--timeout SECONDS` sets both caps for one run.

## The proof cache

A method whose inputs did not change does not need Lean again. The key covers the method's canonical payload, the
pinned toolchain and the digest of the formal core, so a changed contract, signature or core lemma is a miss and a
stale verdict is impossible. A hit returns the stored report, which is byte-identical to what the run would print.

A run that could not reach Lean at all — a checkout without a built `lean/.lake`, a lake that failed to load, a
missing olean — keeps nothing. The key cannot see whether the libraries are built, so a stored failure would be served
until someone deleted the directory; the report says `tartan.toolchain_error` instead and the next run asks again.

A file whose methods are all cached needs no Lean at all. Over docscribe's 76 library files a first run takes about
20 seconds and the second about 0.2; the corpus gate goes from 2.4 seconds to 0.01. The cost is disk: one small JSON
file per method under `~/.cache/tartan/proofs` (`$XDG_CACHE_HOME` is honoured).

- `TARTAN_CACHE_DIR` puts the store somewhere else.
- `TARTAN_NO_CACHE=1` disables it, including the read.

`tartan cert` always compiles: the certificate records the axiom list, and that is a question only Lean can answer.

## Report

```json
{
  "schema_version": 4,
  "summary": {
    "total_methods": 2,
    "proven": 1,
    "conditional": 1,
    "refuted": 0,
    "cutoff": 0,
    "unproven_hypotheses_total": 2,
    "proven_ratio": 0.5,
    "effective_proven_ratio": 1.0,
    "cutoffs_by_reason": {
      "cutoff.declared_shape": 0,
      "cutoff.dynamic_dispatch": 0,
      "cutoff.external_dependency": 0,
      "cutoff.metaprogramming": 0,
      "cutoff.missing_contract": 0,
      "cutoff.search_limit_exceeded": 0,
      "cutoff.unsupported_syntax": 0
    }
  },
  "methods": [
    {
      "file": "samples/crystal/demo.cr",
      "symbol": "A#label",
      "verdict": "proven",
      "unproven_hypotheses": 0,
      "cutoff_reason": null
    },
    {
      "file": "samples/crystal/demo.cr",
      "symbol": "A#frob",
      "verdict": "conditional",
      "unproven_hypotheses": 2,
      "cutoff_reason": null
    }
  ]
}
```

`summary` fields are always present in that order. `methods` is sorted by `(file, symbol)`, and `symbol` carries the
owner (`A#label` for an instance method, `A.label` for a class method, the bare name at the top level), so two classes
that define the same method name stay apart. A cutoff names the method it happened in, in the same spelling, and a
method appears once however the run reached it: Lean proves the type a method carries without looking at its body, so a
proof and a cutoff recorded inside the same body are two facts about one method, and the entry keeps the proof.

| Field                       | Meaning                                                                                                            |
|-----------------------------|--------------------------------------------------------------------------------------------------------------------|
| `total_methods`             | Every def in scope, including private and unannotated methods.                                                     |
| `proven`                    | Methods whose type obligation Lean proved with nothing assumed.                                                    |
| `conditional`               | Methods proven only under undischarged hypotheses.                                                                 |
| `refuted`                   | Methods where the obligation is false.                                                                             |
| `cutoff`                    | Methods the frontend could not translate, or the run could not check, or whose goal says nothing, one reason each. |
| `unproven_hypotheses_total` | Hypotheses still open across the run.                                                                              |
| `proven_ratio`              | `proven / total_methods`, rounded to four places.                                                                  |
| `effective_proven_ratio`    | `(proven + conditional) / total_methods`, rounded to four places.                                                  |

`conditional` counts as covered in `effective_proven_ratio` but never in `proven_ratio`, and
`unproven_hypotheses_total` is printed next to both, so an assumption cannot hide inside a ratio.

When a baseline is loaded, `summary` is recomputed from `methods`. A stale or hand-edited summary cannot skew a gate.

## State model

Translation is single-threaded and follows the order the files are given. A
global written by one file is visible to the files after it; a union keeps two
methods that write one name from narrowing each other. The order is the order of
arguments to `tartan coverage`, so pass files in the order the program loads
them. A stateful call clears the globals the current method saw, because it may
run code that writes them; globals recorded by earlier files stay as they were.

An instance variable read in a method that does not write it gets the type the
class's `initialize` gave it. A write in any other method does not establish the
field for every object, so it does not change that answer.

## Cutoff reasons

A cutoff names one method and carries exactly one reason from a closed set. A site that needs a seventh reason means
the taxonomy is wrong, not that the site is special.

| Reason                         | Cause                                                                                                                              | Example                                         |
|--------------------------------|------------------------------------------------------------------------------------------------------------------------------------|-------------------------------------------------|
| `cutoff.declared_shape`        | A write widens a collection whose shape came from an annotation or declaration, so the declared promise is no longer true.         | `def add(x : Array(Int32)); x << "s"; end`      |
| `cutoff.missing_contract`      | The method or a call lacks a declared type, including a method whose goal is `Top` and one whose premises only restate its goal.   | a method whose inferred goal is `Top`           |
| `cutoff.dynamic_dispatch`      | The receiver type is unknown, so the call target cannot be resolved.                                                               | a method call on a value whose type is `Top`    |
| `cutoff.metaprogramming`       | Macros, `{{ }}`, `{% %}`, and `method_missing`.                                                                                    | `macro` or `def method_missing`                 |
| `cutoff.unsupported_syntax`    | A construct with no IR shape yet.                                                                                                  | `abstract def f` without a body                 |
| `cutoff.external_dependency`   | `require`, `lib`, `fun`, and other code outside the file.                                                                          | `require "json"`                                |
| `cutoff.search_limit_exceeded` | The proof search, the emitter or the toolchain could not finish the obligation, or Lean rejected a module TARTAN expected to hold. | a recursive union that exceeds the search limit |

A method is also counted here rather than as conditional when every premise it carries only restates its own goal: such
a theorem assumes what it proves. A promise from the signature answers only for the call the body itself is; a step
towards it is a cutoff with `cutoff.missing_contract` instead, because nothing in the file says what that call returns.
Premises on a cutoff still count towards `unproven_hypotheses_total`; a cutoff is a verdict about the proof, not about
the assumptions hiding in it.

A method whose goal is `Top` is counted here rather than as proven. `Subtype x top` holds for every `x`, so such a
theorem is true however wrong the method is, and counting it would let a run report coverage it never checked. The
reason is `cutoff.missing_contract` because the missing piece is a type. On a real project this is not an edge case:
over one gem's `lib` directory, 555 of 694 translated methods had a `Top` goal, so the honest proven ratio went from
98% to 19% when the rule was introduced.

Every reason key is emitted even when its count is zero, so a missing key never hides a regression.

## The baseline gate

```shell
tartan coverage corpus/crystal corpus/ruby samples/crystal --write-baseline .tartan/coverage-baseline.json
tartan coverage corpus/crystal corpus/ruby samples/crystal --baseline .tartan/coverage-baseline.json
```

The checked-in baseline covers `corpus/crystal`, `corpus/ruby` and `samples/crystal`, so a Crystal or Ruby case that
loses its verdict fails the gate. CI runs the same command over the same paths.

A run fails when any of these is true:

- an existing method lost confidence: `proven` became `conditional`, `cutoff` or `refuted`, or `conditional` became
  `cutoff` or `refuted`;
- an existing method disappeared and it used to be proven or conditional;
- a conditional method gained open hypotheses;
- a new method is refuted;
- `unproven_hypotheses_total` grew;
- `proven_ratio` or `effective_proven_ratio` dropped **over the methods both runs have**.

Ratios are compared over the shared methods on purpose. Adding a file full of cutoffs is new work, not a regression, and
a gate that fails on it teaches people to stop adding files. A new method is held only to the per-method rules: it may
be cut off, it may not be refuted.

`--min-effective-ratio R` and `--max-refuted N` are absolute thresholds for callers that do not want a baseline file.

## What the numbers look like on real code

As a snapshot taken 2026-12-31 with `./bin/tartan coverage /path/to/docscribe/lib --format text`,
over docscribe's `lib/` (76 files, Ruby) the run reports 1,379 methods: 322 proven, 10 conditional,
0 refuted, 18 open premises, `proven_ratio` 0.2335 and `effective_proven_ratio` 0.2408. The declaration
document run (`--declarations DECL3`) reported 401 proven and ratio 0.2908 on the same date. These are
external snapshots; repository numbers are re-measured by `./scripts/measure.sh` and checked with
`./scripts/measure.sh --check` against `scripts/measurements.txt`. The rate is low because Ruby writes down almost no
types: a method whose goal is `Top`
proves nothing and is counted as `cutoff.missing_contract`, so the ratio measures how many methods carry a type an
obligation can be built on, not how much of the code was read.

Most of the missing coverage is one cause — the value a body calls has no type the file states — which is what an
imported signature document is for. The number worth watching between releases is `proven` plus `conditional`, not
`total_methods`: a rising method count with a flat proven count means more code was reached and nothing more was
proved. Compare a project against its own baseline rather than against another release: before v0.1.10 the denominator
counted diagnostics, so every ratio from an earlier release is lower for the same code.

## Exit codes

- `0`: the report was produced and every gate passed.
- `2`: parse, IO or toolchain error.
- `4`: a coverage gate failed. Not `1`: `1` means a refuted obligation, and a coverage regression is a different
  statement.

A cutoff or a refuted method alone does not fail the command, because the report is the answer. Use `--max-refuted` or
`--baseline` when you want a gate.

A method counts as `refuted` only when the obligation is known to be false, which today means the inferred and declared
types are different primitives. A module Lean rejects in any other case is a limit of the run and lands in
`cutoff.search_limit_exceeded`, so a bug in the emitter cannot masquerade as a counterexample.
