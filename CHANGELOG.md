# Changelog

TARTAN is Lean-backed type verification for Ruby and Crystal. Every entry below describes a release of the tool, what
it lets you verify that the previous one did not, and what it still refuses. Versions follow the release branches:
`vX.Y.Z` on top of `master`.

A refusal is not a failure. TARTAN reports a *cutoff* when a construct is outside the translated subset, and that
verdict is part of the answer, not an error. The numbers quoted here come from `tartan coverage`, which counts a method
with a `Top` goal as a cutoff rather than a proof.

## [0.5.1] — 2026-12-31

This release tightens the frontends on constructs that produced false refutations or stale cutoffs, and extends the CRuby C and RBS tooling with proof-backed checks and CI ratchets.

### Added

- `tartan c-audit` propagates path facts over the function control flow graph (`src/tartan/frontends/cruby_c/cfg.cr`) instead of a linear approximation, and `tartan c-verify` proves bounds obligations for CRuby element access (`RARRAY_AREF`, `RARRAY_PTR`/`RSTRING_PTR` with offsets under length guards, linked to `Buffer.length`) while reporting an index witness for unguarded accesses (`src/tartan/frontends/cruby_c/bounds.cr`).
- `tartan c-verify` caches verdicts, finds C headers (`src/tartan/cache.cr`), emits 32-bit clamp obligations with `--platform ilp32`, and splits quoted paths in `compile_commands` command strings.
- `Tartan.CRuby` states the fixnum range invariant and the `rb_len_t` platform width (`lean/Tartan/CRuby.lean`, `docs/adr/0014-fixnum-range-and-rb-len-t.md`); `CRUBY-CLAMPS.md` records the length-clamp sweep baseline checked in CI (`scripts/check_cruby_clamps.rb`, `scripts/cruby_clamps.json`), and `scripts/check_c_sanitizers.rb` builds four SHA-256-pinned extensions under ASan/UBSan.
- `scripts/check_runtime_sweep.rb` and `scripts/check_snapshot_pins.rb` check the runtime sweep, sanitizer drivers and external snapshot pins against baselines (`scripts/runtime_sweep.json`, `scripts/snapshot_pins.json`); `scripts/check_sarif.rb` validates SARIF output from batched `tartan report` Lean runs, and the clamp sweep compares line numbers and parse error messages.
- The conformance fuzzer covers more Ruby constructs and counts unsupported reasons (`scripts/check_conformance_fuzz.rb`).
- The RBS converter maps procedure types (`^(...) -> Ret`) and block types (`{ ... }`) to `Nominal("Proc")`, accepts method block clauses `{ ... }`/`?{ ... }` without adding a formal parameter, and resolves absolute generics such as `::Range[Integer]` (`spec/fixtures/declarations/block_types.rbs`).
- Ruby and Crystal block parameters destructure tuples and arrays positionally: `Tuple` members bind `elems[i]` (or `Nil` past the end), `Array(T)` elements bind `T | Nil` for multiple parameters, `Hash` yields `[element, Nil...]`, and unresolved nominals fall back to `Top`; `each_with_index`/`with_index` bind `element`, `Int` and `Nil` beyond two parameters.
- `tartan law` folds `normalize` in witness modules so `decide` can check them; `tartan signature-audit` reports `nil` returns reached through call results (new `nil_call` fixtures); `tartan c-verify` recognises equivalent clamp forms and widens the witness search.

### Changed

- Instance-variable guards narrow the field type (`@source.nil?` + `raise` yields the non-nil type) and are invalidated by setter writes, direct writes and impure receiver-less calls.
- `raise_path` is recorded only for raises that escape a method; raises inside a `rescue`-protected body are caught and skipped.
- The Crystal frontend resolves type aliases, alias chains, generic aliases and aliases in relative requires; recursive aliases stay cutoffs.
- Locals are narrowed after early `return` and `raise` branches; the surviving branch keeps its narrowed type.
- `check_crystal_types.rb` records one fewer limit and one more match; the corpus fixtures cover alias resolution, block destructuring, ivar guards and the raise path.

### Limitations

- Element-access bounds and CFG path facts remain over the `Tartan.CRuby` model, not CRuby execution; goto/loop/switch joins still cut off where the CFG cannot carry a fact.
- Procedure types map to the single nominal `Proc`, which drops parameter and return types in declarations; RBS method block clauses are accepted without a formal block parameter, so the declaration language still cannot express block arity.
- `raise_path` suppression covers `IR::Rescue` protected bodies only; `ensure` and other exception edges keep their existing conservative treatment.
- External snapshot tables remain dated snapshots: the docscribe and arfi rows in `STEEP.md` and the docscribe table in `TRUST.md` were re-measured on the v0.5.1 tree, while `RUNTIME-SWEEP.md` is pinned to the v0.5.0 sweep.

## [0.5.0] — 2026-12-30

This release adds Lean-checked obligations for CRuby C length clamps, a law checker over the type algebra, primitive contract proofs over modelled CRuby values, a signature audit, a unified report, and tighter call-site, path-fact and instance-variable inference.

### Added

- `tartan c-verify` recognises the additive and subtractive CRuby length-clamp shapes from the Clang JSON AST, emits a Lean `Int64` obligation and reports proven, refuted (only with a Lean-accepted witness) or cutoff; `CRUBY-CLAMPS.md` records the 8 proven clamps across v4.1.0 `array.c`, `re.c` and `string.c`.
- `Tartan.CRuby.Length` and `Tartan.CRuby.Bounds` model signed 64-bit clamps and element bounds; `Tartan.CRuby.Primitives` proves `Int#+`, `Int#<` and `String#size` over modelled values with the overflow witness `fixnumMax + 1 → bignum`, linked from `contracts/ruby/theorems.json`.
- `tartan law` checks equalities over `Tartan.Ty` with Lean-checked proofs and bounded witness search; `tartan signature-audit` scans declarations for primitive, nil-union and nominal-arity mismatches and confirms them through Lean; `tartan report` emits deterministic markdown, JSON and SARIF reports.
- `scripts/check_conformance_fuzz.rb` generates typed Ruby programs, compares TARTAN verdicts with real runtime classes and shrinks any divergence; `scripts/check_cruby_model.rb` compares the modelled CRuby tags and lengths against the running Ruby headers (187 cases, 0 mismatches on Ruby 4.0.10).
- `lean/Tartan/Mutex.lean` models `Mutex#synchronize` as a standalone prototype and `EXPERIMENTS.md` records the concurrency decision; `tartan c-audit` attaches linear path facts to every check and access and emits cutoffs at goto/loop/switch joins.
- `STEEP.md`, `RUNTIME-SWEEP.md` and the trust-boundary sections in `TRUST.md` and `FIDELITY.md` record external measurements and the limits of the CRuby C model.

### Changed

- `tartan callers` stops refuting unknown nominal arity, nil-containing unions the declaration does not admit and declared `Object`, and the Ruby frontend destructures tuple/array block parameters positionally.
- Instance-variable types are collected across the whole class and through setter writes, while fields never set by `initialize` stay unknown; a raise path adds a named `raise_path` assumption.
- `scripts/check_lean_tests.sh` escapes theorem names containing `?`, and the CRuby corpus job pins Ruby 4.0.10.

### Limitations

- c-verify recognises only two clamp shapes, samples a fixed set of 64-bit values for refutations and does not cache C obligations yet; its proofs cover the `Tartan.CRuby` model, not CRuby execution.
- The C-path facts are a linear path approximation, not a CFG dataflow fixpoint; `tartan report` runs Lean per file; and `tartan law` witness modules must reduce under `decide`.
- External measurement tables are dated snapshots rather than CI-checked numbers, and the frontends still do not narrow locals after early returns or resolve Crystal type aliases.

## [0.4.0] — 2026-12-29

This release opens three bytecode and JIT audits over the same IR, widens the Crystal and Ruby frontends on the
cutoffs the earlier releases measured, and turns the RBS drift numbers into a reproducible runtime baseline.

### Added

- Truthy and falsy narrowing in `if`/`unless`/`&&`/`||` branches and in `||=`/`&&=` on local reads, widened to `!x`, zero-argument `Bool` predicate calls and `case` arms: the truthy branch drops `nil`, the falsy branch keeps only `nil` and `bool`, and an empty or unchanged filter leaves the local alone instead of inventing `Bot`. `lean/Tartan/TruthyNarrow.lean` states the union filter and proves `truthy_filter_subtype` (a filtered union is a subtype of the original), listed in `Claims.lean` and noted in [TRUST.md](TRUST.md) and [EXPERIMENTS.md](EXPERIMENTS.md).
- The Crystal frontend translates `!x`, `x.as(T)`, `x.as?(T)` and `self` instead of cutting those methods off; on `tartan coverage src` that moves `cutoff.unsupported_syntax` entries from 759 to 717 and proven methods from 479 to 487 with no refuted increase. The Ruby and Crystal frontends share the same narrowing rule.
- The RBS declaration converter resolves RBS aliases (recursively, with a cycle guard), interfaces, namespace-relative names, generic parameters and `self`/`instance` across the whole input set, and collection types keep every type argument when branches merge instead of collapsing `Hash(K, V)` to `Hash(K)`; [CONTRACTS.md](CONTRACTS.md) and [RBS-DRIFT.md](RBS-DRIFT.md) record the rules and the re-measured numbers (0 static refutations on all five pinned gems).
- The five per-gem RBS drift runtime drivers live in `spec/fixtures/rbs_drift/` and are documented with their Ruby version and entry point; the broader drivers exercise the documented residual mismatches (multi_xml 4, prism 57 across 15 symbols, rbs 46) and the per-gem decisions are recorded in [RBS-DRIFT.md](RBS-DRIFT.md).
- `tartan yarv-audit PATH... [--format text|json] [--declarations PATH] [--dump JSON]` compiles Ruby 4 bytecode through `scripts/yarv_dump.rb`, flattens every iseq into JSON that `--cross-check` compares with `ruby --dump=insns`, translates the methods to IR (`IR::Validator` clean), and checks each call site against declarations with proven, refuted-with-witness and cutoff verdicts; calldata whose arity disagrees with the declaration is refuted, and an `ARGS_SIMPLE` arithmetic call is reported as a candidate only when the receiver's declaration overrides the operator (a missing declaration is a cutoff). Straight-line code, forward if/else diamonds, `while`/`until` with nested loops and a loop-type fixed point are translated; rescue and ensure tables, blocks, splat calls and `break` stay per-method cutoffs. Report paths are cwd-relative and a saved dump needs no Ruby binary. [YARV.md](YARV.md) records the subset, exit codes and JSON shape.
- `tartan yjit-audit LOG [--format text|json]` parses YJIT compile lines and synthetic `invalidate`/`side_exit` lines, replays every compile as a context-specialized block version against `Tartan.YJIT`, and reports a block compiled past the four-version limit without a modelled invalidation (or a side-exit sample without a modelled guard) as a candidate; `chain_depth` compiles are exempt. `scripts/yjit_fixtures.rb` decodes the Marshal `yjit_exit_locations.dump` from a `--yjit-trace-exits` run into `side_exit` lines in a separate process so the stats at-exit hook does not pollute the compile log; on Ruby 4.0.10 the 17 `corpus/jit` fixtures give 65 functions, 167 blocks, 0 block-version candidates, one real side-exit sample (`fixnum_overflow_guard`) and 0 unparsed lines. [YJIT.md](YJIT.md) records the model, the log grammar and the limits.
- `scripts/extract_zjit_hir.rb` extracts HIR blocks from a raw `--zjit-dump-hir` capture interleaved with test-runner output and validates the framing; `tartan zjit-audit` checks 98% of the typed instructions in the pilot dumps (ERB 1,302 functions, minitest 857, json 849) with 0 candidates after widening the type rules to fixed result types, `Const` literal kinds and a transitive subtype closure. [ZJIT.md](ZJIT.md) and [AUDIT-TRIAGE.md](AUDIT-TRIAGE.md) record the pilot.
- c-audit guards `switch` cases on `rb_type(v)`/`RB_BUILTIN_TYPE(v)`, drops the case guard after `break`/`return`, and walks `goto` labels in place, so json 2.19.9, msgpack 1.8.2 and oj 3.17.3 report 14/67/75 findings with 0 remaining cutoffs (28/26/226 before). [AUDIT-TRIAGE.md](AUDIT-TRIAGE.md) records the before/after table and the wrapper limits.
- The verification server accepts an optional `runtime_report` path on `verify` and `verify_method` requests, marks observed methods in the result, and caches the parsed symbol set by path, mtime and size; [SERVER.md](SERVER.md) and [RUNTIME.md](RUNTIME.md) record the field, the cache and the deferred docscribe-tartan client decision.

### Changed

- The Ruby frontend cutoff work and the Crystal widening are measured on the frontends themselves: the self-coverage floor rises to 488 proven of 1,884 methods with 1,335 cutoffs, and the helper script coverage baseline includes `scripts/yarv_dump.rb` and `scripts/extract_zjit_hir.rb`.

### Limitations

