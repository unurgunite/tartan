# Stdlib contract manifests

The frontend does not hardcode method result types. Every stdlib method it resolves comes from a declarative manifest,
so the trusted path holds data rather than heuristics and the digest of that data enters the certificate identity.

The same document format also carries *declared* signatures, imported from a type checker that ran elsewhere. That is a
second input and a different question: a stdlib manifest says what `String#upcase` returns, while a declarations file
says what `Foo#bar` promised to return. Both are described here because they share the type language.

## Layout

```
contracts/
  crystal/
    core.json
  ruby/
    core.json
    theorems.json
```

The two manifests share their primitive entries, because `Integer#+` describes the primitive and not the language, but
they are separate files so each set of claims names the runtime it describes. They are not copies of each other, and
copying one into the other is a mistake that has been made: Ruby calls `String#include?` where Crystal calls`includes?`,
and Ruby's `Float#ceil` answers an Integer where Crystal's answers a Float. A Ruby table that says `Float` for `ceil` is
a false claim, not a stale one, and a claim about a method Ruby does not have is dead weight that will never match a
call.

A spec keeps the Crystal-only spellings out of the Ruby table (`String#includes?`, `starts_with?`, `ends_with?`,
`Int#//`, `Float#//`), and another checks that each table lists one signature once and states the arity that signature
takes. Both tables were audited entry by entry against their own runtime — every method called on a sample receiver of
the declared type, `responds_to?` asked first so a missing method is not mistaken for a wrong type, and the result
compared with the declared type. That is how the Ruby `ceil`/`floor` claims, the zero-argument `String#count`, the
Crystal spelling `Hash#key?` (Crystal answers `has_key?`) and Crystal's `Int#/` answering a Float were found.

A second audit asked what the declared parameter types accept, whether a call mutates its receiver or arguments,
whether repeated calls answer the same value, and which inputs raise instead of returning. That is how Ruby's
`Int#**` and `Float#**` results became `Int | Rational | Float` and `Float | Complex`, how `String#include?` narrowed from
`Object` to `String`, and how `String#match?` and `String#start_with?` became `String | Regexp`. An entry describes
the value a successful call returns, not that every input returns: division by zero, a negative integer exponent, a
float outside the range of the integer type, and a NaN passed to `ceil` or `floor` raise, and the table does not model
those exceptions.

`ruby scripts/check_contracts.rb` repeats that audit against the installed Ruby and Crystal, covering every entry with
representative receivers and arguments, checking the returned class, input mutation and repeated-call stability, and
counting raising calls separately. CI runs it, and `--self-test` feeds it a contract with a deliberately wrong return
type so a blind clean result cannot pass.

## Proved primitive contracts

Most entries are still trusted data (`trust: "axiom_tcb"`): the runtime audit checks them empirically on sample
receivers, not for every input. A small subset is proved in Lean over the modelled CRuby values in
`lean/Tartan/CRuby.lean` (`Tartan.CRuby.Primitives`), and `contracts/ruby/theorems.json` links each proved entry to its
theorem. `spec/tartan/contract_theorems_spec.cr` fails when a proof names a theorem or claim that is gone, when its
claim is no longer audited, or when a contract entry carries an unknown trust class.

| Contract | Status | Theorem | Limits |
|----------|--------|---------|--------|
| `Int#+/1` -> `Int` | proved | `Tartan.CRuby.Primitives.int_add_contract` | Two fixnum operands only. A sum outside the 63-bit immediate range returns the `bignum` outcome with no value attached; a non-Integer operand raises `TypeError`; coercion is not modelled. A returned fixnum is in the immediate range (`int_add_wellFormed`). |
| `Int#</1` -> `Bool` | proved | `Tartan.CRuby.Primitives.int_lt_contract` | Two fixnum operands only; `true` exactly when the left operand is smaller; a non-Integer operand raises `TypeError`. |
| `String#size/0` -> `Int` | proved | `Tartan.CRuby.Primitives.string_size_contract` | The string is modelled by its byte length only; encodings, embedded NULs and tiny/embedded string layouts are absent; a non-string receiver raises `NoMethodError`. A string whose byte length fits a fixnum returns a fixnum in the immediate range (`string_size_wellFormed`). |
| `RB_TYPE_P` / `Check_Type` | proved (type guard) | `Tartan.CRuby.VALUE.checkType_some` | Tag equality in the model, not the concrete `VALUE` bit layout. |
| all other entries | assumed (`axiom_tcb`) | none | Empirical runtime audit only. |

