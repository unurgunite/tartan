# YJIT abstract types and guards

YJIT has no HIR. Its type assumptions live in `yjit/src/core.rs` (`Type`, `Type::diff`), guards emitted by
`yjit/src/codegen.rs` and block versions with invalidation. This document records the small slice modelled in
`lean/Tartan/YJIT.lean` and separates what is proved from what remains a runtime hypothesis. `tartan yjit-audit`
replays a real `--yjit-log` compile log against that model.

The live differential harness stays in `scripts/jit_diff_pilot.rb`:

```shell
ruby scripts/jit_diff_pilot.rb --ruby34 "$(command -v ruby)" --corpus-dir corpus/jit
ruby scripts/jit_diff_pilot.rb --ruby40 ~/.rbenv/versions/4.0.3/bin/ruby --corpus-dir corpus/jit
```

## Modelled subset

The Lean model in `Tartan.YJIT` keeps YJIT's vocabulary rather than translating it into HIR:

- `YType` covers `unknown`, `unknownImm`, `unknownHeap`, the Ruby tags (`qNil`, `qFalse`, `qTrue`), immediates
  (`fixnum`, `flonum`, `immSymbol`) and heap families (`tString`/`cString`, `tArray`/`cArray`, `tHash`/`cHash`).
- `YType.compatible expected current` mirrors the direction of YJIT's `Type::diff(expected, current)`: a class-exact
  type is compatible with its family type, an immediate or heap type is compatible with the corresponding unknown
  class, and anything is compatible with `unknown`.
- `lowTy` maps each YJIT type into `Tartan.LowTy`, and `RefinesType y t` means `Refines (lowTy y) t` using the existing
  refinement relation from ADR 0004.
- `guard expected current` returns either the narrowed type or a side exit.
- `State` carries a monotone block-version epoch and a list of installed `Entry` versions, one per compiled type
  context (`Entry.ctx`, the encoded `Block::ctx` in `yjit/src/core.rs`); `Step` covers a compatible guard narrowing
  the version of one context, an incompatible guard side exit, invalidation (clears the list and advances the epoch)
  and a fresh install for a new context (fits in the four-version limit `limit_block_versions` applies to non-inline
  contexts).

## What is proved

`guard_preserves` proves that a compatible guard never loses the source contract: if the previous YJIT type refined
`t`, the narrowed type still refines `t`. `step_preserves` lifts that to the block lifecycle: a guard keeps the
invariant for every installed context version, a side exit leaves the version list untouched, invalidation clears it
and advances the epoch, and a recompiled block installs a new context version only when it refines its contract and
fits the per-block version limit. The invariant also states that two versions of one block never share a context, so
lookup by context is unambiguous. `invalidate_version` records that invalidation strictly advances the block
version.

`lean/Tartan/Tests/YjitFixtures.lean` names one theorem `fixture_<stem>` per program in `corpus/jit/`, covering the
Fixnum guards (`nil_after_warm_arithmetic`, `fixnum_overflow_guard`), family and exact heap guards
(`case_class_transition`, `hash_shape_migration`, `freeze_guard_bypass`), side exits (`constant_string_then_int`,
`ivar_narrowing_side_effect`, `ivar_shape_pollution`) and invalidation (`constant_ic_redefinition`,
`ic_invalidation_prepend`, `super_redefinition_after_warm`). The proofs use no `sorry` and no custom axioms.

## Running the real fixtures

`scripts/yjit_fixtures.rb` executes every `corpus/jit/*.rb` program under YARV and YJIT with
`--yjit-call-threshold=2`, parses the wrapped result and `RubyVM::YJIT.runtime_stats` (`compiled_iseq_count`,
`invalidation_count` and the invalidation buckets), and checks the wiring first:

```shell
ruby scripts/yjit_fixtures.rb --ruby "$(command -v ruby)" --corpus-dir corpus/jit --fail-on-diff
ruby scripts/yjit_fixtures.rb --models-only
```

