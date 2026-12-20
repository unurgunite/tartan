# Soundness corpus

The corpus is a set of real Crystal and Ruby files whose expected verification outcome is declared in the file itself.
It answers one question for every file: did the pipeline prove the contract, refuse it, or cut the method off? A file
that violates its contract must never be reported as proven.

## Running it

```shell
./bin/tartan corpus
./bin/tartan corpus corpus/ruby
```

The directory argument defaults to `corpus/crystal`, and the runner picks the frontend from the file extension. The
command exits `0` when every file matches its declaration and `1` when one does not. A missing Lean toolchain is an
error (`2`), not a mismatch, because nothing was checked.

## Declaring an expectation

The first line of a corpus file names the expected verdict:

```crystal
# expect: proven
def refl : Int32
  1 + 2
end
```

| Expectation | Meaning                                                                              |
|-------------|--------------------------------------------------------------------------------------|
| `proven`    | Every method must be translated, emitted and accepted by Lean.                       |
| `unproven`  | No method may be proven. A Lean refutation and an emitter refusal both satisfy this. |
| `cutoff`    | The frontend cannot translate the method, so one or more cutoffs appear.             |

The observed verdict is one of `proven`, `refuted` (the obligation is false), `refused` (the run could not finish it),
`cutoff` (the frontend recorded a cutoff) or `error` (toolchain or execution failure). `unproven` accepts `refuted` and
`refused`, because both mean the obligation is not proven.

## Refuted and refused

When the body yields `Int` and the signature promises `String`, the two types are different primitives, and no
`Tartan.Subtype` rule relates them, so the obligation is false. TARTAN reports `refuted` and `tartan cert` stores the
counterexample.

A pair that is not known to be false stays a refusal. The emitter reports `tartan.unsupported_subtyping` when it has no
proof rule, and a module Lean rejects even though the obligation is not refutable is reported as
`tartan.search_limit_exceeded`: the proof rule, a premise or the toolchain fell short. An incomplete proof search is not
evidence that the contract is violated, so both are execution limits rather than refutations, and the corpus records
them as `refused`. TARTAN never emits a theorem it cannot justify, so the failure mode for an unproven contract is a
refusal or a counterexample, never a false proof.

## Current corpus

| File                 | Expectation | Why                                                                                |
|----------------------|-------------|------------------------------------------------------------------------------------|
| `proven_refl.cr`     | `proven`    | The body type equals the declared type, discharged by reflexivity.                 |
| `proven_widen.cr`    | `proven`    | The body type is one member of the declared union, discharged by union membership. |
| `proven_nil.cr`      | `proven`    | A `nil?` branch narrows the local, and both arms agree with the declared type.     |
| `unproven_return.cr` | `unproven`  | The body yields an integer where the contract promises a string.                   |
| `unproven_narrow.cr` | `unproven`  | The declared type is narrower than the inferred one.                               |
| `cutoff_block.cr`    | `cutoff`    | A block has no IR shape yet.                                                       |
| `cutoff_untyped.cr`  | `cutoff`    | A parameter without a declared type is a missing contract.                         |

`corpus/ruby` holds the Ruby cases the Ruby frontend must keep:

| File                    | Expected | Why                                                                              |
|-------------------------|----------|----------------------------------------------------------------------------------|
| `proven_refl.rb`        | `proven` | A Ruby method whose body type is the goal, reached from a class.                 |
| `proven_block.rb`       | `proven` | A block parameter is bound from the receiver's element type, so the body proves. |
| `proven_multi_write.rb` | `proven` | A multiple assignment binds each name to a part of one value.                    |

## In CI

The `Crystal corpus` job installs Lean, builds the library and the binary, then runs
`./bin/tartan corpus corpus/crystal` and `./bin/tartan corpus corpus/ruby`. The Crystal job runs the same corpus through
`crystal spec`, which skips the Lean stages when `lake` is not on `PATH`.

Adding a corpus file needs no code change: drop the file in `corpus/crystal` or `corpus/ruby` with an `# expect:` line.
Changing the frontend, the emitter or the contract set must keep the corpus green.
