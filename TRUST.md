# Trust and limits

TARTAN checks a theorem about its own canonical IR. It does not prove that a Ruby or Crystal program is correct, and
`proven` does not mean the source file has no bugs. This page states the boundary in one place so a result can be read
without guessing which part is checked by Lean and which part is assumed.

## What TARTAN proves

For a translated method, TARTAN emits a Lean theorem whose statement is `inferred_return_type <: return_type` under the
parameter types and the listed hypotheses. Lean's kernel checks that proof. A proven theorem uses no `sorry`, no
`admit` and no custom axiom; the allowed axioms are `propext`, `Classical.choice` and `Quot.sound`.

The verdicts mean:

- `proven`: every obligation holds with nothing assumed beyond the listed premises.
- `conditional`: the obligation holds under the listed hypotheses, such as `Tartan.CallTyping` for an unproved call.
- `refuted`: Lean rejected the obligation, and a primitive mismatch carries a witness value.
- `cutoff`: the method is outside the translated subset or needs a premise TARTAN does not model. A cutoff is a refusal,
  not a failed proof and not evidence that the code is wrong.

## What TARTAN trusts

The kernel checks that the proof matches the emitted statement. It does not check that the statement describes the
source file. The trusted base therefore includes:

- the frontend that parses Ruby or Crystal and the AST-to-IR translator;
- the Clang JSON AST frontend, the clamp recogniser and the `Tartan.CRuby` model used by `tartan c-verify`. The C
  path reads one translation unit as Clang expands it, without inlining or general interprocedural inference;
  same-file helper guards are summarised per parameter and applied by argument position. It loses facts at function
  boundaries, writes, unknown calls, switch fallthrough and loop writes; switch fallthrough and loop writes are
  reported as cutoffs rather than assumed. `goto` label joins intersect the facts of every incoming path, so facts
  common to all paths survive and the rest drop. The model's `rb_len_t` is a 64-bit signed integer by default; `tartan c-verify`
  infers the target width from the selected Clang (`Int64` on 64-bit targets, `Int32` on 32-bit targets) and
  `--platform lp64`/`llp64`/`ilp32` overrides it, matching `Tartan.CRuby.Length` (`clamp32_bound`);
- the canonical serializer, IR validator and proof-cache key;
- the Lean emitter, including the early-return normalizer and the IR bridge encoders;
- the declaration type parser and writer, and the bundled contract manifests under `contracts/`;
- the Lean toolchain, the core modules in `lean/Tartan/` and the Batteries revision pinned in `lake-manifest.json`.

A defect in any of these can weaken or misdescribe a theorem while Lean still accepts it. The declaration type language
has a Lean model with a soundness theorem, but the parser and renderer are not extracted from that model, so their
agreement with it is tested by examples rather than proved.

## What results do not claim

- A `proven` verdict is not a statement about runtime behaviour, termination, side effects or memory safety. `EvalM` is
  fuel-indexed, so a terminating evaluation is a derivation for some fuel, but no obligation asks for that derivation:
  a loop is typed with `nil` included (it may run zero times) and may diverge, and a recursive call is not followed. A
  path that raises ends in `Bot`: the verdict covers the returning path, and the report names the raise path as a
  `raise_path` assumption instead of hiding it behind bottom. A raise in the protected body of a `rescue` is caught
  by a handler whose filter names the raised class or an ancestor of it, and does not record the assumption; a known
  mismatched class, a class that cannot be read, or a raise in a handler body still does. The common built-in
  exception hierarchy is modelled (`ArgumentError` and `RuntimeError` descend from `StandardError`, and a bare Ruby
  `rescue` catches `StandardError` rather than `Exception`), and a class declared in the same file is matched through
  its declared superclass; superclasses declared in other files are not resolved. Later clauses of one rescue chain do
  not catch raises from earlier handlers.
