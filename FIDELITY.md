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

## Agreement source check

`scripts/check_agrees_source.rb` ties each source-level agreement fixture to a real run. It translates every fixture
with the built binary, runs each method under CRuby (`ruby --disable-gems`) or Crystal (a generated driver compiled with
`crystal build`) on the inputs listed in the script, and compares the returned class and inspection string with the
pinned observation. The expected class is cross-checked against the method's return type in the theorem, every fixture
method must be proven and emit an `<method>_agrees` theorem, and the certificate is re-checked with `tartan cert
--check`. A `--self-test` run mutates the let-binding in `let_form.rb` and requires the harness to report the changed
result, so a green run cannot come from comparing only types or theorem names.

The check runs in the Coverage CI job, is offline and commits no captured runtime output. It is a finite grid over the
small synthetic fixtures, not a proof that the frontend translates every source method faithfully.

## Container element types

Ruby and Crystal array, hash and tuple literals and generic constructors such as `Array(Int32).new` and
`Hash(String, Int32).new` keep their element types in the IR instead of collapsing to `Array(Top)`. Tuples are
positional `Tuple(...)` types, Ruby and Crystal range literals carry their endpoint element type, and the runtime
observer samples the first K elements of observed Array/Hash values with explicit `observed_matches`, `narrower`,
`violated` and `unsampled` statuses; see [RUNTIME.md](RUNTIME.md).

## Crystal compiler type differential

`scripts/check_crystal_types.rb` treats the Crystal compiler as a second opinion on the types the frontend infers. For
every method in `corpus/crystal` and in the pinned `shards 0.19.0` shard (`--fetch` downloads both tarballs into
`~/.cache/tartan/crystal-corpus`), it asks `crystal tool context -c FILE:LINE:COL -f json` for the compiler's type of
each local, parameter and instance variable visible at a position, and compares that with the type TARTAN's IR node at
the same position. A generated driver calls every method so the compiler instantiates it; calls the compiler rejects
are dropped and the driver is rebuilt until it compiles.

Each compared position is classified as a match, a frontend gap (TARTAN says `top` while the compiler knows a
concrete type), a compiler surprise (both concrete but different, after normalizing primitive widths, unions, array and
hash generics and namespace prefixes) or a limit (the compiler's type narrows a TARTAN union, which is expected because
`tool context` is specialized to the call site). `scripts/crystal_types.json` pins the counts; `--check` fails when a
gap or surprise rises or the number of compared positions falls, and `--save` refreshes the baseline. The same script
runs in the Crystal corpus CI job.

The comparison sees only positions the compiler emits a context for: a method the driver never calls, an abstract
method, a position inside a file the driver cannot compile, or a type in a macro expansion does not appear. A gap is a
disagreement about one variable, not a theorem about the method's return type, and the check does not run Lean.

## CRuby C model fidelity

`tartan c-verify` proves obligations over the `Tartan.CRuby` model, not over the CRuby interpreter. The C frontend
reads a single translation unit through Clang's JSON AST: macros are expanded only by Clang, calls are not inlined,
and facts are dropped at function boundaries, writes, unknown calls, `goto` label joins, switch fallthrough and loop
writes, with the last three reported as cutoffs. Length clamps become `Int64` bound obligations over `Length.clamp`;
`RARRAY_AREF(ary, i)`, `RARRAY_PTR(ary)[i]`/`*(RARRAY_PTR(ary) + i)` and `RSTRING_PTR(str)[i]`/`*(RSTRING_PTR(str) + i)`
accesses guarded by a rejecting `i < 0 || len <= i` check on the local `len = RARRAY_LEN(ary)` or `len = RSTRING_LEN(str)`
become `0 ≤ i < len` obligations, and an unguarded access is refuted at the witness index 0 and length 0. The
recogniser is syntactic: it does not model array resizing, aliasing, string encoding or pointer arithmetic beyond a
single indexed or `+` offset. A clamp-shaped statement whose condition names the variables it stores or reads but
cannot be reduced to the two shapes is reported as an `unrecognised` cutoff with a reason, and stays silent otherwise. `scripts/check_cruby_model.rb` checks the model against real CRuby on
a finite grid: a C extension compiled against the running Ruby's headers observes `RB_TYPE_P`, `RARRAY_LEN` and
`RSTRING_LEN` on real `VALUE`s, the same inputs are evaluated through `Tartan.CRuby` with `lake env lean`, and the two
observation sets are compared. It runs in the CRuby corpus CI job on the pinned Ruby version and keeps its baseline in
`scripts/cruby_model.json`; the report is in [CRUBY-MODEL.md](CRUBY-MODEL.md).

## Limits

- The CRuby model fidelity check is a finite grid over 17 values and nine tags, not a proof about all CRuby values;
  it does not exercise the C AST walk, the clamp recogniser or the emitted proof script.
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
- The agreement source check pins a few inputs and expected values per fixture. It catches a changed result or a missing
  theorem for those cases, but it cannot prove that the source-to-IR translation is faithful for every input or method.

See [THREAT-MODEL.md](THREAT-MODEL.md) for the trust boundary and [README.md](README.md#what-a-proof-covers) for what a
proof covers.
