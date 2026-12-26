# RBS versus CRuby drift across the core library

`contracts/ruby/overrides.json` already records five runtime-audited
differences between RBS and CRuby (`Float#**`, `Int#**`, `String#include?`,
`String#match?`, `String#start_with?`), but those were found over the 67
entries in `contracts/ruby/core.json`. The rbs 4.3.0 core library converts to
1,582 signatures, so `scripts/check_core_drift.rb` drives all of them against
real CRuby and reports what disagrees with the declared return type.

## Recipe

```bash
ruby scripts/check_core_drift.rb --fetch --check
ruby scripts/check_core_drift.rb --save
ruby scripts/check_core_drift.rb --json
ruby scripts/check_core_drift.rb --self-test
```

`--fetch` downloads the pinned rbs 4.3.0 gem into `~/.cache/tartan/gems`
(sha256 `b8d2b93b10b13599251ffc47545773b10856ca42be83b1339c743e28ed4c9ee0`,
`TARTAN_GEM_CACHE` overrides the cache). Every `core/**/*.rbs` file is converted
separately through `bin/tartan declarations`; signatures with overloads, block
or procedure types and intersections are omitted by the converter with a
diagnostic, not widened. The script builds deterministic representative
receivers and arguments from the declared parameter types, runs the calls in a
child Ruby process with a fresh working directory and environment per call, and
compares the observed return class with the declared return type. A mismatch is
classified as:

- `documented` when `contracts/ruby/overrides.json` already carries the same
  receiver, method and arity;
- `limitation` for a lowercase RBS alias (`path`, `io_timeout`, `param_types`,
  ...), a generic type variable (`E`, `K`), a namespace-relative name that does
  not resolve to a Ruby constant, or a `nil` return against a non-nil type;
- `drift` otherwise, with a concrete repro command in the JSON output.

`--check` fails when `signatures_checked` falls below the baseline or `drift`
rises (including a new drift signature). The baseline lives in
`scripts/core_drift.json`.

## Measurements

Measured on the v0.3.1 tree with Ruby 4.0.10:

| Metric | Value |
|---|---:|
| Converted signatures | 1,582 |
| Converter diagnostics | 788 |
| Signatures attempted | 1,179 |
| Signatures checked (at least one successful call) | 982 |
| Calls / raises | 2,047 / 465 |
| Mismatches | 11 |
| Documented overrides matched | 0 |
| Limitations | 11 (alias 6, generic 5) |
| New drift | 0 |

The 11 mismatches are all converter limitations, not CRuby drift:

| Signature | Declared | Observed | Reason |
|---|---|---|---|
| `Encoding::Converter#convpath/0` | `conversion_path` | `Array` | alias |
| `File::Stat#ftype/0` | `File::ftype` | `String` | alias |
| `GC.latest_compact_info/0` | `compact_info` | `Hash` | alias |
| `IO#timeout/0` | `io_timeout` | `NilClass` | alias |
| `Method#parameters/0` | `param_types` | `Array` | alias |
| `UnboundMethod#parameters/0` | `Method::param_types` | `Array` | alias |
| `Enumerator#next/0` | `E` | `Integer` | generic |
| `Enumerator#peek/0` | `E` | `Integer` | generic |
| `Range#begin/0` | `E` | `Integer` | generic |
| `Range#end/0` | `E` | `Integer` | generic |
| `Hash#key/1` | `nil \| K` | `String` | generic |

The five existing overrides were not triggered by the representative inputs:
`Int#**` already declares `Numeric` (Rational is a `Numeric`), `String#include?`
is driven with a `String`, `String#match?` and `String#start_with?` accept both
`String` and `Regexp` arguments, and `Float#**` is declared with overloads, so
the converter omits it. The `documented` branch is still exercised by
`--self-test`, which also checks that a substituted return type is classified
as drift and that a checked-count drop or drift rise fails the baseline.

## Coverage limits

Exclusions are reported in the baseline:

| Exclusion | Signatures |
|---|---:|
| Unsafe method (process, filesystem, reflection, blocking) | 137 |
| Setter or initialize | 55 |
| No representative receiver family | 185 |
| Module method that mutates global state | 21 |
| Too many parameters (more than 3) | 1 |
| Unbuildable arguments | 4 |

Of the 1,179 attempted signatures, 982 produced at least one successful call;
the other 197 raised on every representative input (blocking or missing
arguments, missing files, or methods that require a block). Calls are made on
fresh receivers in a clean working directory, so the run does not depend on
earlier side effects; container arguments are compared by class only, which
keeps type variance out of the mismatches, and overloaded signatures never
enter the compared set. The child process is given a 2 second timeout per call.

No new drift was found, so `contracts/ruby/overrides.json` and
`contracts/ruby/core.json` were not changed by this hunt.