The run fails if a fixture has no `MODELS` entry, if a model case has no fixture, if a fixture has no matching
`fixture_<stem>` theorem, if YJIT leaves the fixture uncompiled, or if the YARV and YJIT fingerprints differ. A
fingerprint difference is reported as a candidate with the command to reproduce it; the JSON form (`--json`) carries
the per-fixture compile and invalidation counters.

On Ruby 4.0.3 the checked-in corpus ran 17 fixtures with 0 candidates: every fixture compiled (7 to 10 iseqs), and the
invalidation fixtures reported `method_lookup` or `constant`/`constant_ic` invalidations while the guard-only fixtures
reported none. Ruby 3.4.13 also ran 17 fixtures with 0 candidates, with different invalidation counters, so the runner
does not pin exact counts across Ruby versions.

## Replaying the compile log

`ruby --yjit --yjit-call-threshold=2 --yjit-log=FILE script.rb` writes one line per compiled basic block:

```text
1798471801.809599: grow@corpus/jit/bignum_ivar_in_loop.rb:8 (index: 0)
1798471801.810028: add@sample.rb:1 (index: 12, chain_depth: 1)
```

`index` is YJIT's bytecode offset of the basic block start inside the iseq, not a block version. The log records
compiles only: Ruby 4.0's YJIT does not write invalidation or side-exit events under `--yjit-log`, so the parser also
accepts two synthetic line kinds for logs that record those events:

```text
invalidate grow@corpus/jit/bignum_ivar_in_loop.rb:8 (index: 0)
side_exit grow@corpus/jit/bignum_ivar_in_loop.rb:8 (index: 0) count: 3
```