- Truthy/falsy narrowing in the translator is a tested translation rule, not extracted from Lean. `lean/Tartan/TruthyNarrow.lean` proves only that a filtered union is a subtype of the original (`truthy_filter_subtype`); that a Ruby value taking the truthy branch cannot be `nil` rests on Ruby's two falsy values and the specs, not on a kernel proof. When one arm of an `if`/`unless`/`&&`/`||`/ternary terminates through `return` or `raise`, only the surviving arm reaches the code after it, so its narrowed locals are kept instead of being merged with the dead arm.
- Block parameter destructuring in the translator is a tested translation rule, not extracted from Lean. A tuple binds members by position, an inner `Array(T)` binds `T | nil` per parameter, and an element of unknown shape binds `Top` for every parameter of a multi-parameter block. The Ruby semantics behind it rest on the specs, not on a kernel proof.
- Instance-variable narrowing is the same kind of translation rule: the translator narrows `@x` from a guard test and drops the fact on a write, a self setter or a call that may mutate the receiver. A call without a receiver, or on `self`, keeps the narrowing only when the callee is defined in the same file and a same-file pass proves its body writes no instance variable or global, calls no setter, resolves every call to another such method, does not pass `self` out as an argument, and contains no construct the pass does not model; every other call is treated as mutating. That a mutation invalidates the fact is enforced by the translator and tested by specs, not by a kernel proof.
- Parameter types at the public boundary are assumed. In-file calls and literal or constructor shapes are inferred, but
  an external caller is not checked.
- Calls without a contract or a declaration become hypotheses rather than proved facts.
- Concurrency is not modelled. Threads, fibers, ractors, mutexes and queues are outside the IR, so a verdict says nothing
  about interleavings or data races. `lean/Tartan/Mutex.lean` is a standalone prototype of `Mutex#synchronize` with a
  lock invariant; it is not connected to the IR or to any method body, and no CLI command checks it.
- A `tartan law` verdict proves the law as stated over `Tartan.Ty`. A `proven` verdict rests on the `proof` script in the
  law file and the Lean kernel, not on proof search; a `refuted` verdict rests on Lean accepting the negated ensures
  clause at one assignment found by bounded sampling of a fixed type pool, so a cutoff never means the law holds. The
  witness module folds `normalize` in Crystal before emission so `decide` can reduce the closed terms, which relies on
  the evaluator's `normalize` matching `Tartan.Ty.normalize`.
- Declarations and contracts are validated for shape, size and consistency, not for whether they describe the program
  correctly. A wrong declaration can make a proof meaningless while still being accepted.
- A certificate bundle is a content-addressed record for reproducibility. It is not a signature and does not establish
  who produced it.
- `c-audit` and `zjit-audit` are triage tools over narrow models. A finding is a candidate to inspect, not a confirmed
  bug in CRuby or ZJIT.
- `tartan c-verify` and `tartan c-audit` find Ruby headers on their own only by asking the `ruby` on `PATH` for its
  header directories (or from a `compile_commands.json`); `c-verify --include-dir DIR` or `TARTAN_RUBY_HEADERS` pins
  the header directories explicitly, and the headers used are the ones installed on the machine, not a bundled copy.
  Verification results are not cached when the headers or the Lean toolchain are missing.
- A cached `c-verify` verdict is reused while the obligation text, Lean toolchain, core digest, emitter digest and
  header identity (directories, Ruby version, header content digest) are unchanged; the cache is keyed on the model
  inputs, not on the file path or line number.
