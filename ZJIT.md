# ZJIT HIR audit

`tartan zjit-audit` reads the text dump printed by Ruby's ZJIT with `--zjit-dump-hir` and checks the declared HIR types
against a narrow set of transfer rules. It is a triage tool: a reported mismatch is a bug candidate with a repro, not a
proof that ZJIT is wrong.

## Producing a dump

No captured dump is checked in: the specs build a small synthetic dump in memory. A real dump comes from your own script
and Ruby:

```shell
ruby --disable-gems --zjit-call-threshold=5 --zjit-dump-hir your_script.rb > dump.hir
```

The dump contains `Optimized HIR:` sections with function headers `fn name@file:line:`, basic blocks `bbN(params):`,
typed SSA instructions such as `v3:Fixnum = GuardType v1, Fixnum`, branches `IfFalse v5, bb1()`, `CCall`, `PatchPoint`,
`SideExit` and `Return` lines. The parser keeps the function source location, blocks, parameters, instruction ids,
declared types, opcodes and top-level operands.

## Running the audit

```shell
./bin/tartan zjit-audit dump.hir
./bin/tartan zjit-audit --format json dump.hir
```

Exit codes are `0` when no candidate is found, `1` when a candidate is found, and `2` for a parse or option error. Text
output prints `file:source_line: function: message (dump line N)` followed by a `repro:` line. JSON output includes the
parsed function summary and each candidate.

## CI check

`scripts/zjit_fixtures.rb` generates a HIR dump for every `corpus/jit` program with the Ruby on the machine and
`--disable-gems`, runs `tartan zjit-audit --format json` over each dump, and requires the audit to parse at least one
function. Dumps live in a temporary directory and are deleted afterwards, so no captured compiler output enters the
repository. The CI job installs Ruby 4.0 and skips the runtime check when that build has no ZJIT; a leg where ZJIT is
present reports the number of functions, candidates and failures. Candidates are printed but do not fail the job,
because a candidate is a triage lead rather than a proof; `--fail-on-candidate` exists for a triage run that wants a
non-zero exit.

## Modelled subset and Lean theorem

The Lean model lives in `lean/Tartan/ZJIT.lean` and is documented
in [ADR 0010](docs/adr/0010-zjit-hir-type-soundness.md). It models the atomic type bits `Fixnum`, `Flonum`,
`StringExact`, `TrueClass`, `FalseClass`, `CBool`, `CInt64`, `NilClass`, `heapExact` and `heapObject`, with union and
intersection types and the instructions `guardType`, `fixnumAdd`, `fixnumGt`, `test` and `ret`. `step_sound` and
`program_sound` prove that a well-typed straight-line program either side-exits or preserves the register-type
invariant. The model has no `sorry` and no custom axioms.

The audit uses the same transfer expectations for the covered instructions: guards refine to their guard type, Fixnum
arithmetic requires Fixnum operands and yields Fixnum, Fixnum comparisons yield `BoolExact`, `StringConcat` requires
`String` operands (a `StringExact` value is covered by `String`), `StringCopy`/`StringAppend`/`StringAppendCodepoint`
require `StringExact`, `StringGetbyte` requires `StringExact`, and `Test` yields `CBool`. Instructions outside the covered subset are parsed and reported in the
function summary but do not produce type-rule candidates.

## Bug candidate report

The spec's synthetic dump produces **zero candidates**. It covers `add` (`GuardType Fixnum` + `FixnumAdd`) and `clamp`
(`GuardType Fixnum` + `FixnumGt` + branch), which is the shape a well-typed straight-line ZJIT dump takes.

The candidate path is exercised by an intentionally inconsistent dump in `spec/tartan/frontends/zjit_spec.cr`:

```text
Optimized HIR:
fn bad@sample.rb:1:
bb0():
  EntryPoint interpreter
  v1:BasicObject = GetLocal :x, l0, SP@4
  v2:BasicObject = GetLocal :y, l0, SP@4
  v3:Fixnum = FixnumAdd v1, v2
  Return v3
```

`tartan zjit-audit` reports two candidates (`operand v1 ... expected Fixnum` and `operand v2 ... expected Fixnum`) with
`repro: ruby --zjit --zjit-call-threshold=5 --zjit-dump-hir sample.rb` and exits `1`.

When a real dump produces a candidate:

