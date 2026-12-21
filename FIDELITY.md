# Source-to-IR fidelity

Every TARTAN verdict is a statement about the canonical IR. The frontend, the AST-to-IR translator, the canonical
serializer and the Lean emitter are trusted code, so a translation defect can weaken or misdescribe a theorem while
Lean still accepts it. The kernel checks the proof against the emitted statement, not the statement against the Ruby or
Crystal source.

`spec/support/fidelity_harness.cr` turns a translated file into a small outline of its methods, IR nodes, branch
predicates, call targets, types and cutoffs. `spec/tartan/fidelity_spec.cr` compares those outlines with expectations
written by hand from the source and runs on the checked-in `corpus/crystal` and `corpus/ruby` files as part of
`crystal spec` in CI.

## What the harness covers

- Branch narrowing: the predicate, test type, narrowed subject type and both arms of an `is_a?` or `nil?` branch.
- Calls, blocks and callees: the callee name, return type, argument structure and the block body lowered into the call.
- Exceptions, loops and multiple assignment: the `rescue` body and handler, the loop condition and body, and every
  assignment produced by a destructuring write.
- Cutoffs: the cutoff reason token and symbol for every method or file the frontend refuses.
- Mutations: removing a branch, widening a type or dropping a call from the source must make the harness report the
  missing outline line. The adversarial cases include a branch whose two arms return the same type, so dropping the
  branch still leaves a provable theorem but the harness notices the missing branch.

## Round-trip check

`scripts/check_round_trip.rb` prints the pure part of each translated method back to Ruby and runs both the source
method and the printed method under CRuby on a small input grid. The driver records stdout, the result's inspection
string and any uncaught exception class and message, so the comparison sees behaviour rather than only the result shape.
The printer covers literals, variables, assignments and sequences, boolean, `nil?` and `is_a?` branches, and returns.
It refuses any other node, so a method outside that fragment is never compared with an approximate Ruby form.

The check runs over `samples` and `corpus`, skips the JIT fixtures in `corpus/jit` because those files execute top-level
code and redefine methods, and runs in the Crystal CI job. A `--self-test` control prints a program that calls
`puts "side"` twice; the harness must report that difference, which proves it does not compare only values. The check
is offline, needs no captured machine output, and prints both observations for every divergence.

## Limits

- This is a testing strategy, not a verified translator. A full source-to-IR metatheory proof is out of scope.
- Expectations are hand-written from a small set of source cases and the checked-in corpus. A translator bug that
  affects a shape not covered by those cases can still pass.
- The outline records structure and types, not the full operational semantics of every expression. Calls are checked by
  callee name and argument shape, not by interpreting the callee body.
- The harness shares the IR type algebra and node classes with the translator, so a change to the IR model itself needs
  a matching review of the harness and its expectations.
- New language constructs and new adversarial cases still rely on human review to decide what the IR should contain.
- The corpus is deliberately small: seven Crystal files and three Ruby files. Adding a construct to the supported subset
  should add a case here at the same time.
- The round trip covers only the pure fragment. Calls, exceptions, loops, instance variables, globals and constants are
  outside the printer, and the JIT fixtures are skipped because the source file cannot be isolated from its top-level
  runtime mutations. A translation that changes a side-effecting operation cannot be caught by this check.

See [THREAT-MODEL.md](THREAT-MODEL.md) for the trust boundary and [README.md](README.md#what-a-proof-covers) for what a
proof covers.
