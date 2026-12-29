# Talk demo staging

This page pins the demo commands from `docs/talk/proposal.md` so every step can be rehearsed and timed from a clean
checkout. Run from the repository root; each step is a single command and the whole script stays under 30 seconds once
Lean's `.olean` files are built.

## Build and warm-up (once, before the talk)

```shell
./scripts/with_prism.sh crystal build src/tartan/main.cr -o ./bin/tartan
(cd lean && lake build)
```

The first `lake build` compiles the Lean core and can take minutes; the demo itself never builds Lean from scratch
unless the emitted module for a new method misses the proof cache.

## Timing script

```shell
rm -rf /tmp/talk-certs
time ./bin/tartan verify corpus/crystal/unproven_narrow.cr
time ./bin/tartan verify corpus/crystal/proven_refl.cr
./bin/tartan ir corpus/crystal/proven_refl.cr | python3 -c 'import sys,json; print(json.dumps(json.load(sys.stdin)[0]))' > /tmp/talk-method.json
time ./bin/tartan cert /tmp/talk-method.json --cert-dir /tmp/talk-certs
time ./bin/tartan cert --check /tmp/talk-certs/<id>
time ./bin/tartan coverage corpus/crystal corpus/ruby --format text
time ./bin/tartan c-verify spec/fixtures/cruby_c/slice_clamp_legacy.c
time ./bin/tartan c-verify spec/fixtures/cruby_c/slice_clamp.c
```

Replace `<id>` with the certificate id printed by the `cert` step. Expected exit codes: `1` for the refuted Crystal
method, `0` for the proven method, `0` for both `cert` commands, `0` for coverage, `1` for the legacy C clamp and `0`
for the fixed one. `c-verify` needs `clang` and `lake` on `PATH`.

## What each step is allowed to claim

- `verify corpus/crystal/unproven_narrow.cr`: the inferred `String` is not below the declared `Int32`; the witness is the
  literal `"text"`.
- `verify corpus/crystal/proven_refl.cr`: proven against the bundled `Int#+/1` contract, which is named in the report.
- `cert`: the bundle holds the canonical IR, the emitted Lean module, the toolchain pins and the axiom list.
- `cert --check`: re-emits and recompiles from the stored IR; it does not call `verify`.
- `coverage`: repository baseline numbers (18 methods: 13 proven, 2 refuted, 3 cutoff).
- `c-verify`: the legacy `slice_clamp_legacy.c` is refuted with a Lean-accepted witness; the fixed
  `slice_clamp.c` is proven.

Anything outside these fixtures — docscribe, gem RBS drift, the CRuby sweep in `CRUBY-CLAMPS.md` — is quoted with its
date and report, never presented as a live result.