- `tartan c-verify` proves an obligation about the `Tartan.CRuby` model, not about CRuby's C execution. The model
  covers tags, lengths, length clamps and `Buffer` bounds for `RARRAY_AREF`, `RARRAY_PTR` and `RSTRING_PTR` index
  checks; the emitted statement is only as faithful as the Clang JSON AST walk, the clamp and bounds recognisers and the
  model. The bounds obligation states `0 ≤ i < len` over `Int64` and assumes the length local came from `RARRAY_LEN` or
  `RSTRING_LEN`; it does not model a buffer that is resized between the check and the access, aliasing, string encoding,
  or pointer arithmetic beyond a single indexed or `+` offset. The C path sees one translation unit, relies on Clang for
  macro expansion, does not inline calls and drops facts it cannot order at switch fallthrough and loop writes,
  reporting those as cutoffs; `goto` label joins intersect incoming facts. `tartan c-audit` keeps array elements keyed
  by a constant or known local index distinct from the base variable and from each other, and falls back to the base
  variable with a cutoff reason for other index expressions. It also drops type facts on writes through pointers,
  array elements and struct fields and on calls with pointer or address arguments, and reports cutoffs for guard
  shapes its dataflow does not model. The clamp
  recogniser accepts equivalent reorderings and folded constants of the two shapes and reports other clamp-shaped
  statements whose condition names their variables as `unrecognised` cutoffs with a reason; it does not consult path
  conditions, so a witness may sit on an input the surrounding branches exclude.
- A `tartan signature-audit` finding is a witness, not proof of a bug. Lean rejected the obligation between the
  declared return type and the inferred body type, but the body type is inferred by the frontend, so a lost narrowing
  or an unmodelled construct can make a declaration look false when it holds at runtime. A candidate the static filter
  does not select, or one Lean accepts, says nothing either way. A method whose body reaches nil only through a call
  result is reported as a skipped cutoff with a reason, not as a finding.
- A cutoff is not counted as a proof in coverage or agreement numbers.
- The proved primitive contracts in `Tartan.CRuby.Primitives` (`Int#+`, `Int#<`, `String#size`) are theorems about the
  modelled CRuby values, not about Ruby or CRuby's C implementation. The rest of `contracts/ruby/core.json` remains
  trusted data (`axiom_tcb`), audited empirically on sample receivers only; see [CONTRACTS.md](CONTRACTS.md).
- `VALUE.fixnum` carries an unbounded `Int`. The 63-bit immediate range is an explicit invariant
  (`Primitives.WellFormed`), proved preserved by `Integer#+` and `String#size` (`int_add_wellFormed`,
  `string_size_wellFormed`), not a property of the type; a value obtained some other way is assumed well formed.

## Honest boundary

A result is only useful if a reader knows what it excludes. This section states the boundary with numbers for one
reproducible project and links to the findings that came out of it.

**What each verdict means in practice.** `refuted` is reserved for an obligation TARTAN can show false, and today that
means two different primitive types (`Tartan.Ty.stringTy` versus `Tartan.Ty.intTy`): no `Tartan.Subtype` rule relates
distinct primitives, so the mismatch is a counterexample. Any other failed Lean run stays a limit of the run, reported as
`cutoff` with a reason. `proven` means Lean accepted the theorem for the translated IR under the listed premises.
`cutoff` means the method is outside the translated subset or needs a premise TARTAN does not model. Absence of
refutation is not absence of bugs: a cutoff carries no information about the code's type correctness, and a proven
method says nothing about interprocedural behaviour, runtime effects or unmodelled constructs.

**One project, the numbers.** docscribe `d78421e` (version 1.7.1), 76 files under `lib/`, measured 2026-12-31; the
pin is recorded in `scripts/snapshot_pins.json`. `ruby scripts/check_snapshot_pins.rb --check` checks that this document
still names the pinned commit and version and that a local checkout has not moved; the counts and cutoffs below are
dated snapshots and are not re-measured in CI. `ruby scripts/check_snapshot_pins.rb --measure` re-runs the coverage
commands against the pinned local tree when it is present, compares the counts, ratios and cutoff breakdown with the
pinned summary, and skips with a message when the tree is absent:

```shell
./bin/tartan declarations -o /tmp/docscribe_decl.json ~/projects/docscribe/sig
./bin/tartan coverage --declarations /tmp/docscribe_decl.json ~/projects/docscribe/lib --format json
./bin/tartan coverage ~/projects/docscribe/lib --format json
```

