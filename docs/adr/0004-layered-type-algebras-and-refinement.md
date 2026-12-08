# ADR 0004: Layered type algebras (`Ty` and `LowTy`) and the binary `Refines` relation

- Status: Accepted
- Date: 2026-12-07

## Context

TARTAN has to talk about two very different things. One is a source level contract: a Crystal signature, an RBS
declaration, a Sorbet signature. The other is a machine level representation: a tagged CRuby `VALUE`, an Object Shape,
a C primitive, a YJIT or ZJIT type assumption.

Trying to serve both from one `Ty` and one universal operational semantics would rot. Ruby's object model has open
classes, method lookup, modules and singleton classes; Crystal dispatches statically; C uses tagged words; the JIT has
its own guard language. A single `EvalM` covering all of that is not a model, it is a wish.

## Decision

### Two algebras, kept apart

- `Tartan.Ty` stays the high level algebra: `bot`, `top`, primitives, `nominal`, `union`, `inter`, `tuple`, `proc`. It
  gains records, generics and nominal hierarchy later, but nothing about bit tags ever enters it.
- `Tartan.LowTy` is new and models the machine side: `bot`, `unknown`, `qNil`, `qFalse`, `qTrue`, `fixnum`, `flonum`,
  `staticSymbol`, `heapBasic`, `heapShape`, `lowUnion`.

### A proved relation between the layers

`Tartan.Refines : LowTy → Ty → Prop` states that a machine representation faithfully implements a source type. The
connection to the existing subtyping lattice is a weakening lemma: if `l₁ <: l₂` at the low level and `l₂` refines `t`,
then `l₁` refines `t`. That lemma is what lets a JIT guard or a C tag be compared with an RBS contract without pretending
they are the same object.

### Semantics stay per layer

Each layer keeps its own operational semantics (`Semantics.Crystal`, `Semantics.Ruby`, `Semantics.CRuby`,
`Semantics.JIT`). Cross layer claims are refinement theorems between them, tagged `judgment: "refinement"` in the
certificate, and checked the same way as everything else: `lake build`, the axiom audit and nanoda over the core.

### The Lean below is a design sketch

The following is the intended shape. It has since been implemented, with the divergences listed after the
sketch. Two constraints were known in advance:

1. `LowTy` has a recursive `List LowTy` field, so `deriving DecidableEq` will fail for the same reason it fails on `Ty`.
   It needs the treatment `Ty` already has: a transparent `beq` with hand proved reflexivity and `LawfulBEq`.
2. Constructor names must be reconciled with the current `lean/Tartan/Types.lean` and `lean/Tartan/Subtyping.lean`
   before the module is added, otherwise the relation does not typecheck.

```lean
namespace Tartan

inductive LowTy where
  | bot : LowTy
  | unknown : LowTy
  | qNil : LowTy
  | qFalse : LowTy
  | qTrue : LowTy
  | fixnum : LowTy
  | flonum : LowTy
  | staticSymbol : LowTy
  | heapBasic (klassName : String) : LowTy
  | heapShape (klassName : String) (shapeId : Nat) : LowTy
  | lowUnion : List LowTy → LowTy

inductive LowSubtype : LowTy → LowTy → Prop where
  | refl (l : LowTy) : LowSubtype l l
  | bot (l : LowTy) : LowSubtype .bot l
  | unknown (l : LowTy) : LowSubtype l .unknown
  | shape_to_basic (klassName : String) (shapeId : Nat) :
      LowSubtype (.heapShape klassName shapeId) (.heapBasic klassName)
  | union_left {ms : List LowTy} {l : LowTy} :
      (∀ m ∈ ms, LowSubtype m l) → LowSubtype (.lowUnion ms) l
  | union_right {l m : LowTy} {ms : List LowTy} :
      m ∈ ms → LowSubtype l m → LowSubtype l (.lowUnion ms)

inductive Refines : LowTy → Ty → Prop where
  | bot (t : Ty) : Refines .bot t
  | top (l : LowTy) : Refines l .top
  | nil : Refines .qNil .nilTy
  | bool_false : Refines .qFalse .boolTy
  | bool_true : Refines .qTrue .boolTy
  | fixnum_int : Refines .fixnum .intTy
  | flonum_float : Refines .flonum .floatTy
  | symbol : Refines .staticSymbol .symbolTy
  | heap_basic (klassName : String) : Refines (.heapBasic klassName) (.nominal klassName [])
  | heap_shape (klassName : String) (shapeId : Nat) : Refines (.heapShape klassName shapeId) (.nominal klassName [])
  | union_right {l : LowTy} {t : Ty} {ms : List Ty} :
      t ∈ ms → Refines l t → Refines l (.union ms)
  | low_union_left {ls : List LowTy} {t : Ty} :
      (∀ l ∈ ls, Refines l t) → Refines (.lowUnion ls) t

end Tartan
```

Two worked examples that the module must eventually prove, stated so the shape is fixed even if the proofs change:

- `Refines (.lowUnion [.qTrue, .qFalse]) .boolTy`, the JIT boolean representation refines `Bool`;
- `Refines (.lowUnion [.fixnum, .qNil]) (.union [.intTy, .nilTy])`, a Ruby nilable integer refines `Int | Nil`.

### Divergences from the sketch

- The algebra is split across two modules: `lean/Tartan/LowTypes.lean` holds `LowTy` and `LowSubtype`,
  `lean/Tartan/Refinement.lean` holds `Refines` and its lemmas. The split keeps the machine algebra free of
  `Tartan.Ty` and mirrors the layer boundary the ADR argues for.
- `LowSubtype.unknown` is part of the implemented relation, as sketched. Without it the lattice has no top and
  the example `LowSubtype (.lowUnion [.fixnum, .qNil]) .unknown` has no derivation.
- `LowTy` carries a transparent `beq`, a hand proved `beq_refl`, `eq_of_beq`, and a `LawfulBEq` instance, because
  `deriving DecidableEq` does not apply to the nested `List LowTy` field.
- The weakening lemma `refines_low_weaken` is backed by a `Refines.low_subtype` constructor rather than by a
  standalone case analysis, so a derivation can use the bridge without replaying a constructor grid.
- `Refines` gained no rule for records or generics: those wait for the `Ty` extension that adds the constructors.

## Consequences

Positive:

- `Tartan.Subtyping`, `Tartan.Normalization` and `Tartan.Canonical` stay free of VM details;
- M6 (CRuby C) and M7 (YJIT, later ZJIT) get a fixed obligation shape: a step preserves `Refines`, per instruction;
- one checker, three judgment tags, no second verification pipeline.

Negative:

- every new `Ty` or `LowTy` constructor needs a corresponding `Refines` lemma, and forgetting one is a silent gap;
- two algebras mean two normalizers and two subtyping relations, so shared lemmas must be written twice or abstracted;
- ZJIT HIR is out of scope until M7. It exists in CRuby as `zjit/src/hir.rs` with `--zjit-dump-hir` in a debug build,
  but nothing here depends on it yet.
