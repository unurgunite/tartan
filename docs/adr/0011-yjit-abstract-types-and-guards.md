# 0011 — YJIT abstract types and guard preservation slice

## Context

YJIT does not produce HIR, so the ZJIT HIR parser and straight-line soundness slice do not describe it. YJIT's own
source is explicit about its assumptions: `yjit/src/core.rs` defines the abstract `Type` lattice and `Type::diff`,
`yjit/src/codegen.rs` emits guards that refine those types or take a side exit, and block versions are invalidated when
assumptions stop holding. The runtime differential harness under `scripts/jit_diff_pilot.rb` exercises these cases on
the YARV, YJIT and ZJIT engines but does not prove anything about the model.

## Decision

Add `Tartan.YJIT` in `lean/Tartan/YJIT.lean` as a vertical slice named after YJIT's own abstractions rather than HIR.
The model maps a subset of YJIT types into `Tartan.LowTy`, reuses `Tartan.Refines` for the source contract, and defines
guard compatibility in the direction of `Type::diff(expected, current)`. A compatible guard narrows the type, an
incompatible guard side-exits, invalidation advances the block version and clears the installed context versions, and
an install step requires the new assumption to refine its contract and fit the four-version per-block limit. `State`
keeps one block version per compiled type context (`Entry.ctx`), matching YJIT's context-keyed version list. The proved results are `guard_preserves`, `step_preserves` and
`invalidate_version`. `lean/Tartan/Tests/YjitFixtures.lean` names a `fixture_<stem>` theorem per `corpus/jit` program,
and `scripts/yjit_fixtures.rb` runs those real programs under YARV and YJIT, requires the matching theorem, and reports
a YARV/YJIT fingerprint difference as a candidate with a repro.

## Consequences

The slice gives a precise statement to extend when more YJIT guard and invalidation rules are modelled. It deliberately
excludes runtime `VALUE` tags, code generation, shape transitions, inline caches, side-exit reconstruction and the
invalidation triggers themselves; those remain runtime hypotheses, and the differential harness remains a triage tool
for candidate bugs. `YJIT.md` records the modelled subset, the proved properties, the fixture mapping and the remaining
hypotheses.
