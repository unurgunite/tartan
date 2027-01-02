# 0013 — Declaration type language as a Lean model

## Context

The declarations document is the only way a method's promised types enter TARTAN from outside. `CONTRACTS.md`
describes its type language: primitives (with the spellings RBS and Sorbet use), unions joined with `|`, a nilable
suffix, generic arguments in parentheses, tuples, procedures, `untyped`/`void` as `Top` and `self` as a marker the frontend
resolves. `Contracts::TypeParser` reads that text into `Tartan::IR::Type`, and `Contracts::Converter::TypeText` renders
an IR type back into the same text when `tartan declarations` writes a document.

Two questions were open:

- what does a declaration type *mean* — that is, which values does it accept?
- when the converter renders a type and something parses it back, is the accepted set preserved?

Without an answer, "declared `Array(String | nil)`" is a string a frontend happened to interpret, and a change in
either the renderer or the parser could widen or narrow the goal of every proof that used a declaration document
without any test noticing.

## Decision

Add `Tartan.Decl` in `lean/Tartan/Decl.lean`, a model of the declaration type language next to the kernel's `Ty`:

- `DeclTy` has constructors for the primitives, `selfTy`, generic `nominal(name, args)`, `union(members)`,
  `tuple(elems)` and `proc(params, ret)` — exactly the shape the text grammar can express.
- `Meaning : DeclTy → Ty → Prop` relates a declaration type to the concrete types it accepts: `top` accepts anything,
  `selfTy` accepts anything (the frontend resolves `self` to the owning type before the goal is formed), `bot` has no
  introduction rule, a union accepts a type accepted by one of its members, a nominal or tuple accepts a nominal or
  tuple whose arguments are accepted pointwise (`MeaningList`), and a procedure accepts a procedure whose parameters
  are above the declared parameters (`BelowList`, contravariant: declared parameters are below the accepted
  procedure's parameters) and whose result the declared result accepts.
- `toTy` translates a declaration type into a kernel type: primitives map to themselves, `selfTy` becomes `top`,
  nominals, unions, tuples and procedures keep their shape.
- `meaning_sound` proves that acceptance implies subtyping of that translation
  (`Meaning d t → Subtype t (toTy d)`), with `meaningList_subtypeList` for argument lists and the `Below`/`BelowList`
  relation for the contravariant procedure-parameter direction, so a declaration goal is not a fresh relation bolted
  onto `Ty` but a readable description of the existing subtyping order. The executable `check`/`checkBelow` mirror
  these rules, and `check_none_iff`/`checkBelow_none_iff` prove the checker and the relations agree.
- Union reasoning is proved rather than assumed: `meaning_union_iff`, `meaning_union_cons`, `meaning_union_singleton`,
  `meaning_union_append`, `meaning_union_perm` (member order does not change the accepted set) and `meaning_flatten`
  (a nested union accepts exactly what the flattened union accepts).
- The negative example `nilable_argument_changes_the_set` shows a conversion that changes the accepted set:
  `Array(String | nil)` accepts `Array(nil)` while `Array(String)` does not, so a converter that widened a nilable
  argument to its non-nil member would silently narrow the goal and must be refused instead.

`lean/Tartan/Tests/DeclSemantics.lean` exercises the model: a nilable array accepts an array of nils and is sound, union
order does not matter, nested unions flatten, tuple translation keeps element order, procedure parameters are checked
contravariantly and the return covariantly, and dropping `nil` from a generic argument rejects a previously accepted
value. `#print axioms` shows `meaning_sound` and its list companion depend only
on `propext` and `Quot.sound`, the union lemmas on `propext` alone, and the negative example on no axioms.

## Consequences

The declaration type language now has a machine-checked meaning that the kernel's own subtyping relation agrees with,
so a declaration goal is traceable to `Subtype` instead of being whatever the loader happened to parse. A conversion
that changes the accepted set has a proved counterexample to point at, which is the argument for diagnosing an
unsupported construct instead of widening it to `untyped`.

What is still unproved is the text layer itself. `TypeText.render` writes the language and `Contracts::TypeParser`
reads it, and neither is extracted from `DeclTy`; the round trip is checked by examples
(`spec/tartan/contracts/converter_spec.cr` renders the supported fragment and requires `TypeParser` to parse it back to
the same normalized type), not by a theorem. Both sides therefore stay in the trusted base listed in
[THREAT-MODEL.md](../../THREAT-MODEL.md), and a proof that some declaration text maps to a `DeclTy` is only as good as
the parser that produced it. Procedure types are now inside the model, and RBS block clauses are stored on the
signature as their procedure type rather than becoming a parameter. Full RBS and Sorbet surfaces — overloads,
intersections and method generics — remain outside the model and are diagnosed by the converter rather than guessed at.
