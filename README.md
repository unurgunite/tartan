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
developer preview; source frontends and the `verify` command are planned. See GitHub Releases for the current scope and
release notes.

* [TARTAN](#tartan)
    * [Architecture](#architecture)
        * [Proof selection](#proof-selection)
    * [Requirements](#requirements)
    * [Build](#build)
    * [Commands](#commands)
    * [Exit codes](#exit-codes)
    * [Status](#status)
    * [Development](#development)
    * [CI and releases](#ci-and-releases)
    * [Static tooling](#static-tooling)

## Architecture

TARTAN turns a method into a canonical IR value, emits a Lean theorem for the return type, and lets Lean check the proof. The diagram marks implemented pieces with solid lines and planned frontends and runtime pieces with dashed lines.

```mermaid
flowchart TB
    subgraph CLI["CLI layer (Crystal)"]
        Main["src/tartan/main.cr<br/>binary entry point"]
        Cli["Tartan::CLI<br/>--version · doctor · lean"]
        Doctor["doctor<br/>Crystal · Lean · Lake · elan"]
        LeanCmd["lean<br/>method JSON → Lean module"]
        Stubs["verify · ir · server · cache<br/>(stubs, exit 2)"]
    end

    subgraph IR["Canonical IR (Crystal)"]
        Serializer["Tartan::IR::Serializer<br/>canonical JSON · SHA-256 id"]
        Method["Method / Parameter<br/>purity · source span"]
        Expr["Expr nodes<br/>literal · var · branch · call<br/>phi · rescue · loop"]
        Type["Type algebra<br/>Bot · Top · primitives<br/>nominal · union · inter · tuple · proc"]
        Validator["Validator<br/>bindings · reachability · cycles"]
        Normalize["Type#normalize<br/>flatten · strip · sort · dedup"]
    end

    subgraph Backend["Lean 4 backend (Crystal)"]
        Emitter["Tartan::Backends::Lean4::Emitter<br/>def + theorem"]
        Proof["Proof selection<br/>refl · top · bot · union_sup<br/>inter_elim · nominal · tuple · proc<br/>union_elim · inter_intro"]
        Lake["lake env lean<br/>(--check)"]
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
        CrystalFE["Crystal frontend<br/>Crystal::Parser → IR"]
        RubyFE["Ruby frontend<br/>libprism + RBS/Sorbet"]
        CFE["CRuby C frontend<br/>libclang"]
        YJIT["YJIT HIR frontend"]
        Runner["Runner + proof cache<br/>SHA-256 key · lake env lean"]
        Server["JSON-RPC daemon<br/>Unix socket"]
    end

    Main --> Cli
    Cli --> Doctor
    Cli --> LeanCmd
    Cli --> Stubs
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
    LeanCmd --> Lake
    Lake --> Types
    Types --> Subtyping
    Subtyping --> Normalization
    Normalization --> Canonical
    Subtyping --> Semantics
    Tests --> Types
    Tests --> Subtyping
    Tests --> Canonical

    CrystalFE -.-> Method
    RubyFE -.-> Method
    CFE -.-> Method
    YJIT -.-> Method
    Runner -.-> Emitter
    Runner -.-> Server
    Server -.-> Serializer

    classDef planned fill:#f6f6f6,stroke:#999,stroke-dasharray:4 3,color:#555
    class CrystalFE,RubyFE,CFE,YJIT,Runner,Server planned
```

Source: [assets/diagrams/architecture.mmd](assets/diagrams/architecture.mmd). GitHub renders this block directly; `bash assets/diagrams/render.sh` produces SVG files for viewers without Mermaid support.

### Proof selection

The emitter selects a proof rule from the shape of the inferred and declared types. When no rule applies it raises `UnsupportedSubtyping` and the CLI exits 2.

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

    classDef failure fill:#fff0f0,stroke:#c33,color:#900
    class Fail failure
```

Source: [assets/diagrams/proof-selection.mmd](assets/diagrams/proof-selection.mmd). Regenerate with `bash assets/diagrams/render.sh`.

## Requirements

- Crystal 1.22.3 or newer
- Lean 4.36.0 via elan, for `tartan doctor` and later verification work
- `lake` on `PATH`

The release binary does not bundle Lean. It only reports toolchain status and returns exit code `2` for commands that are
not implemented yet.

## Build

```shell
shards install
shards build
./bin/tartan --version
./bin/tartan doctor
```

## Commands

```shell
tartan --version
tartan doctor
tartan verify
tartan ir
tartan lean method.json
tartan lean method.json --check
tartan server
tartan cache
```

`tartan lean` reads a canonical method JSON payload and prints a self-contained Lean module. Add `--check` to compile it with `lake env lean`, or `--output PATH` to write it to a file. `verify`, `ir`, `server`, and `cache` are placeholders and return exit code `2`.

## Exit codes

- `0`: success
- `1`: type soundness violation
- `2`: execution, parse, or toolchain error

## Status

TARTAN is a developer preview. The canonical type algebra, Crystal IR, Lean 4 emitter, pure semantics, subtyping
metatheory, normalization soundness, and pointwise normalization idempotence are in place. This release adds the
`tartan_solve` and `tartan_narrow` tactics, a positive and negative Lean test corpus, and the tactic limits in
`lean/TACTICS.md`. Source frontends and the `verify` command are not implemented yet. Release notes live on GitHub
Releases.

## Development

```shell
crystal tool format --check src spec bin scripts
crystal spec
./bin/ameba
./bin/catalyst --ci src spec bin scripts
cd lean && lake build && lake lint && lake env leanchecker Tartan.Tests
```

## CI and releases

GitHub Actions runs the Crystal checks on Ubuntu 22.04 and macOS, then builds
and verifies the Lean project. The `ci` job is the required status check on
release branches. On `master`, both `check` and `ci` are required.

Release tags use `vX.Y.Z` and publish a source archive plus Linux and macOS
binaries. The binary does not bundle Lean, so `tartan doctor` reports a missing
toolchain and exits 2.

## Static tooling

```shell
shards build ameba catalyst
./bin/ameba
./bin/catalyst --ci src spec bin scripts
```

`./bin/ameba` loads the `Metrics/MethodLength` rule from
`ameba-method_length`. `./bin/catalyst` runs the performance rules in CI mode.

Golden Lean modules live in `lean/Tartan/Tests/Generated` and are checked by
`crystal spec`. Regenerate them after emitter changes with
`crystal run scripts/generate_golden.cr`.
