<p align="center">
  <img src="assets/logo.png" alt="TARTAN logo" width="128" height="128">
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
    * [Requirements](#requirements)
    * [Build](#build)
    * [Commands](#commands)
    * [Exit codes](#exit-codes)
    * [Status](#status)
    * [Development](#development)
    * [CI and releases](#ci-and-releases)
    * [Static tooling](#static-tooling)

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
metatheory, and normalization soundness are in place. This release adds a Lean test suite, broader Crystal specs,
golden emitted-Lean modules compiled by Lean, and the `tartan lean` command. Source frontends and the `verify`
command are not implemented yet. Pointwise normalization idempotence remains deferred. Release notes live on GitHub
Releases.

## Development

```shell
crystal tool format --check src spec bin scripts
crystal spec
./bin/ameba
./bin/catalyst --ci src spec bin scripts
cd lean && lake build && lake lint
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
