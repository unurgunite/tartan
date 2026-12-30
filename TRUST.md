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
  path reads one translation unit as Clang expands it, without inlining or interprocedural facts, and loses facts at
  function boundaries, writes, unknown calls, `goto` label joins, switch fallthrough and loop writes; the last three
  are reported as cutoffs rather than assumed;
- the canonical serializer, IR validator and proof-cache key;
- the Lean emitter, including the early-return normalizer and the IR bridge encoders;
- the declaration type parser and writer, and the bundled contract manifests under `contracts/`;
- the Lean toolchain, the core modules in `lean/Tartan/` and the Batteries revision pinned in `lake-manifest.json`.

A defect in any of these can weaken or misdescribe a theorem while Lean still accepts it. The declaration type language
has a Lean model with a soundness theorem, but the parser and renderer are not extracted from that model, so their
agreement with it is tested by examples rather than proved.

## What results do not claim

- A `proven` verdict is not a statement about runtime behaviour, termination, side effects or memory safety.
- Truthy/falsy narrowing in the translator is a tested translation rule, not extracted from Lean. `lean/Tartan/TruthyNarrow.lean` proves only that a filtered union is a subtype of the original (`truthy_filter_subtype`); that a Ruby value taking the truthy branch cannot be `nil` rests on Ruby's two falsy values and the specs, not on a kernel proof.
- Parameter types at the public boundary are assumed. In-file calls and literal or constructor shapes are inferred, but
  an external caller is not checked.
- Calls without a contract or a declaration become hypotheses rather than proved facts.
- Declarations and contracts are validated for shape, size and consistency, not for whether they describe the program
  correctly. A wrong declaration can make a proof meaningless while still being accepted.
- A certificate bundle is a content-addressed record for reproducibility. It is not a signature and does not establish
  who produced it.
- `c-audit` and `zjit-audit` are triage tools over narrow models. A finding is a candidate to inspect, not a confirmed
  bug in CRuby or ZJIT.
- `tartan c-verify` proves an obligation about the `Tartan.CRuby` model, not about CRuby's C execution. The model
  covers tags, lengths and length clamps; the emitted statement is only as faithful as the Clang JSON AST walk, the
  clamp recogniser and the model. The C path sees one translation unit, relies on Clang for macro expansion, does not
  inline calls and drops facts it cannot order at `goto` labels, switch fallthrough and loop writes, reporting those as
  cutoffs.
- A cutoff is not counted as a proof in coverage or agreement numbers.
- The proved primitive contracts in `Tartan.CRuby.Primitives` (`Int#+`, `Int#<`, `String#size`) are theorems about the
  modelled CRuby values, not about Ruby or CRuby's C implementation. The rest of `contracts/ruby/core.json` remains
  trusted data (`axiom_tcb`), audited empirically on sample receivers only; see [CONTRACTS.md](CONTRACTS.md).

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