What the proofs do not cover: this is a model of a narrow primitive slice, not a model of Ruby. It does not cover the
allocator, GC, method dispatch, numeric coercion, bignums as values, encodings, or any contract outside the table. A
proved row says the modelled operation returns a value refining the declared `Ty` under the stated tag hypotheses; it
is not a proof about CRuby's C implementation. The overflow case is pinned by
`Tartan.CRuby.Primitives.int_add_overflow_witness` (`fixnumMax + 1` promotes to `bignum`), which is why the table says
the sum returns an `Int` only while it fits a fixnum. The fixnum range itself is an explicit invariant,
`Tartan.CRuby.Primitives.WellFormed`: `fixnum_range_bounds` checks the endpoints, and `int_add_wellFormed` /
`string_size_wellFormed` show that a returned fixnum stays in range; `VALUE.fixnum` still carries an unbounded `Int`,
so a value read out of the model is assumed well formed rather than guaranteed by its type. `rb_len_t` is modelled at
64-bit width (`Int64`) in the emitted `c-verify` obligations and at 32-bit width (`Int32`) with
`tartan c-verify --platform ilp32`; the 32-bit width is proved as `Tartan.CRuby.Length.clamp32_bound` /
`clampLegacy32_unsafe`. See
[docs/adr/0014-fixnum-range-and-rb-len-t.md](docs/adr/0014-fixnum-range-and-rb-len-t.md).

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
      "params": [
        "Int"
      ],
      "return_type": "Int",
      "purity": "pure",
      "trust": "axiom_tcb"
    }
  ]
}
```

| Field         | Meaning                                                            |
|---------------|--------------------------------------------------------------------|
| `receiver`    | Receiver type name, such as `Int`, `String`, `Array`, `Hash`.      |
| `method`      | Method name, including operators.                                  |
| `arity`       | Number of explicit arguments.                                      |
| `params`      | Parameter type names. Recorded for audit; resolution uses `arity`. |
| `return_type` | Result type in the contract type language.                         |
| `purity`      | `pure`, `read_only`, `stateful`, or `opaque`.                      |
| `trust`       | `axiom_tcb`, `hypothesis`, or `verified`.                          |

Entries must be sorted by receiver, then method, then arity. The registry sorts before hashing anyway, so an unsorted
file still produces the same `contracts_sha256`, but a sorted file diffs cleanly.

Both contract manifests and declaration documents are treated as untrusted input. A document larger than
`TARTAN_MAX_IMPORT_BYTES` (4 MiB), one with more than `TARTAN_MAX_IMPORT_ENTRIES` (10,000) entries, one with type text
nested deeper than `TARTAN_MAX_TYPE_DEPTH` (64) levels, or one with empty names or types, an arity that disagrees with
its parameter list, a duplicate contract key or declaration, an unknown parameter kind or an invalid purity token is
rejected with a contract error. Set a numeric limit to `0` to disable it.

## Declared signatures

A file passed with `--declarations PATH` supplies the declared types of the methods under test. `tartan declarations`
converts RBS and Sorbet RBI files into this document, and any other producer can write the JSON directly. Without it, a
language with no annotations has nothing to prove against, and the goal becomes the type inferred from the body, which
is true by construction.

```json
{
  "schema_version": 1,
  "source": "rbs",
  "source_version": "rbs 4.1.3",
  "methods": [
    {
      "owner": "Calc",
      "method": "bump",
      "class_method": false,
      "params": [
        {
          "name": "value",
          "type": "Int",
          "kind": "required"
        }
      ],
      "return_type": "Int"
    }
  ]
}
```

| Field            | Meaning                                                                             |
|------------------|-------------------------------------------------------------------------------------|
| `owner`          | Enclosing module or class, nested as `Outer::Inner`. `null` for a top-level method. |
| `method`         | Method name.                                                                        |
| `class_method`   | `true` for a method defined on the singleton, matching the IR's own field.          |
| `params[].name`  | Parameter name, which must match the source for the binding to line up.             |
| `params[].type`  | Declared parameter type.                                                            |
| `params[].kind`  | `required`, `optional`, `rest`, `keyword`, `keyword_rest` or `block`.               |
| `return_type`    | Declared result type. This becomes the theorem goal.                                |
| `block`          | Optional block clause type: a `Proc` for a required block, or `Proc | nil` when optional. |
| `source`         | Where the claims came from, such as `rbs` or `sorbet`.                              |
| `source_version` | Version of the producer, so a reader can tell which claim it was.                   |
| `external`       | Optional gem provenance: `gem`, `version`, source `files` with `sha256`, and canonical `digest`. |
| `rejected`       | Optional list of symbols rejected by conformance; they are skipped with a warning.  |

A signature is matched by owner, name and the class-method flag, so `Calc#bump` and `Calc.bump` are different
declarations. An annotation in the source wins over an imported signature, because the source is closer to the code.