- The Crystal frontend still cuts off every method that calls a block (about 680 methods in `src`), and the truthy narrowing covers plain local reads and zero-argument predicates only: instance variables, globals, non-local receivers and a split of `bool` into `true`/`false` stay unchanged.
- `yarv-audit` models straight-line code, forward branches and `while`/`until`; rescue and ensure tables, blocks and `yield`, splat and keyword calls, `break`, and the `opt_*` instructions outside the documented list remain per-method cutoffs, and the calldata flags are read from the dump rather than from the VM.
- `yjit-audit` cannot key compile events by the real type context because `--yjit-log` does not record it, per-block invalidation lines stay synthetic, and machine code, side-exit reconstruction, shape transitions and invalidation reachability are outside the model.
- `zjit-audit` checks a straight-line subset of the HIR: `CCallWithFrame` return types come from ZJIT's own annotation table and are not checked against it, and test-suite capture stays a local triage step rather than a CI gate.
- c-audit guards stay local to one function body; wrapper return types across functions, `IndirectGotoStmt` and switch fallthrough through nested conditionals remain outside the model.
- The remaining RBS drift runtime violations are signature-versus-implementation disagreements in the pinned gems (multi_xml `empty_value?` returning `nil` through `&&`, prism C-extension constructor arguments, rbs `Gem::Requirement` rest-parameter flattening), not converter gaps, and the static side stays at zero refutations.

### Measured

`crystal spec` reports 887 examples with 0 failures, `./bin/ameba` 197 files with 0 failures, the self-coverage baseline records 488 proven of 1,884 methods with 0 refuted and 1,335 cutoffs, `lake build` completes 89 jobs, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.12]`.

## [0.3.1] — 2026-12-28

This release opens the Ruby side to real CRuby behaviour and the Crystal side to the compiler: it ranks the Ruby frontend cutoffs on a pinned gem sample, drives core RBS signatures and Crystal inference against the real runtime and compiler, reads CRuby's YARV instruction table into a stack-effect check, and tightens the C extension audit.

### Added

- `scripts/check_ruby_cutoffs.rb` measures the Ruby frontend over 65 pinned gem `lib` directories (4,622 files, 39,924 methods, 42,499 cutoffs with 121 at file level), writes the construct ranking to `scripts/ruby_cutoffs.json`, pins the sample in `scripts/ruby_gem_corpus.txt`, and runs with `--fetch`, `--check`, `--save`, `--json` and `--self-test` without Lean; `scripts/measure_ruby_cutoffs.cr` produces the report. The README ranking now shows the current top constructs (undeclared call returns 34,904, splat 1,566, bare `super` 1,534, `yield` 885) instead of the pre-v0.1.9 snapshot.
- `scripts/check_core_drift.rb` drives the 1,582 converted rbs 4.3.0 core signatures against real CRuby, observes their argument and return classes, and classifies every mismatch as a documented override, a converter limitation or new drift; `scripts/core_drift.json` records 11 documented limitations and 0 drift, and [CRUBY-DRIFT.md](CRUBY-DRIFT.md) reports the covered and unchecked signatures with their reasons.
- `scripts/check_crystal_types.rb` compares `crystal tool context -f json` types with the TARTAN Crystal frontend for `corpus/crystal` and a pinned shards 0.19.0 checkout, classifies positions as matched, frontend gap, compiler surprise or limit, and ratchets `scripts/crystal_types.json` (48 files, 173 methods, 22 compared positions, 14 matches, 7 frontend gaps, 0 compiler surprises, 1 limit); [FIDELITY.md](FIDELITY.md) records the comparison.
- `scripts/yarv_insns.rb` parses CRuby 4.0.3 `insns.def` into a 112-entry instruction table (106 `DEFINE_INSN` plus 6 unified aliases), prints it as text or JSON (`--table`, `--json`), checks it against `scripts/yarv_insns.json` (`--check`) and walks `ruby --dump=insns` output for `corpus/ruby` and `samples/ruby` to verify stack depth never drops below zero and matches depth 1 at every `leave`, reporting unknown opcodes separately; [YARV.md](YARV.md) records the pinned source, exit codes and limits.
- The YARV stack check follows the declared `sp_inc` for instructions whose header uses `...` in pops or pushes, counts `BLOCKARG`/`FORWARDING` across the whole operand text for send-like instructions (including `invokesuperforward`), and stops a straight-line walk at the first `leave` so the unreachable `putnil; leave` CRuby leaves after an explicit `return` is not reported; a scan over the 1,686 Ruby files in the CRuby tree reports 0 candidates and 0 unknown opcodes.
- The C extension audit follows `rb_type(x) == T_*` comparisons and the `__builtin_constant_p` ternary `RB_TYPE_P` expands to, recognizes `rb_check_type`, `StringValue` and `RSTRING_GETMEM`, checks query calls, statement guards and assignments from string factories (`rb_str_new`, `rb_str_buf_new`), tracks the checked type per guard so a mismatched access is still reported, and classifies string factories by family; [AUDIT-TRIAGE.md](AUDIT-TRIAGE.md) adds the triage over the oj, openssl, nio4r and pg extensions.
- [RBS-DRIFT.md](RBS-DRIFT.md) records a drift hunt over bigdecimal 4.1.2, prime 0.1.4, multi_xml 0.9.1, prism 1.6.0 and rbs 4.3.0 with the recipe, the static and runtime counts and the remaining converter limitations; the converter now maps the lowercase RBS type variables `string` and `int` to the primitive types, and a reopened primitive class resolves `self` to its primitive type instead of a nominal one, which removes the last five static refutations.

### Changed

- The Prism serializer and adapter decode integer literals outside the Int64 range without raising `OverflowError`, so files such as Active Record's PostgreSQL quoting module translate instead of becoming parse errors; the Ruby cutoff sample drops from 10 to 9 parse errors.
- Returning early from a method with a bare `return` keeps the `nil` path in the inferred type, and the runtime observer records the observed classes of `nil` returns; the rule is stated in [EXPERIMENTS.md](EXPERIMENTS.md) and [RUNTIME.md](RUNTIME.md).
- `tartan coverage` self-coverage floor rises to 422 proven of 1,651 methods with 0 refuted and 1,174 cutoffs, and the helper script coverage baseline includes the new checks.

### Limitations

- The YARV check covers stack depth only, assumes `leave` enters at depth 1 on every path, treats only `jump`, `branchif`, `branchunless` and `branchnil` as control flow, and is pinned to CRuby 4.0.3 so newer local opcodes are counted as unknown rather than failures.
- The core drift harness edits and observes only methods that the RBS converter accepts; overloads, blocks, intersections and 403 signatures excluded by the denylist or without a representable receiver remain unchecked.
- The Crystal type differential compares positions where the compiler exposes a context, so aliases, records and proc types stay out of the comparison, and the shards sample is fetched into a cache rather than committed.
- The c-audit guards are local to one function body; types from constructors, inter-procedural calls and switch dispatch are still out of the model.

### Measured

`crystal spec` reports 811 examples with 0 failures, `./bin/ameba` 186 files with 0 failures, the self-coverage floor records 422 proven of 1,651 methods with 0 refuted and 1,174 cutoffs, `lake build` completes 87 jobs, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.12]`.

## [0.3.0] — 2026-12-24

This release puts the helper scripts, workflows and their pinned linters under the same gate as the Crystal and Lean code.

### Added

- [EXPERIMENTS.md](EXPERIMENTS.md) states the protocol every widening change follows: the observation with its excluded inputs, the proposition, the equivalence argument, the axiom and claim checks, the adapter tests and the comparison against the real runtime with the smallest disagreeing example kept in the corpus, with worked examples for the declaration checker and runtime observation. The pull request template asks for it, and the file is part of the guarded root documents.
- `scripts/check_external_targets.rb` measures the pinned CRuby, RBS corpus and docscribe-tartan gem 0.3.3 `lib/` targets together against `scripts/external_targets.json`, ratcheting agreement, conversion, methods and proven floors separately from disagreement, unsupported, cutoff and refuted ceilings, reports elapsed time for information without ratcheting it, and the scheduled External targets workflow uploads the JSON report.
- `tartan declarations` canonicalizes RBS owners across nesting, compact paths and absolute names, merges reopened classes, diagnoses conflicting signatures, writes a `--manifest` provenance sidecar with raw source digests and the canonical document digest, emits signatures in canonical symbol order so equivalent layouts produce a byte-identical document, rejects docscribe-tartan-generated RBS as a proof input, and lets a nominal receiver's call return type come from the loaded declarations.
- `tartan callers --declarations PATH [--format text|json] PATH...` checks inferred call-site argument types against imported declarations, reports proven, refuted-with-witness and cutoff sites in deterministic file order, and exits `1` on a refutation.
- `./scripts/lint_helpers.sh` runs shellcheck, actionlint and RuboCop over the helper shell scripts, GitHub workflows and helper Ruby scripts with versions pinned in `.helper-tool-versions` and `Gemfile`; `./scripts/install_helper_tools.sh` installs those tools and runs Bundler, `--self-test` proves each linter catches a bad file, and the Helper lint CI job runs both.
- `tartan runtime` runs a Ruby command under a TracePoint collector and reports observed argument and return classes against declared or inferred types with `matches`, `narrower`, `violated`, `unobserved` and `observed_only` statuses, `--format text|json`, `--declarations`, `--paths`, `--c-calls`, `--baseline`/`--write-baseline`, and exit codes 0/1/2/4; `--self-test` proves a wrong declaration reports `violated` with exit 1, and `tartan verify --runtime-report PATH` marks each verified method as observed or not in text and JSON reports.
- `tartan runtime --enforce` checks observed calls against declarations in the child process, with report mode and `--fail-fast`, while keeping Ruby positional, keyword, rest and block parameter support through TracePoint metadata.
- Container element types are kept through static translation for array, hash, tuple and range literals and generic constructors, and the runtime observer samples the first K Array/Hash elements to depth D with `observed_matches`, `narrower`, `violated`, `unsampled` and `unsupported` statuses, a `sampled` flag and separate counters; see [RUNTIME.md](RUNTIME.md).
- Gem RBS declarations gain `--gem`/`--gem-version` provenance with raw file SHA-256 and canonical digest, travel through reports as explicit `external_signature` assumptions (`proven assuming external signature`), support `--trust-gem-rbs` and `contracts/gem_rbs_allowlist.json`, and can be checked against real Ruby runs with `scripts/check_gem_rbs.rb`; rejected signatures fall back to inference with a warning.
- The repository pins Ruby 4.0.10 in `.ruby-version` and lists `rubocop`, `rubocop-sorted_methods_by_call` and `irb-autosuggestions` in `Gemfile`.
- `ruby scripts/check_script_coverage.rb` measures line and branch coverage of the helper Ruby scripts from their own `--self-test` runs, ratchets it against `scripts/script_coverage.json`, and rejects a new script that neither has a self-test nor an explicit exclusion reason; the CRuby corpus CI job runs it.
- `lean/Tartan/Decl.lean` now has an executable declaration checker: `check` returns `none` exactly when `Meaning` accepts the parsed type, `check_none_iff` and `check_some_not_meaning` prove that equivalence and the soundness of every rejection reason, and `decide` returns a proof-carrying `CheckResult` with either the `Meaning` proof or the concrete `RejectReason`. `Tartan::Contracts::DeclCheck` mirrors the same decision in Crystal, and the declaration warning in `tartan ir` and `tartan verify` now names the rejected shape and the expected and actual types. The declaration type parser rejects malformed type text such as empty unions, unbalanced parentheses and empty generic arguments instead of turning it into a nominal type.
- Premises are bound to the source body they came from: `tartan premise-digests` prints active Ruby definitions with a Prism tree digest that ignores comments, whitespace and locations, and `scripts/check_premise_digests.rb` keeps `scripts/premise_digests.json` for every contract entry plus external declarations with conformance evidence and observed runtime classes and values, invalidating a premise when its body or signature changes. `tartan premises` now reports the value it read as `runtime_reads` alongside the observed class.

### Changed

- The shell and Ruby helpers were cleaned up for shellcheck and RuboCop, including quoting fixes in `benchmark.sh`, `c_tooling.sh` and the round-trip driver.

### Limitations

- The helper linters cover `scripts/`, `.github/workflows/` and the helper Ruby scripts only; the Crystal sources remain with ameba and catalyst, and the Lean sources with `lake lint`.
- `./scripts/install_helper_tools.sh` fetches shellcheck, actionlint and the Gemfile gems over the network, so a clean machine needs network access once before the helpers can be linted.
- RuboCop parses the helpers with `TargetRubyVersion: 4.0` from `.rubocop.yml`, while the scripts stay 2.6-safe so the CI helper jobs keep working on an older system Ruby.

### Measured

