# Runtime observation and enforcement

`tartan runtime` runs a Ruby command under a TracePoint collector, compares the actual argument and return classes
with declared or statically inferred types, and reports what the executed paths did. It is a runtime companion to the
static proof: a proof says what the translated IR promises, and the observer shows what a real process produced.

## Observing a run

```shell
tartan runtime --paths lib --declarations declarations.json -- ruby test/run.rb
tartan runtime --paths lib --declarations declarations.json --format json -- ruby test/run.rb
```

`--paths PATH` filters the collector to source files under `PATH` and gives the static pass the same files; pass the
option more than once for several roots. `--declarations PATH` supplies the schema version 1 declarations document
described in [CONTRACTS.md](CONTRACTS.md); without it, the static pass uses the types inferred by the Ruby frontend.
The collector writes no output to the observed program except when `--fail-fast` raises a violation.

The text report prints one block per method with `file:line`, symbol, status, call count, expected return type,
observed classes, parameter classes, container samples and concrete violations. The JSON report uses
`schema_version` 1, sorts methods by symbol, and includes the same details plus counters for each status and for
sampled, unsampled, unsupported, narrower and violated containers. `--c-calls` also counts C method calls made from
watched paths in a `c_calls` object and prints `c_call` lines; it is off by default because C calls are frequent and
can dominate the run.

### Statuses

- `matches`: every observed argument and return class fits the declared or inferred type.
- `narrower`: the observed classes fit the type, but they cover only part of a union expected by the type.
- `violated`: an observed class is not a member of the expected type, or a sampled container element does not fit the
  expected element type. The report names the actual class and the expected type as the counterexample.
- `unobserved`: the method has a static type but the run never called it.
- `observed_only`: the run observed a method that static translation could not type (for example a method defined at
  runtime with `define_method`), or a method whose static translation was a cutoff. The observation is still recorded
  with its call count and classes, but there is no static obligation to compare against. A cutoff expectation is not
  enforced, so its observations are reported without violations unless a declaration supplied the expected type.

Reports are deterministic and contain no memory addresses or default values. Class names are normalized to Tartan
types: Ruby `Integer` is `IntTy`, `String` is `StringTy`, `TrueClass` and `FalseClass` are `BoolTy`, `NilClass` is
`NilTy`, `Symbol` is `SymbolTy`, `Float` is `FloatTy`, and other classes remain nominal names.

## Enforcing at the public boundary

```shell
tartan runtime --paths lib --declarations declarations.json --enforce -- ruby test/run.rb
tartan runtime --paths lib --declarations declarations.json --enforce --fail-fast -- ruby test/run.rb
```

With `--enforce`, the collector checks each observed call and return against the declarations in the child process.
The default enforce mode reports violations after the command finishes without failing the command's own tests.
`--fail-fast` raises a `TartanRuntime::Violation` exception on the first violation, so the child exits immediately and
the wrapper reports exit code 1. Both modes also produce the normal observation report.

The wrapper accepts Ruby positional, optional, rest, keyword and keyword-rest parameters through `TracePoint`
parameter metadata and the method binding, and handles block parameters by skipping them. It does not rewrite method
bodies, so it works with private methods and methods defined through `define_method`.

## Container sampling

Static translation keeps element types for container literals and constructors: `[1, 2]` is `Array(Int32)`,
`["a", 1]` is `Array(Int32 | String)`, `{"a" => 1}` is `Hash(String, Int32)`, `{1, "a"}` is `Tuple(Int32, String)`,
`1..5` is `Range(Int32)`, and `Array(Int32).new` / `Hash(String, Int32).new` carry their type arguments. The runtime
observer samples the first `--samples N` elements (default 5) of each observed `Array` or `Hash` down to `--depth D`
(default 2). Each container has its own status:

- `observed_matches`: every sampled element fits the expected element type.
- `narrower`: every sampled element fits, but they cover only part of a union element type.
- `violated`: a sampled element does not fit; the detail names the element index and its actual class.
- `unsampled`: the collection was empty, or no element could be sampled.
- `unsupported`: the collection is a custom object without `Array`/`Hash` element indexing, so only its class is
  checked; the summary counts these in `unsupported_containers`.

A `sampled` flag and separate counters record that sampling is not a complete check: when the collection is larger than
`N` or nested deeper than `D`, unseen elements are not claimed. Empty collections and nested containers beyond the depth limit are reported as `unsampled`, and custom collections
without standard `Array`/`Hash` indexing are reported as `unsupported` and checked only by their class.

## Exit codes and baselines

- `0`: every observed class matches and the child command succeeded.
- `1`: at least one violation was reported, or the child failed with a violation.
- `2`: an option, path, collector or child execution error.
- `4`: `--baseline PATH` was supplied and the number of observed methods fell below the baseline.

