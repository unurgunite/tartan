# 0014 — Fixnum range and `rb_len_t` platform width

## Context

`Tartan.CRuby` models a `VALUE` as an inductive whose `fixnum` constructor carries an `Int`:

```lean
inductive VALUE where
  | fixnum (n : Int)
  ...
```

That lets `fixnum n` hold any integer, including values outside CRuby's 63-bit immediate range. The range was only
checked where an operation needed it (`Primitives.inFixnumRange`), not as an invariant of the value itself, and the
primitive contract `String#size` returned `.fixnum (Int.ofNat s.length)` for any modelled string length. On the C
side, `rb_len_t` was modelled as a wrapping 64-bit signed integer (`Length.clamp`, `Length.clampLegacy` over `Int64`).
CRuby defines `rb_len_t` as `long`, except on 64-bit mswin where it is `int64_t`: 64-bit on LP64 and 64-bit mswin,
but 32-bit on ILP32. The `c-verify` obligations are emitted over `Int64`, so they silently assumed a 64-bit
`rb_len_t`.

## Decision

Keep `VALUE.fixnum (n : Int)` as the representation (a bounded subtype would change every pattern match and theorem in
the model) and state the range as an explicit invariant, `Primitives.WellFormed`:

- a `fixnum n` is well formed when `inFixnumRange n = true`;
- a `string` is well formed when its byte length fits a fixnum (`s.length ≤ fixnumMax.toNat`);
- every other value is well formed.

The proved lemmas are `int_add_wellFormed` (`Integer#+` returns a well-formed fixnum, a bignum or a raise, and a
returned fixnum is in range), `string_size_wellFormed` (`String#size` of a well-formed string returns a well-formed
fixnum), and `fixnum_range_bounds` (both endpoints are in range, one past either endpoint is not, and zero is in
range). A witness to the documented overflow is already `int_add_overflow_witness`.

For `rb_len_t`, name the platform families with `Length.Platform` (`lp64`, `llp64`, `ilp32`) and model the 32-bit
width separately with `Int32`: `Length.clamp32` and `Length.clamp32_bound` show the fixed subtraction clamp stays
safe at 32-bit width, while `Length.clampLegacy32_unsafe` shows the pre-fix additive check wraps at
`Int32.maxValue` too. The 64-bit `Length` obligations remain over `Int64` and match LP64 and 64-bit mswin.

## Consequences

- The model's range assumptions are now stated and proved where operations produce values; a value read out of the
  model is assumed well formed rather than guaranteed by the type.
- `tartan c-verify` infers the target width from the selected Clang (`Int64` on 64-bit targets, `Int32` on 32-bit
targets) and accepts `--platform lp64`/`llp64`/`ilp32` to override it, choosing the width with
`Backends::Lean4::CrubyEmitter::Width` and the matching sample pool. `TRUST.md` and
  `CONTRACTS.md` record which width each form proves.
- A future change can replace the `Int` field with a bounded `Fixnum` subtype without changing the theorems'
  statements, because the invariant is already an explicit predicate.
