# Comparing proven types with CRuby

TARTAN proves statements about its canonical IR. Nothing in that proof says CRuby will hand back a value of the
recorded type at runtime, because the frontend, the AST-to-IR translator and the declaration reader are trusted code
([THREAT-MODEL.md](THREAT-MODEL.md)). This check is the cheap way to notice when they disagree with the interpreter
itself: a proven method with primitive types is called for real, and the class of the returned value is compared with
the type the proof claims.

## The corpus

The corpus is the Ruby library that ships with a pinned CRuby release: the files under `lib/` of the tag named in
`scripts/check_cruby_corpus.rb` (currently `v4.0.3`, the same release the C fixtures are adapted from). It is fetched,
never committed:

```bash
ruby scripts/check_cruby_corpus.rb --fetch     # downloads and unpacks into ~/.cache/tartan/cruby
ruby scripts/check_cruby_corpus.rb             # uses the cached tree
ruby scripts/check_cruby_corpus.rb --check     # fails when a recorded number or held verdict moves
```

`TARTAN_CRUBY_CACHE` moves the cache and `--corpus DIR` points at an already extracted tree. Because the tag and the
selection rule are fixed, a change in the numbers comes from TARTAN, not from the corpus.

## What a run does

1. Selects Ruby files under `lib/` up to `--max-bytes` (default 12000), sorted, first `--limit` (default 120).
2. Verifies them with `tartan coverage --format json` and keeps the methods whose verdict is `proven`.
3. Reads `tartan ir` for those files and keeps a method only when every parameter type and the return type are
   primitives or unions of primitives.
4. Calls it in a fresh CRuby process with `lib/` on the load path, using values generated from the parameter types
   (three argument combinations at most), and records the returned class.
5. Compares the class with the proven type: `int` → `Integer`, `float` → `Float`, `string` → `String`, `bool` →
   `TrueClass` or `FalseClass`, `nil` → `NilClass`, `symbol` → `Symbol`, a union → any of its members.

Each method lands in one of three categories:

- **agreement** — every call that returned produced a value inside the proven type.
- **disagreement** — a call returned a value outside it. This is a candidate defect in translation, in the frontend or
  in the contract table, and it fails the run.
- **unsupported** — the method is not callable this way: a non-primitive type, parameters no value can be generated
  for, a file that needs optional gems to load, or a call that only raised. Unsupported is not agreement.

## Baseline

`scripts/cruby_corpus.txt` records the measured numbers for the pinned tag: agreement may not fall, the unsupported
total and each unsupported reason must match exactly, and the disagreement ceiling is zero. There is no tolerance
because the pinned tag and the file selection are fixed; a `lib/` file that needs an optional gem is counted under
`unsupported_load`, so a change there is visible instead of being absorbed. `--write-baseline` regenerates the file
after a deliberate change; a run without `--check` just prints the counts.

Current numbers on the cached `v4.0.3` tree, macOS, Ruby 4.0.3:

| Files | Agreement | Disagreement | Unsupported |
|------:|----------:|-------------:|------------:|
|   120 |        15 |            0 |         188 |
|   400 |        21 |            0 |         806 |

At 120 files the unsupported total splits into `unsupported_return_type` 64, `unsupported_parameter` 41,
`unsupported_load` 27 and `unsupported_raised` 56, with `unsupported_inputs` at zero.

## Held verdicts and known holes

Counting alone cannot tell which method regressed, so `scripts/held_verdicts.txt` records every method the pinned run
proves, as relative file, symbol and verdict. `--write-verdicts` regenerates it after a deliberate change. A row that
disappears or changes fails the check even when the agreement count is unchanged, and the not-weakened check refuses a
pull request that deletes or weakens a row.

`scripts/known_holes.txt` is the opposite list: methods that TARTAN does not prove yet and that the run expects to stay
unproven. It starts empty because no gap is currently accepted. A hole that becomes proven must be removed in the same
change, the `holes N` header must match the row count, and the not-weakened check refuses new rows. Closing a hole
therefore costs an edit rather than silently moving the goalposts.

## Self-test

`--self-test` redefines each candidate method at runtime so it returns a value of an unrelated class and requires the
harness to report a disagreement. It also drives the registry checks with synthetic rows: a lost held verdict, a held
cutoff that became proven, a hole that became proven and a hole count that disagrees with the rows must all be caught.

```bash
ruby scripts/check_cruby_corpus.rb --self-test
cruby_corpus self-test: disagreement caught (Bundler::Checksum#formatted_sources (claimed String, returned Object))
cruby_corpus self-test: held verdicts and known holes caught their mutations
```

Without that control an empty disagreement list could mean agreement or a harness that never looked.

## What this does not cover

- Only primitive and primitive-union return types are checkable, which is a small slice of what TARTAN proves; the rest
  is counted as unsupported rather than assumed. On the `v4.0.3` library most proven methods take or return
  non-primitive types, so the agreement count is a floor, not a measure of the verifier.
- A method is called with at most three argument combinations, so a wrong result on an untried input stays invisible.
  Raising counts as unsupported, which hides the same blind spot from the other side.
- The corpus is the CRuby library, where TARTAN proves relatively little (most methods are cutoffs on external calls).

The scheduled External targets workflow (and `ruby scripts/check_external_targets.rb --fetch --check`) also measures
this CRuby corpus together with the pinned RBS gem signatures and the docscribe-tartan gem `lib/` tree, ratcheting
agreement and conversion floors separately from disagreement and unsupported ceilings. External trees are fetched into
`~/.cache/tartan` and never committed; the scheduled job uploads its JSON report as an artifact.
  Whether the same check finds a real disagreement on a larger, more provable code base is still open; no disagreement
  has been found on this one, and the run is a regression guard rather than evidence that the frontend is sound.
- The observation is a returned class, not the full type: a proven `Integer` accepts any integer, so a proof that is
  too wide cannot be caught here.

## Recorded fixtures

`scripts/corpus_fixtures.txt` pins a small fixture per visible outcome so a regression shows up next to the corpus
counters. Each row names the tool (`verify` or `audit`), the fixture, the method or C function and the expected result:
`proven:<kind>` for a verified return type, `cutoff.<reason>` for a known cutoff, `clean` for a C function with no
finding, or `finding:<operation>` for an expected C audit finding. `scripts/check_corpus_fixtures.rb` classifies every
row as verified, cutoff or mismatch and exits 1 on any mismatch. The current manifest covers a proven Ruby literal, an
untyped-parameter cutoff, a guarded C function, an unguarded `RARRAY_LEN` finding and a `GotoStmt` cutoff.

No unresolved CRuby corpus disagreement exists at the pinned tag, so the mismatch path is exercised by `--self-test`
and by `spec/fixtures/cruby_corpus/mismatch_expectation.txt`, a deliberately wrong expectation that the harness
reports as a mismatch. The script runs in the CRuby corpus CI job after the corpus comparison.
