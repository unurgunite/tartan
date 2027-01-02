# TARTAN against Steep on two projects

This report compares `steep check` with `tartan coverage` and `tartan verify` on two Ruby projects on this machine:
docscribe (`d78421e`, version 1.7.1, Ruby 3.4.5, Steep 2.0.0) and arfi (`bbac173`, version 1.1.0). Measurements were
taken on 2026-12-31 with `./bin/tartan` built from the v0.5.1 tree; the Steep rows are the 2026-12-30 run.

## Recipe

```bash
# docscribe, Steep as configured (MethodBodyTypeMismatch and ArgumentTypeMismatch are :information)
(cd ~/projects/docscribe && bundle exec steep check)
# docscribe, the same run with those two diagnostics set to :error
(cd ~/projects/docscribe && bundle exec steep check --steepfile=Steepfile.strict)
# docscribe, TARTAN with the project's sig/ conversion
./bin/tartan declarations -o /tmp/docscribe_decl.json ~/projects/docscribe/sig
./bin/tartan coverage --declarations /tmp/docscribe_decl.json ~/projects/docscribe/lib --format json
./bin/tartan verify --declarations /tmp/docscribe_decl.json --format json \
  ~/projects/docscribe/lib/docscribe/infer/returns.rb

# arfi, Steep as configured (no diagnostic is downgraded)
(cd ~/projects/arfi && bundle exec steep check)
# arfi, TARTAN with the project's sig/ conversion
./bin/tartan declarations -o /tmp/arfi_decl.json ~/projects/arfi/sig
./bin/tartan coverage --declarations /tmp/arfi_decl.json ~/projects/arfi/lib --format json
```

`Steepfile.strict` is the project Steepfile with `ArgumentTypeMismatch` and `MethodBodyTypeMismatch` changed from
`:information` to `:error`; nothing else changes.

The pinned commits and versions are recorded in `scripts/snapshot_pins.json`; `ruby scripts/check_snapshot_pins.rb --check`
fails when a document stops naming the pinned commit or version, or when a local checkout of either project has moved
past the pinned commit. Both projects are private working trees, so CI cannot re-measure these numbers; the table and
its wall-clock times are a dated snapshot taken on 2026-12-31 and are not checked by CI.
`ruby scripts/check_snapshot_pins.rb --measure` is an optional local check: when a pinned tree is present and at its
pinned commit it re-runs the TARTAN coverage runs and Steep checks, compares the method and verdict counts, ratios,
cutoff breakdowns and Steep diagnostic counts with the summaries in `scripts/snapshot_pins.json`, and prints a skip
message for a tree that is absent. Wall-clock times are not re-measured or compared.

## Measurements

| Project | Tool and configuration | Methods / diagnostics | Cold | Warm cache |
|---|---|---|---:|---:|
| docscribe | Steep as configured | `No type error detected` (exit 0) | 3.6 s | — |
| docscribe | Steep with the two diagnostics at `:error` | 373 problems from 10 files: 342 `ArgumentTypeMismatch`, 31 `MethodBodyTypeMismatch` | ~9.5 s | — |
| docscribe | TARTAN with `sig/` declarations | 1,379 methods: 401 proven, 11 conditional, 1 refuted, 966 cutoff; ratio 0.2908 (effective 0.2988) | 2m 25 s | 4.0 s |
| docscribe | TARTAN without declarations | 1,379 methods: 322 proven, 10 conditional, 0 refuted, 1,047 cutoff; ratio 0.2335 | 18.7 s | — |
| arfi | Steep as configured | `No type error detected` (exit 0) | 3.1 s | — |
| arfi | TARTAN with `sig/` declarations | 217 methods: 49 proven, 0 conditional, 0 refuted, 168 cutoff; ratio 0.2258 | 14.6 s | 0.1 s |
| arfi | TARTAN without declarations | 217 methods: 59 proven, 1 conditional, 0 refuted, 157 cutoff; ratio 0.2719 | 7.2 s | 0.05 s |

Cold means a fresh `TARTAN_CACHE_DIR`; warm reuses the proof cache the same run just filled. Steep has no proof cache in
this comparison, so only one time is given.

The declaration conversions exit 1 with converter warnings (100 lines for docscribe, 138 for arfi: method overloads,
unparenthesised parameters, unsupported RBS types), and the rest of each document stays usable.

## What each side finds

The one refuted method in docscribe is `Docscribe::Infer::Returns#fallback_concrete_type` at
`lib/docscribe/infer/returns.rb:1583`, declared in `sig/` as `-> String` while the body can return `nil`:

```ruby
return fallback if left_is_fallback && right_is_fallback
nil
```

`tartan verify --declarations /tmp/docscribe_decl.json lib/docscribe/infer/returns.rb` reports it as `refuted` with
the witness `nil : Tartan.Ty.nilTy is not a Tartan.Ty.stringTy` and points at line 1583. Steep sees the same method
once `MethodBodyTypeMismatch` is `:error` (`lib/docscribe/infer/returns.rb:1583:10: Cannot allow method body have
type nil because declared as type ::String`), and misses it with the checked-in Steepfile because that diagnostic is
`:information`. So the overlap is the one real mismatch: Steep with a strict Steepfile finds it, and TARTAN finds it
regardless of any Steep configuration.

On arfi neither tool reports a type error: Steep checks the whole of `lib/`, and TARTAN's 49 proven methods carry no
refutation. arfi is the negative control.

TARTAN finds no disagreement that a strict Steep misses on these two projects. The strict Steep run also fails to
finish `lib/docscribe/cli/run.rb` (an internal `ArgumentError: wrong number of arguments (given 0, expected 3)` in
Steep's type checking service) and still counts the file's other diagnostics.

## Where Steep is stronger

- **Coverage.** Steep checks every file and every expression; TARTAN cuts off 966 of 1,379 docscribe methods and 168 of
  217 arfi methods, mostly `cutoff.missing_contract` and `cutoff.dynamic_dispatch`.
- **Speed.** Steep's whole-project check takes about 3.5 seconds and runs in a background daemon; TARTAN's first run over
  docscribe took 2m 25 s with declarations (4.0 s warm) and 18.7 s without, because each method not in the proof cache
  starts Lean.
- **Ruby surface.** Steep understands blocks, overloads, generics, `super`, `yield` and the full signature language;
  TARTAN's converter rejects method overloads and unparenthesised parameters, and the Ruby frontend cuts off the
  constructs listed in README.md.
- **IDE integration.** Steep ships with editor and LSP support; TARTAN has a JSON-RPC daemon but no editor client.

## Where TARTAN is different

- **A witness.** A `refuted` verdict names a concrete value and the two types it cannot have, not only a line number.
- **A certificate.** `tartan cert` writes the canonical IR, the emitted Lean module, the toolchain pins and the axiom
  list, and `tartan cert --check` re-emits and recompiles without trusting the tool that wrote it.
- **A counted refusal.** `cutoff` is a verdict with a reason and a counter; a project can read its ratio and the list of
  reasons instead of a green `No type error detected`.
- **No project config to downgrade.** The docscribe finding is reported with the checked-in Steepfile and with the
  strict one; TARTAN has no setting that turns a refused obligation into a pass.

## Limits

The numbers are snapshots of two projects on one machine, not a benchmark. TARTAN's declared-signature run depends on
the converter's success (`tartan declarations` exits 1 with warnings on both projects). The cold and warm TARTAN times
differ by orders of magnitude, so only cold times are comparable with Steep. Steep's strict run takes longer than its
configured run because it reports more diagnostics, and it hit one internal error.
