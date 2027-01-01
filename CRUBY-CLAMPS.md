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

The sweep below ran over the CRuby 4.1.0 source tree (commit `149c31e`) kept in the same cache the drift checker uses.
The source archive has no generated `ruby/config.h`, so the sweep configures the tree (`autogen.sh` runs only when
`configure` is missing) and passes the generated header directory to Clang:

```bash
CRUBY=~/.cache/tartan/cruby/ruby-4.1.0
(cd "$CRUBY" && ./configure --disable-install-doc)
ARCH_INCLUDE=$(dirname "$(dirname "$(find "$CRUBY/.ext/include" -name config.h | head -1)")")
./bin/tartan c-verify --include "$CRUBY/include" --include "$CRUBY" --include "$ARCH_INCLUDE" "$CRUBY/array.c"
```

Over every top-level `.c` file of the tree:

```bash
for f in "$CRUBY"/*.c; do
  ./bin/tartan c-verify --include "$CRUBY/include" --include "$CRUBY" --include "$ARCH_INCLUDE" "$f"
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

The clamp sweep also recognises equivalent reorderings and folded constants of the two shapes and reports other
clamp-shaped statements whose condition names their variables as `unrecognised` cutoffs with a reason. The
refuted obligation is `string.c:7078 rb_str_slice_bang` (`if (beg + len > slen) len = slen - beg;`), an additive
clamp written with the comparison sides swapped. Its witness uses unconstrained inputs (`orig = 0`), which the
function's earlier `beg != 0` branch excludes; the obligation model has no preconditions. The six cutoffs are
`||`-combined or offset clamp shapes that the recogniser reports as `unrecognised`.

| File | Function | Line | Verdict |
|---|---|---|---|
| `array.c` | `ary_subseq_len` | 1762 | cutoff |
| `array.c` | `ary_splice` | 2404 | cutoff |
| `array.c` | `ary_slice_bang_by_rb_ary_splice` | 4631 | proven |
| `array.c` | `binomial_coefficient` | 7537 | proven |
| `compile.c` | `calc_padding` | 1138 | cutoff |
| `gc.c` | `gc_profile_record_get` | 12812 | cutoff |
| `re.c` | `match_aref` | 3321 | proven |
| `string.c` | `rb_str_subpos` | 3575 | proven |
| `string.c` | `rb_str_rindex` | 5323 | cutoff |
| `string.c` | `rb_str_byterindex` | 5458 | cutoff |
| `string.c` | `rb_str_update` | 6642 | proven |
| `string.c` | `rb_str_slice_bang` | 7078 | refuted |
| `string.c` | `rb_str_bit_count` | 8939 | proven |
| `string.c` | `rb_str_bit_index` | 9079 | proven |
| `string.c` | `str_byte_substr` | 9380 | proven |

Counts: 114 top-level `.c` files, 114 parsed by Clang, 39 with obligations (234 in total: 9 proven, 219 refuted,
6 cutoff). The clamp obligations are 15 in 5 files (8 proven, 1 refuted, 6 cutoff); the other 219 are element-access
bounds obligations (1 proven, 218 refuted).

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
  proven verdict says nothing about the surrounding checks and a witness may sit on an input the surrounding branches
  exclude.
- The witness search draws from a boundary pool around 0, 1 and the `Int64` extremes plus their complements, and stays
  a cutoff until Lean accepts a witness.
- The sweep configures the pinned tree so CRuby's generated `ruby/config.h` exists; hand-running `c-verify` on an
  unconfigured source archive reports files that need generated headers as parse errors, not proofs.
