# CRuby length clamps checked in Lean

`tartan c-verify` turns a recognised length clamp into a Lean obligation over the `Tartan.CRuby` model and runs
`lake env lean` on it. A clamp is `if (cond) { len = orig - pos; }` with no else branch, where the locals have an
integer type, in one of two shapes:

- **additive** — `orig < pos + len`: the sum wraps in 64-bit signed arithmetic, so the condition is skipped for large
  `len`;
- **subtractive** — `len > orig - pos`: the check cannot wrap.

The obligation is `len ≤ orig - pos` after the clamp. A rejected proof is called refuted only when Lean accepts the
negated bound at one concrete input; otherwise the obligation stays a cutoff.

## Recipe

The sweep below ran over the CRuby 4.1.0 source tree (commit `149c31e`) kept in the same cache the drift checker uses:

```bash
CRUBY=~/.cache/tartan/cruby/v4.1.0
./bin/tartan c-verify --include "$CRUBY/include" --include "$CRUBY" "$CRUBY/array.c"
```

Over every top-level `.c` file of the tree:

```bash
for f in "$CRUBY"/*.c; do
  ./bin/tartan c-verify --include "$CRUBY/include" --include "$CRUBY" "$f"
done
```

## Sweep result (CRuby 4.1.0)

The sweep is re-run by `ruby scripts/check_cruby_clamps.rb --check` against the pinned tree (`--fetch` downloads
it and the script configures it when the generated header is absent), compared with `scripts/cruby_clamps.json`.
The compiler is chosen by preprocessing `<stddef.h>` with `TARTAN_CLANG` when set, then `clang`, then `clang-22`
down to `clang-14`; the chosen path is exported as `TARTAN_CLANG` for the `c-verify` runs. The baseline records the files, obligations and verdicts below and
fails on a new refuted obligation, a new cutoff, or drift in any count. A refuted or cutoff verdict recorded in the
baseline is reported by the command and accepted, so the sweep stays green while the model catches up. CI runs it in
the `CRuby corpus` job.

`tartan c-verify` emits two kinds of obligation: length clamps (the two shapes above) and element-access bounds
(`RARRAY_AREF`/`RARRAY_PTR`/`RSTRING_PTR` accesses with an index and length). The sweep records both; the table
below lists every clamp obligation, and the 219 bounds obligations (1 proven, 218 refuted at `index = 0, len = 0`
because the model has no path preconditions) are listed in `scripts/cruby_clamps.json`.

| File | Function | Line | Verdict |
|---|---|---|---|
| `array.c` | `ary_slice_bang_by_rb_ary_splice` | 4631 | proven |
| `array.c` | `binomial_coefficient` | 7537 | proven |
| `re.c` | `match_aref` | 3321 | proven |
| `string.c` | `rb_str_subpos` | 3575 | proven |
| `string.c` | `rb_str_update` | 6642 | proven |
| `string.c` | `rb_str_bit_count` | 8939 | proven |
| `string.c` | `rb_str_bit_index` | 9079 | proven |
| `string.c` | `str_byte_substr` | 9380 | proven |

Counts: 114 top-level `.c` files, 113 parsed by Clang, 8 clamp obligations in 4 files (all proven) and 219 bounds
obligations in 39 files (1 proven, 218 refuted).

The check command is:

```bash
ruby scripts/check_cruby_clamps.rb --fetch --check
```

`--write-baseline` refreshes `scripts/cruby_clamps.json` after a deliberate model change; `--self-test` exercises the
comparison, drift and parser cases without tartan or Lean. The sweep runs one `tartan c-verify` per top-level `.c`
file in parallel (`TARTAN_JOBS` caps the workers at 8).

## Pre-fix check (CRuby 4.0.10 `array.c`, before `004a86462b`)

`ary_slice_bang_by_rb_ary_splice` at line 4301 has the additive condition `if (orig_len < pos + len)` and is
**refuted** with the witness `orig=0, pos=1, len=9223372036854775807`; `binomial_coefficient` at line 7186 is still
proven. The two adapted fixtures in `spec/fixtures/cruby_c` (`slice_clamp.c`, `slice_clamp_legacy.c`) carry the same
pair for the test suite.

## False positives caught during the sweep

The first pass also matched `if (pend < p + n) n = (int)(pend - p);` in `rb_str_escape` and `rb_str_inspect`
(`string.c`): pointer arithmetic that has the additive shape and no length meaning. The recogniser now requires the
locals to have an integer type, and `spec/fixtures/cruby_c/slice_clamp_pointer.c` pins that refusal.

## Limits

- Two shapes only. `orig < len + pos`, `pos <= orig - len` or a clamp inside a helper the walk does not read are
  invisible (false negative), not cutoffs.
- The obligation covers the clamp's own bound. It does not state the function's preconditions on `pos` and `len`, so a
  proven verdict says nothing about the surrounding checks.
- The witness search samples a fixed set of 64-bit values; the verdict stays a cutoff until Lean accepts a witness.
- Files that need generated headers or build configuration are parse errors, not proofs.
