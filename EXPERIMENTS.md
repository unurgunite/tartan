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

## What is not proved

Tests and comparisons are evidence about the cases they cover; they are not proofs. The trust boundary in
[TRUST.md](TRUST.md) lists what the kernel does not check, and a result that rests on a test rather than a theorem is
described as tested, not as proved.