When a call asks for a method's result type, the lookup order is: the source annotation, the imported declaration
document, then the body type inferred from the source. A declaration therefore answers the caller even when the body
would produce another type. When the declared and inferred types are visibly disjoint, translation prints a warning
naming both types, so a stale declaration is not silent. The warning also carries the concrete rejection reason from
`Tartan::Contracts::DeclCheck`, which mirrors the executable Lean checker, so the reader sees the expected and actual
kernel types rather than only the two declaration shapes. Warnings go to stderr and change neither the verdict nor the
exit code.

A setter with a typed parameter, either from a source annotation or from a declaration document, also gives its
attribute that type. An `attr_reader` for the same name can then answer from the field even when the body only copies
the parameter.

`required`, `optional` and `keyword` parameters are bound. A default is evaluated at call time, so inside the body an
optional parameter already has its declared type, and a keyword parameter is passed by name. A signature carrying a
`rest`, `keyword_rest` or explicit `block` parameter changes the calling convention the IR does not model, so that
signature is declined and the method is translated from the source instead, with the parameter typed the way the
source binder types it. A method's block clause is stored separately in `block` rather than in `params`: it binds no
local, does not decline the signature, and `tartan callers` checks the call-site block against it. A declined
signature is reported as unused and named in `declined`, so nothing is dropped quietly.

The signature must also agree with the source on how many parameters there are. A stale signature with the wrong
count is a cutoff naming both numbers, because binding it would line the declared list up against the wrong locals.

Parameters are bound the way they are passed: a positional one by its place in the declared list, a keyword one by the
name it is written with. The document's order therefore does not decide a keyword parameter's type — its name does, and
a keyword the document does not name stays `Top`. A signature that lists a parameter as positional where the source
writes it as a keyword (or the other way round) describes a different method, so it is declined and the method becomes
a cutoff rather than taking a type the caller never passes.
`--declarations` is accepted by `tartan ir`, `tartan verify` and `tartan coverage`.

Declarations are matched against the source, so a stale file is not an error: a method with no signature keeps the
weaker treatment. Because one document often describes several files, a run distinguishes the signatures that belong
to the file from the rest of the document:

- A signature whose owner is defined in the file but whose method is absent is a `missing` declaration. It produces a
  `tartan.declaration_missing` warning in the report and on stderr, so a stale document is not silent.
- A signature a method in the file matched but could not bind (for example a `rest` parameter) is `declined` and is
  warned about on stderr.
- Every other signature the run did not use is only counted in the report's `declarations.unused` field. On a
  project-wide document that count is the useful number; printing every unrelated signature for every file was noise.

These warnings change neither the verdict nor the exit code. `--format json` reports the `declarations` object inside
each report, so a JSON client sees the same usage as stderr.