`crystal spec` reports 788 examples with 0 failures, `./bin/ameba` 181 files with 0 failures, the self-coverage floor records 420 proven of 1628 methods with 0 refuted and 1153 cutoffs, `lake build` completes 87 jobs, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.12]`.

## [0.2.13] — 2026-12-23

This release makes the assumptions behind a verdict visible, pins the CI toolchain and the bundled contracts to their sources, and checks the declaration converter against real gem signatures.

### Added

- `tartan verify` reports now carry an `assumptions` list, schema version 3, naming what a verdict rests on: parameter annotations and declarations, bundled contracts, translated hypotheses, and constants read from a file. Text reports print `assuming:` lines, and `--strict` or `--deny-assumptions` exits 3 when a clean method still rests on assumptions.
- `contracts/*/core.rbs` is now the pinned source for the bundled core contracts, with explicit overrides recorded in `contracts/*/overrides.json` together with their reasons and provenance digests in `contracts/*/provenance.json`. `ruby scripts/generate_contracts.rb --check` (also `./scripts/check_contracts_source.sh`) regenerates the manifests and fails on drift; the runtime-audit corrections for `Int#**`, `Float#**`, `String#include?`, `String#match?` and `String#start_with?` are now visible overrides.
- Every workflow action is pinned by commit SHA, the Lean setup action installs the toolchain pinned in `lean/lean-toolchain` with a sha256 check from `.lean-toolchain.sha256`, caches `.lake` on the toolchain and manifest, and `scripts/check_workflows.rb` (run in CI and listed in the README gates) rejects unpinned actions, unparsable YAML and a missing checksum or version check. The CI C-tooling job restores `.cache/c-tools` keyed on `.c-tooling-versions` and the runner OS and runs `./scripts/install_c_tools.sh --check` before installing, so a restored tool with the wrong version fails with the expected and actual versions.
- `scripts/check_corpus_fixtures.rb` runs the recorded fixture manifest (`scripts/corpus_fixtures.txt`) through `tartan coverage` and `tartan c-audit`, classifying each row as verified, cutoff or mismatch and exiting non-zero on a mismatch. The manifest covers a proven Ruby literal, an untyped-parameter cutoff, a guarded C function, an unguarded `RARRAY_LEN` finding and a `GotoStmt` cutoff; `--self-test` and `spec/fixtures/cruby_corpus/mismatch_expectation.txt` prove a wrong expectation is caught. The script runs in the CRuby corpus CI job.
- `scripts/check_lean_tests.sh` verifies that every module under `lean/Tartan/Tests/` is imported from `lean/Tartan/Tests.lean`, rebuilds `TartanTests`, rechecks each test module with `-DwarningAsError=true`, and confirms every audited theorem name still exists. Its `--self-test` proves a missing import and a renamed theorem are rejected.
- `scripts/check_rbs_corpus.rb` converts a pinned set of real gem `.rbs` and `.rbi` files into declarations documents, checks every document against `schema_version` 1 and `tartan ir --declarations`, and ratchets converted, diagnosed and failed counters. The RBS parser now resolves nested owners and qualified names, keeps keyword parameters as keyword kind rather than optional, skips interfaces without emitting signatures, and diagnoses repeated parameter names.

### Limitations

- Assumptions are reported and ratcheted, not discharged; a verdict that rests on annotations, contracts or hypotheses still depends on them.
- The declarations converter still diagnoses overloads, block and procedure types, and intersections instead of widening them to `untyped`, and the RBS corpus is a pinned offline sample rather than every installed gem.
- Contract provenance records the pinned sources and digests, but a contract still assumes the runtime behaviour of the corresponding CRuby or Crystal method.

### Measured

`crystal spec` reports 722 examples with 0 failures, `./bin/ameba` 165 files with 0 failures, the self-coverage floor records 367 proven of 1394 methods with 0 refuted and 985 cutoffs, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.12]`.

## [0.2.12] — 2026-12-22

This release removes Python from the repository's helper scripts and the C tool installer while keeping every gate and pinned tool the same.

### Added

- `scripts/check_not_weakened.rb` replaces the Python guard with the same data-only `git merge-tree` flow, guarded file list and verdict/hole ratchets. It adds `--self-test`, covering a clean pass and every refusal case, and `scripts/check_self_coverage.rb` replaces the shell wrapper and its embedded Python JSON parser.
- `scripts/install_clang_wheels.rb` installs the pinned clang-format and clang-tidy wheels without Python by unpacking the published binaries. `scripts/install_c_tools.sh` now requires Ruby instead of creating a Python virtualenv, and the `c-tooling` CI job sets up Ruby before installing the tools.
- `TOOLCHAIN.md` records the Ruby helpers and the wheel installer; `README.md` and `scripts/check_ci_parity.sh` point at the Ruby scripts.

### Limitations

- The `not weakened` workflow keeps a one-release fallback that reads the Ruby guard from the pull request head as data when the base tree predates it; every later base runs its own Ruby guard.
- The `c-tooling` job still needs `unzip` to unpack the wheels and a C++ compiler to build cppcheck when no pinned binary is available.
- `scripts/install_c_tools.sh` still bootstraps cppcheck with curl, tar and make, so it is not a fully offline installer.

### Measured

`crystal spec` reports 704 examples with 0 failures, `./bin/ameba` 157 files with 0 failures, and `ruby scripts/check_not_weakened.rb --self-test` passes. `./scripts/install_c_tools.sh` installs clang-format 18.1.8, clang-tidy 18.1.8 and cppcheck 2.23.0 without Python.

## [0.2.11] — 2026-12-22

This release makes the assumptions around a proof visible: the bundled contracts are checked against the real runtimes, the pinned CRuby corpus holds verdicts and known holes with no tolerance, the agreement fixtures are tied to runtime results, and the headline theorems are restated as claims with an axiom audit.

### Added

- `scripts/check_cruby_corpus.rb` now holds every proven method in `scripts/held_verdicts.txt` and records the
  unsupported count by reason, with no tolerance. `scripts/known_holes.txt` starts empty and may only shrink; a hole
  that becomes proven must be removed. The not-weakened check refuses deleted or weakened held rows and new holes.
- `--self-test` drives synthetic held-verdict and known-hole cases, so the ratchet itself is tested.
- `scripts/check_contracts.rb` drives every bundled contract through Ruby and Crystal, checking the returned class,
  input mutation and repeated-call stability while counting domain exceptions separately. `--self-test` feeds the
  harness a deliberately wrong contract, and CI runs the check alongside the existing gates.
- `scripts/check_agrees_source.rb` pins the source-level agreement fixtures to real CRuby and Crystal runs: every
  fixture method must stay proven and carry an `<method>_agrees` theorem, its observed value and class must match the
  pinned grid and the theorem's return type, and `--self-test` requires a mutated program to be caught. The Coverage
  CI job runs it with `--self-test`, and `FIDELITY.md` and `README.md` state that this is a finite check rather than a
  proof of source-to-IR fidelity.
- `TRUST.md` states what a TARTAN proof covers, which components form the trusted base, what a result does not claim and
  how the boundary is tested. `README.md` and `THREAT-MODEL.md` link to it.
- `lean/Tartan/Tests/Claims.lean` restates every headline theorem as a named `Prop` and proves each claim by the
  theorem, so a changed statement breaks the build. Its `#audit_axioms` command collects the axiom closure through
  `Lean.collectAxioms` and allows only `propext`, `Classical.choice` and `Quot.sound`.
- `scripts/check_claims.sh` runs that check in CI and has a `--self-test` mode proving that a statement mismatch and a
  custom axiom are both rejected.

### Fixed

- The Ruby contract table no longer claims a plain result for `Int#**` and `Float#**`: Ruby answers `Rational` for a
  negative integer exponent and `Complex` for a negative base with a fractional exponent; an integer exponent that
  floods the result answers `Float`. The entries now return `Int | Rational | Float` and `Float | Complex`.
  `String#include?` names `String` instead of `Object`, and `String#match?` and `String#start_with?` name
  `String | Regexp`, which is what Ruby accepts.

### Limitations

- The contract conformance check exercises representative receivers and arguments rather than proving a contract for every input; partial operations still raise at run time and are counted separately.
- The pinned CRuby corpus check covers small library methods whose parameter and return types are primitive or primitive unions. Unsupported methods are reported by reason and never counted as agreement, and the held verdicts belong to the v4.0.3 corpus tag.
- The claim statements and `#audit_axioms` cover the named theorems; the optional external comparator run in a fresh kernel is not part of CI.
- The trust page explains the boundary but does not reduce it: the frontend, translator, serializer and emitter remain trusted code.

### Measured

`crystal spec` reports 701 examples with 0 failures, `./bin/ameba` 157 files with 0 failures, `lake build` 87 jobs with `lake lint` clean, `scripts/check_agrees.rb src spec/fixtures/agrees` reports 210 pure methods with 106 agreements, and `scripts/check_self_coverage.sh` records 1383 methods with 365 proven and 0 refuted (ratio 0.2639). `ruby scripts/check_contracts.rb` reports 67 Ruby entries over 1106 calls and 66 Crystal entries over 610 calls with 0 mismatches, `./scripts/check_cruby_corpus.rb --check` keeps 15 agreements, 0 disagreements and 188 unsupported, and the held-verdict registry pins 203 proven methods. `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.9]`.

## [0.2.10] — 2026-12-22

### Added

- The IR bridge covers `raise`, `rescue`, `loop` and `phi`. `Tartan.Expr` and `Tartan.IR.Expr` gain `raiseException`,
  `rescue`, `loop` and `phi` constructors with matching `Typed`, `Compiles`, `lower` and `EvalM` rules, and the
  preservation theorem now walks them. A raise is typed at any type and steps to `bot`, a rescue needs both arms below
  the result type and steps into the handler when the body yields `bot`, a loop needs a boolean condition with the body
  type and `nil` below the result type, and a phi names the bindings that merge and lowers to an effect.
- `SemanticExpr` and `SemanticIR` emit the new terms, accept a phi only when every incoming value is a plain variable
  read, and keep an assignment whose binding nobody reads as the value it evaluates, so a loop body ending in an
  assignment encodes. `spec/fixtures/agrees/` gained `rescue_form.rb`, `loop_form.cr` and `phi_form.cr`.
- `./scripts/c_tooling.sh` runs `clang-format`, `clang-tidy` (`bugprone-*`, `performance-*`), `cppcheck` and the Clang
  static analyzer over the CRuby fixtures, with `--strict` turning a missing tool into an error. A checked-in
  `.clang-format` fixes the C style, `scripts/lint_c.sh` adds `-Wpedantic`, and CI installs the tool set in a `C tooling`
  job.
- `scripts/install_c_tools.sh` and `.c-tooling-versions` install `clang-format` 18.1.8, `clang-tidy` 18.1.8 and
  `cppcheck` 2.23.0 from the same sources everywhere, so a finding cannot depend on which machine ran the check.
- `scripts/c_tooling.sh` gained `--real-headers`, which runs the same tools over a fixture that includes the headers
  of the Ruby on the machine, and `--self-test`, which audits a deliberately broken fixture so a blind clean cannot
  pass as a good result.
- `scripts/c_sanitizers.sh` builds a miniature CRuby payload model under AddressSanitizer and UndefinedBehaviorSanitizer,
  where the guarded access runs clean and the unchecked read is caught.
- `TOOLCHAIN.md` records the pinned matrix — Crystal, Lean, Batteries, elan, libprism, the Clang driver, the three C
  analysis tools and both CRuby versions — and says what may drift.

### Changed

- The `C tooling` CI job runs on ubuntu-22.04 with `TARTAN_CLANG=clang-14`, installs the pinned analysis tools and the
  Ruby headers, then runs `c_tooling.sh --strict --real-headers --self-test` and `c_sanitizers.sh`.

### Limitations

- The bridge encodes a phi only when every incoming value is a plain variable read, and a loop only when its condition and its body stay inside the encoded fragment. Records, non-boolean truthy branches, a narrow over a non-variable and effect nodes with non-atomic operands stay refused.
- The loop rule is fuel-indexed and stops at a false condition, so the theorem covers a bounded run rather than termination of arbitrary source loops.
- The C checks cover the fixtures under `spec/fixtures/cruby_c` and the headers of the installed Ruby. The sanitizer harness is a miniature payload model rather than compiled CRuby, and cppcheck on real headers needs two documented suppressions (`syntaxError` for `RBIMPL_ATTR_NORETURN()` in `variable.h`, `shiftTooManyBitsSigned` in `internal/fl_type.h`).
- The Clang driver and the C analysis tools are pinned separately: `clang-14` on Linux for the AST the audit walks, and `clang-format`/`clang-tidy` 18.1.8 from PyPI wheels for the analysis.

### Measured

`crystal spec` reports 692 examples with 0 failures, `./bin/ameba` 154 files with 0 failures, `lake build` 85 jobs with `lake lint` clean, `scripts/check_agrees.rb src spec/fixtures/agrees` reports 210 pure methods with 106 agreements (11 fixtures, 9 compiled and 2 hypothesized), and `scripts/check_self_coverage.sh` records 1383 methods with 365 proven and 0 refuted (ratio 0.2639, up from 1370 and 355 in `[0.2.9]`). `./scripts/check_round_trip.rb` reports 0 divergences and `./scripts/check_cruby_corpus.rb --check` keeps 15 agreements, 0 disagreements and 188 unsupported; `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.9]`.

## [0.2.9] — 2026-12-21

This release teaches the Crystal frontend the constructs TARTAN's own source is written in, so it reads most of its own
methods instead of stopping at the first `unless`, `@ivar` or literal.

### Added

- The Crystal frontend reads `unless`, `case`/`when`, `&&`/`||`, `while`/`until` and `begin`/`rescue`. A `rescue`
  variable is now recorded on the IR node instead of being typed and then dropped, so both frontends keep it.
- The Crystal frontend reads instance variable reads and writes, constants, local `op=` and multiple assignment,
  and array, tuple, range, regex and char literals and string interpolation. Class variables, named tuple literals
  and constant writes inside a method stay cutoffs.
- The Crystal frontend accepts default parameter values, generic constructors such as `Array(Int32).new`, typed local
  declarations, type aliases, and `include`/`extend`. A default value is skipped rather than evaluated, a declaration
  types the local, and an enum is a cutoff that names its members.
- Four `Nil`-returning declarations in the CLI and the daemon now end in `nil` instead of returning a number or a
  boolean. The newly readable declarations turned them into refuted methods when TARTAN checked its own source.
- The `not weakened` guard runs on `pull_request` instead of `pull_request_target`. The latter never started: every
  run concluded `startup_failure` in zero seconds with no check run, in this repository and in another project using
  the same trigger. The guard still checks out the base commit and executes no pull request code.
- `scripts/check_self_coverage.sh` keeps `tartan coverage src` above the floor recorded in
  `scripts/self_coverage.txt`, so a release that reads less of TARTAN's own source fails instead of quietly lowering
  the number in the release notes. CI runs it in the coverage job. A macro stays a `metaprogramming` cutoff, now pinned
  by a spec: TARTAN does not expand macros, because expansion needs the compiler's semantic stage.

### Limitations

- Crystal class variables, named tuple literals, blocks, macros and constant writes inside a method stay cutoffs; a macro is never expanded because expansion needs the compiler's semantic stage.
- Reading more of its own source mostly moves methods from `unsupported_syntax` to `missing_contract` and `dynamic_dispatch`: a method that no longer stops at an `unless` or an `@ivar` now reaches calls that have no contract yet.
- The `not weakened` guard runs with the pull request workflow file because `pull_request_target` never started here; it checks out the base commit but GitHub still reads the workflow from the pull request.

### Measured

`crystal spec` reports 681 examples with 0 failures, `./bin/ameba` 151 files with 0 failures, `lake build` 85 jobs with `lake lint` clean, `scripts/check_self_coverage.sh` records 1370 methods with 355 proven and 0 refuted (ratio 0.2591, up from 28 proven and 0.0209 in `[0.2.8]`), and `scripts/check_agrees.rb src spec/fixtures/agrees` reports 203 pure methods with 100 agreements. `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.8]`, moved to 11/11 Crystal corpus files and 18 methods with 13 proven and ratio 0.7222.

## [0.2.8] — 2026-12-21

This release widens the typed IR bridge to narrowing branches, rebinding and effect nodes, gives the declaration type language a Lean model, and compares proven primitive types with CRuby on a pinned library corpus.

### Added

- The IR-to-EvalM bridge covers narrowing branches (`is_a`/`is_nil` over a variable, lowering to `narrow` with the
  subject narrowed in the then arm), same-type rebinding of an existing local, and opaque effect nodes for calls, ivar
  and global reads and writes, constant reads, literal equality tests and `respond_to?`, whose result type and state
  preservation are hypotheses; a widening truthy branch, raise, rescue, loops and phis stay refusals.
- `spec/tartan/backends/lean4/bridge_conformance_spec.cr` records a `compiled`, `hypothesized` or `refused` outcome for
  every `Tartan::IR::Expr` subclass, so a new IR node without a bridge decision fails the suite, and
  `scripts/check_agrees.rb` reports the three outcomes separately.
- `spec/fixtures/agrees/narrow_form.rb` and `effect_form.cr` pin the narrowing and effect shapes at source level.
- `lean/Tartan/Decl.lean` gives the declaration type language a Lean model: a `Meaning` relation over kernel types,
  `meaning_sound` connecting acceptance to `Subtype` of the translated type, union order and flattening lemmas, and a
  negative example where dropping `nil` from a generic argument changes the accepted set.
- `scripts/check_cruby_corpus.rb` compares proven primitive types with the classes CRuby returns for them on a pinned
  CRuby library corpus that is fetched into a cache and never committed, with a baseline where agreement may not fall,
  a `--self-test` control and categories that keep unsupported apart from agreement.

### Changed

- Development dependencies move to Catalyst 0.16.0 with the capacity rule `CAT-038` enabled at warning; the judgment-only rules stay off, and the dead helpers the unused-declaration rule found are removed.

### Limitations

- The bridge still refuses `raise`, `rescue`, loops, phis, records, non-boolean truthy branches, narrowing over a non-variable and effects with non-atomic operands; effect nodes carry their result type and state preservation as hypotheses rather than proofs.
- The declaration type model covers the supported type language, not full RBS or Sorbet; the text-level render and parse round trip is checked by examples and stays in the trusted base.
- The CRuby corpus comparison checks primitive return types over a small input grid and found no disagreement, so it is a regression guard rather than evidence of soundness.

### Measured

`crystal spec` reports 654 examples with 0 failures, `./bin/ameba` 150 files with 0 failures, `lake build` completes 85 jobs with `lake lint` passing, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.7]`. `scripts/check_agrees.rb` reports 37 pure methods with 23 agreements (16 compiled, 7 hypothesized), and the CRuby corpus check reports 15 agreements, 0 disagreements and 188 unsupported over 120 files.

## [0.2.7] — 2026-12-21

This release adds the checks that keep the verifier honest: a witness for every refuted obligation, a mutation self-test corpus, a guard that refuses pull requests weakening the checks, a behavioural round trip of the pure IR, and scripts that keep CI, local gates and generated files in sync.

### Added

- Refuted obligations carry a `witness` field in JSON, text and SARIF output: a finite value of the inferred primitive type together with the inferred and declared types.
- `scripts/check_ci_parity.sh` compares the CI workflow, the composite Crystal action and the README Development gate list, and `scripts/check_generated.sh` regenerates the Lean golden modules and embedded emitter digest in a temporary directory and fails on drift; both run in CI and the local gate list.
- `spec/tartan/mutation_spec.cr` and `MUTATIONS.md` add mutation self-tests for wrong returns, falsified declarations, corrupted IR, tampered certificate modules, removed branches and calls, C guard mutations, ZJIT guard removal, unsupported converter syntax and repeated-run controls.
- `scripts/check_not_weakened.py`, `scripts/audited_theorems.txt` and `.github/workflows/not-weakened.yml` refuse pull requests that remove examples, theorems, guarded files or CI jobs, add a `sorry` or custom axiom, add a lint suppression, lower the coverage baseline or raise a benchmark budget.
- `scripts/check_round_trip.rb` prints the pure part of each translated method back to Ruby and compares its behaviour with the source on a small input grid. It covers literals, variables, assignments and sequences, the three branch predicates and returns, and refuses any other node. The `--self-test` control catches a program that evaluates a side effect twice; the Crystal CI job runs the check over `samples` and `corpus`.

### Limitations

- The witness names a value of the inferred primitive type and the two types; it is not a full counterexample trace, and non-primitive obligations and cutoffs carry no witness.
- The round-trip printer covers only the pure fragment; calls, exceptions, loops, ivar/global/constant accesses and side-effecting changes stay outside it, and `corpus/jit` fixtures are skipped because they redefine methods at runtime.
- The not-weakened guard runs on pull requests targeting `master` and release branches after its workflow exists on the base branch, and it compares counts and guarded files rather than judging whether a rewrite preserves the intent of a check.

### Measured

`crystal spec` reports 639 examples with 0 failures, `./bin/ameba` 146 files with 0 failures, `lake build` completes 81 jobs with `lake lint` passing, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.6]`.

## [0.2.6] — 2026-12-21

This release connects the canonical IR to Lean's `EvalM` semantics, proves that a typed pure-fragment expression preserves its type when evaluated, and checks that the emitted `Tartan.Expr` agrees with the reference lowering in the kernel.

### Added

- `lean/Tartan/IR.lean` defines a typed subset of the canonical IR and a checked lowering to `Tartan.Expr`;
  `evalM_preserves_type_ir` proves that a typed IR expression which compiles and evaluates returns a value refining
  its declared type while the state stays well formed. `Tartan.IR.lower` is the reference lowering and `lower_spec`
  proves it agrees with every `Compiles` derivation. The Lean backend emits `def <method>_expr : Tartan.Expr := ...`,
  the corresponding `def <method>_ir : Tartan.IR.Expr := ...`, and `<method>_agrees : <method>_expr =
  Tartan.IR.lower <method>_ir := rfl`, so the two Crystal encoders are checked against the reference lowering in the
  kernel. Certificate manifests carry the `typing_contract` judgment that the checker validates.
- `spec/fixtures/agrees/` pins the four source-level pure forms (assignment sequence, return, boolean branch and
  variable) with synthetic Ruby and Crystal fixtures; `semantic_ir_source_spec.cr` translates them through the
  frontends, asserts the emitted `letE`, `ret`, `ite` and `var` terms, and compiles each `_agrees` theorem when Lake
  is present. `scripts/check_agrees.rb` reports how many proven methods emit an agreement theorem and re-checks each
  certificate with `tartan cert --check`; the coverage CI job runs it over `src` and the fixtures.
- Early returns in statement position are normalized by the pure IR encoders: a branch before a continuation
  distributes the continuation into both arms, so `return 1 if flag; 2` emits an `ite` with a `ret` arm and a final
  value arm. Nested early returns use the same rewrite, and the emitted `_agrees` theorem still checks the two
  encoders against `Tartan.IR.lower`. The rewrite is a Crystal-side normalization, not a proved source-to-IR step.

### Limitations

- The IR bridge covers the pure fragment: literals, variables, fresh assignment sequences, boolean `truthy` branches and returns, plus early-return normalization; calls, exceptions, loops, phi merges, global/ivar/constant reads and non-`Bool` or `is_a`/`is_nil` branches remain outside the fragment and do not emit an agreement theorem.
- The bridge requires assignment bindings to be fresh in the Lean typing rule, and the early-return normalization is a Crystal-side encoder step rather than a proved source-to-IR transformation; the frontend, serializer and emitters remain the trusted base.
- Certificate validation checks the `typing_contract` judgment name but does not yet tie a pure-fragment bundle to its specific theorem or emit witnesses for refuted obligations.

### Measured

`crystal spec` reports 621 examples with 0 failures, `./bin/ameba` 141 files with 0 failures, `lake build` completes 81 jobs with `lake lint` passing, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.5]`.

## [0.2.5] — 2026-12-21

This release models YJIT abstract types and guard preservation in Lean, maps both JIT fixture sets into the Lean model, and runs the real YJIT and ZJIT fixtures in CI.

### Added

- `lean/Tartan/YJIT.lean` models a slice of YJIT's abstract types, guards and block-version invalidation without
  inventing an HIR: compatible guards preserve the source contract through `Refines`, invalidation advances the block
  version and drops assumptions, and a fresh install requires a refining contract. Compile-time examples cover the
  `corpus/jit` fixture shapes; [YJIT.md](YJIT.md) and ADR 0011 separate what is proved from runtime hypotheses.
- `lean/Tartan/Tests/ZjitFixtures.lean` states one `fixture_<stem>` theorem for every `corpus/jit` program in the
  modelled ZJIT slice, covering Fixnum, String, Hash, BoolExact, heap-class membership and a side exit after `test`;
  the `TartanTests` Lake target compiles all 17 without `sorry` or custom axioms, and `spec/tartan/zjit_fixtures_spec.cr`
  requires a theorem for every `corpus/jit` fixture stem.
- `scripts/yjit_fixtures.rb` runs every `corpus/jit` fixture under YARV and YJIT, requires a matching
  `fixture_<stem>` theorem in `lean/Tartan/Tests/YjitFixtures.lean`, checks that YJIT compiled the program, and reports
  any YARV/YJIT fingerprint difference as a candidate with a repro. The jit-diff CI job runs it after the engine
  comparison and checks Ruby 3.4 and 4.0; a Ruby leg without YJIT reports the fixture wiring check instead of failing
  the build.
- `scripts/zjit_fixtures.rb` generates a real HIR dump for every `corpus/jit` program with `--disable-gems`, audits
  each one with `tartan zjit-audit`, and skips the runtime check when the Ruby build has no ZJIT. The ZJIT CI job runs it
  on Ruby 4.0 and never commits captured dumps.

### Changed

- The README command reference puts every command under its own subheading with examples and short descriptions, and
  the inline architecture diagram matches its source diagram so GitHub renders it again.

### Limitations

- The YJIT model is a Lean slice of the abstract-type and block-version rules, not a dump-extracted proof about the
  runtime JIT; YJIT exposes no guard-type dump, so fixture cases map to the model by hand.
- The ZJIT fixture theorems state type-membership and side-exit properties in the straight-line slice; they do not
  extract live dumps or model control-flow merges, object shapes, invalidation or code generation.
- The YJIT and ZJIT fixture runners compare behaviour and require compilation; they do not pin exact compiled or
  invalidation counters across Ruby versions, and ZJIT candidates are triage leads rather than proofs.

### Measured

`crystal spec` reports 595 examples with 0 failures, `./bin/ameba` 129 files with 0 failures, `lake build` completes 77
jobs with `lake lint` passing, and `./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.4]`.

## [0.2.4] — 2026-12-20

This release bounds resource use, converts RBS and Sorbet signatures into declarations, adds a source-to-IR fidelity harness and publishes a triage pass over real C and ZJIT inputs.

### Added

- A source-to-IR fidelity harness (`spec/support/fidelity_harness.cr`, `spec/tartan/fidelity_spec.cr`) compares
  hand-written outlines of branches, calls, blocks, exceptions, loops, multiple assignment and cutoffs against the
  translator output, runs mutation cases for a dropped branch, widened type or dropped call, and checks the Crystal and
  Ruby corpus in `crystal spec`. [FIDELITY.md](FIDELITY.md) records its coverage and limits.
- Verification now enforces configurable size limits with safe defaults: `TARTAN_MAX_IR_NODES` (100,000 expression
  nodes per method) and `TARTAN_MAX_PROOF_BYTES` (4 MiB per emitted module). An over-limit method becomes a
  `tartan.search_limit_exceeded` cutoff before Lean starts, and the runner refuses to spawn Lean for an oversized
  module file; `0` disables a cap.
- Contract manifests and declaration documents are validated as untrusted input before use: byte size
  (`TARTAN_MAX_IMPORT_BYTES`, 4 MiB), entry count (`TARTAN_MAX_IMPORT_ENTRIES`, 10,000), type nesting depth
  (`TARTAN_MAX_TYPE_DEPTH`, 64), empty names or types, arity/parameter mismatches, duplicate keys and invalid purity
  tokens are rejected with a contract error.
- `tartan declarations PATH...` converts `.rbs` and Sorbet `.rbi` files, or directories walked recursively, into a
  schema_version 1 declarations document. It maps primitives, unions, optionals, generics and tuples, recovers Sorbet
  parameter kinds from the Ruby `def`, and reports unsupported constructs such as overloads, block types and
  intersections as diagnostics instead of widening them to `untyped`.
- Declaration type parsing accepts `top` and `bot` and parses unions nested inside generic arguments, tuple elements and
  nilable types.
- [AUDIT-TRIAGE.md](AUDIT-TRIAGE.md) records a triage pass over pinned CRuby 4.0.3 sources, the json 3.3.1 and msgpack
  1.8.3 C extensions, and two locally generated ZJIT HIR dumps. `c-audit` now recognizes the uppercase inline
  accessors and macro targets from real CRuby headers (`RSTRING_LEN`, `RSTRING_PTR`, `RARRAY_PTR`, `rb_array_len`),
  and `spec/fixtures/cruby_c/inline_accessors.c` pins that pattern.

### Limitations

- Size limits and declaration validation reject structurally invalid input; contract accuracy remains the caller's
  responsibility.
- The declaration converter supports a subset of RBS and Sorbet and reports overloads, block types and intersections as
  diagnostics rather than widening them to `untyped`.
- The fidelity harness checks selected source shapes against hand-written outlines; it does not prove the translator.
- The C and ZJIT audits remain triage tools over narrow subsets, with false positives where constructors, caller
  dispatch or class checks establish a type.

### Measured

`crystal spec` reports 593 examples with 0 failures, `./bin/ameba` 127 files with 0 failures, and
`./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.3]`.

## [0.2.3] — 2026-12-20

This release hardens the runner and the stores, makes the pinned toolchain reproducible, and states what a proof covers. No Lean theorem or IR shape changed.

### Added

- The Lean compiler runs with `--memory=4096`, enforced by Lean itself on every platform. `TARTAN_LEAN_MEMORY_MB`
  changes the cap and `0` disables it; the limit is passed before Lean starts, so a runaway proof hits Lean's memory
  check instead of growing until the machine swaps.
- `scripts/bootstrap_lean.sh` reads `lean/lean-toolchain`, installs elan and the pinned Lean toolchain, and supports
  `--check` and `--offline` modes without running `lake build`.
- `scripts/check_docs.sh` runs the CLI examples marked `docs-check` in `README.md` and checks that `COVERAGE.md` has
  a table row for every cutoff reason; CI calls it after building the binary so documentation cannot rot silently.
- `README.md` gains a "What a proof covers" section: `proven` is a claim about the canonical IR under the recorded
  premises, and the frontend, translator, serializer and emitter are part of the trusted base.
- `CERTIFICATES.md` states that `cert_id` is a content hash, not a signature, and that provenance needs a trusted
  channel.

### Changed

- `THREAT-MODEL.md` records the memory cap, the trusted translation boundary and the pinned dependencies that decide a
  verdict: `shard.lock`, the Batteries commit and Lean toolchain, prism 2.2.0, the CRuby fixture release and CI
  clang-14.
- The proof cache and certificate store set their root and entry directories to mode `0700`, so another local user
  cannot read stored verdicts or bundles by default.
- `tartan doctor` requires the C compiler and the pinned prism cache only in a source checkout. A released binary
  links prism statically and reports those tools as optional, so a clean machine with Lean and lake passes without a
  Crystal build environment. Clang is optional outside a checkout and the C audit reports its own error when it is
  absent.
- The README describes declaration input as a JSON document rather than direct RBS or Sorbet parsing.
- The development shards move to Catalyst 0.16.0 (ameba and ameba-method_length already matched their latest releases).
  `CAT-038` is enabled at warning, the four Hashes it flagged are pre-sized, three unused private helpers are gone, and
  `.catalyst.yml` records which Catalyst rules are gated and which stay off as noise.

### Limitations

- The memory cap is Lean's own check, not an OS rlimit: a process that ignores Lean's limit is not killed by the kernel.
- The install branch of `scripts/bootstrap_lean.sh` is not exercised on CI; only `--check` and `--offline` are tested
  there.
- `proven` still assumes the translation from source to canonical IR is correct; that boundary is documented but not
  proved.
- The libclang decision remains deferred to the C frontend work; `tartan c-audit` shells out to the Clang driver.

### Measured

`crystal spec` reports 562 examples with 0 failures, `./bin/ameba` 115 files with 0 failures, and
`./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.2]`.

## [0.2.2] — 2026-12-19

This release adds the first ZJIT frontend: an audit of the HIR dump printed by Ruby 4.0's ZJIT, plus a Lean model and
theorem for the straight-line instruction subset the audit reasons about.

### Added

- A ZJIT HIR parser and audit (`tartan zjit-audit`) reads Ruby 4.0.3 `--zjit-dump-hir` dumps into functions, blocks
  and typed instructions, and reports type-rule mismatches as bug candidates with source locations and repro commands.
  The specs build their dump in memory, so no captured dump is checked in.
- `Tartan.ZJIT` models a straight-line HIR subset and proves `step_sound` and `program_sound` without `sorry` or custom
  axioms; `ZJIT.md` and ADR 0010 record the instruction rules, limits and candidate triage.
- `tartan zjit-audit` accepts `--format text|json`, exits 0 when no candidate is found, 1 when at least one candidate
  is reported and 2 for parse or option errors, and the command list in `tartan --help` includes it.

### Changed

- The CLI routes `c-audit` and `zjit-audit` through one audit entry point and keeps the existing error handling for
  unknown options, missing values and empty input paths.

### Limitations

- A candidate is triage material for a repro, not a proof that ZJIT is wrong. The Lean theorems cover only the modelled
  straight-line subset, not the whole optimizer.
- The model excludes control-flow merges beyond a single straight-line list, block-call edges, object-shape guards,
  patch-point invalidation, side-exit snapshots and code generation.
- The parser reads the Ruby 4.0.3 text dump format, so a format change in a later Ruby release needs a parser update.
- CI parses synthetic dumps but does not run a real ZJIT dump, because ZJIT is not present in the Linux Ruby builds used
  by the workflow.

### Measured

`crystal spec` reports 557 examples with 0 failures, `./bin/ameba` 114 files with 0 failures, and
`./scripts/measure.sh --check` still matches the numbers quoted in `[0.2.1]`. `lake build` completes 71 jobs,
`lake lint` passes, and `#print axioms` reports only `propext` and `Quot.sound` for the two ZJIT theorems.

## [0.2.1] — 2026-12-19

This release adds the first CRuby C frontend: an audit of the type guards CRuby
requires before touching array and string payloads, built from Clang's JSON AST
and linked to RBS-derived declarations.

### Added

- A CRuby C audit frontend (`tartan c-audit`) reads Clang's JSON AST into a small LowIR of functions, calls, type checks
  and field accesses, and reports `RARRAY_LEN`, `RARRAY_PTR`, `RSTRING_LEN` and `RSTRING_PTR` uses that lack a preceding
  `RB_TYPE_P` or `Check_Type` guard. `tartan doctor` now checks for the Clang driver as well, and `scripts/lint_c.sh`
  runs strict compiler warnings over the C fixtures.
- The C parser handles loops and records unsupported statements (`switch`, `goto`, indirect `goto`) as per-function
  `cutoff.unsupported_syntax` events. A CRuby 3.4.5 subset fixture covers real bodies from `array.c`, `string.c`,
  `hash.c`, `numeric.c` and `vm_insnhelper.c`, and CI pins `clang-14` on Linux.
- `tartan c-audit --declarations PATH` links C function symbols to RBS-derived declarations; JSON output exposes the
  linked contract return type, and the C frontend uses linked parameter and return types instead of `Top`. A signature
  whose parameter count does not match the C function is not linked.

### Changed

- Guard tracking follows negated conditions, early returns and loop
  conditions. `if (!RB_TYPE_P(x, T_ARRAY)) return;` protects the statements
  after the `if`, `while` and `for` conditions protect their bodies, and a
  `do-while` body is checked before its condition.

### Limitations

- The C audit is a static guard check, not a Lean proof: a missing guard
  becomes a `cutoff.unsupported_syntax` event and the C frontend never turns a
  finding into a proved obligation.
- The CRuby corpus is an adapted standalone subset with stub headers rather
  than full CRuby translation units.
- Parsing uses the Clang driver's JSON AST rather than an in-process FFI to
  `libclang`; the driver and `libclang-14-dev` are pinned on Linux CI.

## [0.2.0] — 2026-12-18

This release adds the first axiom-free Lean model of CRuby values and heap
headers and corrects the roadmap wording around the two planned JIT frontends.

### Added

- `Tartan.CRuby` models `VALUE` immediates, `RubyType` tags, `RBasic`, `RObject`,
  `RArray` and `RString`, with `RB_TYPE_P` and `Check_Type` decisions, array and
  string length accessors, and freezing and reshaping operations.
- Heap state is represented by `Heap` and the explicit runtime hypothesis
  `HeapInvariant`, which requires every live object's `(shapeId, klass)` pair to
  be present in the shape table. Live-set filtering and freezing every live
  object are proved to preserve that hypothesis.
- Heap values and immediate tags are linked to the existing `LowTy`/`Refines`
  algebra, and `lean/Tartan/Tests.lean` exercises the new operations and
  preservation theorems.
- ADR 0009 records the modelled slice and the runtime assumptions left outside
  it.

### Changed

- `README.md` and the architecture diagram now describe the planned frontends
  separately: YJIT abstract types with guards and block versions, and ZJIT HIR.

### Limitations

- The CRuby model is abstract: it does not model the concrete `VALUE` bit
  layout, C struct offsets, ivar storage, string and array buffers, allocation,
  mark/sweep reachability, exceptions or method dispatch.
- `HeapInvariant` is an input hypothesis about a heap snapshot, not a theorem
  about CRuby's garbage collector.
- Neither the YJIT nor the ZJIT frontend is implemented by this release; the
  change only records the intended split.

### Measured

`crystal spec` reports 549 examples with 0 failures, `./bin/ameba` 110 files with
0 failures, and `./scripts/measure.sh --check` still matches the numbers quoted
in `[0.1.17]`. `lake build` and `lake lint` pass, and the C audit adds no Lean
axioms.

## [0.1.18] — 2026-12-18

This release makes the daemon usable from a project outside the TARTAN checkout: the Lean project can be named
explicitly, and a check that would need Lean without a project reports a toolchain error instead of letting `lake`
fetch a toolchain.

### Added

- `tartan server --workspace DIR` names the Lean project root. The directory is validated before the daemon binds,
  and `SERVER.md` records that a relative `path` parameter still resolves against the daemon's start directory.
- `spec/tartan/cli_spec.cr` and `spec/tartan/diagnostics/verifier_spec.cr` cover the workspace flag and the
  fail-fast report; existing test workspaces now carry a `lakefile.lean` marker.

### Changed

- `Diagnostics::Verifier` checks the workspace for `lakefile.lean` or `lakefile.toml` after the proof cache lookup
  and before starting `lake`. A directory without a project produces one `tartan.toolchain_error` that names the
  directory and exits with code 2. A method settled without Lean still reports its own cutoff first.
- `README.md` documents `--workspace`, absolute `path` values and the fail-fast behavior.

### Limitations

- `--workspace` names the Lean project directory, not the checkout root; omitting it keeps the previous detection
  order (`lean/` when it holds `lakefile.lean`, otherwise the working directory).
- A workspace without a lakefile is refused even when a user arranged `LEAN_PATH` by hand, because the runner
  clears the environment before invoking Lean.

### Measured

`crystal spec` reports 536 examples with 0 failures, `./bin/ameba` 106 files with 0 failures, and
`./scripts/measure.sh --check` still matches the numbers quoted in `[0.1.17]`.

## [0.1.17] — 2026-12-18

This release closes the cross-cutting set: the hot paths have a recorded budget the CI checks, the daemon's two
resource limits can be configured and refuse work over capacity, and the emitter no longer lets a hostile method or
parameter name break out of the generated Lean.

### Added

- `scripts/benchmark.sh` times a cold `lake env lean` compile, cold and cached `tartan verify`, plain translation and
  a cold `tartan coverage` over the Crystal corpus, each the median of `BENCHMARK_REPEATS` (default 5) runs after one
  warm-up. `--check` compares the medians against `scripts/benchmarks.txt` and runs in the coverage CI job; the README
  and `spec/tartan/benchmark_spec.cr` carry the measured numbers and the budget shape.
- `TARTAN_MAX_REQUEST_BYTES` and `TARTAN_MAX_INFLIGHT` let a deployment change the daemon's request-line cap and
  in-flight limit without a rebuild; unusable values keep the defaults (8 MiB, 8). A request that finds no slot is
  answered with `-32005` and the connection stays open.
- `spec/tartan/backends/lean4/emitter_identifiers_spec.cr` emits hostile method and parameter names, checks every
  identifier against Lean's grammar and keyword list, and compiles the hostile module through `lake env lean` when
  lake is on PATH.

### Changed

- The emitter header breaks both `/-` and `-/` in the source method name so a name cannot close the block comment and
  inject commands. Identifiers now start with a letter or `_`, a bare `_` maps to `__`, colliding parameters get a
  numeric suffix, and a parameter named `_h1` no longer collides with the first premise binder.
- `SERVER.md` documents the two environment variables and the `-32005` code; `THREAT-MODEL.md` records the in-flight
  cap and the slot release on timeout.

### Limitations

- The Lean process still has no memory limit and no filesystem or network isolation.
- A timed-out verification releases its daemon slot while the Lean process keeps running, so live Lean processes can
  exceed `TARTAN_MAX_INFLIGHT` by the number of timed-out checks.
- Header sanitization covers the single-method emitter header only; contract and hypothesis text still reaches the
  theorem statement through the contracts layer.
- Benchmarks are wall-clock budgets calibrated on a laptop, so a slower runner means re-measuring with the reason
  recorded in `scripts/benchmarks.txt`.

### Measured

`crystal spec` reports 533 examples with 0 failures, `./bin/ameba` 106 files with 0 failures,
`./scripts/measure.sh --check` still matches the numbers quoted in `[0.1.13]`, and `./scripts/benchmark.sh --check`
passes with every metric within budget.

## [0.1.16] — 2026-12-18

This release lets a socket client ask about one method instead of a whole file, closes the paths where a bundle or a
compiler process could reach outside its own directory, and turns the canonical-form rules into tests. `tartan doctor`
also reports what a source build needs.

### Added

- The daemon answers `verify_method` with one report, its types and the method's own cutoffs for a symbol in report
  spelling, and `infer_method` with the declared and inferred types alone and no Lean run. A symbol the file does not
  produce is `-32602`, not an empty result.
- `tartan doctor` checks a C compiler and the pinned `.cache/prism/2.2.0` archive, so a source build fails with the
  missing piece named instead of a linker error.
- `THREAT-MODEL.md` records the assets, the limits in place and the gaps that remain, and
  `docs/adr/0008-canonical-ir-and-determinism.md` records the canonical-form guarantees that
  `spec/tartan/determinism_spec.cr` now checks.
- `COVERAGE.md` gives an example for each cutoff reason, and `coverage_spec` rejects a new reason without a row.

### Changed

- The Lean compiler runs with a cleared environment that holds only `PATH`, `HOME`, `TMPDIR`, `ELAN_HOME` and a C
  locale, so tokens, proxies and `TARTAN_*` overrides no longer reach it.
- A certificate manifest entry is resolved through `bundle_path`, so `..` and any non-plain name fail the check instead
  of being read.
- `release.yml` verifies every published checksum before creating a release.

### Limitations

- The Lean process has a deadline but no memory limit and no filesystem or network isolation; the threat model lists
  the rest.
- `infer_method` re-translates the whole file for each call.
- The determinism tests cover permutations of a representative type set, not arbitrary recursive types.
- `libclang` is not checked because the C frontend that would use it is not in the tree yet.

### Measured

`crystal spec` reports 524 examples with 0 failures, `./bin/ameba` 104 files with 0 failures, and
`./scripts/measure.sh --check` still matches the numbers quoted in `[0.1.13]`.

## [0.1.15] — 2026-12-17

This release makes the daemon answer for the resources a client spends on it. A request line is capped, and a
verification that runs too long ends as an error the client can recognize instead of a socket it has to abandon.

### Added

- A request line is capped at 8 MiB. A longer line is drained to its newline and answered with JSON-RPC error
  `-32600`, and the connection stays open for the next request.
- `verify` takes an optional `timeout_ms`. When the deadline passes the daemon answers error `-32000` naming the
  limit, through `Server.run_with_deadline`, which is public so the path can be tested without Lean.

### Limitations

- The deadline bounds the wait, not the work: a Lean run cannot be cancelled, so the check keeps going after the
  error is sent and its proof still reaches the cache.
- The line cap is a constant, not a setting.
- The Lean subprocess still inherits the daemon's environment, and the proof cache paths are not yet confined.

### Measured

`crystal spec` reports 512 examples with 0 failures, `./bin/ameba` 103 files with 0 failures, and
`./scripts/measure.sh --check` still matches the numbers quoted in `[0.1.13]`.

## [0.1.14] — 2026-12-17

This release lets a socket client annotate a file from the answer that proved it. The daemon's verification result
now carries the types behind each verdict, so a client such as `docscribe-tartan` can replace a fallback `Object`
from the same response that proved the method, without a second `tartan ir` call. What is proved does not change, and
the report schema stays at `version: 2`.

### Added

- A verification result carries the method's types. Each entry in `reports` from `tartan server` gains a `types`
  object: `params` as `name` and `type` pairs, `return_type`, and `inferred_return_type` from the body, all in the type
  encoding `tartan ir --format json` uses. `IR::Serializer.dump_types` writes it from the translated method, and a
  verify
  entry keeps that method beside its report. The synthetic `<file>` entry has no `types`, so a client can tell a file
  that never parsed from a method that was translated. `SERVER.md` documents the field.

### Limitations

- The types are socket-only. `tartan verify --format json` is unchanged: a client that runs the CLI still pairs `ir`
  output with the report by symbol.
- A cutoff symbol has a report and no `types`, because no method reached the IR to name a type.

### Measured

No new measurement is taken here. The repository numbers quoted in `[0.1.13]` stand, and
`./scripts/measure.sh --check` still matches them.

## [0.1.13] — 2026-12-16

This release follows the program further before it guesses. A field is read from the constructor that establishes it,
a global from the file that wrote it, `self` from the class that owns the method, a class constant as the class it
names, and a write through an index chain back to the collection it widens. Ruby `while` and `until` reach the IR, the
Crystal frontend stops refusing a file for declarations that say nothing about a method's body, and a translator bug
costs one method instead of the whole file. No false proof is introduced: the corpus gate keeps `refuted` at 0.

### Added

- A field is answered from the class's `initialize`. `@count` read in `report` used to be `Top` when only the
  constructor wrote it; the constructor is the method that establishes every object's fields, so its writes seed a
  class-wide table and a later reader answers from it. A write in the reading method still wins.
- A global crosses files. `tartan coverage` threads one globals table through the file list in argument order, so a
  `$level` written in one file answers a read in the next. Repeated writes union instead of narrowing each other, and a
  stateful call still clears what the current method learned.
- `self` has a type. A declaration may say `return_type: "self"`, and the frontend resolves it to the owning nominal
  (`Set#merge` means `Set`) before Lean sees it; the kernel type algebra needs no new constructor.
- A method that returns a class constant is typed. A file-defined class or module read as a value answers its own
  nominal name instead of `Top`, so `def builder; Builder; end` is `Builder`.
- Each target of a positional multiple assignment gets its own type. `a, b = 1, "two"` is `a : Int, b : String` rather
  than both `Int | String`.
- `while` and `until` are translated. Both lower to `IR::Loop`, with the nil-or-body static type and the loop's local
  assignments merged back into the method.
- A write through an index chain widens the base collection. `h[:a][:b] = v` walks the chain down to the slot and
  rebuilds the hash bottom-up, including an empty literal; `obj.items[:k] = v` stays a documented limit.
- A write against a declared shape is reported. Widening a parameter declared `Hash(Symbol, Integer)` emits
  `cutoff.declared_shape` with the old and new shape in the message, and coverage gains that reason key.
- `cert --check` verifies freshness. The checker re-reads `lean/Tartan` and `contracts/<language>/core.json` and
  compares them with the stored TCB hashes; a mismatch exits `3` and prints the stale hashes, while structural damage
  stays exit `1`.
- Declaration usage is visible in every format. A verify report carries an optional `declarations` object with the
  unused count and the missing and declined symbols; a declaration whose owner is in the file but whose method is
  absent becomes `tartan.declaration_missing` on a synthetic `<file>` report.
- The Ruby `while` and `until` nodes leave the unsupported subset, and the Crystal adapter ignores `require`,
  annotations, `lib`/`fun`/external variable bindings and visibility modifiers instead of cutting the file.
- `scripts/measure.sh` prints every repository number quoted in the docs with the command that produced it,
  `scripts/measurements.txt` stores the expected values, `--check` names the row to update, and CI runs that check.

### Changed

- A declaration that visibly contradicts the body warns. When the inferred type is disjoint from the declared return
  type, the CLI prints both types; the verdict and exit code do not change. An ordinary widening stays silent.
- A typed setter teaches its reader. `def name=(value : String)` or a declaration signature for the setter gives
  `attr_reader :name` the parameter's type even though the body is not a literal assignment.
- The declaration lookup order is documented: source annotation, then imported declaration, then the body's inferred
  type. A declaration answers callers even when the body would produce another type.
- A translator bug costs one method. An `InternalError` while translating a `def` becomes a cutoff on that symbol with
  the detail in its message, and the rest of the file still reaches the IR. In `tartan coverage`, a file that cannot be
  parsed or translated becomes one `<file>` cutoff entry and the other files are still reported.
- Coverage schema moves from `3` to `4` for the new cutoff reason. The repository baseline and the documents are
  migrated; `from_json` still reads an older baseline because it recomputes the summary from the methods array.
- The prism decoder has a reference again. A Ruby fixture compares the serialized tree with Prism 2.2.0's own parse
  output over the corpus and sample files, filtered through a schema generated from the decoder's node table, and CI
  installs Ruby 3.4 with `prism` 2.2.0 for it.

### Fixed

- An `||=` whose slot was `nil` no longer keeps `nil` in the result. `@value = nil; @value ||= "text"` is `String`,
  because the branch that skips the assignment can only be taken when the old value was `nil`. A truthy old value keeps
  its own type instead of joining the new one.
- A declaration for a method that becomes a cutoff is no longer reported unused; the signature was read before the
  cutoff, and the report now remembers it.
- A generic declaration parses every argument. `Hash(Symbol, Integer)` used to become a `Hash` with one comma-joined
  argument; the parser now splits the argument list on commas.
- A translator failure on sorbet-runtime no longer ends the file. `old_included = ...replace_method(...) do |arg|
  old_included.bind_call(self, arg) end` read the name before the assignment bound it; the translator now pre-binds
  assignment targets and converts the failure into a per-method cutoff.

### Limitations

- The state model is single-threaded and ordered by the file list given to `tartan coverage`. A global assigned at file
  top level rather than inside a method is not exported, and a class field is learned only from the same file's
  `initialize`.
- A declared shape is checked only for method parameters typed by annotation or declaration; other declared locals are
  not tracked. Chain writes need literal index keys and prefer local-variable chains, because an opaque call clears
  instance-variable types before the write is recorded.
- Only `while` and `until` are translated in the Ruby frontend. `next`, `break`, splat arguments, `yield`, `super`,
  class variables and regexp back-references stay cutoffs whose message names the construct.
- The Crystal frontend gains only the mechanical declarations; macros, type declarations and path assignments remain
  cutoffs.
- A certificate says nothing about the compiler binary or the Ruby runtime, only about the core and contract files it
  hashed. `cert --check` must run in a checkout that still has `lean/` and `contracts/`.
- The prism comparison needs Ruby with `prism` 2.2.0; a machine without it skips the comparison through the spec's
  guard.

### Measured

Repository numbers are re-measurable with `./scripts/measure.sh` and checked by `--check` in CI. External numbers are
dated snapshots taken with `./bin/tartan coverage <path> --format text` on the date beside them.

- The repository gate holds: 12 methods, 8 proven, 0 conditional, 2 refuted, 2 cutoff, ratio 0.6667, with
  `cutoff.missing_contract` 1 and `cutoff.unsupported_syntax` 1. The new `cutoff.declared_shape` key is present at 0.
- The corpus matches: `corpus/crystal` 7/7 and `corpus/ruby` 3/3.
- The Crystal stdlib sweep keeps 1,308 methods and 19,980 cutoff lines: the newly ignored nodes were file-level
  cutoffs, not lost methods, so the method count does not move.
- Reading the failing sorbet-runtime file now yields 21 methods instead of aborting the run; the remaining cutoffs are
  legitimate `missing_contract` refusals.

## [0.1.12] — 2026-12-15

This release changes how an answer leaves the tool rather than how it is reached. Three changes: the proof cache can
be inspected and trimmed and no longer keeps a verdict obtained before the Lean core was built, the verifier runs as a
long-lived JSON-RPC daemon on a unix socket, and every command speaks a format a caller can parse, including SARIF for
editors. No construct enters the translated subset here, so the corpus counts stay where v0.1.11 left them.

### Added

- The verifier serves over a unix socket. `tartan server [--socket PATH]` speaks newline-delimited JSON-RPC 2.0
  (`protocol` 1), with `ping` and `verify` methods; `verify` takes a path, or source text plus `language`, and optional
  declarations, and answers `{file, exit_code, reports, cutoffs}` where every `reports[i].report` is the same object
  `tartan verify --format json` writes. A batch array answers in order, and CLI and daemon run the same `Tartan::Verify`
  code, so their diagnostic codes cannot drift. The socket is `$TARTAN_SOCKET` or `$XDG_CACHE_HOME/tartan/tartan.sock`,
  mode `0600`; a stale socket file is replaced, a live one refuses the bind, and `SIGINT`/`SIGTERM` remove it on exit.
  No pid file is written. `SERVER.md` documents the protocol.
- The proof cache can be inspected and trimmed. `tartan cache stats` prints the directory, entry count, size and oldest
  entry; `tartan cache prune --older-than DAYS` and `--max-size SIZE` (K/M/G read 1024-based) delete by age and then
  oldest-first, and no flags delete nothing. Both accept `--format json`. Certificates live in their own store, so
  pruning the proof cache never touches a released certificate.
- Diagnostics are available as SARIF 2.1.0. `--format sarif` is accepted by `verify`, `ir`, `coverage` and `premises`;
  `verify` writes one log per run covering every method and cutoff of the file. `ruleId` is the diagnostic code or the
  cutoff reason token, cutoffs carry their hint and source span, and open premises are notes.
- Every command now has `--format` and `--help`. `verify`, `ir`, `coverage` and `premises` take `text`, `json` or
  `sarif`; `corpus`, `cert`, `lean`, `cache stats`, `cache prune` and `doctor` take `text` or `json`; `server` takes
  `json`. Every JSON document carries a version field: the verify report stays at `version: 2`, `premises` gained
  `version: 1` together with the new `corpus`, `doctor`, `cache`, `lean` and `cert --check` documents, and `coverage`
  remains at `schema_version: 3`. `DIAGNOSTICS.md` lists them.
- Cutoff events carry a hint. `IR::CutoffReason#hint` gives one actionable line per reason; the CLI prints it under the
  cutoff on stderr, `coverage` prints it under each event in text mode, and SARIF carries it in the rule and result
  properties.

### Changed

- A verdict is cached only after the Lean core was built. `Tartan::Cache.built?` checks for
  `<workspace>/.lake/build/lib/lean/Tartan.olean` instead of classifying failures by their error text, and
  `storable?` requires that build fact and no `tartan.toolchain_error` diagnostic. A run that produced a parseable
  Lean message from an unbuilt `lean/.lake` used to be stored under `lean.error`; it no longer is. The cache schema is
  bumped to `3`, so entries written under `2` are not read.
- `tartan server` and `tartan cache` are real commands now; no CLI command is left as a placeholder.

### Limitations

- No syntax or inference is added: gem corpus cutoffs, stdlib cutoffs and the docscribe figures match v0.1.11.
- The daemon is local only: unix socket, no TCP, no authentication beyond the `0600` socket permissions, and no C-ABI
  embedding. The protocol has no per-request timeout and no cancellation; batch requests are processed in order.
- Cache trimming is manual; storing never evicts. Prune removes files from the proof cache directory and leaves the
  certificate store alone.
- SARIF locations reproduce the path the diagnostic prints: a relative path stays relative and an absolute path stays
  absolute in `artifactLocation.uri`.
- `tartan cache --format json` is accepted by the `stats` and `prune` subcommands, not before the subcommand.

### Measured

Every number in this file is a snapshot taken at its release. Repository numbers can be re-measured with
`./scripts/measure.sh` (and checked with `--check`); numbers for external projects such as docscribe were
taken with the `./bin/tartan coverage <path> --format text` command on the date recorded beside them.

- The daemon batches better than spawning the binary. On the 76 docscribe library files (1,253 method reports) a cold
  batch after the cache schema bump took 128.426 s; a warm batch on one connection took 0.298, 0.285, 0.268 and
  0.265 s, against 0.60, 0.62 and 0.60 s per separate `tartan verify --format json` run (about 2.2 times slower). The
  single batch response line was 842,688 bytes.
- Corpus figures are unchanged from v0.1.11: 21,241 gem files reach the IR with 134,725 methods and 141,819 cutoffs;
  the 57 gated `lib/ruby/3.4.0` files keep 1,057 methods and 1,308 cutoffs; on the docscribe library, without
  declarations 305 methods are proven, 10 conditional, 1,064 cutoff with 18 assumptions (ratio 0.2212), and with the
  declaration document 370 proven, 9 conditional, 1,000 cutoff with 26 assumptions (ratio 0.2683); 0 refuted.

## [0.1.11] — 2026-12-14

This release follows a value to where it really comes from, and a write to where it really lands. Eight changes, each
about a claim that was wider than the program: a reader answered `Top` for a collection the class builds in
`initialize`, a prepended module took a call it never defined, `Foo.new` ignored the class's own `self.new`, a keyword
parameter was bound by the position the document listed it in, a write into a collection left the old element type
behind, a hash knew its values but not its keys, a constant assigned by its path was refused, and a hash answered with
a value for a key it could not hold. No construct enters the translated subset here; every change makes an answer that
already existed narrower and truer.

### Added

- A reader is answered from the collection its class builds. `attr_reader :items` with `@items = []` in `initialize`
  used to answer `Top`, because only literal assignments were recorded; a collection literal names the value, so it is
  recorded too. Over the gem corpus that answered 4,841 of 136,295 accessor lookups before and 20,785 after, and turned
  529 methods from `Top` to a type.
- A hash names its keys as well as its values. A literal carries `Hash[Key, Value]`, the shape an imported document
  already spells; `keys` answers the key type, `key?` and `include?` a `Bool`, `h[k]` and `dig` the value or `nil`, and
  a block over `each`/`each_pair`/`map`/`select` gets the key and the value. Mixed keys carry the union, so
  `{a: 1, "b" => 2}` is `Hash[String | Symbol, Int]` — what Ruby means — and each read is answered against both.
- A constant assigned by its path is read. `Config::MAX = 10` used to refuse the whole file; the file-level table now
  keys a constant by the name it is written with and by the path a caller spells, so `LIMIT = …` inside `class Config`
  answers `Config::LIMIT` as well, and the read carries the `ConstantValue` premise every constant read carries.

### Changed

- A write into a collection widens it, wherever the collection lives. `a[i] = v` widens an array's element type,
  `h[:k] = v` widens a hash's key and value, and both work through an instance variable: `@items = []; @items[0] = "x"`
  leaves `@items` holding strings. A collection the literal left empty takes the first write, while a slot already
  known to hold anything (`Top`) stays unknown rather than becoming the narrower new answer.
- A call is taken back from a prepended module only when that module defines the name. The rule used to be blunt — any
  `prepend` disabled same-file inference for the class — which discarded 2,238 answers in the gem corpus where no
  prepended module defined the method. The precise rule recovers 5 proofs there and loses none.
- A class's own `self.new` answers for the object it builds. `Foo.new` still means an instance of `Foo` — a stated
  assumption, since a class may replace `new` — but only when the file does not type `new` itself.
- A keyword parameter is bound by the name it is passed with, not by the index the document lists it in. A keyword the
  document does not name stays `Top`; a signature that lists a parameter as positional where the source writes it as a
  keyword (or the other way round) is declined, and the method becomes a cutoff.
- A key the hash cannot hold answers `nil`. `{a: 1}["x"]` used to be `Int | Nil`, as if a symbol-keyed hash might have a
  string key. `fetch` is deliberately left alone: a missing key there raises rather than answering `nil`.

### Fixed

- Two false proofs are closed. A document that listed `b:` before `a:` used to swap two keyword types, so a method could
  prove a promise its body broke; and a `def self.new` returning a string used to be assumed a `Foo`. Both now answer
  `refuted` or a cutoff instead of `proven`.
- A constant path assignment can no longer end the file. `cxx::LANGUAGE = v`, which is a method call on a local
  rather than a constant, produced a constant named by nothing and stopped the run with `cutoff symbol must not be
  empty`; it is a refusal with a reason now, and the rest of the file is verified.

### Limitations

- A write into a collection that already had a declared shape widens it rather than reporting the mismatch. The
  mismatch surfaces through the method's goal when the collection is returned, and nowhere when it is not.
- A write through a chain (`h[:a][:b] = v`) types the value but does not widen the base collection.
- A prepend whose target is a constant path is not followed.
- A `def self.new` with a rest parameter is not matched, because the same-file callee map is keyed by exact arity.
- Everything the previous release refused is still refused: splat arguments, `yield`, `while`/`next`, `super` without
  arguments, class variables, `class << object`, regexp back-references, and the index assignment `x[i] ||= v`.

### Measured

Nothing here translates a construct the previous release refused, so the method count does not move: over 21,241 gem
library files 134,725 methods reach the IR, as at v0.1.10, while cutoffs fall from 143,438 to 141,819. On the 57 gated
files of `lib/ruby/3.4.0` the count is unchanged at 1,057 methods and cutoffs fall from 1,315 to 1,308.

On the audited project (1,379 methods) the run without declarations still reports 305 proven and 10 conditional,
`proven_ratio` 0.2212, because these changes narrow answers rather than create them; with the project's declarations it
reports 370 proven (366 at v0.1.10), 9 conditional and 0.2683. The changes are measurable where the corpus has the
shape: the accessor table answered 4,841 → 20,785 lookups over the gem corpus, the prepend rule recovered 5 proofs in
the 66 files that prepend anything, and the hash key work turned 12 more methods from cutoff to proven over the 440
files whose types moved. No method lost a proof in any of those comparisons, and `refuted` stays 0 everywhere.

## [0.1.10] — 2026-12-13

This release adds no mapping. It makes the numbers true. Every count, verdict and premise this tool reported before it
was measured against a denominator that counted diagnostics, a cache that remembered a broken toolchain as if the
program were broken, and a premise that restated the goal it was meant to discharge. No proof was invented here; proofs
that already held simply stopped being hidden behind those three.

### Added

- An imported document may spell the Ruby types: `Integer` reads as `Int` and `Boolean` as `Bool`. An unknown name still
  becomes a nominal type, which is how a typo surfaces as a type nothing can satisfy — so the spellings a producer
  actually emits have to be known, and `Integer` was not.
- The Ruby manifest answers for `Array#any?`, `Array#include?` and `String#match?`. It used to carry the Crystal
  spellings of the same predicates — `includes?`, `starts_with?` — which no Ruby file calls, so the methods Ruby does
  call
  had no entry. On the audited project those three were 8 of the 16 call premises and are now answered: proven 328 →
  354,
  open premises 60 → 52. Each entry is an axiom in the trusted base, so the three are the ones a premise asked for and
  not a sweep of the predicate family.
- `tartan verify` on a source file reports every method. An obligation the emitter cannot write a proof for used to end
  the run at that method, so a file whose first method hit one reported a single verdict and the rest were never looked
  at.
- A contract table is the one its own runtime answers. Both tables were checked entry by entry against Ruby and Crystal:
  every method called on a sample receiver of the declared type, `responds_to?` asked first so a missing method is not
  mistaken for a wrong one, and the result compared with the declared type. Ruby's table lost the Crystal spellings
  (`String#includes?`, `starts_with?`, `ends_with?`, `Int#//`, `Float#//`) and gained `include?`, `start_with?`,
  `end_with?`; Crystal's gained `Hash#has_key?` (it has no `key?`) and corrects `Int#/` to a `Float`. A contract that
  names a method the runtime does not have is dead weight, and one that declares the wrong type is a false claim.
- A certificate records the contract table of the language the payload came from. `tartan cert` wrote the Crystal
  table's digest into every certificate, Ruby ones included, so the adapter string and the digest were provenance of the
  wrong table. The language comes from the payload's source extension, or from the provider of a premise.
- A constant built by `Struct.new`, `Class.new` or `Module.new` is typed as the class the constant names. It used to be
  an instance of `Struct`, which Ruby contradicts: the value is the class, and a read inside a method carried the false
  premise `ConstantValue ... (nominal Struct)`. A constant the initializer leaves `Top` makes no premise at all, and
  `tartan premises --format json` answers an empty report instead of a line of prose.

### Changed

- A coverage report counts each method once. The report held a diagnostic entry per event as well as a method entry, and
  the two named the same method differently — a cutoff event carried the bare name, a method entry the owner-qualified
  one — so `total_methods` was nearly twice the number of methods. The denominator is the number of methods again.
- A premise answers only for the call the body itself is. The frontend used to fill an unresolved call's type with the
  enclosing method's declared return, which made the premise name a receiver the callee never had (`Bool#strip` for a
  `Bool`-returning method) and restated the goal: 658 of 675 comparable premises on the audited project. A step towards
  the goal is now a cutoff, which is what the file actually supports.
- Cutoffs from `tartan verify` go to the error stream with the command as their label. They were on the output stream,
  where a `--format json` run had `tartan ir:` lines in the middle of its JSONL.

### Fixed

- A declaration without a body is no longer verified as a body. `def crystal_type_id : Int32` inside `struct Object`
  is implemented by the compiler; reading the empty body as `nil` refuted the declaration against its own return type.
  Nineteen declarations in the Crystal standard library were reported as `tartan.refuted_obligation`. They are now a
  cutoff, and `def reset : Nil; end` stays a body of `Nil`. This is a Crystal-only rule: an empty Ruby method really
  does return `nil`.
- The proof cache stores no verdict that a broken toolchain produced, and its schema moved to 2, so entries already
  poisoned are not read either. The cache key hashes the toolchain and the formal core but cannot see whether the
  libraries behind them are built, so a run that never reached Lean — a missing `lean/.lake`, a module that would not
  load, an absent `.olean` — wrote verdicts that a later, healthy run then replayed. The symptom was a release looking
  like it had lost its proofs: 2,574 entries, zero proven, in a quarter of a second.

### Limitations

- A premise still assumes the declared return for the call the method's body itself is: a method whose body is one call
  is answered for rather than proved. That is a bidirectional check, not a proof of the callee, and it stays until
  contracts supply one.
- Imported declarations raise proofs but do not by themselves discharge premises: the call premises they open name
  callees (256 distinct on the audited project) and both core manifests hold claims about the primitive receivers only,
  none of them covering those callees. Closing that gap is the next release, not this one.
- A constant that holds a class makes no claim, because the type language has no name for a class object. A method that
  answers with such a constant is a cutoff rather than a theorem about `Struct`.
- `Integer` and `Boolean` change no verdict on the audited project today, because the declarations' integer returns are
  not reached by the goals that matter. It is here so that a wrong type cannot surface later as a false refutation: an
  unknown spelling is a nominal, and a nominal is a type no body can satisfy.

### Measured

On the audited project (`docscribe`, 1,379 methods) the report no longer counts diagnostics: 275 proven, 27 conditional,
`proven_ratio` 0.1994 and effective 0.219, where the same run used to report 2,574 entries and 0.1068. With the
project's `sig/` declarations the premise fix turns 270 → 328 proven, `proven_ratio` 0.2088 → 0.2379, effective 0.2088
→ 0.2495, and open premises 1,070 → 77; the per-method census over the same 1,251 methods agrees (proven 270 → 328,
cutoffs
963 → 907, `tautological_premises` 203 → 15). The gated standard library is unchanged at 1,057 methods and 1,315
cutoffs, because this release translates nothing new: the gem corpus over 21,241 files is likewise unchanged at 134,725
methods and 143,438 cutoffs.

The later changes in this release move those numbers again, without a declaration document this time: 305 proven and 10
conditional of the 1,379 methods, 18 open premises, `proven_ratio` 0.2212 and effective 0.2284. The contract-table audit
is what moves them — Ruby's `include?`, `start_with?` and `end_with?` now answer, and `ceil`/`floor` answer `Integer`.

The later changes in this release move the same project again. Auditing the two contract tables takes the per-method
census over the 1,251 translated methods to 366 proven (from 328 at the premise fix), 9 conditional, 876 cutoffs and 23
open premises — down from 1,070 before the premise fix. `tartan premises` over the project's 76 library files finds no
violated constant premise, where the `Struct` typing produced 10. The Crystal standard library, 2,200 files, translates
1,308 methods with 21,125 cutoffs and refutes nothing, where the body-less declarations produced 19 refutations; its
cutoffs are frontend gaps (`VisibilityModifier` 2,803, `Require` 2,285, `LibDef` 1,342), not contract gaps.

## [0.1.9] — 2026-12-13

This release is not about the lines the frontend types correctly but about the lines it used to give up on: an
`alias`, a global variable, a `defined?`, a multiple assignment, a `||=`. Each is a line any reader of Ruby knows what
it means, and each used to turn the whole method into a cutoff.

### Added

- A method alias is a second name for the body it copies. `alias new old` records no method; a call to `new` resolves to
  `old` and answers with `old`'s declared signature when the file declares one, and with the type inferred from its body
  otherwise. An alias inside `class << self` names a class method. A later `def` of the same name takes the name back,
  because Ruby copies the body at the alias; a chain of aliases that loops answers `Top` instead of spinning.
- Global variables are typed. `GlobalRead` and `GlobalWrite` mirror the instance-variable expressions: a write records
  its value's type for the rest of the method, a read of a slot this method never wrote is `Top`, and a call that is not
  pure forgets every slot. `alias $new $old` reads and writes one slot.
- `defined?(expr)` is `String` or `Nil`. Ruby does not evaluate the argument, so TARTAN does not translate it either: an
  unsupported construct inside it cannot fail the method it sits in.
- A multiple assignment binds each name to a part of one value, so `a, b = 1, 2` leaves both names `Integer`. The parts
  are not tracked positionally, so `x, y = 1, "two"` leaves both names `Integer | String`: that is what could be in the
  name, and no tuple type is invented to say which part went where.
- The assignment operators are a read and a write. `@x ||= v` and `@x &&= v` write the union of what the slot held and
  what was assigned, so a read afterwards is right whether or not the right side ran. `@x += v` is the call `@x + v`
  would have been, typed through the operator's contract; an operator with no contract leaves the slot with what it
  held. All three cover a local, an ivar and a global.

### Changed

- `Phi` normalizes the union it builds. A phi of `Nil` and `Top` used to order the union as it was written rather than
  canonically, which is the kind of difference a cache key must not have.
- A method that aliases, reads a global or uses an assignment operator now has a different IR payload, so its cached
  proof is a miss once and is proved again.

### Fixed

- File-level cutoffs on the gated standard-library corpus fall from 176 to 22: what is left there is a constant path
  assignment, a class variable, `class << object`, `x[i] ||= v`, a shareable constant, a splatted multiple assignment
  and an `until`.

### Limitations

- A global a method never writes is `Top`, exactly as an ivar it never writes. Globals written in another file are
  outside the model, which is why a file cannot be judged alone when it reads one.
- The model stays single-threaded: two threads writing one global are one writer here.
- A multiple assignment with a splat, a nested group or an attribute write on the left is a cutoff, as are the index,
  constant, call and class-variable forms of the assignment operators.
- `defined?` answers `String | Nil` rather than the exact string, because the IR has no literal-string type.
- Still outside the subset: splat arguments, `yield`, `while`/`next`, `super` without arguments, class variables,
  `class << object`, constant path assignment and regular-expression back-references.
- No standard-library file translates fully yet. The closest are `openssl.rb` (one missing contract), `find.rb` (a
  splat and a `throw`) and `rdoc.rb` (a `gem` call and `expand_path`).

### Measured

On the 57 gated files of `lib/ruby/3.4.0`, counted with `tartan ir`: 918 → 1,057 methods reach the IR and cutoffs fall
from 1,460 to 1,315. Over 21,241 gem library files: 95,910 → 134,725 methods, cutoffs 149,188 → 143,524.

## [0.1.8] — 2026-12-12

This release is about what the types already know. A collection's literal carries its element type, so calls on it
answer from that instead of asking for a contract; and a verification whose inputs did not change no longer starts a
compiler.

### Added

- Container and constructor types. `array[i]`, `first`, `last`, `at`, `slice`, `pop`, `shift`, `min`, `max` give the
  element or `Nil`; `fetch` gives the element; `join` a string; `size`/`length`/`count` an integer; `empty?` a boolean;
  `to_a` the array back. A hash answers `[]`/`fetch` with its value type, `keys` with an array, `values` with an array
  of its values. A string answers `[]`/`slice`/`at` with a string or `Nil`, `chars`/`split` with an array of strings,
  `to_sym` with a symbol. `<<`, `push`, `unshift`, `append`, `prepend` and `concat` give the collection back, and
  `a[i] = v` evaluates to `v`.
- `Foo.new` is an instance of the class the name denotes, taken as a stated assumption because Ruby lets a class
  replace `new`.
- `raise` has the type with no values (`Bot`), so a method that only raises is not a cutoff.
- A proof cache. The key is the method's canonical payload, the pinned toolchain, the digest of `lean/Tartan` and the
  digest of the emitter sources compiled into the binary, so a changed contract, a signature, a core lemma or a change
  to how modules are written is a miss — nothing has to be remembered or bumped. A file whose methods are all cached
  runs no Lean at all, and `tartan cert` still compiles because the certificate records the axiom list.

### Measured

Over six application gems the number of methods stays at 1,558 while goals other than `Top` go 317 → 373; over Ruby
3.4.13's whole standard library methods stay at 11,458 while goals go 2,174 → 3,172. On docscribe with its signatures
imported, proven goes 228 → 239, open premises 1,480 → 1,229 and the effective ratio 0.1069 → 0.1176.

Cold and warm, on this machine: docscribe's 76 library files take 20.3 s then 0.21 s; the gating corpus run 2.38 s then
0.008 s; `tartan verify` on a small file 3.0 s then 0.014 s. Output is identical either way.

### Limitations

- `Foo.new` is an assumption, not a fact, and a class that replaces `new` with something else would be typed wrongly.
- `a[i] = v` is typed as `v` even when the receiver is unknown: that is Ruby's rule for the expression's value, but the
  write itself is not checked.
- A hash carries the type of its values only; a key read is checked by shape, not against the key's type.
- The cache has no eviction, so `~/.cache/tartan/proofs` grows with the number of distinct methods.
- Everything from 0.1.7 that is still not translated is still not translated: `@x ||= v`, `super`, splat arguments,
  method aliases, `yield`, `while`/`next` and multiple assignment.

## [0.1.7] — 2026-12-11

The release answers one question the previous one left open: when a method's body calls a method of the same file,
TARTAN reads that method's body and takes its type, so the obligation stops being a promise.

### Added

- Calls inside a file are typed from the callee's body. A receiver-less call and a call on `self` resolve against the
  file's own definitions, in passes until nothing new is learned. The answer is used only when that callee needed no
  premise and no cutoff of its own; otherwise the assumption would silently become a fact one level up. Mutual
  recursion keeps the premise, which the tautology rule then reports as a cutoff.
- `include` and `extend` lend their definitions. The chain is walked into the modules those modules include and the
  first definition along it answers, which is the order Ruby searches. A module named by a path (`include Deep::Inner`)
  resolves to the module the file defines under that path.
- `class << self` is translated: its definitions become class methods of the enclosing class, so a service object
  written entirely as a singleton body translates instead of yielding no methods.
- `attr_reader` is answered from the instance variable it reads when every literal assignment to that variable agrees on
  a type.
- A constant named by its path (`Math::PI`) is typed as the class the name denotes.
- `tartan premises` checks the open premises of a file against a running program, and `tartan coverage` reports the
  verdict split for Ruby as well as Crystal.

### Changed

- The callee map is keyed by class, name, arity and kind, so `A#value` and `B#value` no longer union and `def label`
  never answers `def self.label`.
- `COVERAGE.md` documents what the ratios mean on real code and why `proven` plus `conditional` is the number to
  watch.

### Fixed

- The emitter reserves Lean's own declaration keywords. A method named `show` or `private` emitted `def show := ...`,
  which Lean rejects, and `initialize` collides with the name Lean generates for `deriving` handlers. Both produced
  modules Lean could not parse, reported as `search_limit_exceeded` instead of being proved.
- A constant path that is not all constants (`foo::Bar`) is reported as a cutoff rather than reaching the translator as
  an error.

### Limitations

- A class that prepends a module gets no answer for a name it defines itself, even when the prepended module does not
  touch that name. Answering from the class's own body would name a method Ruby does not call.
- Mixins are followed to a depth of eight edges.
- A `Math::PI` value is `Nominal "Math::PI"`, not `Float`: it says what the name is, so a call on it still needs a
  contract.
- A reader over a variable assigned only through a setter with a parameter stays a cutoff.
- `@x ||= v`, `super`, splat arguments, method aliases, `yield`, `while`/`next` and multiple assignment are not
  translated yet. Each is recorded with its reason in `src/tartan/frontends/ruby/subset.cr`.

### Measured

Over 609 gems (20,747 library files): 117,508 methods reached, 19,029 goals other than `Top`, 7,399 open premises.
Over Ruby 3.4.13's whole `lib/ruby/3.4.0` (981 files): 11,458 methods and 2,174 meaningful goals. Over docscribe's
`lib/`: 2,515 coverage entries, 231 proven, 12 conditional, 0 refuted.

## [0.1.6] — 2026-12-11

### Changed

- A method whose goal normalizes to `Top` is no longer reported as proven. `Subtype x top` holds for every `x`, so such
  a theorem proves nothing; the method is now `cutoff.missing_contract` with the `tartan.vacuous_goal` diagnostic and
  no certificate bundle.
- A method held up only by premises that restate its own goal is a cutoff, not conditional
  (`tartan.tautological_premises`). A premise from a contract or a declaration is distinguishable and still counts.
- `unproven_hypotheses_total` sums the premises of every entry, including cutoffs. Before, only conditional entries
  were counted, so the total collapsed to a handful.

### Fixed

- `tartan coverage` expands `.rb` as well as `.cr`, so a Ruby project can be covered at all.
- The Ruby corpus is part of the coverage baseline gate.

## [0.1.5] — 2026-12-11

### Added

- A declaration may only add information. A signature whose parameters are not all bindable (rest, keyword rest, block)
  is declined instead of costing a method that translated fine without the document; the unused declaration is
  reported.
- An arity mismatch between the source and its declared signature stays a loud cutoff, because declining it would drop
  the declared return type too and make the obligation a tautology.

### Changed

- `src/tartan/frontends/ruby/subset.cr` enumerates every prism node the frontend does not translate, with a
  construct-level reason. The reason string is the cutoff message, and a spec holds the map to prism's generated table
  in both directions.

## [0.1.4] — 2026-12-10

### Added

- Ruby blocks are translated: block parameters are bound from the receiver's element type, and the call's type comes
  from a structural table over the receiver and method name.
- Collection literals carry their element type (`Array(Int)`, `Hash(String)`), and `tartan premises` understands it.
- `--declarations -` reads the declaration document from stdin, so a producer can pipe it.

## [0.1.3] — 2026-12-10

### Added

- `tartan premises <source.rb>` turns the open premises of a file into assertions against a running program and reports
  each as held, violated, missing or untyped. A violated premise is a real finding; a program that crashes under a
  check is reported as an error rather than a violation.
- A JIT differential harness (`scripts/jit_diff_pilot.rb`) runs programs and whole test suites under YARV, YJIT and
  ZJIT and compares observations, not just output text.
- A constant is typed from a wider range of initializers: collection literals become `Array`/`Hash`, and constants are
  resolved in dependency order so a constant that names another constant gets its type.

## Earlier releases

| Version | What it added                                                                                                                                          |
|---------|--------------------------------------------------------------------------------------------------------------------------------------------------------|
| 0.1.2   | Optional and keyword parameters, arbitrary `if` conditions, instance variables, constants with a stated stability premise, unused-declaration warnings |
| 0.1.1   | Verification against declared types from an imported declaration document instead of the inferred ones                                                 |
| 0.1.0   | The Ruby frontend: prism binding, serialized-tree decoder, node mapping, Ruby contract manifest                                                        |
| 0.0.12  | Coverage that proves every method and a baseline gate                                                                                                  |
| 0.0.11  | Certificate bundles, the cert command, and the macOS job kept off the release path                                                                     |
| 0.0.10  | Crystal soundness corpus, declarative stdlib contracts, cutoff taxonomy                                                                                |
| 0.0.9   | The Crystal frontend                                                                                                                                   |
| 0.0.8   | Emitter proof search and tactic coverage                                                                                                               |

## Exit codes

`0` every obligation holds, `1` a refuted obligation (a counterexample), `2` an execution, parse or toolchain error,
`3` undischarged premises under a strict flag, `4` a coverage gate failed.
