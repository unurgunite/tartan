# Threat model

TARTAN runs as a developer tool, a CLI and a local daemon that both read source code and certificates written by others.
This note states what it trusts, what it limits, and what remains out of scope. [TRUST.md](TRUST.md) states the same
boundary for a reader of a verdict.

## Assets and trust boundaries

- **Source files and declarations** (`--declarations`, `verify` input) are untrusted input. They are parsed, not
  executed; the frontends never eval code.
- **Certificate bundles** are untrusted input. A bundle is a manifest and a Lean module someone else wrote or edited;
  `tartan cert --check` checks it without trusting the tool that produced it.
- **The Lean toolchain** (`lake`, `lean`, the core library) is trusted. TARTAN executes it for every proof run, so a
  hostile toolchain on `PATH` is outside the boundary.
- **The frontend, the AST-to-IR translator, the canonical serializer, the early-return normalizer, the IR bridge
  encoders and the Lean emitter** are trusted code. The Lean kernel checks that the proof matches the emitted statement, not that the
  statement describes the Ruby or Crystal source. A defect in translation or normalization can weaken or misdescribe
  a theorem while Lean still accepts it, so source-to-IR fidelity is assumed rather than proved.
  [FIDELITY.md](FIDELITY.md) describes the structural test harness that catches dropped branches, widened types and
  dropped calls on the corpus and on targeted cases, and the human review that remains necessary for new constructs.
- **The declaration type reader and writer** (`Contracts::TypeParser` and `Contracts::Converter::TypeText`) are
  trusted. `Tartan.Decl` gives the type language a proved meaning and `meaning_sound` ties acceptance to `Subtype`, but
  neither side is extracted from that model, so a parser or renderer defect can still change the goal a document sets.
  The round trip is checked by examples and the boundary is recorded in
  [ADR 0013](docs/adr/0013-declaration-type-language.md).
- **The daemon socket** is a local unix socket with mode `0600`. Any process running as the same user can send requests;
  the daemon is not a privilege boundary between local accounts.

## Limits in place

- Every `lake env lean` run has a wall-clock deadline (`LeanRunner.run` and `--timeout`). A run that passes it is
  killed.
- On every platform, Lean gets `--memory=4096` so a runaway proof is bounded in megabytes (`TARTAN_LEAN_MEMORY_MB`). Set
  it to `0` to disable the cap, or to a positive number to change it. Lean enforces the limit itself, so it does not
  depend on an address-space rlimit.
- The compiler process gets a minimal environment: `PATH`, `HOME`, `TMPDIR`, `ELAN_HOME` and a fixed `C` locale, with
  everything else cleared. Tokens, proxies and `TARTAN_*` overrides from the daemon's environment do not reach generated
  code.
- The daemon caps a request line at 8 MiB (`TARTAN_MAX_REQUEST_BYTES`) and drains the rest of an oversized line before
  answering `-32600`, so a client cannot grow the process without bound on one connection. At most 8 requests run at
  once (`TARTAN_MAX_INFLIGHT`); over that the daemon answers `-32005` rather than queueing more Lean processes. A
  timed-out `verify` answers `-32000`, and its slot is released when the error is sent.
- Certificate manifests are untrusted: the proof file they name must be a plain file inside the bundle directory, so a
  manifest cannot point the checker at another file on disk.
- IR size and proof size are bounded before Lean starts: `TARTAN_MAX_IR_NODES` (100,000 expression nodes per method)
  and `TARTAN_MAX_PROOF_BYTES` (4 MiB per emitted module). An over-limit method becomes a cutoff
  (`tartan.search_limit_exceeded`), and the runner refuses to spawn Lean for an oversized module file. `0` disables
  either cap.
- Imported contract manifests and declaration documents are parsed as untrusted data: byte size
  (`TARTAN_MAX_IMPORT_BYTES`, 4 MiB), entry count (`TARTAN_MAX_IMPORT_ENTRIES`, 10,000), type nesting depth
  (`TARTAN_MAX_TYPE_DEPTH`, 64), empty names or types, arity/parameter mismatches, duplicate contract keys or
  conflicting declarations for one symbol, unknown parameter kinds and invalid purity tokens are rejected before use.
  Identical duplicate declarations are deduplicated. `0` disables a numeric cap. The `--manifest` sidecar records raw
  source SHA-256 digests and the canonical document digest; it is provenance, not a trust upgrade, and declarations
  loaded from local RBS remain assumptions.
- Emitted Lean escapes identifiers and string literals before writing modules.

## Out of scope / known gaps

- The Lean process has a memory cap, but the cap is Lean's own accounting, not an OS kill: Lean exits with an error when
  it reaches the limit, and the daemon reports that as a cutoff. A process that ignores Lean's limit is bounded only by
  wall time and the operating system.
- The Lean runner does not isolate the process from the filesystem or the network: generated code is Lean source plus
  the core library, and a proof judged by TARTAN is expected to be untrusted only in the sense that the certificate
  check recompiles it. Lean's own sandboxing is not enabled.
- The semantic accuracy of imported contracts (`TARTAN_CONTRACTS`, `contracts/*.json`) and Lean core modules in the
  workspace is trusted: they are shape-checked as untrusted data, but a modified workspace can still prove anything,
  which is why the certificate manifest records the core and contracts digests and reports them as stale when they
  change.
- A declaration document is untrusted input, but its semantic accuracy is the caller's responsibility: TARTAN validates
  its shape and prunes signatures that do not match the source, not whether the declared types are the ones the
  program should have.
- Gem RBS signatures are external assumptions, not axioms. Their provenance (gem, version, file, SHA-256 and canonical
  digest) travels into reports, and trust is `assumed` until the gem/version/digest is allowlisted or `--trust-gem-rbs`
  is passed. `scripts/check_gem_rbs.rb` checks them against a real Ruby run; rejected symbols are skipped with a warning
  and fall back to inference, but a signature that passes a finite conformance run is still not a proof of every input.
- RBS generated by docscribe-tartan from YARD comments is a heuristic artifact, not a proof input. The converter
  diagnoses the docscribe header or verdict markers and emits no signatures, because accepting it would close a loop
  where a guessed type becomes a proved type and is written back as documentation.
- `proven` describes the canonical IR under the recorded premises, not the runtime behaviour of the source file or the
  absence of bugs in it. The fidelity harness is a testing strategy rather than a verified translator, so a translation
  defect outside its expectations can still reach Lean.
- Declaration paths are opened with the daemon's own privileges. A client that can talk to the socket can already ask it
  to read any file the user can read, so the path is not restricted.

## Pinned dependencies

The inputs that decide a verdict are pinned: `shard.lock` fixes the Crystal shards, `lean/lake-manifest.json` fixes
Batteries at a commit and `lean/lean-toolchain` fixes Lean 4.36.0, `PRISM_VERSION` in `scripts/build_prism.sh` fixes
prism 2.2.0, `CrubyC::CRUBY_VERSION` names the CRuby release the C fixtures were adapted from, and CI installs clang-14
before running the C audit. A change to any pin is a change to the toolchain digest and therefore a cache miss, not a
silent reuse of earlier proofs.
