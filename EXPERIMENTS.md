# Experiment protocol

A change that widens what TARTAN reads, translates or proves is an experiment about the real runtime. This page records
the protocol every such change follows so a reviewer can tell a checked result from a plausible one. The rule is
simple: state what you observed before you write code, and leave behind the evidence that would have caught you being
wrong.

## What counts as a finished fragment

A fragment is finished when all of the following exist in the repository:

- a written specification of the construct, its inputs and its result type;
- an audited proof or decision connecting the executable rule to that specification;
- a passing example that the fragment accepts;
- a failing or unsupported example that it refuses, with the reason named.

A fragment without a refusal example is not finished, because a checker that accepts everything has not been shown to
reject anything.

## The per-change protocol

Before changing a frontend, converter, contract or Lean model, write down the following, in the pull request or in a
note beside the change:

1. **Observation.** What the current tree does, with the exact command and the observed output. State the excluded
   inputs, so the observation is not read as broader than it is.
2. **Proposition.** What the change claims: for a translator rule, that a source construct maps to a given IR shape;
   for a contract, that the runtime returns the declared class; for a Lean rule, that the model preserves a stated
   relation.
3. **Equivalence.** Why the executable decision agrees with the proposition. For a proof rule this is the Lean theorem;
   for a text-level rule such as a parser, the agreement is tested by examples and the gap is stated in
   [TRUST.md](TRUST.md) rather than implied to be proved.
4. **Theorem dependency check.** For a Lean change, the axioms of every headline theorem stay within `propext`,
   `Classical.choice` and `Quot.sound`. `./scripts/check_claims.sh` and `./scripts/check_lean_tests.sh` enforce the
   audited list and fail on a new `sorry`, `admit` or custom `axiom`.
5. **Adapter tests.** For a JSON, declaration or contract change, a spec pins the parsed shape, so a malformed or
   reworded document fails loudly instead of silently widening to `Top`.
6. **Comparison with the real checker or runtime.** Where a real runtime exists, compare against it over a small input
   grid and keep the smallest disagreeing example. An exception, a missing optional gem or an unsupported type is
   counted as unsupported, never as agreement.

## Keeping the smallest disagreement

When a comparison finds a mismatch, keep the smallest input that reproduces it and record the expected real answer
beside the actual model answer. The fixture is named after the behaviour, never after a ticket or a tracker entry, and
it stays in the corpus so the gate runs it on every change. A mismatch is fixed by correcting the model or the
contract, not by widening the expectation until the two agree.

## Worked examples

Several recent changes show the protocol applied end to end.

### Declared type checking (`Tartan.Decl`)

1. **Observation.** `./bin/tartan declarations` on an RBS file containing `Array[String]` returns
   `Array(String)`, and a method body returning `Integer` under a `String` declaration is rejected.
2. **Proposition.** The executable checker `Tartan.Decl.check` accepts a declaration/type pair exactly when the
   `Meaning` relation holds for the supported fragment.
3. **Equivalence.** `check_none_iff` proves `check d t = none` iff `Meaning d t`, and `check_some_not_meaning`
   proves every rejection reason names a real failure. The Crystal mirror `Contracts::DeclCheck` is tested against
   the same accepted and rejected shapes, not proved equal.
4. **Theorem dependency check.** `check_none_iff` and `check_some_not_meaning` are audited in `Claims.lean` and
   use only `propext`, `Classical.choice` and `Quot.sound`.
5. **Adapter tests.** `spec/tartan/contracts/decl_check_spec.cr` pins accepted unions, nominal/tuple arity,
   primitive mismatches and declarations loaded from JSON.
6. **Comparison.** The declaration-rejection diagnostic carries the same reason text as the checker, so the CLI
   and the Lean model report the same witness.

### Container element types and runtime observation

1. **Observation.** A Crystal tuple literal `{1, "a"}` translated to `Nominal("Tuple", [Int32 | String])` instead of
   a positional tuple, and Ruby `1..5` had no element type. Runtime sampling only checked top-level classes.
2. **Proposition.** Array/tuple/hash/range literals and constructors infer element types statically, and sampling the
   first K elements at depth D compares observed elements against those declared element types.
3. **Equivalence.** Static inference is tested by frontend specs; runtime sampling is tested against real Ruby
   executions because the runtime is outside the kernel. The gap is stated in [TRUST.md](TRUST.md).
4. **Theorem dependency check.** No Lean change, so no new audited theorem is required.
5. **Adapter tests.** `spec/tartan/runtime_spec.cr` covers `observed_matches`, `narrower`, `violated` with an element
   counterexample, first-K sampling, empty `unsampled` and custom `unsupported` containers.
6. **Comparison.** The runtime observer reports the offending element (`element 0: Integer is not Tartan.Ty.stringTy`)
   instead of only the container class, and `--samples 1` on `["a", 1]` accepts the sampled prefix.

### Bare returns and exception exits

1. **Observation.** `tartan runtime` on docscribe-tartan reported six `NilClass` return violations for methods with
   `return if condition` early exits; `def early(x); return if x; 1; end` inferred `Int` instead of `Int | Nil`. After
   that fix two violations remained on methods that raised on their error path, because Ruby fires `:return` with
   `nil` when an exception unwinds a frame.
2. **Proposition.** A bare `return` contributes `nil` to the method's inferred return type, and an exception exit is
   not a return observation.
3. **Equivalence.** The inferred return type is the union of the body type and every `return` value type, so every
   path that exits normally is covered; the collector drops `:return` events while a raised exception is unwinding.
