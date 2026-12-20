# Certificates

A certificate is the artifact a third party checks instead of trusting TARTAN. It binds one obligation to the exact
type algebra, contract set, premises and Lean toolchain that discharged it, under an id derived from semantic inputs
only.

## What a bundle contains

A bundle is a directory named by its `cert_id` with exactly three files:

| File            | Content                                              |
|:----------------|:-----------------------------------------------------|
| `manifest.json` | hashes, verdict, premises, axioms and toolchain pins |
| `ir.json`       | the canonical IR that was proved                     |
| `Module.lean`   | the emitted Lean module                              |

The manifest holds no payload, so it stays small enough to read in a review. The payload lives beside it.

The `cert_id` is a content hash, not a signature. It proves that the bundle is internally consistent and reproducible;
it does not identify who produced it. Publish the id through a channel you already trust when provenance matters.

## Writing a bundle

```shell
tartan cert method.json
tartan cert method.json --cert-dir .tartan/certs
tartan ir source.cr | tartan cert - --cert-dir .tartan/certs
```

Bundles go to `$XDG_CACHE_HOME/tartan/certs`, or `~/.cache/tartan/certs` when the variable is unset. `--cert-dir`
overrides the location, which is what CI and audits pass so the artifacts can be uploaded and compared between runs.

Every run writes the manifest, the IR and the module, and prints the id, the verdict, the axioms and the directory:

```
certificate bf79e742bb5e31882505696c862ff68c1862f6fd7fd35041208bd1a34697455e
verdict     proven (0 open premises)
bundle      /Users/you/.cache/tartan/certs/bf79e742bb5e31882505696c862ff68c1862f6fd7fd35041208bd1a34697455e
```

A refuted obligation is written too. A refutation is a reproducible counterexample and belongs in the corpus, so
throwing it away would discard the only machine-checkable record that the bug is real.

A refutation is only claimed when the obligation is known to be false: the inferred and the declared type are two
different primitive types, which no `Tartan.Subtype` rule relates. The bundle then stores a module whose proof is a
deliberate attempt (`exact Tartan.subtype_refl _`) that Lean rejects, and the rejection is the counterexample. Any
other pair the emitter cannot prove stays an execution limit with exit code `2`, because an incomplete proof search is
not evidence that the obligation fails.

## Re-checking a bundle

```shell
tartan cert --check <bundle-dir|cert_id>
```

The check does not trust the tool that produced the bundle. It:

1. recomputes `cert_id` from the stored inputs and compares it with the manifest;
2. recomputes `ir_sha256` and `lean_sha256` from the stored files;
3. compares the recorded `core_sha256` and `contracts_sha256` with the files in the current checkout, so a
   certificate is also a statement about the trust base on disk;
4. re-emits the module from `ir.json` and compares it byte for byte, which catches an emitter that drifted;
5. compiles the module with `lake env lean`;
6. requires the compiled result to agree with the recorded verdict: a module that compiles cannot back a refutation.

A certificate promises freshness as well as provenance: if the Lean core or the contract table for its adapter changed
after it was issued, the bundle is valid for the trust base it recorded but stale for the checkout on disk. The checker
prints which digest differs and reports it separately from a broken bundle (`stale` in `--format json`).

Exit code `0` means the bundle checks out against the current files, `1` means the bundle itself is invalid (or both
invalid and stale), `2` means the check could not run, and `3` means the bundle is valid but its recorded trust base
differs from the current Lean core or contract table. `--check` must run from a TARTAN checkout (or a working tree with
`lean/` and `contracts/`); missing files are reported as a check problem.

## What goes into `cert_id`

```
cert_id = sha256(canonical_json{
  schema_version, judgment, ir_sha256, core_sha256, contracts_sha256, sorted(hypothesis_ids)
})
```

`cert_id` is bare hex because it names a directory. `ir_sha256` is the digest of the canonical IR with source
positions and the derived method id removed, so moving a method does not change its identity while the full IR, spans
included, stays in `ir.json`.

Deliberately excluded: the TARTAN version, the source path, source line and any timestamp. A patch release that
changes neither the type algebra, the contracts nor the premises must not invalidate a proof that is still true.

`core_sha256` covers the Lean core, not the tests: every `lean/Tartan/**/*.lean` outside `lean/Tartan/Tests`, plus
`lean/Tartan.lean` and `lean/lean-toolchain`, each hashed as `path\0content` over a lexicographically sorted list.
`contracts_sha256` is the digest of the loaded contract set. Both come from [CONTRACTS.md](CONTRACTS.md) and ADR 0001.

## Reading a manifest

```json
{
  "schema_version": 1,
  "cert_id": "bf79e742...",
  "judgment": "typing_contract",
  "verdict": "proven",
  "subject": {
    "language": "crystal",
    "symbol": "User#greet",
    "file": "src/user.cr",
    "span": {
      "start_line": 12,
      "start_column": 3,
      "end_line": 18,
      "end_column": 5
    }
  },
  "tcb": {
    "tartan_version": "0.1.0",
    "frontend_adapter": "crystal",
    "lean_toolchain": "leanprover/lean4:v4.36.0",
    "lean_commit": "611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9",
    "core_sha256": "e466c0de...",
    "contracts_sha256": "099d4992..."
  },
  "inputs": {
    "ir_sha256": "fad49b6e...",
    "ir_payload": {}
  },
  "hypotheses": [
    {
      "id": "hyp:sha256:dc3ff7fb...",
      "provider": "crystal",
      "symbol": "String#frobnicate",
      "contract": "String#frobnicate -> Tartan.Ty.stringTy",
      "lean_prop": "Tartan.CallTyping \"String#frobnicate\" Tartan.Ty.stringTy",
      "discharged": false,
      "discharged_by_cert": null
    }
  ],
  "proof": {
    "theorem_name": "Tartan.Generated.greet_sound",
    "statement": "theorem greet_sound : Tartan.Subtype (greet) (Tartan.Ty.stringTy)",
    "lean_file": "Module.lean",
    "lean_sha256": "7d028bd4...",
    "axioms": []
  }
}
```

`judgment` names which claim the proof supports: `typing_contract`, `vm_assumption` or `refinement`. Without it the
word "sound" means different things at different layers. `verdict` and the hypothesis object are described in
[DIAGNOSTICS.md](DIAGNOSTICS.md); the design rationale is
in [docs/adr/0001](docs/adr/0001-tcb-and-certificate-bundle.md).

## What a certificate does not prove

The theorem states a typing claim about the canonical IR, not about the runtime behaviour of the source file. The
adapter that turns source into IR is part of the trusted base, and the current emitter does not model calls, so a
premise is recorded but not consumed by the proof. Both limits are deliberate and named: closing them is the
source-to-IR metatheory work, not something a bundle can pretend to have.
