# 0010 — ZJIT HIR type soundness vertical slice

## Context

TARTAN's roadmap splits the JIT work into two frontends: YJIT abstract types with guards and block versions, and ZJIT
HIR from Ruby 4.0. ZJIT's HIR is a typed SSA form printed by `ruby --zjit --zjit-dump-hir`. Before TARTAN can treat ZJIT
dumps as verification evidence, it needs a parser for the text format, an explicit model of the type lattice and
transfer rules, and a soundness statement that names the subset it covers instead of assuming the whole optimizer is
correct.

## Decision

Add a ZJIT HIR audit in `Tartan::Frontends::ZJIT`. The parser reads `Optimized HIR:` functions, block headers, typed
virtual registers, opcodes and top-level operands from the `--zjit-dump-hir` text dump. The audit compares the types
printed in the dump with the transfer rules of a straight-line subset and reports mismatches as candidates with the
function's source location and a repro command. The first fixtures come from Ruby 4.0.3 and cover constants,
locals, `GuardType`, `FixnumAdd`, `FixnumGt`, `Test`, branches, `CCall` and returns.

The Lean model in `Tartan.ZJIT` is a small lattice of atomic type bits with union and intersection, values that carry
those atoms, and the instructions `guardType`, `fixnumAdd`, `fixnumGt`, `test` and `ret`. A guard passes only when the
runtime value has the guarded type and otherwise takes a side exit; `FixnumAdd` requires operands typed `Fixnum` and
produces `Fixnum`; `FixnumGt` produces `BoolExact`; `test` produces `CBool`. The proved theorems are:

- `step_sound`: one well-typed instruction either side-exits or leaves every register matching its updated static type;
- `program_sound`: a well-typed straight-line instruction list preserves the register-type invariant at every normal
  step.

The model is axiom-free apart from Lean's standard `propext` and `Quot.sound` in the current proof, and has no `sorry`.

## Consequences

The parser and audit can be exercised today on real Ruby 4.0.3 dumps through `tartan zjit-audit`, and the Lean slice
gives a precise statement to extend when the supported HIR subset grows. The slice deliberately excludes control flow
merges beyond a single straight-line list, block-call edges, object-shape guards, patch-point invalidation, side-exit
snapshots and code generation; a candidate from the audit is triage material for a repro, not a proof of a ZJIT defect.
`lean/Tartan/Tests/ZjitFixtures.lean` maps each `corpus/jit` fixture to a named `fixture_<stem>` theorem in the
modelled slice, compiled by `TartanTests`; the `ZJIT.md` report records the rules, the fixture mapping, the current
candidate count and the repro template.
