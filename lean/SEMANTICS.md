# Semantics model

`Tartan.Semantics` models the pure fragment of the ANF core. It keeps the heap and environment explicit and proves type
preservation without `sorry` or custom axioms.

## State

A `State` has three fields:

- `heap : Addr -> Option Value` stores typed values.
- `env : String -> Option Addr` maps variables to heap addresses.
- `next : Addr` is the next unused address.

`State.alloc` writes a value at `next`, binds the name to that address, and increments the watermark.

## Well-formedness

A state is well formed for a typing context `Γ` when both hold:

- `EnvMatches Γ s`: every variable in `Γ` resolves to a heap value whose type is a subtype of the declared type.
- `Fresh s`: every address at or above `next` is unused.

The freshness invariant keeps allocations from overwriting values that the old environment still references.

## Expressions

The pure fragment has five forms:

- `lit` with a static type and an optional boolean payload.
- `var` for a heap read.
- `letE` for a fresh binding.
- `ite` for a two-way branch.
- `ret` for a returned value.

Opaque calls are outside this fragment. They will enter as contract hypotheses once call signatures are available.

## Typing

`HasType Γ e T` is the static judgment. A `letE` binding must use a name that is fresh in `Γ`, so the new binding does
not shadow an older one. Branch arms must have the same type. The condition has type `boolTy`.

## Evaluation

`EvalM fuel e s v s'` is a fuel-indexed big-step relation:

- literals return their payload without changing the state.
- variables read the heap through the environment.
- `letE` evaluates the value, allocates it, and evaluates the body in the extended state.
- `ite` evaluates the condition and then one branch, selected by the boolean payload.
- `ret` returns the value of its subexpression.

The relation is not an executable interpreter. It is a proof object that records one evaluation step. The fuel index
documents the intended cost model.

## Preservation

`evalM_preserves_type` states:

> If a pure expression has type `T`, the starting state is well formed for `Γ`, and `EvalM` returns a value `v` and
> state `s'`, then `Subtype v.ty T` holds and `s'` is well formed for `Γ`.

The proof is by induction on the evaluation derivation. The `letE` case uses the freshness invariant to show that
allocation does not disturb older bindings.

## IR bridge

`lean/Tartan/IR.lean` defines a typed subset of the canonical IR (`Tartan.IR.Expr`) with literals, variables, assignment
sequences, boolean `ite` and returns. `Tartan.IR.Typed` relates an IR expression to a `Tartan.Ty` under a `TyEnv`, and
`Tartan.IR.Compiles` lowers the same expression to a `Tartan.Expr`: an assignment sequence becomes `letE`, a truthy
branch over a `BoolTy` subject becomes `ite`, and a return becomes `ret`. `Tartan.IR.lower` is the reference lowering
and `lower_spec` proves that every `Compiles` derivation agrees with it. `evalM_preserves_type_ir` combines the
typing relation, the lowering and `evalM_preserves_type` to show that a typed IR expression which compiles and
evaluates returns a value whose type is a subtype of its declared type while the state stays well formed. On the
Crystal side `Tartan::Backends::Lean4::SemanticExpr` emits the corresponding `Tartan.Expr` terms and `SemanticIR` emits
the `Tartan.IR.Expr` terms; the emitter writes `<method>_expr`, `<method>_ir`, and
`<method>_agrees : <method>_expr = Tartan.IR.lower <method>_ir := rfl`, so the kernel checks that the two encoders agree
with the reference lowering. Present statement-position branches distribute their continuation into both arms before
encoding, so early returns become an `ite` with a `ret` arm and nested early returns are rewritten the same way; that
rewrite is a trusted Crystal-side encoder step (`PureSequence`), not a theorem about the raw IR.

A narrowing branch over a variable lowers to `Tartan.Expr.narrow` and `Tartan.IR.Expr.narrow`: `Typed.narrowVar`
requires the subject's declared type to admit the test type, types the then arm under the narrowed environment
`TyEnv.extend Γ name testTy` and the else arm under `Γ`, and `EvalM.narrow` steps to either arm according to
`NarrowMatch`. Assignment sequences are typed both as a fresh binding (`Typed.assignSeq`, `Γ name = none`) and as a
same-type rebinding of an existing local (`Typed.assignSeqSame`), the latter justified by `TyEnv.extend_same`. Opaque
effect nodes lower to `Tartan.Expr.effect`/`Tartan.IR.Expr.effect`, whose `HasType.effect` and `EvalM.effect`
constructors carry the recorded result type and a state-preservation premise, so a call, read, write or literal
comparison is a named hypothesis rather than a claim; the encoders tag each node with its origin (`call:<callee>`,
`ivar:<name>`, `global-write:<name>`, `const:<name>`, `eq-literal`, `responds-to:<method>`) and require every operand to
be a literal or a variable, binding a statement-position effect to a generated `#seq` local.

A `raise` lowers to `Tartan.Expr.raiseException`/`Tartan.IR.Expr.raiseException`, typed at any type (`HasType.raiseException`)
and stepping to the bottom type, so a raising body leaves the goal to the handler. A `rescue` lowers to `rescue`, whose
`HasType.rescue` needs both the body and the handler below the result type and whose `EvalM` steps into the handler
only when the body's value type is `bot`. A `loop` lowers to `loop`, which needs a `BoolTy` condition, the body type
and `nil` both below the result type, and whose `EvalM` rules stop on a false condition with `nil` and recurse at the
same fuel for one more iteration. A `phi` lowers to `Tartan.Expr.effect "phi" ty` and `Tartan.IR.Expr.phi names ty`,
where `Typed.phi` requires every named binding to be below `ty`; the encoders accept it only when every incoming value
is a plain variable read. The fragment does not cover records, non-boolean truthy branches, narrowing over a
non-variable subject or effect nodes with compound operands; those remain cutoffs, and the source-to-IR translation
itself stays in the trusted base. See [ADR 0012](../docs/adr/0012-ir-evalm-soundness.md).

## Limits

- No opaque calls, exceptions, loops, or recursion yet.
- The heap is append-only. There is no field mutation or aliasing model.
- The model is single-threaded and has no fibers or concurrency.
- `EvalM` is a relation, not an executable function. A later card can add an interpreter and connect it to the relation.
