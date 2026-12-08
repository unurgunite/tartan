# Stdlib contract manifests

The frontend does not hardcode method result types. Every stdlib method it resolves comes from a declarative manifest,
so the trusted path holds data rather than heuristics and the digest of that data enters the certificate identity.

## Layout

```
contracts/
  crystal/
    core.json
  ruby/
    core.json
```

The two manifests hold the same entries today, because `Integer#+` describes the primitive and not the language, but
they are separate files so each set of claims names the runtime it describes. A spec loads both and fails if the entry
sets drift apart.

The loader resolves one language's manifest, `contracts/<language>/core.json`, in this order:

1. the `TARTAN_CONTRACTS` environment variable,
2. `contracts/<language>/core.json` relative to the working directory,
3. `contracts/<language>/core.json` next to the running binary,
4. the same path one directory above the binary.

`TARTAN_CONTRACTS` is authoritative and language independent: it replaces whichever manifest the frontend would load.
The Crystal frontend reads `contracts/crystal/core.json` through `Contracts.default`, the Ruby frontend reads
`contracts/ruby/core.json` through `Contracts.ruby`. Release archives ship the `contracts` directory next to `tartan`,
so the second and third locations both work. A missing or malformed manifest is a contract error, which `tartan ir` and
`tartan coverage` report and exit `2`.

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
- Any other bare name becomes a nominal type with that name, so `UUID` is a nominal `UUID` and needs no declaration.

The grammar has no escaping and no nesting beyond parentheses, so a manifest cannot express anything the IR cannot hold.
A misspelled primitive is the sharp edge: `Intt` parses as a nominal type named `Intt` rather than failing, so the entry
has to be read as written.

## Trust levels

`axiom_tcb` marks a contract the trusted base asserts without proof, which is the current state of the table: it is
reviewed data, not a theorem. `hypothesis` marks a contract that must become a theorem premise, and `verified` marks one
backed by a certificate. Today every entry is `axiom_tcb`, and the manifest digest is what makes that assumption
explicit and auditable.

## Determinism

`contracts_sha256` is the SHA-256 of the canonically rendered entries joined by newlines. Each entry renders as fixed
field order JSON, so two structurally identical manifests produce the same digest regardless of whitespace or key
order. Changing any contract changes the digest, which changes the certificate identity of every proof that used it.