`--declarations -` reads the document from stdin, so a producer can pipe it straight in:

```bash
tartan declarations lib/ | tartan verify lib/foo.rb --declarations -
```

### Converting RBS and Sorbet

`tartan declarations PATH...` converts `.rbs` and `.rbi` files into a schema_version 1 document. Paths may be files or
directories, and directories are walked recursively; a mixed tree produces one document with `source` set to `rbs`,
`sorbet` or `rbs+sorbet`, and `source_version` naming the converter version. `--output PATH` writes the document to a
file instead of stdout. `--manifest PATH` writes a provenance sidecar naming every input file with its raw SHA-256,
the converter version, and the canonical digest of the produced document; the sidecar is independent of the
declarations document, so a reviewer can compare both.

```bash
tartan declarations lib/ sig/ --output declarations.json --manifest declarations.manifest.json
tartan verify lib/foo.rb --declarations declarations.json
tartan callers --declarations declarations.json lib/ --format json
```

Owners are canonicalized before signatures are written. Nested blocks combine (`module A; class B` is `A::B`), compact
paths keep their prefix (`module A; class B::C` is `A::B::C`), and an absolute path ignores the enclosing block
(`class ::A::B` is `A::B`). Reopened classes in one file or across files merge: identical signatures are
deduplicated, while conflicting signatures for one symbol are reported as diagnostics and omitted instead of picking
one arbitrarily. Top-level RBS `def` declarations are diagnosed rather than assigned a guessed owner; Ruby top-level
methods match declarations under `class Object`. Signatures are emitted sorted by symbol, so nested, compact,
absolute, reopened and multi-file spellings of the same declarations produce a byte-identical document and canonical
digest; the raw file SHA-256 in the manifest still changes when the source text changes.

RBS generated by docscribe-tartan from YARD comments is a heuristic artifact and is not a proof input. The converter
diagnoses a docscribe header or verdict marker and emits no signatures for that file, so a derived signature cannot
become a declaration that Lean proves against. Keep derived RBS for documentation and hints only; hand-reviewed RBS is
the input the declarations path accepts.

When a receiver has a known nominal type, its call return type is looked up in the loaded declarations after bundled
contracts and before container-specific inference. The lookup is by owner, method name and instance-method flag; it
does not follow inheritance, `include`, or `extend`, and a missing signature leaves the previous cutoff or hypothesis
behavior unchanged.

The converter maps primitives, unions, optionals, generics and tuples into the type language below. RBS method types
use the same parameter kinds as the document, and `def self?.foo` emits both the singleton and instance signatures.
The lowercase RBS names `string` and `int` map to `String` and `Integer`.

Before any signature is read, every RBS file in the input set is scanned for declarations: `type NAME = TYPE` aliases,
`interface NAME` blocks, class and module owners, and each owner's type parameters. A name in a signature that is one
of these is resolved instead of becoming a nominal type no Ruby value can satisfy: aliases are expanded recursively
(with a cycle guard; a self-referential alias becomes `untyped`), interfaces and generic type parameters become
`untyped`, and a relative class name gains the enclosing namespace (`PseudoPrimeGenerator` inside `Prime` is
`Prime::PseudoPrimeGenerator`). `self` and `instance` resolve to the owner's own type, or to the primitive type for a
reopened primitive owner (`Integer`, `String`, `Float`, `Symbol`, `NilClass`, `TrueClass`, `FalseClass`). A name the
input set does not declare stays nominal, so the runtime harness still checks it against a real class. Sorbet `sig`
blocks provide parameter and return types, while the following `def` line provides parameter names and kinds;
`T.nilable`, `T.any`, `T::Array`, `T::Hash`, `T::Set`, `T.untyped` and `T::Boolean` are understood.

