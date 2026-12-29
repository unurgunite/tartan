# Talk proposal

**Title:** Your type checker can be wrong: proofs, certificates and honest refusals for Ruby

**Track/format:** 30 minutes, live demo from this repository, English.

## The pain

Ask a room of Ruby developers whether they trust their type checker and most will nod. Then ask them to open
Steepfile. A rule can be downgraded to `:information`, a signature can be loosened to `untyped`, and the check that
would have caught the bug in `Parser::Source::Buffer#source` never runs. Steep is not broken; it is a useful tool that
answers a softer question than people hear. The same gap exists in every static checker that reports "no errors" without
saying what it proved, what it assumed and what it skipped.

## The claim

TARTAN translates Ruby and Crystal methods into an intermediate representation and turns each type obligation into a
Lean 4 theorem. Lean's kernel checks the theorem. The output is not a green tick: it is one of four verdicts — proven,
conditional with named premises, refuted with a witness, or cutoff with a reason — plus a certificate bundle that anyone
can re-check without trusting TARTAN.

The talk shows three things a conventional checker cannot do:

1. Refuse a method with a concrete counterexample (`refuted`) instead of guessing or staying quiet.
2. Name every premise the proof rests on (`conditional`), instead of filling an unresolved call with `Top`.
3. Say "I cannot check this" as a first-class result (`cutoff`) and count those cases, instead of returning success.

## Honest boundary (the part that earns trust)

`tartan` on docscribe (2026-12-15 snapshot, 76 files, 1,379 methods): 305 proven, 10 conditional, 0 refuted, 18
assumptions without declarations, ratio 0.2212; with the converted RBS declarations, 370 proven, ratio 0.2683. The other
~950 methods are cutoffs and the report lists why. Absence of refutation is not absence of bugs.

Where the tool has found real disagreements: RBS declarations that do not match the running gem (multi_xml
`empty_value?`, prism constructor arguments, rbs `Gem::Requirement` rest flattening), five core RBS runtime overrides
(`Int#**`, `Float#**`, `String#include?`, `String#match?`, `String#start_with?`), and CRuby C length clamps checked as
Lean obligations: the pre-fix `Array#slice!` clamp is refuted with a Lean-accepted witness and the fixed clamp is
proven. These are examples of witness-driven findings, not a bug-finding rate.

## Demo (live, < 30 seconds total)

Every step is one command from the repository root, run with a fresh certificate directory in `/tmp`.

| # | Command | What the room sees | Time |
|---|---|---|---|
| 1 | `./bin/tartan verify corpus/crystal/unproven_narrow.cr` | `refuted`, with `"text" : Tartan.Ty.stringTy is not a Tartan.Ty.intTy` as the witness | < 1 s |
| 2 | `./bin/tartan verify corpus/crystal/proven_refl.cr` | `proven`, `assuming: contract Int#+/1` | < 1 s |
| 3 | `./bin/tartan ir corpus/crystal/proven_refl.cr \| python3 -c 'import sys,json; print(json.dumps(json.load(sys.stdin)[0]))' > /tmp/method.json && ./bin/tartan cert /tmp/method.json --cert-dir /tmp/certs` | certificate id, verdict, axioms `propext` and `Quot.sound`, bundle path | ~1 s |
| 4 | `./bin/tartan cert --check /tmp/certs/<id>` | `checks out`, re-emitted and recompiled without trusting the tool | ~1 s |
| 5 | `./bin/tartan coverage corpus/crystal corpus/ruby --format text` | table with proven, conditional, refuted, cutoff and cutoffs by reason | < 2 s |
| 6 | `./bin/tartan c-verify spec/fixtures/cruby_c/slice_clamp_legacy.c` | `refuted`, witness `orig=0, pos=1, len=9223372036854775807` | ~1 s |
| 7 | `./bin/tartan c-verify spec/fixtures/cruby_c/slice_clamp.c` | `proven` | ~1 s |

All seven commands together take well under the 30-second budget on a laptop with the Lean oleans warm. Steps 1–5
run on Crystal and Ruby fixtures inside the repository; step 6–7 need Clang, which ships with macOS.

The docscribe and gem numbers are snapshots, not part of the live run; the deck labels them with their date and the
report that records them (`RBS-DRIFT.md`, `COVERAGE.md`, `CRUBY-CLAMPS.md`).

## Structure and timing

| Minutes | Beat |
|---|---|
| 0–4 | A green `steep check` and what it does not mean; the downgraded rule |
| 4–8 | Four verdicts and the certificate: what "proven" actually says |
| 8–14 | Live demo, steps 1–5 |
| 14–19 | Where the witness came from: `Array#slice!` in real CRuby, steps 6–7 |
| 19–24 | Honest boundary: docscribe numbers, cutoffs, what the tool structurally cannot see |
| 24–28 | RBS drift findings and the five core overrides |
| 28–30 | What comes next: a law layer, more C primitives, and a public re-check command |

## Backup plan

If Lean is not available on the conference laptop, the same commands run against pre-recorded terminal output and the
certificate bundles checked into `/tmp/certs` on the demo USB stick; `spec/` exercises the same paths with a fake
`lake`, so the CLI output is reproduced without the toolchain.

## Projector and setup

- Terminal at 16 pt, dark background, width 110 columns.
- No network needed; `./bin/tartan` is built from the branch in the repository and Lean oleans are prebuilt.
- One shell window, repository root, commands pasted from the table above.

## Speaker notes

The one sentence to leave in the room: TARTAN does not ask you to trust that it is right; it produces a proof you can
re-check, a witness you can run, or a refusal you can count.
