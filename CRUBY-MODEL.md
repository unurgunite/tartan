# Comparing the CRuby model with the runtime

`tartan c-verify` emits Lean obligations whose statements are about the model in
`lean/Tartan/CRuby.lean`: tags, lengths and the length clamp are modelled, not
the CRuby interpreter ([TRUST.md](TRUST.md)). Lean proves the obligation over
that model, so a model that disagrees with CRuby would make a proof describe
something other than CRuby. `scripts/check_cruby_model.rb` pins the gap with a
finite grid: it compiles a small C extension against the headers of the running
Ruby, observes `RB_TYPE_P`, `RARRAY_LEN` and `RSTRING_LEN` on real `VALUE`s,
evaluates the same inputs through the Lean model and compares the results.

## Recipe

```bash
ruby scripts/check_cruby_model.rb
ruby scripts/check_cruby_model.rb --check
ruby scripts/check_cruby_model.rb --write-baseline
ruby scripts/check_cruby_model.rb --json
ruby scripts/check_cruby_model.rb --self-test
```

A run needs Ruby with its development headers (`rubyhdrdir`), a C compiler and
`lake` with the Lean project built (`cd lean && lake build`). `--check` fails
when the number of compared cases falls below `scripts/cruby_model.json` or
mismatches rise above it; `--write-baseline` refreshes that file after a
deliberate change to the grid. Exit codes are 0 for agreement and a met
baseline, 1 for a mismatch or baseline violation, and 2 for a setup error such
as a missing `lake`, compiler or header.

## What a run does

1. Builds a C extension against the headers of the running Ruby. The extension
   exposes `RB_TYPE_P` over the nine modelled tags as a bit mask, `RARRAY_LEN`
   when the value is an array and `RSTRING_LEN` when it is a string.
2. Creates 17 real `VALUE`s: `nil`, `false`, `true`, fixnums 0, 1 and -1,
   floats 0.0 and 1.5, a symbol, a plain object, arrays of length 0, 1 and 3, a
   frozen array of length 3, strings of length 0 and 3, and a frozen string of
   length 3.
3. Generates a Lean module that imports `Tartan.CRuby`, builds the matching
   model values and prints the same observations with `#eval`, then runs
   `lake env lean` on it from `lean/`.
4. Compares the observations by case: 9 tags across 17 inputs for
   `RB_TYPE_P`, and `rarrayLen?`/`rstringLen?` across all 17 inputs, including
   `none` for values of another type.

A mismatch is reported as the case, the runtime value and the model value, for
example `cruby_model: mismatch type|nil|array: runtime=false model=true`, and
the run exits 1 before checking the baseline.

## Measurements

Measured on 2026-12-30 with Ruby 4.0.10 (the version pinned in `.ruby-version`):

| Metric | Value |
|---|---:|
| Inputs | 17 |
| Modelled tags | 9 |
| `RB_TYPE_P` cases | 153 |
| `RARRAY_LEN` and `RSTRING_LEN` cases | 34 |
| Compared cases | 187 |
| Mismatches | 0 |

No mismatches were observed. The self-test proves the comparison is not blind:
it flips a tag result (`type|nil|array`), changes an array length to `none`,
lowers the baseline count and raises the mismatch count, and requires every
change to be reported.

## Coverage limits

- The grid is finite: 17 values, nine modelled tags. It is a smoke test of the
  model, not a proof that the model agrees with CRuby for every value.
- The model has nine tags. Bignums, regexps, hashes, classes and modules,
  structs, data objects, complex and rational values, and dynamic symbols are
  outside `RubyType` and are not compared.
- The harness compares the tag test and the length accessors. It does not
  compare the heap layout, frozen flags, shape identities, allocation or GC,
  and it does not exercise the Clang AST walk, the clamp recogniser or the
  emitted proof script; those remain trusted or tested by their own checks.
- The extension is compiled against the headers of the Ruby that runs the
  script, so headers and runtime belong to the same installation. Agreement on
  another CRuby version is not measured here.
- `Check_Type` is not driven separately. In the model `checkType` reduces to
  equality of the tag (`checkType_some`), which is the same test `RB_TYPE_P`
  performs and which the grid covers.