1. Keep the dump and the Ruby source that produced it.
2. Re-run the ruby command from the candidate's `repro:` line and confirm the
   mismatch is present in the optimized HIR, not in a hand-edited fixture.
3. Reduce the Ruby source until the mismatch disappears or the minimal
   reproducer remains, and record the Ruby commit and platform.

The slice intentionally leaves control-flow merges, block-call edges, object shapes, patch-point invalidation, side-exit
snapshots and code generation outside the model; a candidate touching those areas is a prompt to extend the model before
calling it a bug.

## ZJIT pilot on real test suites (v0.4.0)

Targets on Ruby 4.0.10 (+PRISM, arm64-darwin25), with HIR dumps written under `/tmp` and not committed:

| Target | Suite source | Suite result | HIR functions | Instructions | `StringConcat` | Candidates before String fix | Candidates after |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| `erb` | CRuby `v4.0.3` `test/erb/test_erb.rb` | 40 tests, 3 errors | 1,302 | 16,793 | 107 | 107 | 0 |
| `minitest` | `minitest-6.0.0` `test/minitest/test_minitest_test.rb` | 64 runs, 0 failures | 857 | 10,838 | 80 | 80 | 0 |
| `json` | CRuby `v4.0.3` `test/json/json_parser_test.rb` | 51 tests, 1 failure, 4 errors | 849 | 13,446 | 94 | 93 | 0 |

Commands (paths point at the cached trees; adjust to your checkout):

```bash
# erb
cd "$CRUBY" && ruby --zjit --zjit-call-threshold=1 --zjit-dump-hir test/erb/test_erb.rb > /tmp/erb_zjit.raw 2>/tmp/erb_zjit.err
# minitest
cd "$MINITEST" && ruby --zjit --zjit-call-threshold=1 --zjit-dump-hir -Ilib -Itest test/minitest/test_minitest_test.rb > /tmp/mini_zjit.raw 2>/tmp/mini_zjit.err
# json
cd "$CRUBY" && ruby --zjit --zjit-call-threshold=1 --zjit-dump-hir -Itool/lib -Ilib -Itest/lib test/json/json_parser_test.rb > /tmp/json_zjit.raw 2>/tmp/json_zjit.err
```

Because `--zjit-dump-hir` writes to stdout, the test runner output is interleaved with `Optimized HIR:` blocks.
`scripts/extract_zjit_hir.rb` strips the runner output, keeps the HIR blocks and reports the function and foreign
line counts (2667, 930 and 894 foreign lines on the three captures, including test-runner source snippets such as
`     133:     assert_equal(...)` that a shape-only filter used to keep inside a block). Kept lines must satisfy the
instruction grammar and the `fn`/`bb` framing, so a stray indented line or a dump format change is reported as
`zjit_extract: <malformed line>` with exit 2 instead of being passed to the audit:

```bash
ruby scripts/extract_zjit_hir.rb /tmp/erb_zjit.raw --out /tmp/target_erb.hir
ruby scripts/extract_zjit_hir.rb /tmp/mini_zjit.raw --out /tmp/target_minitest.hir
ruby scripts/extract_zjit_hir.rb /tmp/json_zjit.raw --out /tmp/target_json.hir
ruby scripts/extract_zjit_hir.rb --self-test
```

Then run:

```bash
./bin/tartan zjit-audit --format json /tmp/target_erb.hir
./bin/tartan zjit-audit --format json /tmp/target_minitest.hir
./bin/tartan zjit-audit --format json /tmp/target_json.hir
```

The captures exposed a model bug in the audit rather than in ZJIT: it required `StringExact` operands for
`StringConcat`, while ZJIT types a `GuardType x, String` value as `String` and its `StringConcat` result as
`StringExact` (`zjit/src/hir.rs` asserts `String` operands). Before the fix the three dumps produced 107, 80 and 93
candidates respectively (all `StringConcat` operands typed `String`); after accepting `String` operands in
`StringConcat` and treating `StringExact` as covered by `String` in the subtype check, all three report 0 candidates.
`StringCopy` still requires `StringExact`; a spec covers both the accepted `String` concat and the rejected `String`
copy. No real ZJIT bug was found; the remaining cost is parser extraction of dumps interleaved with test-runner output.

### Widening the modelled subset (v0.4.0)

