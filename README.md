<p align="center">
  <img src="assets/icons/icon_848x848.png" alt="TARTAN logo" width="128" height="128">
</p>

<h1 align="center" id="tartan" aria-label="TARTAN">⊢ ⊤∀ℝ⊥∀ℕ</h1>

<p align="center">
  <strong>T</strong>ype <strong>A</strong>nalysis, <strong>R</strong>easoning, <strong>T</strong>heorems, <strong>A</strong>nnotations, and <strong>N</strong>ormalization.<br>
  <em>Lean-backed type verification for Ruby and Crystal.</em>
</p>

TARTAN is a Lean-backed type verification engine for Ruby and Crystal. It translates source code into a canonical
A-Normal Form IR and compiles verification obligations into Lean 4 theorems checked by Lean's kernel. TARTAN is a
developer preview; the Crystal and Ruby frontends translate a documented subset each and the command line reads both.
See GitHub Releases for the current scope and release notes.

* [Architecture](#architecture)
    * [Proof selection](#proof-selection)
    * [What a proof covers](#what-a-proof-covers)
    * [IR to EvalM](#ir-to-evalm)
* [Trust and limits](TRUST.md)
* [Experiment protocol](EXPERIMENTS.md)
* [Requirements](#requirements)
* [Changelog](#changelog)
* [Build](#build)
* [Commands](#commands)
* [Measuring the numbers](#measuring-the-numbers)
* [Benchmarking the wall clock](#benchmarking-the-wall-clock)
* [Output formats](#output-formats)
* [Exit codes](#exit-codes)
* [Diagnostics](#diagnostics)
* [Certificates](#certificates)
* [Crystal frontend](#crystal-frontend)
* [Ruby frontend](#ruby-frontend)
* [Proof cache](#proof-cache)
* [Status](#status)
* [JIT differential](#jit-differential)
* [Development](#development)
* [CI and releases](#ci-and-releases)
* [ZJIT HIR audit](#zjit-hir-audit)
* [YARV bytecode audit](#yarv-bytecode-audit)
* [YJIT abstract types](#yjit-abstract-types)
* [CRuby C audit](#cruby-c-audit)
* [Static tooling](#static-tooling)

## Architecture

TARTAN turns a method into a canonical IR value, emits a Lean theorem for the return type, and lets Lean check the
proof. `tartan verify` reports the Lean diagnostics back on the method source span. The diagram marks implemented pieces
with solid lines and planned frontends and runtime pieces with dashed lines.

```mermaid
flowchart TB
    subgraph CLI["CLI layer (Crystal)"]
        Main["src/tartan/main.cr<br/>binary entry point"]
        Cli["Tartan::CLI<br/>--version · doctor · ir · lean · verify · cert"]
        Doctor["doctor<br/>Crystal · Lean · Lake · elan"]
        LeanCmd["lean<br/>method JSON → Lean module"]
        Verify["verify<br/>method JSON → diagnostics"]
        IrCmd["ir<br/>source → IR JSON"]
        CertCmd["cert<br/>method JSON → certificate bundle"]
        CovCmd["coverage · corpus<br/>per-file batch · baseline gate"]
        Stubs["server · cache<br/>unix socket · stats/prune"]
    end

    subgraph IR["Canonical IR (Crystal)"]
        Serializer["Tartan::IR::Serializer<br/>canonical JSON · SHA-256 id"]
        Method["Method / Parameter<br/>purity · source span"]
        Expr["Expr nodes<br/>literal · var · branch · call<br/>phi · rescue · loop"]
        Type["Type algebra<br/>Bot · Top · primitives<br/>nominal · union · inter · tuple · proc · record"]
        Validator["Validator<br/>bindings · reachability · cycles"]
        Normalize["Type#normalize<br/>flatten · strip · sort · dedup"]
    end

    subgraph FE["Frontends (Crystal)"]
        Prism["Prism binding<br/>pm_serialize_parse"]
        Decoder["Serialized tree decoder<br/>generated node table"]
        RubyAdapter["Ruby adapter<br/>prism nodes → neutral tree"]
        RubyFE["Ruby frontend"]
        Adapter["Crystal adapter<br/>Crystal::Parser → neutral tree<br/>(only file naming the compiler API)"]
        Symbols["SymbolTable<br/>declared signatures"]
        Translator["Translator<br/>locals · branch narrowing · cutoffs"]
    end

    subgraph Backend["Lean 4 backend (Crystal)"]
        Emitter["Tartan::Backends::Lean4::Emitter<br/>def + theorem"]
        Proof["Proof selection<br/>refl · top · bot · union_sup<br/>inter_elim · nominal · tuple · proc · record<br/>union_elim · inter_intro"]
        Lake["lake env lean<br/>(--check)"]
    end

    subgraph Diag["Diagnostics (Crystal)"]
        LeanOutput["LeanOutput<br/>parse errors · warnings · goals"]
        Reporter["Reporter<br/>map Lean positions to IR spans"]
        Tracer["Tracer<br/>branch trace · types"]
        Report["Report<br/>schema 2 · verdict · JSON · text"]
    end

    subgraph Cert["Certificates (Crystal)"]
        Tcb["Tcb<br/>core · contracts · toolchain digests"]
        Manifest["Manifest<br/>cert_id · verdict · premises · axioms"]
        Bundle["Bundle + Store<br/>manifest.json · ir.json · Module.lean"]
        Checker["Checker<br/>recompute id · re-emit · recompile"]
    end

    subgraph Lean["Lean 4 kernel"]
        Types["Tartan.Types<br/>Ty · key · canonicalUnion/Inter"]
        Subtyping["Tartan.Subtyping<br/>Subtype · SubtypeList · trans"]
        Normalization["Tartan.Normalization<br/>normalize_sound"]
        Canonical["Tartan.Canonical<br/>GoodTy · normalize_idempotent"]
        Semantics["Tartan.Semantics<br/>State · Heap · EvalM · preservation"]
        Tests["Tartan.Tests + Generated<br/>#guard · example · golden modules"]
    end

    subgraph Planned["Planned frontends and runtime"]
        RBS["RBS/Sorbet contracts<br/>JSON manifests"]
        CFE["CRuby C frontend<br/>libclang"]
        YJIT["YJIT abstract types frontend<br/>guards · block versions"]
        ZJIT["ZJIT HIR frontend"]
        Runner["Runner<br/>cache reuse of certificates"]
        Server["JSON-RPC daemon<br/>Unix socket"]
    end

    Main --> Cli
    Cli --> Doctor
    Cli --> LeanCmd
    Cli --> Stubs
    Cli --> IrCmd
    IrCmd --> Adapter
    IrCmd --> RubyFE
    Cli --> CovCmd
    RubyFE --> Prism
    Prism --> Decoder
    Decoder --> RubyAdapter
    RubyAdapter --> Symbols
    Adapter --> Symbols
    Symbols --> Translator
    Translator --> Method
    Cli --> Verify
    Verify --> Serializer
    Verify --> Lake
    Lake --> LeanOutput
    LeanOutput --> Reporter
    Reporter --> Tracer
    Tracer --> Expr
    Reporter --> Report
    Verify --> Report
    Cli --> CertCmd
    CertCmd --> Verify
    CertCmd --> Manifest
    Manifest --> Tcb
    Manifest --> Bundle
    Bundle --> Serializer
    CertCmd --> Checker
    Checker --> Emitter
    Checker --> Lake
    LeanCmd --> Serializer
    Serializer --> Method
    Method --> Type
    Method --> Expr
    Expr --> Type
    Validator --> Method
    Type --> Normalize
    Normalize --> Emitter
    Emitter --> Proof
    Emitter --> Types
    Proof --> Subtyping
    Lake --> Types
    Types --> Subtyping
    Subtyping --> Normalization
    Normalization --> Canonical
    Subtyping --> Semantics
    Tests --> Types
    Tests --> Subtyping
    Tests --> Canonical
    RBS -.-> Translator
    CFE -.-> Method
    YJIT -.-> Method
    ZJIT -.-> Method
    Runner -.-> Emitter
    Runner -.-> Server
    Server -.-> Serializer
    classDef planned fill:#f6f6f6,stroke:#999,stroke-dasharray:4 3,color:#555
    class RBS,CFE,YJIT,ZJIT,Runner,Server planned
```

Source: [assets/diagrams/architecture.mmd](assets/diagrams/architecture.mmd). GitHub renders this block directly;
`bash assets/diagrams/render.sh` produces SVG files for viewers without Mermaid support.

### Proof selection

The emitter selects a proof rule from the shape of the inferred and declared types. When no rule applies it raises
`UnsupportedSubtyping` and the CLI exits 2.

```mermaid
flowchart TD
    Start["Inferred type I<br/>Declared type D"] --> Eq{"normalize I =<br/>normalize D?"}
    Eq -->|yes| Refl["subtype_refl"]
    Eq -->|no| Top{"D = Top?"}
    Top -->|yes| TopRule["subtype_top"]
    Top -->|no| Bot{"I = Bot?"}
    Bot -->|yes| BotRule["subtype_bot"]
    Bot -->|no| UnionSup{"D is a union<br/>and I is a member?"}
    UnionSup -->|yes| US["union_sup<br/>(by simp [definition])"]
    UnionSup -->|no| InterElim{"I is an intersection<br/>and D is a member?"}
    InterElim -->|yes| IE["inter_elim<br/>(by simp)"]
    InterElim -->|no| Shape{"Same nominal,<br/>tuple, or proc?"}
    Shape -->|nominal| Nom["Subtype.nominal<br/>SubtypeList over arguments"]
    Shape -->|tuple| Tup["Subtype.tuple<br/>SubtypeList over elements"]
    Shape -->|proc| Proc["Subtype.proc<br/>params reversed (contravariant)<br/>plus return type"]
    Shape -->|no| UnionElim{"I is a union and<br/>every member <: D?"}
    UnionElim -->|yes| UE["union_elim<br/>rcases each member"]
    UnionElim -->|no| InterIntro{"D is an intersection<br/>and every member >: I?"}
    InterIntro -->|yes| II["inter_intro<br/>each member proved recursively"]
    InterIntro -->|no| Fail["UnsupportedSubtyping<br/>CLI exit 2"]
    classDef failure fill: #fff0f0, stroke: #c33, color: #900
    class Fail failure
```

Source: [assets/diagrams/proof-selection.mmd](assets/diagrams/proof-selection.mmd). Regenerate with
`bash assets/diagrams/render.sh`.

### What a proof covers

The theorem is about the canonical IR, not about the source file at runtime. `proven` means the obligation holds for the
translated method under the listed premises. The frontend, the AST-to-IR translator, the canonical serializer and the
Lean emitter are part of the trusted base: the kernel checks that the proof matches the statement, not that the
statement matches the Ruby or Crystal source. A translator defect can therefore weaken or misdescribe a theorem while
Lean still accepts it. That boundary is stated in [TRUST.md](TRUST.md) and [THREAT-MODEL.md](THREAT-MODEL.md), and a
bundle records the IR and
core digests rather than a source-level certificate in [CERTIFICATES.md](CERTIFICATES.md). The source-to-IR fidelity
harness in [FIDELITY.md](FIDELITY.md) checks the structural expectations that keep the translation honest, including
branches, calls, blocks, exceptions, loops, multiple assignment and the existing corpus. A second check prints the pure
part of a method back to Ruby and compares its behaviour with the source, so a translation that keeps the IR shape but
changes evaluation order or repeats a side effect is not invisible.

The statements themselves are part of the build. `lean/Tartan/Tests/Claims.lean` restates each headline theorem as a
named `Prop` and proves that claim by the theorem, so a changed statement fails to elaborate even if the theorem name
still exists. The same module runs `#audit_axioms`, which uses `Lean.collectAxioms` and accepts only `propext`,
`Classical.choice` and `Quot.sound`; `sorryAx` and custom axioms fail it. `./scripts/check_claims.sh --self-test` runs
this check, proves that a statement mismatch and a custom axiom are both rejected, and is part of the Lean CI job.

### IR to EvalM

`lean/Tartan/IR.lean` adds a typed subset of the canonical IR, a `Compiles` relation that lowers it into the pure
`Tartan.Expr` semantics from `lean/Tartan/Semantics.lean`, and `Tartan.IR.lower`, a reference lowering whose agreement
with every `Compiles` derivation is proved by `lower_spec`. `evalM_preserves_type_ir` proves that a typed IR
expression which compiles and evaluates produces a value whose type is a subtype of its declared type while the state
stays well formed. The Crystal backend lowers methods in that fragment to both `Tartan.Expr` terms (`SemanticExpr`) and
`Tartan.IR.Expr` terms (`SemanticIR`) and emits `<method>_expr`, `<method>_ir`, and
`theorem <method>_agrees : <method>_expr = Tartan.IR.lower <method>_ir := rfl`, so the kernel checks the two encoders
against the reference lowering. Certificate manifests carry the `typing_contract` judgment and `Certificate::Checker`
rejects unknown judgment names. The bridge covers literals, variables, assignment sequences with fresh bindings and
same-type rebinding, boolean `ite`, narrowing branches, opaque effect nodes, raises, rescues, loops, phis and returns,
including early returns normalized into branches with `ret` arms. A narrowing branch over a variable (`is_a` with a test type, `is_nil` with
`nil`) lowers to `Tartan.Expr.narrow`/`Tartan.IR.Expr.narrow`, which narrows the subject in the then arm. A call, ivar
or global read and write, constant read, literal equality test or `respond_to?` lowers to an opaque `effect` node
tagged with its origin, whose result type and state preservation are hypotheses rather than claims, and an opaque node
in statement position is bound to a generated `#seq` local so the surrounding sequence keeps its shape. A `raise`,
`rescue` or `loop` lowers to its own `raiseException`, `rescue` or `loop` term, where a raise is typed at any type, a
rescue needs both arms below the result type, and a loop needs a boolean condition whose body and `nil` result are
below the result type; a `phi` names the bindings that merge and lowers to an effect, requiring every incoming value to
be a plain variable read. An assignment whose binding nobody reads keeps only the value it evaluates, so a loop body
ending in an assignment still encodes. Records, non-boolean truthy branches, narrower branches whose subject is not a
variable and effect nodes with a non-atomic operand remain cutoffs under ADR 0002, and the source-to-IR translation
stays inside the trusted base described above. The early-return rewrite is a
Crystal-side normalization inside the encoders, checked for encoder agreement but not proved as a source-to-IR
translation step. The decision and its limits are recorded in [ADR 0012](docs/adr/0012-ir-evalm-soundness.md) and in
[lean/SEMANTICS.md](lean/SEMANTICS.md).

`spec/fixtures/agrees/` holds small synthetic Ruby and Crystal sources for the source-level shapes the bridge covers:
an assignment sequence (`let_form.rb`), an explicit return (`return_form.rb`), a boolean branch (`ite_form.cr`), a
variable (`var_form.cr`), early-return and nested early-return methods (`early_return.cr`,
`nested_early_return.cr`), a narrowing branch (`narrow_form.rb`), an assignment fed by a call (`effect_form.cr`), a
rescue (`rescue_form.rb`), a loop (`loop_form.cr`) and a phi (`phi_form.cr`). `spec/tartan/backends/lean4/semantic_ir_source_spec.cr` translates them through the real
frontends, checks the emitted terms and compiles every `<method>_agrees` theorem when Lake is available.
`ruby scripts/check_agrees.rb src spec/fixtures/agrees` reports how many proven methods emit an agreement theorem,
splits them into `compiled` and `hypothesized` outcomes and re-checks each certificate with `tartan cert --check`; the
coverage CI job runs it over `src` and the fixtures. `ruby scripts/check_agrees_source.rb --self-test` additionally
runs every fixture under CRuby or Crystal on a small input grid, checks that the observed value and class agree with the
pinned observation and the theorem's return type, and verifies that a mutated program is caught. This is a finite check
of the source-level examples, not a proof of source-to-IR fidelity.
`spec/tartan/backends/lean4/bridge_conformance_spec.cr` records one
outcome for every `Tartan::IR::Expr` subclass, so an IR node added without a bridge decision fails the suite.

## Requirements

- Crystal 1.22.3 or newer
- Lean 4.36.0 via elan, required by `tartan doctor` and `tartan verify --format` compilation steps
- `lake` on `PATH`
- A C compiler and `.cache/prism/2.2.0` when building from source (`tartan doctor` reports both)

The release binary does not bundle Lean. `tartan doctor` reports `missing` and `tartan verify` reports a
`tartan.toolchain_error` diagnostic with exit code `2` when Lean or Lake is absent.

`scripts/bootstrap_lean.sh` installs elan and the toolchain pinned in `lean/lean-toolchain`. Pass `--check` to verify a
machine without downloading anything, or `--offline` to fail instead of reaching the network. The script does not run
`lake build`; that stays an explicit step.

On every platform the Lean compiler runs with `--memory=4096`, which Lean enforces itself. Set
`TARTAN_LEAN_MEMORY_MB` to a positive number of megabytes to change the cap, or to `0` to disable it.

## Changelog

`CHANGELOG.md` records what each release added, changed and still refuses.

## Build

TARTAN links [prism](https://github.com/ruby/prism) statically to read Ruby
source. The library is pinned and built from source by a script, so a compiler
is all you need:

```shell
./scripts/build_prism.sh   # once per version, builds .cache/prism/2.2.0
./scripts/with_prism.sh shards build
./scripts/with_prism.sh crystal spec
./bin/tartan --version
./bin/tartan doctor
```

`with_prism.sh` sets `CRYSTAL_LIBRARY_PATH` and runs the command. The released
binaries already carry the parser, so nothing is installed at run time.

## Commands

Every command accepts `--help`. Output formats are described under [Output formats](#output-formats), and the exit
statuses under [Exit codes](#exit-codes).

### --version

```shell
tartan --version
```

Prints the TARTAN version.

### doctor

```shell
tartan doctor
tartan doctor --format json
```

Checks that the Lean toolchain, `lake`, `elan` and the compiler inputs needed on this machine are present. A missing
required tool is reported and exits `2`; a release binary does not need the source-build tools.

### verify

```shell
tartan verify method.json
tartan verify method.json --format json
tartan verify method.json --format sarif
tartan verify source.cr
tartan verify script.rb --declarations signatures.json
```

Emits the module, compiles it with `lake env lean`, and reports diagnostics as text, with `--format json`, or as a
SARIF 2.1.0 log with `--format sarif` for editors and code scanning. The JSON schema and the SARIF mapping are
versioned and documented in [DIAGNOSTICS.md](DIAGNOSTICS.md). Lean errors are mapped back to the method source span,
and every error carries the branch trace of the walked IR. Use `-` as the input path to read the payload from stdin. A
`.cr` or `.rb` path is translated first and every method is verified; text mode prints one block per method, JSON mode
one object per line, and sarif one log with every method and cutoff of the run.

`--declarations PATH` reads the declarations JSON document described in [CONTRACTS.md](CONTRACTS.md).
`--runtime-report PATH` reads a `tartan runtime --format json` report and marks each method `observed` or not; the same path is accepted as the `runtime_report` param on the server's `verify` and `verify_method` requests
(`Observed in tests: yes` or `no` in text output, and an `observed` boolean in JSON), so a proof can be read together
with the evidence that the method actually ran in a test.

The report carries a four-valued verdict. `proven` means every obligation in the translated IR holds with nothing
assumed, `conditional` means it holds under the listed premises, `refuted` means the obligation is false, and `cutoff`
means the check could not run. `proven` is not a claim that the source method is free of runtime bugs: the translation
boundary above and the premises are part of every verdict. A `refuted` verdict is reserved for an obligation TARTAN can
show to be false, which today means two different primitive types, since no `Tartan.Subtype` rule relates them. Any
other Lean failure is a limit of the run, reported as `tartan.search_limit_exceeded` with exit code `2`, because the
proof rule, a premise or the toolchain fell short rather than the code being wrong.

A premise is a call the frontend could not resolve: instead of a silent `Top` the emitted theorem takes it as a `Prop`
parameter, so the assumption is visible in the statement. `--strict` or `--deny-assumptions` turns any open premise into
exit code `3`, and `--max-hypotheses N` exits `3` when more than `N` premises stay open.

### ir

```shell
tartan ir source.cr
tartan ir script.rb
tartan ir source.cr --output methods.json
tartan ir source.cr --format text
tartan ir source.cr --format sarif
```

Parses a Crystal or Ruby file, translates every fully typed method into the canonical IR, and prints a JSON array of
method payloads. Feed one of them to `tartan lean` or `tartan verify` to reach Lean. `--output PATH` writes the payload
to a file, `--format text` prints one line per method, and `--format sarif` writes the cutoffs as a SARIF 2.1.0 log.
Constructs outside the supported subset are reported as cutoffs with a hint on stderr and make the command exit `2`,
because an unchecked obligation is not a refutation.

### lean

```shell
tartan lean method.json
tartan lean method.json --check
tartan lean method.json --format json
```

Reads a canonical method JSON payload and prints a self-contained Lean module. Add `--check` to compile it with
`lake env lean`, or `--output PATH` to write it to a file.

### declarations

```shell
tartan declarations lib/ --output declarations.json --manifest declarations.manifest.json
```

Converts `.rbs` and `.rbi` files, or directories walked recursively, into a declarations JSON document. Unsupported
constructs are reported as diagnostics instead of being widened to `untyped`. `--manifest PATH` writes a sidecar with
each input file's raw SHA-256, the converter version and the canonical digest of the produced document. Add
`--gem NAME --gem-version VERSION` to pin an unpacked gem's RBS signatures as external assumptions with source digests;
`tartan verify --declarations` prints `proven assuming external signature` with their provenance,
`--strict`/`--deny-assumptions` lists them, and `--trust-gem-rbs` or an allowlist entry marks them verified (see
[CONTRACTS.md](CONTRACTS.md)).

### callers

```shell
tartan callers --declarations declarations.json lib/
tartan callers --declarations declarations.json --format json lib/
```

Checks call sites across Ruby and Crystal files, or directories walked recursively, against a declarations document.
The receiver and argument types come from the inferred IR: a call is `proven` when every argument type is a subtype
of the declared parameter type, `refuted` with a witness when an argument is visibly outside it, and a `cutoff` when
the receiver is ambiguous or the declaration is missing. An argument whose nominal type arguments the caller does
not know, a nil-containing union the declaration does not admit, and a declared `Object` stop at a cutoff instead of
refuting; a refutation is reserved for a visible primitive mismatch. The report is ordered by file, line and column
and exits `1` when any call site is refuted.

### runtime

```shell
tartan runtime --paths lib --declarations declarations.json -- ruby test/run.rb
tartan runtime --paths lib --declarations declarations.json --enforce --fail-fast -- ruby test/run.rb
```

Runs a Ruby command under a TracePoint collector and compares observed argument and return classes with declared or
inferred types. Reports use `matches`, `narrower`, `violated`, `unobserved` and `observed_only`; Array and Hash
elements are sampled to a bounded depth with `observed_matches`, `narrower`, `violated`, `unsampled` and `unsupported`
statuses. `--enforce` checks calls in the child, `--fail-fast` stops on the first violation, `--c-calls` counts C calls
made from watched paths, and `--baseline` / `--write-baseline` ratchet the observed-method count.
[RUNTIME.md](RUNTIME.md) records the options, measured overhead and limits.

### coverage

```shell
tartan coverage source.cr
tartan coverage source.cr --format json
tartan coverage source.cr --format sarif
```

Translates and proves every method under the given files or directories, and reports how they split between proven,
conditional, refuted and cut off. A file is proved with one Lean run, every method in its own namespace; if that run
fails, the file is re-proved method by method so a single broken method cannot hide its neighbours' diagnostics. Every
method is counted once, so the report diffs cleanly between runs.

`--baseline .tartan/coverage-baseline.json` compares the run with the checked-in baseline and exits `4` on a
regression; `--write-baseline` refreshes it. The report and the baseline are the same document. The schema lives in
[COVERAGE.md](COVERAGE.md).

### report

```shell
tartan report corpus/crystal --format markdown
tartan report corpus/crystal --format json --out report.json
tartan report lib --declarations declarations.json --runtime runtime-report.json --format sarif --out report.sarif
```

Verifies every method under the given files or directories and writes one audit document instead of one output stream
per command: the summary counts, proven obligations, refuted obligations with their witness, cutoffs with a reason and
span, and, with `--runtime`, the methods a `tartan runtime --format json` report observed. Eligible methods of a file
are checked in one batched `lake env lean` run before the per-method path is used, and the reports keep the same
verdicts, witnesses and spans. Paths are written relative to the working directory and the document carries no
timestamp, so two runs over one tree are byte identical; `ruby scripts/check_sarif.rb --report <path>` validates the
SARIF 2.1.0 form in CI without uploading anything. A file the frontend cannot read becomes one file-level cutoff rather
than stopping the run. Exit `0` means every method was proven or conditional, `1` a method was refuted, and `2` an
execution error or a cutoff.

### signature-audit

```shell
tartan signature-audit lib/ --declarations sig/
tartan signature-audit lib/ --declarations declarations.json --format json
```

Finds declared return types that the method body contradicts. A static pass selects candidates — a union carrying
`nil` against a declaration that does not admit it, a different primitive, or the same nominal with a different
number of type arguments — and Lean checks each emitted obligation. A candidate Lean rejects prints as
`<symbol>: declared <type>, body <type>, witness <value>` and exits `1`; a candidate Lean accepts is printed as
skipped, and a clean tree exits `0`. `--declarations` accepts a declarations JSON document, an RBS or RBI file or
directory converted on the fly, or `-` for stdin; `--gem NAME --gem-version VERSION` reads cached RBS for a gem.
Exit `2` is an option or toolchain error.

A finding is a witness, not proof of a bug: it says the declared type and the inferred body type cannot both hold
under the Lean model, and the inferred type can itself be an approximation. The nil-union candidate is picked when a
nil literal or a value whose type carries nil is what the body returns on some path, so an unmodelled `||` does not
produce one. When nil enters only through a call result — a callee whose declared return type carries nil, or a call
whose return type is unknown next to an explicit nil — the method is printed as skipped with the reason and the nil
witness instead of as a finding.

### corpus

```shell
tartan corpus
tartan corpus corpus/ruby
tartan corpus --format json
```

Translates every file under the given directory (`corpus/crystal` by default), proves each method through Lean, and
compares the result with the `# expect: <verdict>` line at the top of the file. The runner picks the frontend from the
extension, so `tartan corpus corpus/ruby` covers the Ruby cases. It exits `0` when every file matches and `1` when one
does not, and it is the regression gate that keeps a violated contract from being reported as proven. The corpus format
and the current cases live in [CORPUS.md](CORPUS.md).

### premises

```shell
tartan premises script.rb
tartan premises script.rb --format sarif
```

Takes the open premises from a method and checks them against the running program. It generates a Ruby script that
loads the file and asks the value it finds whether the assumed type describes it, then reports `held`, `violated`,
`missing` or `untyped` per premise (`--format json` for tools, `--format sarif` for editors). A premise that holds is a
fact instead of an assumption; a violated one exits `1`, because the claim the theorem rests on is false.

Only constant premises are checked today: a constant exists once the file is loaded, while a call premise would need a
receiver and arguments. The constant is looked up the way Ruby looks it up, innermost scope first, so a read inside
`A::B` finds `A::B::NAME`, then `A::NAME`, then `NAME`.

### cert

```shell
tartan cert method.json
tartan cert method.json --format json
tartan cert --check <bundle|cert_id>
```

Verifies a method and writes a certificate bundle: a manifest with the toolchain pins, premises and axioms, the
canonical IR, and the emitted Lean module, all under an id hashed from semantic inputs only. `--check` re-checks an
existing bundle by recomputing the id, re-emitting the module from the stored IR and compiling it again. The layout, the
id inputs and the meaning of every field live in [CERTIFICATES.md](CERTIFICATES.md).

### server

```shell
tartan server
```

Serves `tartan verify` over JSON-RPC 2.0 on a unix socket, one request or a batch array per line of JSON, so another
process checks many files over one connection without spawning the binary. The report objects and exit codes are the
same as `tartan verify --format json`, and a repeated check of an unchanged method is answered from the proof cache.
`--workspace DIR` points the daemon at a Lean project outside its working directory, and clients outside the TARTAN
checkout should send absolute file paths. The protocol, socket path and workspace rules live in [SERVER.md](SERVER.md).

### c-audit

```shell
tartan c-audit --include spec/fixtures/cruby_c spec/fixtures/cruby_c/safe.c
tartan c-audit --include spec/fixtures/cruby_c --format json spec/fixtures/cruby_c/unsafe.c
```

Reads CRuby C sources through Clang's JSON AST and checks array and string payload accesses against the type guards
visible in the function. Exit `0` means every access is guarded, `1` reports a missing guard, and `2` is a Clang or
option error. See [CRuby C audit](#cruby-c-audit).

### c-verify

```shell
tartan c-verify --include spec/fixtures/cruby_c spec/fixtures/cruby_c/slice_clamp.c
```

Emits a Lean obligation for every length clamp recognised in CRuby C sources and checks it against the `Tartan.CRuby`
model with `lake env lean`. Exit `0` means every obligation was proven, `1` a clamp was refuted with a witnessed
input, `2` a Clang, Lean or option error, and `3` an obligation stayed a cutoff. See
[CRuby C audit](#cruby-c-audit).

### law

```shell
tartan law spec/fixtures/laws/idempotence.law
tartan law --format json spec/fixtures/laws/refuted.law
```

A `.law` file states a property of the type algebra as `ensures a = b` with optional `requires` clauses and an
optional `proof` script. The law is translated to a Lean theorem and checked with `lake env lean`. Exit `0` means
every law was proven, `1` a law was refuted with a concrete type assignment that Lean accepted, and `2` a cutoff,
parse, Lean or option error. See [Laws over the type algebra](#laws-over-the-type-algebra).

### zjit-audit

```shell
tartan zjit-audit dump.hir
```

Reads a ZJIT `--zjit-dump-hir` text dump and reports declared-type mismatches as triage candidates with a repro line.
Exit `0` means no candidates, `1` means a candidate was found, and `2` is a parse or option error. See
[ZJIT HIR audit](#zjit-hir-audit).

### yarv-audit

```shell
tartan yarv-audit --declarations spec/fixtures/yarv/declarations.json spec/fixtures/yarv/correct.rb
tartan yarv-audit --declarations decls.json --format json corpus/ruby
```

Reads YARV bytecode through `scripts/yarv_dump.rb`, translates the supported subset into IR and checks each call site
against declarations. A call whose arguments contradict a declaration is refuted with a witness, and an
`ARGS_SIMPLE` call whose receiver is a user class or whose argument is a Float is reported as a candidate. Exit `0`
means no refuted call and no candidate, `1` a refuted call or a candidate, and `2` a parse, option or tool error. See
[YARV bytecode audit](#yarv-bytecode-audit).

### yjit-audit

```shell
tartan yjit-audit /tmp/yjit.log
tartan yjit-audit --format json /tmp/yjit.log
```

Reads a YJIT `--yjit-log` compile log (plus synthetic `invalidate` and `side_exit` lines), replays block installs and
invalidations against `Tartan.YJIT`, and reports a block compiled past the four-version per-block limit (YJIT's
`--yjit-max-versions`) without a modelled invalidation, or a side-exit sample without a modelled guard, as a
candidate. Exit `0` means no candidates, `1` means a candidate was
found, and `2` is a parse or option error. See [YJIT abstract types](#yjit-abstract-types).

### cache

```shell
tartan cache stats
tartan cache stats --format json
tartan cache prune --older-than 30
tartan cache prune --max-size 100M
```

`tartan cache stats` reports the entry count, size and oldest entry, and `tartan cache prune` removes entries older
than a number of days or above a size budget. See [Proof cache](#proof-cache).

## Measuring the numbers

`./scripts/measure.sh` re-measures the repository numbers quoted in README.md, COVERAGE.md and
CHANGELOG.md. It needs a built `bin/tartan` and a built Lean project (`cd lean && lake build`), and exits
2 with a message when either is missing. `./scripts/measure.sh --check` compares the result with
`scripts/measurements.txt` and fails with the metric and file to update; CI runs it in the coverage job.

The current repository snapshot measured by that script is:

| Metric                                                                                                       | Value                                                                        |
|--------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------|
| Crystal corpus (`./bin/tartan corpus corpus/crystal`)                                                        | 11/11 files match                                                            |
| Ruby corpus (`./bin/tartan corpus corpus/ruby`)                                                              | 3/3 files match                                                              |
| Coverage baseline methods (`./bin/tartan coverage corpus/crystal corpus/ruby samples/crystal --format text`) | 18 total, 13 proven, 0 conditional, 2 refuted, 3 cutoff                      |
| Coverage ratios (same command)                                                                               | proven 0.7222, effective 0.7222                                              |
| Cutoffs by reason (same command)                                                                             | 1 `cutoff.missing_contract`, 2 `cutoff.unsupported_syntax`, the other four 0 |

Numbers outside this repository are dated snapshots, not live measurements. The docscribe library numbers (76 files,
1,379 methods, 322 proven, 10 conditional, 0 refuted, 18 assumptions, ratio 0.2335 without declarations; 401 proven
with the declaration document, ratio 0.2908; recorded 2026-12-31) came from
`./bin/tartan coverage /path/to/docscribe/lib --format text` and the equivalent run with `--declarations DECL3`. They
are marked with their date and are not checked by `--check`. The docscribe and arfi counts and wall-clock times in
[STEEP.md](STEEP.md) and [TRUST.md](TRUST.md) are the same kind of dated snapshot: CI checks that the documents still
name the pinned commits and versions, not that the numbers still hold. `ruby scripts/check_snapshot_pins.rb --measure`
re-runs the TARTAN coverage runs and Steep checks against the pinned local trees when they exist, compares the counts,
ratios, cutoff breakdowns and Steep diagnostics with `scripts/snapshot_pins.json`, and prints a skip message for a tree
that is absent. It is an optional local check, not a CI gate; wall-clock times are illustrative and are not compared.
[STEEP.md](STEEP.md) compares Steep and TARTAN on docscribe and arfi with the commands and raw counts.

## Benchmarking the wall clock

`./scripts/benchmark.sh` times the paths a user waits on: a cold `lake env lean` compile, a cold and a cached
`tartan verify`, a plain translation, and a cold `tartan coverage` over the Crystal corpus. Every metric is the median
of `BENCHMARK_REPEATS` (default 5) runs after one warm-up, and the cold metrics set `TARTAN_NO_CACHE=1`, so the number
follows Lean startup and translation, not a stored verdict. `./scripts/benchmark.sh --check` compares each median with
the budget in `scripts/benchmarks.txt` and fails naming the metric that went over; budgets are upper bounds, not
records, and CI runs the check in the coverage job. A number on a different machine moves, so a failure there means
re-measuring and raising a budget with a reason, not a revert.

The medians this snapshot was taken from (macOS, Crystal 1.22.3, Lean 4.36.0, 2026-12-31):

| Metric                                                      | Median  |
|-------------------------------------------------------------|---------|
| Cold `lake env lean` compile (`lean/Tartan/Subtyping.lean`) | 30 ms   |
| Cold `tartan verify samples/crystal/demo.cr`                | 717 ms  |
| Cached `tartan verify samples/crystal/demo.cr`              | 7 ms    |
| Translation alone (`tartan ir samples/crystal/demo.cr`)     | 7 ms    |
| Cold `tartan coverage corpus/crystal`                       | 2150 ms |

## Output formats

Every command has `--help` and `--format`. Commands that report diagnostics or findings (`verify`, `ir`, `coverage`,
`premises`) support `text`, `json` and `sarif`; `report` supports `markdown`, `json` and `sarif`; the rest support
`text` and `json`, except `server`, whose output is JSON-RPC and accepts `--format json`. Every JSON document carries
a version field, listed in [DIAGNOSTICS.md](DIAGNOSTICS.md#other-versioned-json-documents).

## Exit codes

- `0`: success, including a conditional verdict without a strict flag
- `1`: type soundness violation or a failed check (a refuted obligation, a corpus mismatch, a violated premise, a
  certificate that does not check out, or a rejected module under `tartan lean --check`)
- `2`: execution, parse, or toolchain error
- `3`: undischarged premises under `--strict`, `--deny-assumptions` or `--max-hypotheses`
- `4`: a coverage gate failed (see [COVERAGE.md](COVERAGE.md))

## Diagnostics

`tartan verify` writes a report to stdout and usage errors to stderr. The JSON report is versioned and deterministic:

```json
{
  "version": 2,
  "verdict": "refuted",
  "diagnostics": [
    {
      "code": "lean.tactic_error",
      "severity": "error",
      "message": "Tactic `apply` failed: ...",
      "file": "src/example.cr",
      "line": 10,
      "column": 2,
      "goal": "⊢ ...",
      "trace": [
        "return Tartan.Ty.intTy"
      ]
    }
  ],
  "hypotheses": []
}
```

Fields are always present in that order. `hypotheses` lists the open premises with their stable `hyp:sha256:...` ids, so
two runs over the same source produce identical ids. `file`, `line`, `column`, and `goal` are `null` when Lean did not
report them, and `trace` is always an array. Lean prints one header per position, so when a tactic fails on several
goals of the same line the goals are folded into one diagnostic separated by a blank line. Messages with different text
at one position stay separate. When the method has no source span, an error repeated for different generated positions
is folded once, and the fold keeps one goal block per error. Warnings are never folded. Codes, each with the exit code
it produces:

| Code                           | Meaning                                                                               |
|--------------------------------|---------------------------------------------------------------------------------------|
| `lean.unsolved_goals`          | Lean left unsolved goals.                                                             |
| `lean.tactic_error`            | A tactic failed.                                                                      |
| `lean.type_mismatch`           | A term has the wrong type.                                                            |
| `lean.timeout`                 | Lean ran out of heartbeats.                                                           |
| `lean.error`                   | Any other Lean error.                                                                 |
| `lean.warning`                 | A Lean warning; it never changes the exit code.                                       |
| `tartan.unsupported_subtyping` | The emitter has no proof rule for the pair of types.                                  |
| `tartan.refuted_obligation`    | The inferred and declared types are different primitives, so the obligation is false. |
| `tartan.search_limit_exceeded` | Lean rejected a module TARTAN expected to hold.                                       |
| `tartan.parse_error`           | The method payload is not valid canonical IR JSON.                                    |
| `tartan.toolchain_error`       | Lean or Lake is missing, or the module could not be loaded.                           |
| `tartan.io_error`              | The input could not be read.                                                          |
| `tartan.internal_error`        | Anything else.                                                                        |

A warning next to an error is reported as its own diagnostic:

```json
{
  "version": 2,
  "verdict": "proven",
  "diagnostics": [
    {
      "code": "lean.warning",
      "severity": "warning",
      "message": "Variable name `x` is not explicitly referenced.",
      "file": "src/example.cr",
      "line": 10,
      "column": 2,
      "goal": null,
      "trace": []
    }
  ],
  "hypotheses": []
}
```

The full schema lives in [DIAGNOSTICS.md](DIAGNOSTICS.md).

## Certificates

`tartan cert` turns a verification run into a bundle a third party can check: `manifest.json`, `ir.json` and
`Module.lean`, stored under an id hashed from the semantic inputs only. The manifest names the Lean toolchain and
commit, the digests of the Lean core and the contract set, every premise the verdict rests on, the theorem statement
and the axioms the proof uses.

```shell
tartan cert method.json --cert-dir .tartan/certs
tartan cert --check .tartan/certs/<cert_id>
```

The id deliberately leaves out the TARTAN version, the source path and any timestamp, so a patch release or a moved
method does not invalidate a proof that is still true. `--check` recomputes the id, re-emits the module from the stored
IR and compiles it again, so a bundle is evidence rather than a claim. Details are in
[CERTIFICATES.md](CERTIFICATES.md).

## Crystal frontend

`tartan ir` runs Crystal's own parser through a thin adapter, so the compiler API is named in exactly one file. The
adapter lowers the AST into a neutral node tree, a symbol table records the declared signatures, and the translator
builds canonical IR with source spans on every node.

The supported subset is deliberately small:

- Modules, classes, and structs, walked for method definitions.
- Methods whose parameters and return type are fully declared.
- Primitive types (`Int*`, `UInt*`, `Float*`, `String`, `Bool`, `Symbol`, `Nil`), unions, generics, and named types.
- Local variables, assignment, `return`, literals, and sequential bodies.
- `if` and `unless`, with `is_a?` or `nil?` conditions that narrow the tested local in both branches; a local used
  as the condition itself drops `nil` in the truthy branch and keeps only the falsy members in the other, `!x` flips
  the sides, a zero-argument predicate call typed `Bool` narrows its receiver, and any other condition is a plain
  branch. `!x` is a call on `x` named `!`, so the same flip applies to `!x` as a condition and as a value (`Bool`).
- `x.as(T)` and `x.as?(T)`, lowered onto the `is_a?` branch: the passing side has the narrowed type, `as?` yields
  `nil` on the failing side, and `as` keeps the operand at its non-passing type on the failing side because it
  raises there instead of returning.
- `self` inside a method, which reads as the enclosing class (`SelfNode`).
- `case`/`when` and `&&`/`||`, lowered to branches. `when` compares with `===`, which the IR does not model, so the
  subject stands in as the test and the result type is the union of every arm; on a local subject a `when nil` arm
  keeps only `nil` and any other arm drops the falsy members.
- `while` and `until` loops, typed as the body's type or `nil` because the body may not run.
- `begin`/`rescue`, typed as the union of the body and every rescue arm; a rescue variable is bound as `Exception` in
  its arm.
- Instance variables: `@name` reads and writes become `IvarRead` and `IvarWrite`, typed by a write earlier in the same
  method and `Top` otherwise. A guard test on `@name` (`nil?`, truthiness, a `Bool` predicate call) narrows the field
  in the arm it holds, and keeps the narrowing after the branch when the other arm raises or returns. A write, a self
  setter or a call that may mutate the receiver drops the narrowing. A call without a receiver, or on `self`, keeps the
  narrowing when the callee is a same-file method whose body a purity pass proves cannot write instance variables or
  globals, call setters or unknown methods, pass `self` out as an argument, or contain a construct the pass does not
  model; otherwise the call drops the narrowing as before. Class variables stay a cutoff.
- Constants: a constant the file assigns at top level is read as a `ConstantRead` with a `ConstantValue` premise, and a
  path the file does not assign is named by its class path. Writing a constant inside a method is a cutoff.
- Local `op=` assignments and multiple assignment, including `p, q = 1, 2` and `p, q = [1, 2]`.
- Array, tuple, range, regex and char literals and string interpolation become constructor calls naming `Array`,
  `Tuple`, `Range`, `Regex`, `Char` and `String`, with their parts still translated. A tuple carries the union of its
  parts as one element parameter, and a named tuple literal stays a cutoff.
- Generic constructors such as `Array(Int32).new` and `Hash(String, Int32).new`, which become a constructor call whose
  result carries the spelled-out type arguments.
- Parameters with a default value. The value is not evaluated, because it runs in the caller's scope; the type comes
  from the restriction and is `Top` when the restriction is missing.
- A typed local declaration, `x : Int32` or `x : Int32 = 5`, which types the local from the declaration. A declaration
  that contradicts the type the translator already bound is a cutoff rather than a guess. A field or class variable
  declaration stays a cutoff.
- `include` and `extend`, which are ignored: method lookup is not modelled, so neither changes a type the IR records.
  A type alias such as `alias Count = Int32` is expanded to the type it names, including alias chains, aliases to generic
  types and aliases reached through a `require`; a recursive alias is a cutoff. An `enum` is a cutoff that names
  its members.
- Calls whose result type is known: the declarative contract set in `contracts/crystal/core.json`, the element type of
  an array accessor, plus methods already declared in the same file.

The contract set is versioned JSON. Each entry names a receiver, a method, an arity, the parameter types, the result
type, the purity and the trust level, and the loader indexes it by receiver, method and arity. The digest of the
canonically sorted entries is what the certificate manifest records as `contracts_sha256`, so editing the table changes
the certificate identity. Set `TARTAN_CONTRACTS` to point the binary at a different manifest; release archives ship the
`contracts` directory next to the binary.

Anything else is a cutoff, and a cutoff costs one method rather than the file: the other methods still translate. Each
cutoff carries one reason from a closed set: `missing_contract`, `dynamic_dispatch`, `metaprogramming`,
`unsupported_syntax`, `external_dependency`, or `search_limit_exceeded`. An unknown receiver method yields a
`Top`-typed opaque call, which is sound because the emitter proves it with `subtype_top`. A construct with no sound IR
shape becomes an `Unsupported` cutoff carrying the source span and the node class. `tartan ir` prints every cutoff to
stderr and exits `2` without claiming a proof; `tartan coverage` counts them by reason instead.

## Ruby frontend

The Ruby frontend parses with prism, the parser that ships inside Ruby 3.4, and reuses the neutral node tree and the
translator of the Crystal frontend. Only `src/tartan/frontends/ruby/adapter.cr` names prism's node shapes, and prism
itself is reached through five functions over its serialized tree, so the binding does not follow prism's per-release
struct layouts.

Ruby has no type annotations, so the frontend makes two different assumptions than the Crystal one:

- A parameter with no declared type is `Top`. Nothing is assumed about it, and any call on it stays a cutoff. A
  parameter type from a declarations file replaces that `Top`.
- A method with no declared return type is proved against the type inferred from its body. That theorem is true by
  construction, so it finds nothing; it is what you get when nothing declared a type.

A file passed with `--declarations PATH` supplies the declared types, which turns both of those around.
`tartan declarations PATH...` converts RBS and Sorbet RBI files into the document described in
[CONTRACTS.md](CONTRACTS.md), including unions, optionals, generics and tuples, and reports unsupported constructs
instead of widening them to `untyped`. The declared return type becomes the goal, so a body that returns `Int` where
the signature says `String` is a refutation instead of a tautology. `--declarations` is accepted by `tartan ir`,
`tartan verify` and `tartan coverage`. Reports include a `declarations` object when a document is supplied: an `unused`
count for the whole document, plus `missing` and `declined` symbol lists for this file.

The type language those documents are written in has its own Lean model (`lean/Tartan/Decl.lean`): `meaning_sound`
proves that a type accepted by a declaration is below the declaration's translation into `Tartan.Ty`, and union order
or nesting does not change the accepted set. The text that renders and parses that language is not extracted from the
model, so it is checked by examples and stays in the trusted base; [ADR 0013](docs/adr/0013-declaration-type-language.md)
records both halves.

The supported subset is the same shape as Crystal's, with Ruby spelling:

- Modules and classes, walked for method definitions; `def self.foo` keeps the class-method flag.
- Methods with required, optional and keyword parameters, plus rest, keyword-rest and block parameters, which are
  bound to their runtime types: `*rest` is an `Array`, `**keywords` a `Hash` and `&block` a `Proc`. A destructuring
  parameter like `def move((x, y))` is still a cutoff, because it binds names to parts of one argument.
- Integer, float, string, symbol, boolean, and `nil` literals.
- Array, hash, range, regular-expression and string-interpolation literals, which are typed by the value they build:
  `Array`, `Hash`, `Range`, `Regexp` and `String`. A list carries the union of its parts as its element type, so`[1, 2]`
  is `Array(Int)` and `[1, "two"]` is `Array(Int | String)`, and a hash carries the union of its values. An empty
  literal stays unparameterised: it says nothing about what will be written into it later, so it must not claim an
  element type.
- Local variables, assignment, `return`, sequential bodies, and parenthesized expressions.
- Instance variables written and read in the same method, with a call that may mutate the receiver in between dropping
  what was written. A read with nothing written before it is `Top`, because another method may have set it.
- Instance variable guards. An `is_a?`, `nil?` or truthy test on `@x` narrows the field in each branch like it does a
  local, and keeps that narrow after the branch when the other arm raises or returns (`if @x.nil?; raise; end; @x`).
  A write to the field, a self setter or a call that may mutate the receiver drops the narrow, because the value the
  guard saw is no longer guaranteed.
- `if`, `unless`, `case`/`when` and `and`/`or` with any condition. An `is_a?` or `nil?` test narrows the tested local
  in each branch; a local used as the condition drops `nil` in the truthy branch and keeps only `nil` and `Bool` in
  the falsy one, and `x ||= v`/`x &&= v` keep the truthy or falsy side of the old value. The same narrowing applies
  under `!` (the branches flip), through a zero-argument predicate call on the local whose signature says `Bool`
  (`value.empty?` narrows `value` like `if value` would), and to a `case` on a local: a `when nil` arm keeps only
  `nil`, any other arm drops the falsy members. Any other condition keeps the branch and takes the union of both
  sides, since nothing is known about the tested value. `case` becomes one branch per arm and `and`/`or` a branch
  that yields one side or the other, so the result is the union of every alternative.
  A local assigned in a branch exists after it, typed as the union of the branches with `nil` for the side that never
  ran, which is how Ruby binds it.
- `begin`/`rescue`, where the value is either the body's type or the rescue's, and `rescue => error` binds the
  exception as a nominal `Exception` for the rescue body only.
- Calls into the same file, typed from the callee's body instead of from the caller's promise. A body that needs a
  premise or hits a cutoff teaches nothing, so it is left out of the map rather than lending its assumption to every
  caller; mutual recursion never settles and stays unknown. A call with no such answer keeps its premise, and a premise
  that only restates the goal is a cutoff. On docscribe with its RBS signatures imported this replaced 225 premises with
  computed types and moved 43 more methods from `cutoff` to `proven`.
- `self` and calls on it. `self.foo` is a call into the class the method belongs to, so it resolves through the same
  map as a bare call; the map is keyed by class, name, arity and kind, so `def label` and `def self.label` stay
  separate methods and two classes that both define `value` are not confused for one another. A bare `self` is typed
  as the enclosing class. `class << self` reads as the class method body it is. Across 629 installed gems this removed
  10,970 cutoffs and let 8,384 more methods reach the IR.
- Methods a class mixes in. `include M` lends `M`'s methods to instances and `extend M` lends them to the class, so a
  call the class does not define itself is answered from the modules it mixed in, following a module into the modules
  it includes and taking the first definition along that chain, which is the order Ruby searches. The class's own
  definition always wins; a module named by its path (`include Deep::Inner`) is found like any other. `prepend` is the
  exception that cannot be answered: a prepended module comes before the class's own method, so when the prepended
  module defines the name the call stays a cutoff instead of naming a method Ruby would not call. A prepended module
  that does not define the name takes nothing away, and the class's own answer stands.
- Attribute readers. `attr_reader :name` creates a method the tree does not contain, so a call to it is answered from
  the instance variable of that name when every literal or collection assignment to it in the file agrees on a type.
  `@items = []` therefore answers `Array`, which is what makes the common `initialize`-builds-the-field shape readable.
  A field built by any other call stays unanswered, because the call's type would be a guess. `attr_writer` and
  `attr_accessor`'s writer are not readers: they return what was assigned, not the stored value, so they are not
  answered this way.
- Instance variable reads across methods. A read of `@x` in one method is typed from what every method of the class
  writes into `@x`, including a write through `self.x = v`, and the answer no longer depends on the order the methods
  are defined in. A field the class writes with a value nobody typed is unknown rather than `nil`: a read of it can cut
  a goal off, but it cannot refute one.
- Constants named by a path. `Math::PI` in a body is a value of the class the name denotes, so it is typed as that
  class rather than refused. That says what the name is, not what shape the object has, so a call on such a value still
  needs a contract. When the file assigns the path itself (`Config::MAX = 10`) the read answers with the assigned type
  and carries a premise, the same as a constant written with a plain name.
- Container and constructor types. A collection answers from its element type, which the literal already carries:
  `array[i]`, `first`, `pop` give the element or nothing, `keys`/`values`/`chars`/`split` give a collection, `size`
  gives an integer, and `<<`/`push` give the collection back. `Foo.new` is an instance of `Foo` — an assumption, since
  a class may replace `new`, and one that only applies when the file does not type the name as something else: a
  `def self.new` in the same file answers the call instead. `raise` has the type with no values, and `a[i] = v`
  evaluates to `v`. A write into a collection widens what the collection holds: after `a[0] = "x"` an array that held
  integers holds strings too, so a later read is that union rather than the element type from before the write. The same
  holds for a hash, whose keys and values are both widened by `h[:k] = v`, and for a collection held in an instance
  variable: `@items = []; @items[0] = "x"` leaves `@items` holding strings. A hash answers for its keys as well as its
  values, so `{a: 1}.keys` is an array of symbols and `h.map { |key, value| key }` an array of keys. A key the hash
  cannot hold is a check rather than a guess: `{a: 1}["x"]` is `nil`, since a hash keyed by symbols has no string key,
  while `{a: 1, "b" => 2}` carries both kinds as `Hash[String | Symbol, Int]` and answers the value or `nil` for either.
  On docscribe with its signatures imported this took the number of goals that say something from 317 to 373 over six
  application gems, and from 2,174 to 3,172 over Ruby's standard library, without changing the method count.
- Constant reads, typed by the constant's single assignment in the file. That the value survives until the read is
  not proved from the source, so the theorem carries a named premise, `Tartan.ConstantValue "NAME" (Tartan.Ty.intTy)`,
  which shows up in the manifest and makes the verdict conditional. The initializer is typed the same way a body is,
  with three additions: a collection literal keeps its element type, a call through the contract set keeps its declared
  return type, and a constant whose initializer reads another constant is typed after it, so `FIRST = SECOND` resolves
  whatever order the two are written in. A cycle resolves to nothing, so it stays `Top`. A constant assigned twice, or
  not at all, stays `Top` as well. Two constants make no premise at all: one the initializer leaves `Top`, because the
  premise would say only that it holds something, and one built by `Struct.new`, `Class.new` or `Module.new`, because
  the value is the class the constant names — `Row = Struct.new(:total)` types `Row` as the class `Row`, and `Row.new`
  is an instance of it.
- Calls whose receiver type resolves through the primitive contract set.
- Blocks. The body is translated rather than skipped, with the parameters bound from the receiver: `[1, 2].each { |x|
  x + 1 }` knows `x` is an `Int`, `{a: 1}.each { |k, v| v }` knows the value is one, and `"ab".each_char { |c| c }`
  knows `c` is a `String`. Where the receiver says nothing the parameter is `Top`, and the body still has to prove what
  it claims. The call's result comes from the callee, not from the block: `each`, `select`, `sort_by` and
  `each_with_index` return the receiver, `map` returns an array of what the block produced, and `find` returns an
  element or `nil`. Since a block may run zero times, a local it assigns holds either its old type or the new one after
  the call. A block with several parameters destructures an array element: a tuple binds its members by position and
  binds `nil` past the end, an inner `Array(T)` binds `T | nil` at every position because its length is not known,
  and an element whose shape is unknown (a plain value, an unparameterised or nested generic, or a type that may
  implement `to_ary`) binds `Top`, since the block may receive either a destructured array or the value itself. A
  block parameter that splats, and a call whose callee is unknown, fall back to the ordinary call rules.

The command line reads both languages: `tartan ir notes.rb` and `tartan verify notes.rb` pick the frontend from the
extension, and `tartan verify` prints one block per method because a file holds many.

Anything else becomes a cutoff on that method. Each one names the construct it stands for rather than the parser's
node type, and the list is explicit in `src/tartan/frontends/ruby/subset.cr`: `multiple assignment is not modelled`,
`method aliases are not modelled`, `super is not modelled`, and so on. A spec asserts that every node type prism 2.2.0
can produce is either translated by the adapter or listed with a reason, so a new prism release fails a test instead of
quietly shrinking what the frontend reads, and a node that gains support has to lose its stale entry.

Ranking those cutoffs over 65 pinned gem `lib` directories (4,622 files) gives the current work order. The frontend
reached 39,924 methods there and recorded 42,499 cutoffs (121 at file level); the largest method groups were:

| Cutoffs |                                                                        Construct |
|---------|---------------------------------------------------------------------------------:|
| 34,904  | a call whose return type nothing declares (`[]` 7,200, `class` 454, `to_s` 411) |
| 1,566   |                                                                 a splat argument |
| 1,534   |                                                        `super` without arguments |
| 885     |                                                                          `yield` |
| 844     |                                                           `super` with arguments |
| 545     |                                                                           `next` |
| 341     |                                                an abstract method without a body |
| 336     |                                                                   `x[i] \|\|= v` |
| 194     |                             a multiple assignment with more than plain names |
| 158     |                                                                          `break` |
| 153     |                                                          an interpolated regexp |
| 148     |                                                                class variables |

The sample is pinned in `scripts/ruby_gem_corpus.txt`, the full breakdown is in `scripts/ruby_cutoffs.json`, and
`ruby scripts/check_ruby_cutoffs.rb [--fetch] [--check] [--save]` refreshes or checks it without running Lean; the
gem archives live in a cache outside the repository. This replaces the earlier 1,497-gem snapshot, which predated
support for constant paths, plain multiple assignment, `@x ||= v` and `class << self`. The run recorded 9 parse
errors, all ERB generator templates under devise, so none of them contributes a construct below.

That ranking is honest about its own shape: it counts the first unsupported construct of each method, not every
construct in the file, so fixing one entry does not remove its whole number. It ranks work, it does not estimate it.

Reaching the IR is also not the same as proving something. Ruby declares no types, so a method whose body the frontend
cannot type gets the goal `Top`, and `Subtype x top` holds however wrong the method is. Such a method is counted as a
cutoff rather than as proven, and `tartan verify` names the reason `tartan.vacuous_goal`. The same goes one level
down: a call with no declared type is a cutoff, and only the call the method's body itself is may take the type the
method promised, so the theorem says "if this call returns what I promised, then I return it" for that one call and
nothing else. A premise that only restates the goal still makes the verdict a cutoff (`tartan.tautological_premises`)
rather than a conditional proof. The frontend used to fill every unresolved call with the calling method's promise,
which restated the goal in bulk; on the audited project that reason fell from 203 diagnostics to 7 once it stopped.
The ratio in COVERAGE.md is the number to watch, not the method count.

A constant premise is also the one kind of premise that can be checked without inventing arguments, so
`tartan premises notes.rb` turns each of them into a runtime assertion and reports whether the value the program
actually has matches the type the theorem assumed. A premise that holds is evidence the frontend's inference is right;
one that is violated is a bug found without a proof. A parameterised collection is checked through its elements too, so
an `Array(Int)` holding a string is a violation rather than a value that matches the container's class.

Ruby reads its own manifest, `contracts/ruby/core.json`. The two files share their primitive entries — `Integer#+`
describes the primitive and not the language — but they are not copies: Ruby calls `String#include?` where Crystal
calls `includes?`, and Ruby's `Float#ceil` answers an `Integer` where Crystal's answers a `Float`. Each table was
checked entry by entry against its own runtime, and the spec fails if a Crystal claim is missing from the Ruby table or
answered differently there, if either table lists a signature twice, or if an entry's params do not match its arity.

## Proof cache

A verification whose inputs did not change is answered from a content-addressed store instead of starting Lean
again: the key is the method's canonical payload, the pinned toolchain and the digest of `lean/Tartan`. A contract,
a signature or a core lemma that changes is a miss, so a cached verdict cannot go stale. A file whose methods are all
cached runs no Lean at all — over docscribe's library the second run takes 0.2 seconds instead of 20. `TARTAN_CACHE_DIR`
moves the store and `TARTAN_NO_CACHE=1` turns it off. `tartan cert` always compiles, because the certificate records
which axioms the proof used.

A verdict reached before `lake build` has produced the core's olean is not stored, under any diagnostic code: the
message such a run prints describes the workspace, not the method, and serving it later would hide the fixed build.
`tartan cache stats` reports the entry count, size and oldest entry, and `tartan cache prune` removes entries older
than `--older-than DAYS` or the oldest ones above `--max-size SIZE`; without a limit it removes nothing. Certificates
live in their own store and are never touched by prune.

## Status

TARTAN is a developer preview. The canonical type algebra, Crystal IR, Lean 4 emitter, pure semantics, subtyping
metatheory, normalization soundness, pointwise normalization idempotence, and the `tartan_solve` and `tartan_narrow`
tactics are in place. `tartan cert` writes and re-checks certificate bundles, and `tartan verify` reports a four-valued
verdict: a call the frontend cannot resolve becomes a named premise instead of a silent `Top`. The emitter chains rules,
so an intersection below a union no longer stops at an execution limit. `tartan verify` compiles the emitted module,
parses Lean failures, maps them to the method source span, and reports a versioned JSON or text diagnostic with the IR
branch trace. A rejection only counts as a refutation when the obligation is provably false, that is when the inferred
and declared types are different primitives; any other rejection is a limit (`tartan.search_limit_exceeded`, exit 2)
because the tool, not the code, fell short. Folding keeps one goal block per folded error and never folds warnings.
Release notes live on GitHub Releases.

The Crystal frontend translates a documented subset of Crystal into the canonical IR, reports the rest as per-method
cutoffs, and `tartan ir` and `tartan coverage` expose it from the command line. The stdlib method result types it relies
on come from a declarative contract set in `contracts/crystal/core.json`, not from tables in code, so the trusted path
keeps no hardcoded heuristics. A call the contract set cannot resolve becomes a premise instead of a silent `Top`, so
the method is reported as `conditional` rather than `proven`. The Ruby frontend mirrors that shape: it parses with
prism, maps prism nodes onto the same neutral tree, and the command line reads `.rb` directly, so a Ruby file reaches a
compiled Lean theorem. What Ruby still lacks is declared types, which arrive with RBS and Sorbet contracts.

## JIT differential

`scripts/jit_diff_pilot.rb` runs one program under every engine of one Ruby version and compares what the program
observed: the class and value it produced, the exception it raised, or that the process died. A difference is a lead,
not a verdict.

```shell
ruby scripts/jit_diff_pilot.rb --ruby34 "$(command -v ruby)" --corpus-dir corpus/jit
ruby scripts/jit_diff_pilot.rb --ruby40 ~/.rbenv/versions/4.0.3/bin/ruby --corpus-dir corpus/jit
```

A whole test suite can be compared instead of one program, which is where a guard that lies actually shows up:

```shell
ruby scripts/jit_diff_pilot.rb --ruby40 ~/.rbenv/versions/4.0.3/bin/ruby \
  --suite-cmd "bundle exec rspec" --suite-dir ../docscribe
```

Suite mode compares the exit status and the set of failing tests, which is the behavioural part, and separately the
normalised output, which is a note rather than a failure: a suite that passes everywhere and logs a different temporary
path is not a bug. Output goes to a file rather than a pipe and the suite runs in its own process group, because a suite
that leaves a daemon behind keeps an inherited pipe open and would hang a pipe-based reader forever. Leftover processes
are reported and killed, so one engine cannot talk to the previous engine's server.

A run with only one engine is refused rather than reported as a pass, because a single engine agrees with itself on
every case.

Two rules keep a green run meaningful. Engines are grouped by version, because comparing 3.4 against 4.0 would mix JIT
behaviour with release differences. Every program run also reports `compiled_iseq_count`, because without it "the
engines agree" may mean only that the JIT never compiled anything. ZJIT is not in the Linux builds of Ruby 4.0 yet, so
CI compares YARV against YJIT and ZJIT stays a local run.

## Development

```shell
./scripts/with_prism.sh crystal tool format --check src spec bin scripts
./scripts/with_prism.sh shards build tartan ameba catalyst
./scripts/with_prism.sh crystal spec
./bin/ameba
./bin/catalyst --ci src spec bin scripts
./scripts/measure.sh --check
./scripts/benchmark.sh --check
./scripts/lint_c.sh
./scripts/c_tooling.sh --strict --real-headers --self-test
./scripts/install_c_tools.sh
./scripts/c_sanitizers.sh
ruby scripts/check_contracts.rb
./scripts/check_contracts_source.sh
./scripts/check_docs.sh
./bin/tartan corpus corpus/crystal
./bin/tartan corpus corpus/ruby
./scripts/check_ci_parity.sh
./scripts/check_generated.sh
ruby scripts/check_self_coverage.rb
ruby scripts/check_premise_digests.rb --check
ruby scripts/check_script_coverage.rb
ruby scripts/check_cruby_corpus.rb --check
ruby scripts/yarv_insns.rb --check
ruby scripts/yarv_insns.rb
ruby scripts/yarv_dump.rb --self-test
./bin/tartan yarv-audit samples/ruby
ruby scripts/extract_zjit_hir.rb --self-test
ruby scripts/check_corpus_fixtures.rb --self-test
ruby scripts/check_rbs_corpus.rb --check
ruby scripts/check_core_drift.rb --check
ruby scripts/check_cruby_model.rb --check
ruby scripts/check_cruby_clamps.rb --check
ruby scripts/check_gem_rbs.rb --self-test
ruby scripts/check_conformance_fuzz.rb --self-test
ruby scripts/check_sarif.rb --self-test
ruby scripts/check_runtime_sweep.rb --check
ruby scripts/check_snapshot_pins.rb --self-test
ruby scripts/check_c_sanitizers.rb --self-test
./bin/tartan runtime --self-test
ruby scripts/check_crystal_types.rb --fetch --check
ruby scripts/check_agrees_source.rb --self-test
./scripts/check_claims.sh --self-test
ruby scripts/check_workflows.rb
./scripts/install_lean.sh
./scripts/check_lean_tests.sh --self-test
./scripts/install_helper_tools.sh
./scripts/lint_helpers.sh --self-test
cd lean && lake build && lake lint
```

The round trip is checked by `ruby scripts/check_round_trip.rb`; it needs the built binary and `ruby` on `PATH`.
`ruby scripts/check_agrees_source.rb --self-test` ties the agreement fixtures to real CRuby and Crystal runs and needs
the built binary, `ruby`, `crystal` and Lean. `ruby scripts/check_rbs_corpus.rb --fetch --check` converts pinned gem
signature files into declarations documents and fails when conversion drops or a diagnostic appears; `--write-baseline`
refreshes `scripts/rbs_corpus.txt`. `ruby scripts/check_core_drift.rb --check` drives the 1,582 converted rbs 4.3.0
core signatures against real CRuby, classifies mismatches as documented overrides, converter limitations or drift, and
keeps `scripts/core_drift.json`; the report is in [CRUBY-DRIFT.md](CRUBY-DRIFT.md). `ruby scripts/check_cruby_model.rb --check` compares
the `Tartan.CRuby` model with real CRuby values on a finite grid, keeps `scripts/cruby_model.json` and reports in
[CRUBY-MODEL.md](CRUBY-MODEL.md). `ruby scripts/check_cruby_clamps.rb --check` runs `tartan c-verify` over the pinned
CRuby 4.1.0 tree, keeps `scripts/cruby_clamps.json` and reports in [CRUBY-CLAMPS.md](CRUBY-CLAMPS.md); it fails on a
refuted obligation, an unexpected cutoff, or drift in the recorded counts, and `--fetch` downloads the pinned tree into
the cache. `ruby scripts/check_gem_rbs.rb --declarations PATH -- ruby driver.rb` checks gem
signatures against the actual argument and return classes of a Ruby run, reports violations with counterexamples, and
`--update-declarations` records rejected symbols so later proofs fall back to inference with a warning; `--self-test`
proves a deliberately wrong gem signature is caught and rejected.

`ruby scripts/check_conformance_fuzz.rb --seed N --count N` generates small typed Ruby programs and runs each one
through `tartan verify` and the real Ruby runtime. Parameters can be `Integer`, `String`, `Bool`, `Array(...)`,
`Hash(...)`, tuples, nilables or unions; the grammar covers arithmetic, comparisons, branches, `Array`/`Hash` methods
(`size`, `empty?`, `include?`, `key?`, `any?` with a block), `String` methods (`bytesize`, `count`, `match?`),
`rescue` expressions, loops and instance-variable reads and writes. Calls go through a generated helper class whose
method count, parameter types and return types vary, including identity returns and collection or tuple returns such
as `Array(Integer)`, `Hash(String, Integer)` and `Tuple(Integer, String)`, and calls are chained across the generated
methods. A `nil?` test is only generated for a nilable parameter, so the emitter never sees a call in a branch that
its declared type cannot reach. A program is `proven` or `refuted` by TARTAN and the returned classes are compared
with the declaration: a proven case whose runtime value violates the declaration is a divergence, and is shrunk by
replacing subexpressions and inputs with simpler ones until it stops reproducing. The minimum is written to
`spec/fixtures/conformance_fuzz/` under a name derived from the behaviour, not from a tracker number; generated noise
stays out of the tree. `cutoff`, `conditional` and error verdicts are counted as unsupported rather than agreement,
with a breakdown by every diagnostic code and cutoff reason the run reports, and a refuted case whose runtime value
still conforms is counted as an unconfirmed refutation. `--self-test` exercises the generator, generated helper
classes, shrinker, determinism, nilable `nil?` checks and the unsupported/agreement split. A recorded run of seeds
1–5 with 50 programs each gave 230 agreements, 20 unsupported cases (all `tartan.unsupported_subtyping` on
mixed-type branches), 0 unconfirmed refutations and 0 divergences.

`ruby scripts/check_runtime_sweep.rb --check` reruns the 16-gem runtime observation sweep from
[RUNTIME-SWEEP.md](RUNTIME-SWEEP.md) against pinned gem versions and pinned `gem_rbs_collection` signatures, and fails
when the observed, violated, matched or unobserved counts, the violation rows (kind, symbol, parameter, expected type,
observed class and reason), the violation kind counts, or the matched symbols drift from `scripts/runtime_sweep.json`;
`--fetch` downloads missing pinned inputs, `--write-baseline` refreshes the baseline, and `--self-test` exercises the
comparison and parser. `ruby scripts/check_snapshot_pins.rb --check` checks that the external project snapshots quoted
in [STEEP.md](STEEP.md) and [TRUST.md](TRUST.md) still name their pinned commits and versions in
`scripts/snapshot_pins.json`, and that local checkouts of those projects have not moved past the pins.
`ruby scripts/check_snapshot_pins.rb --measure` re-measures the dated TARTAN coverage and Steep counts for docscribe
and arfi when the pinned local trees are present, compares them with the pinned summaries in `scripts/snapshot_pins.json`,
and prints a skip message for any tree that is absent; it is not a CI gate.
`ruby scripts/check_c_sanitizers.rb --check` builds the json, msgpack, oj and zlib extensions from the pinned gem
archives with AddressSanitizer and UndefinedBehaviorSanitizer, runs the committed drivers under
`spec/fixtures/cruby_c/sanitizer_extensions/` and compares the results with `scripts/c_sanitizers.json`. The build
uses the clang named by `TARTAN_CLANG` and the platform extension suffix; `msgpack` suppresses the upstream
zero-length `memcpy`/`NULL + 0` UBSan report in `ext/msgpack/buffer.c` on glibc.

`./scripts/install_c_tools.sh --check` verifies that a restored C tool cache matches `.c-tooling-versions`, and `ruby scripts/check_workflows.rb` parses every workflow, pins every action by commit SHA and verifies the Lean checksum setup.

`./bin/tartan runtime --self-test` exercises the runtime observer and enforcement path with a deliberately wrong declaration; `./bin/tartan runtime --paths lib --declarations declarations.json -- ruby test/run.rb` observes a real test command, and `./bin/tartan runtime --paths samples/ruby --format json -- ruby -I samples/ruby -r demo -e 'p Demo.new.counter'` runs the Ruby sample shipped in `samples/ruby/demo.rb`. The static container-element pass, runtime sampling, `tartan verify --runtime-report` observed marks and the measured run on docscribe-tartan are described in [RUNTIME.md](RUNTIME.md).

The repository pins Ruby in `.ruby-version` and its development gems in `Gemfile` (`rubocop`, `rubocop-sorted_methods_by_call` and `irb-autosuggestions`). `./scripts/install_helper_tools.sh` installs the shellcheck and actionlint versions pinned in `.helper-tool-versions` and runs Bundler for the Gemfile gems, and `./scripts/lint_helpers.sh` runs shellcheck, actionlint and `bundle exec rubocop` over `scripts/`, `.github/workflows/` and the helper Ruby scripts; `--self-test` confirms each linter catches a deliberately bad file.

`ruby scripts/check_contracts.rb` drives every bundled contract through Ruby and Crystal, checking the returned class,
input mutation and repeated-call stability while counting domain exceptions separately. `--json` emits per-entry
observed classes and sample values as runtime reads, which the premise ledger stores as conformance evidence. `--self-test`
confirms the harness catches a deliberately wrong contract.

`ruby scripts/check_self_coverage.rb` runs `tartan coverage src` against `scripts/self_coverage.txt` and fails when the
proven count falls, a cutoff disappears from the record, or a refutation appears. The figure exists because TARTAN's own
source is the largest Crystal program the frontend meets, and every release that reads more of it raises the floor with
`--write-baseline`. It is a floor rather than a target: a release does not have to move it.

`ruby scripts/check_premise_digests.rb --check` verifies that every contract premise in `scripts/premise_digests.json`
still points at an unchanged source definition. `tartan premise-digests PATH...` prints the active Ruby definition
(last definition in load order) and a Prism tree digest that ignores comments, whitespace and locations; a body change
invalidates the premise while formatting does not. The ledger also records conformance evidence per premise, including
the observed runtime classes and values, and a gem version without matching evidence is not treated as proof.
`--declarations PATH` binds external declarations signatures to their Ruby bodies, `--driver COMMAND` runs that command
under `scripts/check_gem_rbs.rb` to collect the runtime observation, `--save` refreshes the ledger and prints the commit
command, and `--self-test` covers reopened definitions, formatting-only edits, body edits and signature changes.

`ruby scripts/check_script_coverage.rb` runs each helper Ruby script's `--self-test` under the built-in `Coverage`
module and ratchets line and branch counts against `scripts/script_coverage.json`; a new script without a self-test must
be added to the exclusion map with a reason, and `--save` refreshes the baseline after the numbers rise.

`ruby scripts/check_crystal_types.rb --fetch --check` asks the Crystal compiler for the type of every local it has a
context for (`crystal tool context -f json`) and compares it with the type TARTAN's Crystal frontend assigned to the
same variable. Positions where TARTAN says `top` while the compiler knows a concrete type count as frontend gaps, two
concrete but different types count as compiler surprises, and a compiler type that narrows a TARTAN union counts as a
limit. The corpus is `corpus/crystal` plus the pinned `shards 0.19.0` shard fetched into a cache; the baseline
`scripts/crystal_types.json` is grow-only for matched positions and fails when a gap or surprise rises.

`ruby scripts/check_cruby_corpus.rb --fetch --check` compares proven primitive types with what CRuby returns on the
pinned library corpus, which is fetched into a cache and never committed. The baseline is exact, and a held-verdict
file pins which methods must stay proven while a known-holes file may only shrink; [CRUBY-CORPUS.md](CRUBY-CORPUS.md)
records the categories, the registries and what the check cannot see.

`ruby scripts/yarv_insns.rb --check` compares the YARV instruction table parsed from CRuby's `insns.def` with
`scripts/yarv_insns.json`, and `ruby scripts/yjit_fixtures.rb --ruby "$(command -v ruby)" --bin ./bin/tartan --corpus-dir corpus/jit` compares YARV
and YJIT on every `corpus/jit` fixture and runs `tartan yjit-audit` over each collected `--yjit-log`, reporting
functions, blocks, candidates and unparsed lines; it also decodes the `yjit_exit_locations.dump` from a separate
`--yjit-trace-exits` run into synthetic `side_exit` lines (`--decode-exit-dump`, `--self-test`). `--fail-on-diff` and
`--fail-on-candidate` turn fingerprint differences and audit candidates into exit `1`, and the audit step is skipped
with a note when `./bin/tartan` is absent.

`ruby scripts/yarv_insns.rb` walks `ruby --dump=insns` output for `corpus/ruby` and
`samples/ruby` to check stack depth at every `leave`; `--table` (with `--json`), `--dump`, `--save` and
`--self-test` print and refresh the table. [YARV.md](YARV.md) records the pinned source, exit codes and the limits.

`ruby scripts/yarv_dump.rb --cross-check FILE.rb` writes the flattened YARV dump and compares every iseq's opcode
list with `ruby --dump=insns`; `./bin/tartan yarv-audit --declarations decls.json corpus/ruby` translates the
straight-line subset into IR and checks each call site, reporting refuted arguments with a witness and `ARGS_SIMPLE`
assumptions as candidates. A wrong calldata arity is refuted rather than cut off, while loops (including nested ones)
are translated to `IR::Loop` with a fixed-point local type, and `break`, rescue/ensure tables, blocks and splat calls
stay per-method cutoffs. A saved dump (`--dump`) needs no Ruby binary; source auditing uses the local Ruby and stores
paths relative to the working directory. [YARV.md](YARV.md) has the modelled subset, the limits and the exit codes.

`ruby scripts/check_external_targets.rb --fetch --check` runs the pinned CRuby, RBS corpus and docscribe-tartan
(gem 0.3.3, installed with `gem install` on demand) measurements together against `scripts/external_targets.json`, reporting methods, proven, agreement, unsupported and
elapsed time per target and keeping agreement/conversion/proven floors and disagreement/unsupported/cutoff ceilings
separate; elapsed time is reported for information and never ratcheted. The scheduled and manually dispatched External
targets workflow uploads its JSON report as an artifact.

The commands below are checked by `scripts/check_docs.sh`, which also verifies that `COVERAGE.md` has a table row
for every cutoff reason; CI runs it after the binary is built, so documentation cannot rot silently.

<!-- docs-check:start -->

```shell
./bin/tartan --version
./bin/tartan ir samples/crystal/demo.cr --format json
./bin/tartan ir samples/crystal/demo.cr --format text
./bin/tartan c-audit --include spec/fixtures/cruby_c spec/fixtures/cruby_c/safe.c
./bin/tartan declarations spec/fixtures/declarations/big_decimal_util.rbs > /dev/null
```

<!-- docs-check:end -->

## Checks not weakened

The `not weakened` workflow runs on pull requests into `master` and release branches. It triggers on
`pull_request` rather than `pull_request_target`, because the latter never started in this repository: every run
concluded `startup_failure` in zero seconds and created no check run. Both triggers check out the base commit, so the
pull request's own code is never executed; the difference is that GitHub reads the workflow file from the pull request
under `pull_request`, so the guard must be treated as a report on honest changes rather than a sandbox. It computes the
merge with `git merge-tree` as data and runs the base branch's `scripts/check_not_weakened.rb` against the two trees. A pull request fails when it removes a Crystal example or Lean theorem, adds a `sorry`, `admit` or custom axiom, adds a lint suppression, lowers the coverage baseline, raises a benchmark budget, removes a CI job, drops an audited theorem or deletes a guarded corpus, fixture, ADR or root document, and it refuses a deleted or weakened row in `scripts/held_verdicts.txt` or a new row in `scripts/known_holes.txt`. The audited theorem names live in `scripts/audited_theorems.txt`.

## CI and releases

GitHub Actions runs the Crystal checks on Ubuntu 22.04, then builds and verifies the Lean project. The `ci` job is the
required status check on release branches. On `master`, both `check` and `ci` are required.

macOS runs only when a `workflow_dispatch` run sets its `macos` input to true. It is not part of `ci` and it is allowed
to fail, so a slow or red macOS run is reported but never blocks a merge on its own.

Release tags use `vX.Y.Z` and publish a source archive plus Linux and macOS binaries. The binary does not bundle Lean,
so `tartan doctor` reports a missing toolchain and exits 2.

## ZJIT HIR audit

`tartan zjit-audit` reads the text dump printed by Ruby's ZJIT with `--zjit-dump-hir` and reports mismatches between the
declared HIR types and a small set of transfer rules as bug candidates with source locations and repro commands. The
parser keeps functions, blocks, virtual-register types, opcodes and operands from the dump; the Lean slice in
`lean/Tartan/ZJIT.lean` proves that well-typed straight-line guards, Fixnum operations, truthiness tests and returns
either side-exit or preserve the register-type invariant. No captured dump is checked in: the specs build a small
synthetic dump in memory, and you pass a dump you produced locally. The instruction rules, modelled subset, limits and
candidate triage steps live in [ZJIT.md](ZJIT.md); parsing and candidate checks are documented
in [ADR 0010](docs/adr/0010-zjit-hir-type-soundness.md). CI generates a real dump for every `corpus/jit` program and
audits it, skipping the runtime check when the Ruby build has no ZJIT.

```shell
ruby --zjit-call-threshold=5 --zjit-dump-hir your_script.rb > dump.hir
./bin/tartan zjit-audit dump.hir
./bin/tartan zjit-audit --format json dump.hir
```

## YARV bytecode audit

`tartan yarv-audit` reads the JSON written by `scripts/yarv_dump.rb` (a flattened
`RubyVM::InstructionSequence#to_a` tree) and translates the straight-line subset into IR: locals, literals,
assignments, calls with their calldata `mid`/`argc`, simple if/else diamonds as `IR::Branch`, and `leave` as
`IR::Return`. Every method is checked with `IR::Validator`, and each call site is checked against a declarations
document with the same proven/refuted/cutoff comparison as `tartan callers`, including a witness for a refutation.
A call whose calldata arity disagrees with the declaration is refuted rather than cut off. When CRuby's `opt_*`
instruction carries `ARGS_SIMPLE`, a receiver declared as a user class (for example `Money#+`) or an Integer receiver
with a Float argument, whose declarations define the operator itself, is reported as an
`args_simple` candidate with a repro command; a user class with no declaration for the operator is recorded as a
`cutoff.missing_contract` method cutoff.

```shell
ruby scripts/yarv_dump.rb --cross-check my_script.rb > dump.json
./bin/tartan yarv-audit --declarations decls.json my_script.rb
./bin/tartan yarv-audit --declarations decls.json --dump dump.json
./bin/tartan yarv-audit --declarations decls.json --format json corpus/ruby
```

`scripts/yarv_dump.rb --cross-check` compares every iseq's opcode list with `ruby --dump=insns` and exits 1 on a
mismatch. Loops, rescue/ensure tables, blocks, yield, splat calls and `opt_*` instructions outside the documented
call list are cut off per method instead of guessed. The limits, exit codes and per-field JSON shape live in
[YARV.md](YARV.md).

## YJIT abstract types

YJIT has no HIR. [YJIT.md](YJIT.md) records the slice of YJIT's abstract types, guards and block-version invalidation
modelled in `lean/Tartan/YJIT.lean` ([ADR 0011](docs/adr/0011-yjit-abstract-types-and-guards.md)): a compatible guard
narrows a value without losing the source contract it refines, invalidation drops the assumption and advances the block
version, and a fresh block installs a new assumption that again refines its contract. The examples in
`lean/Tartan/Tests.lean` follow the shapes of the `corpus/jit` fixtures; the runtime differential harness remains
`scripts/jit_diff_pilot.rb`, and a mismatch from it is a candidate with a repro rather than a Lean proof about YJIT.
`Tartan.YJIT.State` keeps one version per compiled type context, up to the four-version per-block limit
`limit_block_versions` applies before reusing one generic context.
`tartan yjit-audit LOG` parses `ruby --yjit-log` compile events and replays them against the same model: the log
carries no type context, so each compile of a block id installs one context version and a compile past the
four-version limit with no modelled invalidation — like a side-exit sample with no modelled guard — becomes a
candidate with a repro (exit `0` clean, `1` candidates, `2` parse or option error). To run the real `corpus/jit` fixtures under
YARV and YJIT and audit their logs with the built binary, use `ruby scripts/yjit_fixtures.rb --ruby
"$(command -v ruby)" --bin ./bin/tartan --corpus-dir corpus/jit --fail-on-diff` (add `--fail-on-candidate` to fail on
audit candidates); each fingerprint difference or audit candidate is reported with a repro. The model does not cover
machine code, reconstructing a side exit into the guard that failed (the dump is decoded into frame-level samples),
shape transitions, inline caches or invalidation triggers.

## CRuby C audit

`tartan c-audit` reads CRuby C sources through Clang's JSON AST and reports array and string payload accesses
(`RARRAY_LEN`, `RARRAY_PTR`, `RSTRING_LEN`, `RSTRING_PTR`) that are not preceded by `RB_TYPE_P` or `Check_Type` on the
same variable.

```shell
tartan c-audit --include spec/fixtures/cruby_c spec/fixtures/cruby_c/unsafe.c
```

It exits 0 when every access is guarded, 1 when a missing guard is found, and 2 when Clang or an option fails.
`--format json` emits each finding with its file, function and source span. Each check and access in the JSON also
carries its path facts: the `(variable, type, positive)` list of type facts that hold on the path reaching it,
including negated conditions, so `if (RB_TYPE_P(x, T_ARRAY)) ... else ... RSTRING_LEN(x)` records `array` as false on
the else path. The audit is deliberately narrow: guards are tracked through function bodies and `if` branches, and
constructs outside that slice stay visible in the LowIR instead of being claimed as proved.

Guard tracking is a must-dataflow fixpoint over the function's control flow graph: every `if`, `switch`, loop,
`goto`, `break`, `continue` and `return` edge carries its facts, and a join keeps only facts that hold on every
incoming path. `if (!RB_TYPE_P(x, T_ARRAY)) return;` protects the statements after the `if`; the same holds after a
non-returning `rb_raise` call. A `while` or `for` condition protects its body, and a `do` body is checked before its
condition. Facts stop at a write to the variable. A write through a pointer, array element or struct field, and a
call that takes a pointer or an address argument (`&x`), conservatively drops the affected facts: `&x` drops `x`,
while a pointer variable or any other address expression drops all tracked facts. Calls whose arguments are values,
literals or string literals keep the facts. Compatible facts about one variable coexist (`not array` and `string`
both hold after `if (RB_TYPE_P(x, T_ARRAY)) ...; if (RB_TYPE_P(x, T_STRING))`), while a positive guard withdraws
contradictory facts for that variable. `goto` label joins intersect the facts that hold on every incoming path, so a
fact common to all paths survives and conflicting facts drop. Where a `switch` fallthrough or a loop body write drops
a fact that some path carried, the audit records a `cutoff.unsupported_syntax` cutoff naming the dropped facts instead
of assuming they still hold. The
recognized guards are `RB_TYPE_P` (including the `__builtin_constant_p` ternary the Ruby 4.0 headers expand it to),
`Check_Type`, `rb_check_type`, `StringValue` and `rb_type(x) == T_*` comparisons; a bare guard call statement
protects the rest of its block, a local assigned from a string factory such as `rb_str_new` or `rb_str_buf_new`
carries a string guard until the next write, and a simple local helper that leaves any parameter guarded on every
return or whose return expression is a guard is treated as a guard, with each summary matched to the call argument at
the same parameter position. A guard the dataflow cannot model (a
helper that guards only some paths, or a guard inside an unmodelled `||` condition) is reported as a
`cutoff.unsupported_syntax` cutoff rather than silently trusted. Field paths (`s->field`) and array subscripts keyed
by a constant or known local variable (`a[0]`, `a[i]`) are keyed separately from the base variable; other index
expressions fall back to the base variable and record a cutoff reason. Each guard records the type it checks, and an
access is cleared only by a guard of the matching type, so `RB_TYPE_P(x, T_ARRAY)` followed by `RSTRING_LEN(x)` is
reported instead of accepted. The C fixtures are also checked with
`clang -fsyntax-only -Wall -Wextra -Werror` by `scripts/lint_c.sh`. `spec/fixtures/cruby_c/cruby_subset.c` carries
adapted bodies from CRuby 3.4.5 (`array.c`, `string.c`, `hash.c`, `numeric.c`, `vm_insnhelper.c`) so the parser is
exercised on real CRuby shapes; `switch` cases and `goto` labels are walked in place instead of being dropped as
per-function cutoffs. CI pins the Linux Clang driver to `clang-14` and the corpus fixture to CRuby 3.4.5.
`spec/fixtures/cruby_c/branch_guard.c` pins the path-fact cases: a guard on one branch only, an early-return
negation, an `rb_raise` negation, and a `goto` label join.
`--declarations PATH` links C function symbols to RBS-derived declarations, so `c-audit --format json` reports each
function's linked return type and `tartan ir`/`verify` on a `.c` file uses linked parameter and return types instead of
`Top`. A signature is linked only when its parameter count matches the C function, so a stale declaration cannot shift
types onto the wrong arguments. The access table recognizes both the lowercase stub names and the uppercase inline
functions and macro targets from real CRuby headers (`RSTRING_LEN`, `RSTRING_PTR`, `RARRAY_PTR`, `rb_array_len`).
[CRUBY-CLAMPS.md](CRUBY-CLAMPS.md) records a sweep of length clamps recognised in CRuby 4.1.0 C sources and
checked as Lean obligations: 15 clamp obligations in 5 files (8 proven, 1 refuted, 6 cutoff) and 219 element-access
bounds obligations in 39 files (1 proven, 218 refuted at `index = 0, len = 0` because the model has no path
preconditions). The refuted clamp is `rb_str_slice_bang`, whose witness is excluded by an earlier branch. The sweep is checked in CI by `ruby scripts/check_cruby_clamps.rb --fetch --check`, which keeps
`scripts/cruby_clamps.json`.
[CRUBY-MODEL.md](CRUBY-MODEL.md) compares the `Tartan.CRuby` model with real CRuby values on a finite grid
(`ruby scripts/check_cruby_model.rb --check`).
[AUDIT-TRIAGE.md](AUDIT-TRIAGE.md) records a triage pass over pinned CRuby 4.0.3 sources, the json, msgpack, oj,
openssl, nio4r and pg extensions, and locally generated ZJIT dumps, including the false-positive explanations and the
remaining limits.
`tartan c-verify` turns the length clamps of a C body into Lean obligations. A clamp is `if (cond) { len = orig - pos; }`
with no else branch, recognised in two shapes: the additive `orig < pos + len`, whose sum can wrap in 64-bit signed
arithmetic, and the subtractive `len > orig - pos`. The locals must have an integer type, so pointer arithmetic that
reads like a clamp is left out. The obligation is that the stored `len` is at most `orig - pos`, and it is emitted
over the width reported by the selected Clang target (`Int64` on 64-bit targets, `Int32` on 32-bit targets, matching
the `rb_len_t` proved as `Tartan.CRuby.Length.clamp32_bound`); `--platform ilp32` or `--platform lp64` overrides the
inference.
A condition or stored value written in an equivalent form is reduced to the same shape first: operands in either
order, the two sides of a comparison swapped, the same constant folded into both sides, and a negative offset written
as `orig - pos` or `orig + -pos`. A rejected proof is reported as refuted only when Lean accepts the negated bound at
one concrete input; otherwise the obligation stays a cutoff. A clamp-shaped statement whose condition names the
variables it stores or reads but is not one of the two shapes is reported as an `unrecognised` cutoff with a reason,
while a condition naming none of them (such as `if (last)`) stays silent.
`tartan c-verify` also recognises element accesses through `RARRAY_AREF(ary, i)`, `RARRAY_PTR(ary)[i]` or
`*(RARRAY_PTR(ary) + i)`, and `RSTRING_PTR(str)[i]` or `*(RSTRING_PTR(str) + i)`. When the function reads
`len = RARRAY_LEN(ary)` or `len = RSTRING_LEN(str)` and an enclosing check rejects `i < 0 || len <= i` with `return` or
`raise`, the access is an obligation that Lean proves `0 ≤ i < len`; an access with no such guard is refuted at the witness
`index = 0, len = 0`. The guarded fixtures are `spec/fixtures/cruby_c/bounds_guarded.c` and `bounds_ptr_guarded.c`, and the
unguarded ones are `bounds_unguarded.c` and `bounds_ptr_unguarded.c`. `spec/fixtures/cruby_c/slice_clamp.c` is the fixed form from `array.c` v4.1.0 and
`slice_clamp_legacy.c` is the pre-fix form from v4.0.10 (`004a86462b`).
Proven and refuted verdicts are cached in the proof cache keyed by the obligation text, Lean toolchain, core digest,
emitter digest and the identity of the headers Clang read (directories, Ruby version when they come from the Ruby on
`PATH`, and a digest of the header contents); a cached run prints `(cached)` in text output and `"cached": true` in
JSON without starting Lean. For C sources, `--include` is optional: a `compile_commands.json` in the file's directory
(or a parent) supplies `-I` flags (also accepted through `--compile-commands PATH`), and otherwise `c-audit`/`c-verify`
ask the Ruby on `PATH` for `rubyhdrdir` and `rubyarchhdrdir`. `c-verify --include-dir DIR` (repeatable) or
`TARTAN_RUBY_HEADERS` pins the Ruby header directories explicitly instead of querying `ruby` on `PATH`; results are not
cached when the headers or the toolchain are missing. The JSON output records the header identity in each result's
`headers` field.
`./scripts/c_tooling.sh` runs the wider C tool set over the same fixtures: `clang-format` in check mode against
the checked-in `.clang-format`, `clang-tidy` with the `bugprone-*` and `performance-*` checks, `cppcheck` with
warnings, style and performance enabled, and the Clang static analyzer. `performance-no-int-to-ptr` is off
because CRuby's own header accessors cast a `VALUE` to a pointer, which is the shape the stub mirrors. Without
`--strict` a missing tool is reported and skipped; CI installs the whole set and runs it with `--strict`. The C
fixtures are syntax-only, so the sanitizers and the profilers named in the tooling list need runnable C code and
wait for one.

## Laws over the type algebra

`tartan law` checks properties written over the type algebra `Tartan.Ty`. A law file has one declaration:

```text
law normalize_idempotent (t : Ty)
  ensures normalize(normalize(t)) = normalize(t)
  proof exact Tartan.normalize_idempotent t
```

`requires` adds a premise, `ensures` is the equality to prove, and the optional `proof` is the Lean tactic script that
closes the goal. Parameters bind as theorem parameters, so the script starts with `intro` only for the premises. A law
without a `proof` is tried with `decide`, which only closes a law over closed terms. Terms are variables, the primitive
atoms `bot`, `top`, `nil`, `bool`, `int`, `float`, `string` and `symbol`, the list constructors `union([...])`,
`inter([...])`, `tuple([...])`, `nominal("Name", [...])`, and `normalize(t)`.

A law is `proven` when Lean accepts the emitted theorem. When Lean rejects it, the evaluator samples concrete types from
a fixed pool (`Evaluate.pool`) for a violation of the ensures clause, shrinks it greedily to an earlier pool entry, and
emits a second module that negates the ensures clause at that assignment. Each side of the witness clause is folded by
the evaluator before emission, because `Tartan.Ty.normalize` sorts through a well-founded merge sort that `decide`
cannot reduce; the unfurled clause stays in the module comment. The law is `refuted` only when Lean accepts that
witness module; otherwise it is a `cutoff` with the reason. The search is bounded sampling, so `cutoff` never means
the law holds, and `proven` rests on the `proof` script the file supplies, not on proof search.
`spec/fixtures/laws/` holds a proven idempotence law, a normalization roundtrip, a congruence law after refactoring, a
refuted law, a law refuted only after `normalize`, and a cutoff.

## Mutation self-tests

`spec/tartan/mutation_spec.cr` checks that the verifier, fidelity harness, certificate checker, C audit, ZJIT audit and declarations converter fail on known-bad input. The covered failure modes and blind spots live in [MUTATIONS.md](MUTATIONS.md); run the cases with `./scripts/with_prism.sh crystal spec spec/tartan/mutation_spec.cr`.

## Static tooling

```shell
shards build ameba catalyst
./bin/ameba
./bin/catalyst --ci src spec bin scripts
```

`./bin/ameba` loads the `Metrics/MethodLength` rule from
`ameba-method_length`. `./bin/catalyst` runs the performance rules in CI mode.

Golden Lean modules live in `lean/Tartan/Tests/Generated` and are checked by `crystal spec`. Regenerate them after
emitter changes with `crystal run scripts/generate_golden.cr`.