`tartan yjit-audit LOG [--format text|json]` keys every event by `name@file:line (index)`. The log does not record
the type context, so each compile of a block id without a modelled invalidation installs one context version in order
(matching YJIT's `find_block_version`, which compiles a new version for a context it has not seen); an `invalidate`
clears the installed versions and advances the epoch, and a block compiled past the four-version limit
(`--yjit-max-versions`) becomes a `block_version` candidate. Compiles with `chain_depth > 0` are exempt from the limit
because `limit_block_versions` returns the context unchanged for them. A `side_exit` sample becomes a `side_exit`
candidate because the model has no guard at that point to consume the sample. Any other non-empty line is counted in
`unparsed`. Exit codes are `0` with no candidates, `1` with a candidate and `2` for a parse or option error.

`scripts/yjit_fixtures.rb` collects one compile log per `corpus/jit` fixture, calls `./bin/tartan yjit-audit --format json`
on it, and adds `functions`, `blocks`, `candidates` and `unparsed` to the text and JSON report:

```shell
ruby scripts/yjit_fixtures.rb --ruby "$(command -v ruby)" --bin ./bin/tartan --corpus-dir corpus/jit
ruby scripts/yjit_fixtures.rb --ruby "$(command -v ruby)" --bin ./bin/tartan --corpus-dir corpus/jit --fail-on-candidate
```

The audit step is skipped with a note when the binary is absent, so the job that does not build Crystal still runs the
YARV/YJIT fingerprint comparison. On Ruby 4.0.10 the run reports 17 fixtures, 65 functions, 167 blocks, 48 candidates
and 0 unparsed lines: no `block_version` candidates, and one `side_exit` candidate from `fixnum_overflow_guard`, the
only fixture whose decoded exit dump carries samples. Every block in the 17 logs compiled at most four times without
a modelled invalidation, which is the per-block version limit YJIT applies before reusing one generic context, so the
context-version model accounts for the repeats that previously came out as 47 `block_version` candidates. A block
compiled past the limit without an `invalidate` line is still reported with a repro such as `ruby --disable-gems --yjit
--yjit-call-threshold=2 --yjit-log=/tmp/yjit.log corpus/jit/bignum_ivar_in_loop.rb`.

### Decoding `yjit_exit_locations.dump`

`--yjit-trace-exits` writes a Marshal dump of `RubyVM::YJIT.exit_locations`: a Hash with `:raw`, `:lines`, `:frames`,
`:samples`, `:missed_samples` and `:gc_samples`. Each `:raw` sample is `[stack_length, frame ids..., instruction, count]`
where the last id is a YARV opcode pseudo-frame (`file: "nonexistent.def"`, `samples > 0` on the exit instruction, for
example `opt_plus`) and the preceding ids are Ruby frames with `name`, `file`, `line`, `total_samples`, `edges` and a
`lines` histogram. The fixture runner runs each fixture once with `--yjit-log`, `--yjit-trace-exits` and
`--yjit-stats=quiet` in a temporary directory, then decodes the dump, takes the innermost Ruby frame (`frame ids[-2]`),
reads its executing line from `lines` (falling back to the method's first line), strips the working-directory prefix,
sums counts per location and appends one `side_exit NAME@FILE:LINE count: N` line per location to the compile log
before auditing. A small `at_exit` hook copies the compile log before Ruby runs the at-exit stats/dump hook, whose own
helper methods (`<internal:yjit>`, `Integer#times`) would otherwise land in the log; `--yjit-stats=quiet` only silences
the printed stats, not the hook.

```shell
ruby scripts/yjit_fixtures.rb --decode-exit-dump yjit_exit_locations.dump
ruby scripts/yjit_fixtures.rb --self-test
```

`--decode-exit-dump PATH` prints the synthetic `side_exit` lines for a dump, and `--self-test` writes a synthetic dump
to a temporary file and checks decoding, count merging and an empty dump. On Ruby 4.0.10 only
`fixnum_overflow_guard.rb` produces samples: 2 exits on `Object#add_step@corpus/jit/fixnum_overflow_guard.rb:3`
(opcode `opt_plus`, Fixnum overflow), which becomes one `side_exit` candidate. The other 16 fixtures produce no samples:
their guards either chain to a new block version or raise from the interpreter without recording an exit stack.

### Invalidation events

`--yjit-log` records compiles only and has no invalidation lines. `RubyVM::YJIT.runtime_stats` (and the `--yjit-stats`
output) exposes aggregate counters — `invalidation_count` plus `invalidate_method_lookup`, `invalidate_bop_redefined`,
`invalidate_constant_state_bump`, `invalidate_constant_ic_fill`, `invalidate_no_singleton_class`,
`invalidate_ep_escape`, `invalidate_everything` — with no block or iseq identity. The fixture runner reports those
counts in its `inv` column and JSON (`invalidations`, `method_lookup`, `constant`, `constant_ic`), but per-block
`invalidate` lines in a log remain synthetic and are covered by the specs. The compile log also has no context id, so
the audit infers one fresh context per compile in order; the engine's own `max_versions` fallback does not print
anything, so a compile past the limit is the signal that the modelled epoch missed an invalidation.

## What remains a runtime hypothesis

Proving the Lean step does not prove YJIT correct. The following stay outside the model:

- the actual runtime type of a `VALUE` and whether a guard's machine-code test matches `Type::diff`;
- machine code, register allocation and stack maps;
- side-exit reconstruction: the fixture runner decodes the `--yjit-trace-exits` dump into frame-level `side_exit`
  samples, but not into which guard or type assumption failed;
- object shape transitions, inline caches and polymorphic call sites;
- the actual type context of a logged block version: the Lean `State` models the list of context-keyed versions and
  the four-version limit, but `--yjit-log` prints no context id, so `yjit-audit` installs one inferred context per
  compile in order and the real context `find_block_version` matched is not checked;
- which events invalidate a block version and whether every affected block is reached; `--yjit-log` records neither
  invalidation nor side exits, and `runtime_stats` gives only aggregate invalidation counts without block identity, so
  per-block invalidation lines stay synthetic while side-exit samples come from the decoded dump;
- the differential fixtures themselves, which observe YARV, YJIT and ZJIT behaviour rather than the Lean model.

A mismatch reported by the differential harness is a candidate with a Ruby repro to triage, not a Lean theorem about
YJIT. Extending the model means adding the missing guard, transition or invalidation rule first and then replaying the
fixture against it.
