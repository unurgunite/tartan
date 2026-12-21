# 0012 — Typed IR bridge to EvalM

## Context

`Tartan.Semantics` already defines a fuel-indexed operational semantics `EvalM` for a small pure ANF expression language
and proves that evaluation preserves the static type recorded in the value environment. That theorem is about
`Tartan.Expr`, not about the canonical `Tartan::IR` produced by the Crystal frontends. Before the verifier can call a
certificate a `typing_contract`, it needs a typed statement about the IR itself and a lowering into the semantics that
is checked rather than assumed.

## Decision

Add `Tartan.IR` in `lean/Tartan/IR.lean` as a typed subset of the canonical IR with constructors for literals,
variables, assignment sequences, boolean `ite` and returns. A `Typed` relation ties each IR expression to a `Tartan.Ty`
and an environment of variable types; a `Compiles` relation lowers the same expression into `Tartan.Expr`:

- a literal lowers to `Tartan.Expr.lit` with its type and boolean payload;
- a variable lowers to `Tartan.Expr.var`;
- a `seq` whose first statement assigns a value lowers to `Tartan.Expr.letE` and the rest of the sequence;
- a truthy `ite` over a `BoolTy` subject lowers to `Tartan.Expr.ite`;
- a narrowing branch over a variable lowers to `Tartan.Expr.narrow` (or `Tartan.IR.Expr.narrow`), which narrows the
  subject in the then arm under `Typed.narrowVar` and steps according to `NarrowMatch`;
- an opaque call, read, write, literal equality test or `respond_to?` lowers to an `effect` node tagged with its
  origin, whose result type and state preservation are `HasType.effect`/`EvalM.effect` hypotheses;
- a `raise` lowers to `raiseException`, typed at any type and stepping to `bot`; a `rescue` lowers to `rescue`, whose
  body and handler must both be below the result type and whose `EvalM` steps into the handler when the body yields
  `bot`; a `loop` lowers to `loop`, which requires a boolean condition with the body type and `nil` below the result
  type and whose `EvalM` steps stop with `nil` on a false condition and recurse at the same fuel otherwise;
- a `phi` lowers to `Tartan.IR.Expr.phi names ty` (an `effect "phi" ty` in `Tartan.Expr`), requiring every incoming
  binding to be below `ty`; the encoders accept a phi only when every incoming value is a plain variable read;
- a return lowers to `Tartan.Expr.ret`.

The Crystal encoders also normalize statement-position early returns before lowering: a `seq` whose first expression
is a branch distributes the continuation into both arms, a `ret` arm ignores the continuation, and pure
statement-position literals or variables are dropped. Thus `return 1 if flag; 2` becomes a branch whose then arm is
`ret 1` and whose else arm is `2`. This rewrite lives in `Tartan::Backends::Lean4::PureSequence` and is shared by
`SemanticExpr` and `SemanticIR`; the per-method `_agrees` theorem checks their agreement, but the rewrite itself is a
trusted encoder step rather than a theorem about the raw IR.

`Tartan.IR.lower` is the reference lowering that implements these rules, and `lower_spec` proves that every
`Compiles` derivation agrees with it. The bridge types an assignment either as a fresh binding (`Typed.assignSeq`
requires `Γ name = none`) or as a same-type rebinding of an existing local (`Typed.assignSeqSame`, justified by
`TyEnv.extend_same`). `spec/tartan/backends/lean4/bridge_conformance_spec.cr` records one outcome — `compiled`,
`hypothesized` or `refused` — for every `Tartan::IR::Expr` subclass, so a node added to the IR without a bridge
decision fails the suite instead of silently dropping out of the fragment.

The proved theorems are `compiles_pure`, `compiles_typed` and `evalM_preserves_type_ir`: a typed IR expression that
compiles and evaluates for enough fuel produces a value whose type is a subtype of the declared type while the state
stays well formed.

On the Crystal side, `Tartan::Backends::Lean4::SemanticExpr` lowers methods inside the same pure fragment to
`Tartan.Expr` terms and the emitter writes `def <method>_expr : Tartan.Expr := ...` for them. For the same methods
`Tartan::Backends::Lean4::SemanticIR` writes `def <method>_ir : Tartan.IR.Expr := ...`, and the emitter adds
`theorem <method>_agrees : <method>_expr = Tartan.IR.lower <method>_ir := rfl`, so the kernel checks that both Crystal
encoders agree with the reference lowering. Methods outside the fragment are not lowered and keep their existing
proof obligation. Certificate manifests now carry the `typing_contract` judgment, and `Certificate::Checker` rejects
a judgment name outside `Manifest::JUDGMENTS` instead of silently accepting a mislabeled bundle.

## Consequences

The bridge gives the pure fragment a machine-checked connection from the canonical IR to the semantics that the
preservation theorem is about, and the emitted `_expr`, `_ir` and `_agrees` definitions make that connection visible in
every certificate bundle for a pure method. The `_agrees` theorem closes the gap between the two Crystal encoders and
the reference lowering, but it is not a proof that the Ruby or Crystal source translates to the IR correctly: the
frontend, translator, pure-sequence normalizer and serializer remain the trusted base described in
[THREAT-MODEL.md](../../THREAT-MODEL.md) and [FIDELITY.md](../../FIDELITY.md). Records, non-boolean branches, narrowing
over a non-variable subject and effect nodes with compound operands remain outside the pure fragment; they stay
explicit cutoffs under ADR 0002, and the effect nodes that are modelled (calls, ivar and global reads and writes,
constant reads, literal equality and `respond_to?`) are hypotheses rather than claims. The `refinement` judgment is left
for a later slice that models those effects,
and a pure-fragment certificate is a statement about the typed IR, not a proof of the source program's runtime
behavior.