Unsupported constructs are reported as `file:line: message` on stderr and the command exits `1`, while supported
methods still produce a usable document. Overloaded methods, intersections (`A & B`, `T.all`) and types outside the
mapping are omitted rather than widened to `untyped`, so a diagnostic always names what was left out. A procedure type
(`^(A) -> B`) or block type (`{ (A) -> B }`) is recorded as `Proc(Param..., Ret)` with its parameter and return
types, and a method's block clause (`() { (A) -> B } -> R`, or `?{ ... }` when optional) is stored as the signature's
`block` type (`Proc(A, B)` or `Proc(A, B) | nil`) rather than added as a parameter. A leading `::` keeps a
name absolute, so `::Range[Integer]` stays `Range(Integer)` even inside `Parser::Source::Range`. The converter reads only paths passed on the command line; it does not discover an RBS collection on its
own, and declarations loaded from RBS remain assumptions rather than proved facts.

### Checking call sites

`tartan callers --declarations PATH [--format text|json] PATH...` checks call sites across Ruby and Crystal files, or
directories walked recursively, against the loaded declarations. It resolves each receiver to an owner, looks up the
signature by owner, method name and arity, and compares the inferred argument types with the declared parameter types.
A subtype is `proven`, a visibly disjoint argument is `refuted` with a witness, and an unknown or union receiver,
missing declaration or keyword parameter stays a `cutoff`. A call-site block is checked against the signature's
`block` type: a missing required block, a block passed where the declaration accepts none, or a block whose inferred
parameter or return type does not fit the declared `Proc` is `refuted`; a call site whose frontend cannot infer a block
type stays a `cutoff`. The report is ordered by file, line and column and exits `1` when any call site is refuted.

The supported fragment is also executable in Lean: `Tartan.Decl.check` decides whether a parsed kernel type is accepted
by a declaration type and returns `Tartan.Decl.RejectReason` when it is not, including procedure types. `check_none_iff`
proves that the checker accepts exactly the types `Meaning` accepts, and `check_some_not_meaning` proves that every
returned reason rules out acceptance. `Tartan::Contracts::DeclCheck` mirrors that decision in Crystal for diagnostics
and tests; the text parser and renderer stay outside the proved contract, because `check` operates on already-parsed
`IR::Type` values.

## Deriving the bundled contracts

`contracts/<language>/core.rbs` is the pinned source for the bundled manifests. Each `core.rbs` file names its source
version and runtime tag in its header, and `ruby scripts/generate_contracts.rb` parses it into `core.json` plus a
`provenance.json` digest record (source digest, override digest, generated digest and contract set version).

A change to the bundled contracts is made in `core.rbs`, or in `contracts/<language>/overrides.json` when a runtime
audit disagrees with the source. Every override names its receiver, method, arity and the reason it exists; the
generator applies overrides only to known entries and fails on an unknown or malformed entry. The current overrides
cover the Ruby runtime-audit corrections: `Int#**` and `Float#**` can return `Rational`, `Complex` or `Float`,
`String#include?` expects a `String`, and `String#match?` and `String#start_with?` also accept a `Regexp`.

`./scripts/check_contracts_source.sh` (which runs the generator with `--check`) fails when `core.json` or
`provenance.json` no longer matches the source and overrides, and CI runs it before the conformance audit.

## Type language

The result type is a small language, not a general expression:

- Primitives: `Int`, `Float`, `String`, `Bool`, `Symbol`, `Nil`, plus the spellings `bool` and `nil`, and the ones an
  RBS or Sorbet document uses: `Integer` for `Int` and `Boolean` for `Bool`.
- Unions joined with `|`, for example `String | Nil`.
- A nilable suffix, so `String?` is `String | Nil`.
- Generics written with parentheses, for example `Array(Int)`.
- Tuples written as `Tuple(Int, String)`, split on commas at the top level only.
- Procedures written as `Proc(Param, ..., Ret)`: the last argument is the return type and the preceding ones are the
  parameter types. `Tartan.DeclTy` models procedures with contravariant parameters and a covariant return, reusing the
  kernel `Subtype.proc` rule, so a signature carrying a procedure is checked rather than reported as unsupported.