`--write-baseline PATH` writes a JSON ratchet with the observed method count, violation count and per-method statuses.
`--baseline PATH` compares the current run against it: fewer observed methods exits 4, and more violations than the
baseline exits 1. The observed-method floor is intentionally coarse so calling the same tests with extra instrumentation
does not make the baseline brittle; refresh it with `--write-baseline` when coverage grows.

`tartan runtime --self-test` builds a temporary Ruby program with a deliberately wrong declaration and requires a
`violated` JSON report and exit code 1, proving the observer and the exit-code ladder are wired together.

## Observed marks in the verify report

```shell
tartan runtime --paths lib --format json -- ruby test/run.rb > runtime-report.json
tartan verify lib/calc.rb --runtime-report runtime-report.json --format text
```

`tartan server` accepts the same report as the optional `runtime_report` param on `verify` and `verify_method`, so
a daemon client does not need to run the CLI to mark a method observed; the `observed` field appears in each report
entry exactly as it does for `tartan verify --runtime-report`. The daemon caches the parsed report per path and
re-reads it when the file's modification time or size changes. See [SERVER.md](SERVER.md).

`tartan verify --runtime-report PATH` reads a `tartan runtime --format json` report and marks every verified method
`Observed in tests: yes` when the report recorded at least one call for its symbol, and `no` otherwise. JSON reports
carry the same information as an `observed` boolean; the field is omitted when no runtime report was passed, so the
existing report schema is unchanged for callers that do not use it. The mark is evidence about one run, not a proof:
an `unobserved` method is still verified statically, and an observed method is still only as good as the declarations
it was verified against.

## A real run on docscribe-tartan

On 2026-12-26, `tartan runtime --paths lib --format json -- bundle exec rspec` ran from the docscribe-tartan checkout
(commit `1d6dcc1`, 65 rspec examples, 0 failures). The report covered 204 methods: 170 observed, 6 `matches`, 164
`observed_only` cutoffs, 34 `unobserved`, 565 sampled containers, 1 unsampled and 0 `violated`, exiting 0. The report
is deterministic: two consecutive runs produced identical summaries and method entries.

An earlier run on 2026-12-25 reported six violations and two more after the bare-return fix. All of them came from the
collector, not from the gem: Ruby fires a `:return` trace event with a `nil` value when a method exits through an
exception (for example `Client#fallback_verify_method` raising `UnknownMethodError` for an unknown symbol), so an
unwind was recorded as a `nil` return. The collector now tracks `:raise` and `:rescue` events and skips returns from
frames the exception unwound through. The two remaining violations after the bare-return fix were this exception-exit
artefact, not missing `nil` paths.

## Measured overhead

On a local CRuby 4.0.10 run on 2026-12-24, a one-method script took about 11 ms of fixed translation and wrapper
startup over plain `ruby`, and 50,000 observed calls took about 690 ms under the wrapper against 113 ms plain, roughly
12 µs per observed call (call and return events). Overhead grows with the number of observed calls and sampled
collection elements; narrowing `--paths` and lowering `--samples` or `--depth` reduces it.

## Sweep over the gem corpus

[RUNTIME-SWEEP.md](RUNTIME-SWEEP.md) records a run of this command on 16 cached gems with the drivers committed
der `spec/fixtures/runtime_sweep/`: 990 observed methods, 19 violated, triaged into declaration drift, converter
limits and collector limits. The limit that matters most there: observation depends on the driver, so absence of
violations is not absence of bugs.

## Limits

- The collector runs in one Ruby process. Child processes created with `fork` or `spawn`, and calls made on other
  threads, are not observed; the report only covers the main observed process.
- A method that exits through an exception has no return value. The collector tracks `:raise` and `:rescue` events and
  skips the `:return` event Ruby fires with `nil` while the exception unwinds, so only real returns are compared.
- C methods and Ruby methods implemented in extensions are not traced by TracePoint unless `--c-calls` is passed, and
  even then they are only counted per `Class#method` without argument or return checks. Methods defined through
  `method_missing` are not observed unless Ruby dispatches a real Ruby method. `define_method` methods are observed as
  `observed_only` because the static translator does not build an IR method for them.
- Only executed paths are observed. A method that is never called is `unobserved`, and a branch that never runs cannot
  produce a violation.
- Type checks use actual Ruby classes, not full generic or structural checking. `Array(String)` is checked as an
  `Array` at the call boundary; element types are sampled separately and marked as sampled rather than complete.
  Later mutation of an object after the call is not observed, and mutated collections are only seen when they cross an
  observed method boundary.
- When a method unwinds through an exception, the `:return` event may report a synthesized `nil` value. Treat return
  observations from frames unwound by an exception as best-effort rather than a normal return value.
- The observer records classes only. It does not verify value invariants, object identity, aliasing or purity, and it
  does not replace a proof over the translated IR.
