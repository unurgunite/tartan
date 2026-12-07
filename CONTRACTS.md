# Stdlib contract manifests

The frontend does not hardcode method result types. Every stdlib method it resolves comes from a declarative manifest,
so the trusted path holds data rather than heuristics and the digest of that data enters the certificate identity.

## Layout

```
contracts/
  crystal/
    core.json
```

The loader resolves the manifest in this order:

1. the `TARTAN_CONTRACTS` environment variable,
2. `contracts/crystal/core.json` relative to the working directory,
3. `contracts/crystal/core.json` next to the running binary,
4. the same path one directory above the binary.

Release archives ship the `contracts` directory next to `tartan`, so the second and third locations both work. A
missing or malformed manifest is a contract error, which `tartan ir` and `tartan coverage` report and exit `2`.

## Schema

```json
{
  "schema_version": 1,
  "namespace": "crystal",
  "contract_set_version": "0.0.10",
  "target_runtime": "crystal >= 1.22.3",
  "entries": [
    {
      "receiver": "Int",
      "method": "+",
      "arity": 1,
      "params": ["Int"],
      "return_type": "Int",
      "purity": "pure",
      "trust": "axiom_tcb"
    }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `receiver` | Receiver type name, such as `Int`, `String`, `Array`, `Hash`. |
| `method` | Method name, including operators. |
| `arity` | Number of explicit arguments. |
| `params` | Parameter type names. Recorded for audit; resolution uses `arity`. |
| `return_type` | Result type in the contract type language. |
| `purity` | `pure`, `read_only`, `stateful`, or `opaque`. |
| `trust` | `axiom_tcb`, `hypothesis`, or `verified`. |

Entries must be sorted by receiver, then method, then arity. The registry sorts before hashing anyway, so an unsorted
file still produces the same `contracts_sha256`, but a sorted file diffs cleanly.

## Type language

The result type is a small language, not a general expression:

- Primitives: `Int`, `Float`, `String`, `Bool`, `Symbol`, `Nil`.
- Unions joined with `|`, for example `String | Nil`.
- Generics written with parentheses, for example `Array(Int)`.
- Any other bare name becomes a nominal type with that name.

Anything outside this grammar cannot be expressed in a manifest, which keeps a typo a load error rather than a silent
approximation.

## Trust levels

`axiom_tcb` marks a contract the trusted base asserts without proof, which is the current state of the table: it is
reviewed data, not a theorem. `hypothesis` marks a contract that must become a theorem premise, and `verified` marks one
backed by a certificate. Today every entry is `axiom_tcb`, and the manifest digest is what makes that assumption
explicit and auditable.

## Determinism

`contracts_sha256` is the SHA-256 of the canonically rendered entries joined by newlines. Each entry renders as fixed
field order JSON, so two structurally identical manifests produce the same digest regardless of whitespace or key
order. Changing any contract changes the digest, which changes the certificate identity of every proof that used it.