- `untyped` and `void` become `Top`: they promise nothing the body has to satisfy. `self` is kept as a marker and
  translation resolves it to the class that owns the method, so `self` in `Set#merge` means `Set`.
- Any other bare name becomes a nominal type with that name, so `UUID` is a nominal `UUID` and needs no declaration.

The grammar has no escaping and no nesting beyond parentheses, so a manifest cannot express anything the IR cannot hold.
`lean/Tartan/Decl.lean` gives this language a Lean model (`Tartan.DeclTy`) and a `Meaning` relation over kernel types,
with `meaning_sound` proving that an accepted type is below the declaration's translation (`Subtype t (toTy d)`) and
lemmas showing that union order and nested unions do not change the accepted set. That is what makes "the declaration
says `String`" a statement about subtyping rather than a string someone parsed. The text layer itself —
`TypeText.render` and `TypeParser.parse` — is not extracted from that model: the round trip is checked by examples in
`spec/tartan/contracts/converter_spec.cr` and sits in the trusted base described in [THREAT-MODEL.md](THREAT-MODEL.md).
See [ADR 0013](docs/adr/0013-declaration-type-language.md).

A misspelled primitive is the sharp edge: `Intt` parses as a nominal type named `Intt` rather than failing, so the entry
has to be read as written. `tartan ir` printing the type is how such a typo is caught, which is one reason the IR is
the artifact worth reading when a verdict surprises you.

## Trust levels

`axiom_tcb` marks a contract the trusted base asserts without proof, which is the current state of the table: it is
reviewed data, not a theorem. `hypothesis` marks a contract that must become a theorem premise, and `verified` marks one
backed by a certificate. Today every entry is `axiom_tcb`, and the manifest digest is what makes that assumption
explicit and auditable.

### Gem RBS signatures and trust

Signatures converted from a gem's RBS collection are external claims. Pass `--gem NAME --gem-version VERSION` to
`tartan declarations` (for example over an unpacked gem's `sig/` directory) to record the gem name, version, each raw
source file's SHA-256 and the canonical declarations digest in an `external` object:

```bash
tartan declarations --gem example --gem-version 1.2.3 sig/ --output example.json
```

When that document is loaded, TARTAN records every used signature as an `external_signature` assumption carrying the
gem name, version, source file, canonical digest and trust status. Reports print `Verdict: proven assuming external
signature.` and list the assumption with its provenance; JSON reports add `verdict_text` and the assumption fields. The
signature is never presented as an unconditional proof.

Trust is explicit. An external document is `assumed` by default. Passing `--trust-gem-rbs` to `tartan verify` marks it
`verified`, and a document whose gem, version and digest match an entry in `contracts/gem_rbs_allowlist.json` (or the
file named by `TARTAN_GEM_RBS_ALLOWLIST`) is also `verified`. A measured drift hunt over five pinned gems, with the
reproduction recipe and the fixed and remaining converter limitations, is in [RBS-DRIFT.md](RBS-DRIFT.md). `--strict` and `--deny-assumptions` list these assumptions
and exit 3 while any remain open.

`ruby scripts/check_gem_rbs.rb --declarations PATH -- COMMAND...` runs a Ruby command under TracePoint and compares the
actual argument and return classes of declared gem methods with their declared types. A violation prints the concrete
counterexample (`Integer is not String`) and exits 1; `--update-declarations` adds the failing symbols to the document's
`rejected` list. The loader skips rejected signatures and warns that inference is being used instead, so a wrong gem
signature falls back to the previous `Top`/hypothesis behavior without crashing. `--self-test` creates a deliberately
wrong gem signature, catches it with the harness, rejects it, and confirms the second run is clean. Unsupported RBS
constructs (overloads and intersections) stay diagnostics from the converter and are omitted rather than counted as
errors. A missing signature is likewise not an error.

## Determinism

`contracts_sha256` is the SHA-256 of the canonically rendered entries joined by newlines. Each entry renders as fixed
field order JSON, so two structurally identical manifests produce the same digest regardless of whitespace or key
order. Changing any contract changes the digest, which changes the certificate identity of every proof that used it.