The first pilot modelled only `GuardType`, `Test`, `StringCopy`/`StringConcat`, the Fixnum operations and a few
string instructions, which covered 7-11% of the typed instructions in the three pilot dumps. Most instructions
outside that subset were `Const` (4,498 in `erb`), `GetLocal` (2,685), `Send`/`SendWithoutBlock` (3,686),
`LoadSelf` (1,302), `GetConstantPath` (625), `GetIvar` (490) and `NewArray` (228).

The audit now also checks:

- `Const` literal forms against their Ruby type: `Value(nil)` is `NilClass`, `Value(true)`/`Value(false)` are
  `TrueClass`/`FalseClass`, integer `Value(N)` is `Fixnum`, `Value(VALUE(0x...))` is `RubyValue`, and the C
  constant forms map to `CPtr`, `CDouble`, `CBool`, `CInt*`/`CUInt*` and `CShape`.
- Result types that ZJIT fixes in `infer_type`: `NewArray`/`ArrayDup`/`ToArray`/`ToNewArray` are `ArrayExact`,
  `NewHash`/`HashDup` are `HashExact`, `ToRegexp` is `RegexpExact`, `NewRange*` is `RangeExact`, `ArrayLength`
  is `CInt64`, `IsA`/`BoxBool`/`ArrayInclude`/`IsBlockGiven` are `BoolExact`, `IsNil`/`IsMethodCFunc`/`IsBitEqual`
  are `CBool`, `BoxFixnum` is `Fixnum`, `UnboxFixnum` is `CInt64`, `StringIntern` is `Symbol`, `ObjectAlloc` is
  `HeapBasicObject`, `AnyToString` is `String`, `LoadPC`/`LoadEC` are `CPtr`, and the calls/locals/ivar/global
  loads are `BasicObject`.
- The ZJIT subtype DAG from `zjit/src/hir_type/gen_hir_type.rb`: `StringExact` is a `String`, `Fixnum`/`Bignum`
  are `Integer`, `TrueClass`/`FalseClass` are `BoolExact`, `Class` is a `Module`, and every Ruby value is a
  `BasicObject`/`RubyValue`. `CBool` and the `CInt*`/`CPtr` C types are separate from Ruby values, so a C value
  declared as a Ruby type is still reported.

With these rules the audit covers about 98% of the typed instructions in the three pilot dumps and still reports
0 candidates on all of them; `corpus/jit` (17 fixtures) stays at 0 candidates. The remaining frequent instructions
are `CCall`/`CCallWithFrame`/`CCallVariadic` and `PatchPoint`/`EntryPoint`/`IncrCounter`/`Jump`/`IfTrue`/`IfFalse`,
which have no result type to check.

`CCall*` results are deliberately outside the model. ZJIT takes their type from the CRuby annotations in
`zjit/src/cruby_methods.rs`, and the two lowering paths disagree: a call reduced from `SendWithoutBlock` carries the
annotation (`String#to_s` is annotated `StringExact`), while a call reduced from `Send` hardcodes `BasicObject` in
`reduce_send_to_ccall`. Checking a dump's `CCall*` type against a table copied from those annotations would only
compare ZJIT with itself, and it already produced five false candidates in the ERB suite dump where annotated
`String#to_s` calls are printed as `BasicObject`. The transfer-rule check therefore leaves them out and reports only
instructions whose type ZJIT derives from its own rules.

Recommendation: keep `zjit-audit` as a local triage tool with the `corpus/jit` CI dump check, and do not add a
full test-suite capture gate yet. The capture is noisy (test output on the same stream), the widened model still
checks only types printed in the dump rather than executing the program, and the audit reports zero candidates
after the fixes. Revisit a test-suite gate when the model covers calls with known signatures, blocks or side
exits.

## Fixture model cases

`lean/Tartan/Tests/ZjitFixtures.lean` gives every `corpus/jit` program a matching `fixture_<stem>` theorem and is
compiled by the `TartanTests` Lake target. The straight-line ZJIT slice does not model block versions or heap shapes, so
the theorems state the type-membership or side-exit property the fixture's hot path relies on rather than claiming to
extract a live dump: Fixnum guards reject heap and nil values, String and Hash guards accept their exact heap class,
`BoolExact` is disjoint from Fixnum, `jit_side_exit_ensure` takes a side exit when a String reaches a Fixnum guard, and
`super_redefinition_after_warm` ends with a `CBool` through `test` and `ret`. All 17 theorems are proved without
`sorry` or custom axioms.