| Run | Methods | Proven | Conditional | Refuted | Cutoff | Proven ratio |
|---|---:|---:|---:|---:|---:|---:|
| with converted `sig/` | 1,379 | 401 | 11 | 1 | 966 | 0.2908 |
| without declarations | 1,379 | 322 | 10 | 0 | 1,047 | 0.2335 |

Most of the project is cut off. With declarations the 966 cutoffs are 468 `cutoff.missing_contract`, 252
`cutoff.dynamic_dispatch`, 197 `cutoff.unsupported_syntax`, 41 `cutoff.search_limit_exceeded` and 8
`cutoff.declared_shape`. A `tartan coverage` run over the same tree prints that breakdown, and `tartan report` writes
the per-method verdicts, premises and reasons in one document.

**Why the boundary is where it is.** The Ruby frontend translates a subset of the language, so blocks, `super` without
arguments, `yield` and many `[]` calls are cut off rather than guessed. There is no interprocedural inference: a call
without a contract becomes a `Tartan.CallTyping` premise, and a premise that restates the method's own goal is a cutoff
rather than a conditional proof (`tartan.tautological_premises`). `--strict` reports any open premise as exit code 3.
A `refuted` verdict in `tartan callers` can come from the frontend's inferred argument type rather than from a wrong
declaration: the call-site check compares a declared signature with an inferred type, and an inference bug looks the
same as a signature bug until the witness is read.

**Where the tool did disagree with real code.** [RBS-DRIFT.md](RBS-DRIFT.md) records runtime disagreements between
converted gem RBS and the gems themselves (multi_xml, prism, rbs), and the five core contract overrides in
`contracts/ruby/overrides.json` (`Int#**`, `Float#**`, `String#include?`, `String#match?`, `String#start_with?`) came from
the same checks. The docscribe run above refutes `Docscribe::Infer::Returns#fallback_concrete_type` at
`lib/docscribe/infer/returns.rb:1583` with the witness `nil : Tartan.Ty.nilTy is not a Tartan.Ty.stringTy`; Steep reports
the same method only when `MethodBodyTypeMismatch` is raised from `:information` to `:error` ([STEEP.md](STEEP.md)).
[CRUBY-CLAMPS.md](CRUBY-CLAMPS.md) records the `Array#slice!` length clamp refuted at the pre-fix revision and proven at
the fixed one. These are examples of a witness and a re-checkable certificate, not a bug-finding rate: a grep can find
some of the same lines, and `no refutations` over a project with this cutoff share is weak evidence of correctness.

## Where the boundary is tested

Several checks keep the trusted base honest without making it verified:

- [FIDELITY.md](FIDELITY.md) checks source-to-IR structure and round-trips the pure fragment back to Ruby.
- [MUTATIONS.md](MUTATIONS.md) proves the verifier fails on known-bad input.
- [CRUBY-CORPUS.md](CRUBY-CORPUS.md) compares proven primitive types with what CRuby returns on a pinned corpus.
- [CRUBY-MODEL.md](CRUBY-MODEL.md) compares the `Tartan.CRuby` model with real CRuby values on a finite grid.
- [lean/SEMANTICS.md](lean/SEMANTICS.md) and [ADR 0012](docs/adr/0012-ir-evalm-soundness.md) describe the pure IR
  semantics and the bridge agreement theorem.
- [THREAT-MODEL.md](THREAT-MODEL.md) lists assets, limits and untrusted inputs.
- [TOOLCHAIN.md](TOOLCHAIN.md) records the pinned compilers and analysis tools.
- [EXPERIMENTS.md](EXPERIMENTS.md) states the protocol a widening change follows: the observation, the proposition,
  the equivalence argument, the axiom check and the smallest disagreeing example kept in the corpus.

## How to reduce what is assumed

Write parameter and return types explicitly, or supply a declarations document converted from authored RBS or Sorbet
signatures. Prefer authored signatures over signatures generated from comments, because a generated signature can encode
a guess and then feed it back as a premise. Review the contracts a proof relies on when a method crosses a boundary that
matters, and read `conditional` results as a list of what still needs evidence.