4. **Theorem dependency check.** No Lean change, so no new audited theorem is required.
5. **Adapter tests.** `ruby_spec` and `crystal_spec` pin `Int | Nil` for `return if x; 1` and unions for explicit
   early returns; `runtime_spec` pins the early-return observation and that a raising method records no return class.
6. **Comparison.** The docscribe-tartan runtime report now has 0 violations (204 methods, 170 observed, exit 0), and the
   new specs fail on the previous translator and collector.

### Truthy and falsy narrowing in branches

1. **Observation.** For `def check(value); if value; value; else; value; end; end` with `value` declared
   `String | nil`, the fetched branch for the then side had the type `String | nil` instead of `String`: the
   translator lowered every non-`is_a?`/`nil?` condition through `translate_truthy_if`, which refined nothing. The
   same applied to `unless`, to `&&` and `||`, which lower to the same `IfNode`, and to `x ||= v`/`x &&= v`, whose
   `IR::Phi` took the whole old type. Excluded inputs: `Top` and method-call conditions, whose value is not a local
   the branch can say anything about.
2. **Proposition.** In a truthy test on a local, the branch that runs when the test holds cannot see `nil`, and the
   other branch sees only the falsy members (`nil`, and `Bool` because the IR has no type for `true` alone).
   `x ||= v` keeps the truthy side of the old value before the phi, and `x &&= v` keeps the falsy side.
3. **Equivalence.** Ruby has exactly two falsy values, `nil` and `false`, so removing `NilTy` from the then branch
   and keeping only `NilTy`/`BoolTy` in the else branch is sound for every runtime value; a type that has no
   falsy member leaves the branch unchanged rather than claiming `Bot`. This is a tested translation rule, not a
   Lean theorem, and the gap is stated in [TRUST.md](TRUST.md).
4. **Theorem dependency check.** `lean/Tartan/TruthyNarrow.lean` mirrors the filter in the type algebra and proves
   `truthy_filter_subtype`: `truthyFilter t <: t`, so dropping members is a sound narrowing. It is listed in
   `lean/Tartan/Tests/Claims.lean` and accepted by `#audit_axioms` (`[propext, Quot.sound]`). The other direction —
   which runtime values reach the branch — is not a Lean statement.
5. **Adapter tests.** `ruby_spec` pins `String`/`Nil` for the two sides, `Bool` kept on both sides, the `unless`
   orientation, a condition that does not name a local, and `||=`/`&&=`; `crystal_spec` pins the truthy side for
   `String?`. The positive specs fail on the previous translator.
6. **Comparison.** A small Ruby run gives the same split: `nil` and `false` take the falsy branch, `""` and `0`
   take the truthy branch, so the truthy type keeps `String` and `Int` while the falsy side holds only `Nil | Bool`.

### Concurrency: a mutex prototype and a corpus estimate

1. **Observation.** TARTAN's IR has no model of Ruby concurrency: no threads, fibers, ractors, mutexes or queues. In the
   pinned 65-gem corpus (`scripts/ruby_gem_corpus.txt`, 5,366 `.rb` files, 4,763 under `lib/`) 229 files mention one of
   `Thread`, `Mutex`, `Monitor`, `Fiber`, `Ractor`, `Queue` or `ConditionVariable` (202 under `lib/`), and 36 of the 65
   gems touch at least one of them (35 under `lib/`). By construct, files mentioning: `Thread` 108, `Mutex` 74, `Ractor`
   45, `Monitor` 23, `Queue` 20, `Fiber` 16, `ConditionVariable` 4; `.synchronize` appears in 103 files.
2. **Proposition.** A mutex is a shared cell plus a lock whose state and owner agree (`Invariant`); an acquire either
   fails or sets the lock to held with one owner, a release only succeeds for that owner, and a `synchronize` block
   (acquire, body, release) preserves the invariant, rejects a second acquire while held and increments the shared
   counter exactly once.
3. **Equivalence.** This is a model of one primitive, not of Ruby's scheduler: no fairness, no re-entrancy, no blocked
   waiters, and no interleaving of two threads beyond calling `acquire` on the state left by the first. The corpus
   numbers are lexical mentions, not counts of verified concurrency use, and include tests and documentation strings.
4. **Theorem dependency check.** `lean/Tartan/Mutex.lean` proves `acquire_preserves_invariant`,
   `acquire_rejects_second_owner`, `synchronize_preserves_invariant` and `synchronize_increments`. They are listed in
   `lean/Tartan/Tests/Claims.lean` and accepted by `#audit_axioms` (`[propext]`).
5. **Adapter tests.** No adapter exists: the model is not connected to the IR and no Crystal code reads `Thread`,
   `Mutex` or `Fiber`, so the specs do not exercise it.
6. **Comparison.** The decision is **not to integrate concurrency into the IR for v0.5.0**. Most mentions are
   incidental (`Thread.current`, `Mutex` wrappers in metrics and caches), the translator has no representation of
   concurrent effects or interleavings, and a proof over a single critical section would not connect to any method
   body. The prototype stays as a standalone Lean model; if interleaving is taken up later it needs its own design
   (effects in `EvalM`, a scheduler model and a coupling to IR calls), not an extension of the current port.

## What is not proved

Tests and comparisons are evidence about the cases they cover; they are not proofs. The trust boundary in
[TRUST.md](TRUST.md) lists what the kernel does not check, and a result that rests on a test rather than a theorem is
described as tested, not as proved.
