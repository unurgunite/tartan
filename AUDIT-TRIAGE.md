# Audit triage

This note records a triage pass over real inputs for `tartan c-audit` and `tartan zjit-audit`. It is a sample of how the audits behave on real code, not a soundness claim about CRuby, the audited extensions, or ZJIT.

## Tool versions and inputs

- TARTAN: the v0.2.4 development tree (`./bin/tartan --version` prints `tartan 0.2.3` before the release record bumps it).
- Clang: `Apple clang version 21.0.0 (clang-2100.1.1.101)`, used through `clang -Xclang -ast-dump=json -fsyntax-only`.
- Ruby: `ruby 4.0.3 (2026-04-21 revision 85ddef263a) +PRISM [arm64-darwin25]`.
- CRuby: the `v4.0.3` tag tarball fetched from `https://codeload.github.com/ruby/ruby/tar.gz/refs/tags/v4.0.3` and extracted outside the repository.
- Extensions: installed gem sources `json-3.3.1` and `msgpack-1.8.3`.
- ZJIT inputs: two small Ruby programs compiled locally with `ruby --zjit --zjit-call-threshold=1 --zjit-dump-hir`. The dumps were written under `/tmp` and are not checked in.

## C audit

The first run on real code returned zero findings on all inputs. Real CRuby 4.0.3 headers expose the payload accessors as uppercase inline functions and macro aliases (`RSTRING_LEN`, `RSTRING_PTR`, `RARRAY_PTR`, and `RARRAY_LEN` expanding to `rb_array_len`), while the audit only matched the lowercase stub names `rstring_len`, `rstring_ptr`, `rarray_len`, and `rarray_ptr`. The access table now recognizes both spellings, and `spec/fixtures/cruby_c/inline_accessors.c` pins the real-header pattern.

With the table updated, the audit reports:

| Input | Functions | Findings | Cutoffs |
| --- | ---: | ---: | ---: |
| CRuby `array.c string.c hash.c numeric.c vm_insnhelper.c` | 3438 | 340 | 198 |
| `json-3.3.1` `parser.c generator.c` | 414 | 30 | 57 |
| `msgpack-1.8.3` `ext/msgpack/*.c` | 1544 | 84 | 26 |

Example commands (the include paths point at the extracted CRuby tree and the installed gem sources):

```bash
./bin/tartan c-audit --format json \
  --include "$CRUBY/include" --include "$CRUBY" --include "$CRUBY/internal" \
  --include "$RUBY_INCLUDE/ruby-4.0.0" --include "$RUBY_INCLUDE/ruby-4.0.0/arm64-darwin25" \
  "$CRUBY/array.c" "$CRUBY/string.c" "$CRUBY/hash.c" "$CRUBY/numeric.c" "$CRUBY/vm_insnhelper.c"

./bin/tartan c-audit --format json \
  --include "$RUBY_INCLUDE/ruby-4.0.0" --include "$RUBY_INCLUDE/ruby-4.0.0/arm64-darwin25" \
  --include "$GEMS/json-3.3.1/ext/json/ext" --include "$GEMS/json-3.3.1/ext/json/ext/parser" \
  --include "$GEMS/json-3.3.1/ext/json/ext/generator" \
  "$GEMS/json-3.3.1/ext/json/ext/parser/parser.c" "$GEMS/json-3.3.1/ext/json/ext/generator/generator.c"

./bin/tartan c-audit --format json \
  --include "$RUBY_INCLUDE/ruby-4.0.0" --include "$RUBY_INCLUDE/ruby-4.0.0/arm64-darwin25" \
  --include "$GEMS/msgpack-1.8.3/ext/msgpack" \
  "$GEMS"/msgpack-1.8.3/ext/msgpack/*.c
```

### Triaged candidates

- `json-3.3.1` `generator.c:1153`, `generate_json_array`, `RARRAY_LEN(obj)` — false positive. The caller `generate_json_general` switches on `RB_BUILTIN_TYPE(obj)` and calls `generate_json_array` only under `case T_ARRAY` (`generator.c:1316-1318`). The audit tracks only local `RB_TYPE_P` and `Check_Type` guards, not `switch` dispatch or interprocedural facts.
- `json-3.3.1` `parser.c:984`, `json_string_unescape`, `RSTRING_PTR(result)` — false positive. `result` comes from `rb_str_buf_new(bufferSize)` on the previous line, which returns a String; the audit does not model constructor return types.
- `msgpack-1.8.3` `buffer.c:518`, `msgpack_buffer_all_as_string`, `RSTRING_PTR(string)` — false positive. `string` is created by `rb_str_new(NULL, length)` on the previous line.
- CRuby `internal/array.h:57`, `rb_ary_entry_internal`, `RARRAY_LEN(ary)` — false positive. Callers establish the array class first, for example `vm_insnhelper.c:7017` checks `RBASIC_CLASS(recv) == rb_cArray` before calling it; the audit does not model class-equality guards or the internal helper contract.

The cutoffs are mostly `cutoff.unsupported_syntax` from `switch` and `goto` statements, which the audit recorded instead of guessing; both are walked now, see "Switch guards and wrapper results".

## v0.3.1 pilot on installed C extension gems

First pass on `json-3.3.2`, `msgpack-1.8.7` and `oj-3.17.8`; second pass adds `openssl-4.1.0`, `nio4r-2.7.5`
and `pg-1.7.1-arm64-darwin`, all from the gems installed with Ruby 4.0.10. Every run uses the same
`Apple clang 21.0.0` driver with `--include` for the Ruby headers (`rubyhdrdir`, `rubyarchhdrdir`), plus the
OpenSSL 3.5 headers for `openssl` and `libpq` for `pg`. No gem sources are committed; the cache stays outside
the repository.

| Input | Functions | Findings | Cutoffs | Before model changes |
| --- | ---: | ---: | ---: | ---: |
| `json-3.3.2` `parser.c generator.c` | 418 | 24 | 60 | 30 |
| `msgpack-1.8.7` `ext/msgpack/*.c` | 1548 | 74 | 25 | 91 |
| `oj-3.17.8` `ext/oj/*.c` | 45030 | 78 | 228 | 177 |
| `openssl-4.1.0` `ext/openssl/*.c` | 14394 | 42 | 101 | 231 |
| `nio4r-2.7.5` `ext/**/*.c` | 882 | 4 | 10 | 4 |
| `pg-1.7.1-arm64-darwin` `ext/*.c` | 2086 | 44 | 71 | 44 |

The findings left after the second pass fall into four shapes, none of which looked like a confirmed gem bug:

- Constructor and factory results: `rb_str_new`, `rb_str_buf_new`, `rb_str_new_cstr` and friends now clear the
  guard, so what remains are results of local helpers and library calls (`ossl_str_new`, `ossl_to_der`,
  `rb_protect`, `rb_convert_type`, `rb_funcall(... inspect ...)`, `rb_attr_get`). Following them needs
  interprocedural summaries or runtime type knowledge that c-audit does not have.
- Struct fields: `RSTRING_PTR(this->null_string)` in `pg` is reported against the struct, not a local, because
  field accesses are not typed. The reported variable is the first name inside the access expression.
- Guards established inside a conditional branch, such as `if (!NIL_P(str)) StringValue(str);` followed by a
  later use after a second `if (NIL_P(str)) str = ...` factory branch. The branch-local guard does not survive
  the join.
- `switch (rb_type(v))` dispatch was an unsupported cutoff and the cases inside it were checked without a guard.

The strongest candidate for a later check is still the `oj` `custom.c`/`dump.c` wrapper `oj_safe_string_convert`,
which calls `StringValue(rstr)` in `oj.h` and then hands `rstr` to `RSTRING_PTR`/`RSTRING_LEN`.

Model changes from these pilots:

- `rb_check_type` and `StringValue` are recognized as guards alongside `Check_Type` and `RB_TYPE_P`.
- `rb_type(x) == T_ARRAY` (and the negated `!=` form) narrows like `RB_TYPE_P`. The type constant is a macro for
  an integer literal by the time Clang prints the AST, so the comparison is matched on the literal rather than on
  a name; guard matching also works without a source span, because macro expansions from a header carry offsets
  but no line.
- `RB_TYPE_P` in the shipped Ruby 4.0 headers expands to a `__builtin_constant_p` ternary whose constant arm
  calls `rbimpl_RB_TYPE_P_fastpath`. Both that name and a `ConditionalOperator` condition are followed, which
  removes the `rb_num2char_inline` false positives (40 in `oj`, 1 each in `json` and `msgpack`).
- `RSTRING_GETMEM(str, ptr, len)` is audited as a payload access on its first argument (it expands to
  `RSTRING_PTR` and `RSTRING_LEN` in real CRuby headers).
- The `rb_string_value`, `rb_string_value_ptr` and `rb_string_value_cstr` calls behind the `StringValue` macros
  are guards. Because Ruby 4.0 defines `StringValue(v)` as `rb_string_value(&(v))`, the `&` and the cast are
  read through.
- A variable assigned from a string factory carries a string guard from the assignment to the next write.
  Factories are recognized by Ruby C API family prefix (`STRING_FACTORY_PREFIXES`): `rb_str_new*`,
  `rb_str_buf_new*`, `rb_str_cat*`, `rb_str_append*`, `rb_str_dup*`, `rb_str_sub*`, `rb_str_encode*`,
  `rb_str_export*`, `rb_str_conv_enc*`, `rb_str_scrub`, `rb_str_ellipsize`, `rb_str_replace`,
  `rb_str_resize`, `rb_str_freeze`, `rb_sprintf`/`rb_vsprintf`/`rb_enc_sprintf`/`rb_f_sprintf`,
  `rb_external_str_new*`, `rb_locale_str_new*`, `rb_filesystem_str_new*`, `rb_obj_as_string`, `rb_id2str`,
  `rb_sym2str`, `rb_sym_to_s`, `rb_inspect`, `rb_any_to_s`, `rb_ary_to_s`, `rb_big2str`, `rb_fix2str`,
  `rb_enc_uint_chr`, `rb_econv_str_*`, `rb_econv_substr_*` and the `rb_interned_str*`/`rb_enc_interned_str*`
  families. The families are deliberately narrow: the VALUE-returning functions in the same Ruby headers
  that return another type (`rb_str_equal`, `rb_str_intern`, `rb_str_length`, `rb_str_split`,
  `rb_str_to_inum`, `rb_str2inum`, `rb_check_string_type`) stay outside every prefix, so an unknown
  function remains an unguarded access instead of silently becoming a guard. The factory macros expand to a
  `__builtin_constant_p` ternary whose branches call `rb_str_new_static`/`rb_str_new` or
  `rbimpl_str_new_cstr`/`rb_str_new_cstr`, so only callee names are read from the ternary and the `rbimpl_`
  prefix is folded onto `rb_`. `spec/fixtures/cruby_c/real_guards.c` covers both directions: a factory from
  the family clears the access, while `VALUE length = rb_str_length(value); RSTRING_LEN(length)` stays a
  finding.
- A bare guard call statement (`Check_Type(x, T_STRING);`, `StringValue(x);`) guards the rest of the block, and
  statements inside `case` bodies and other generic statement children now go through the same post-statement
  guard step as top-level compound statements.
- A guard records the type it checks: `string` for `RB_TYPE_P`/`Check_Type`/`StringValue` with `T_STRING` and
  for string factories, `array` for `T_ARRAY`, and the constant's name otherwise. An access is cleared only by
  a guard of the matching type, so `RB_TYPE_P(x, T_ARRAY)` followed by `RSTRING_LEN(x)` is reported as
  `RSTRING_LEN on x is guarded as array, not string`. Before this, any guard satisfied any access, which would
  have hidden a type-confusion bug. None of the six gems contains that shape; the probe and
  `spec/fixtures/cruby_c/real_guards.c` pin it (`wrong_string_guard`, `wrong_array_guard`).
- `spec/fixtures/cruby_c/real_guards.c` pins all of the above, including a factory assignment and a factory
  declaration inside `switch` cases, a statement guard inside a `case`, and a guard whose type does not match
  the access it would hide.

## Switch guards and wrapper results

`switch (rb_type(v))` and `switch (RB_BUILTIN_TYPE(v))` now carry the label's type constant as a guard for `v`
inside each `case` body. `default:` and unknown labels drop the guard, the guard does not leak past the switch,
and a `case` body that accesses the wrong payload still produces a finding (`RSTRING_LEN on v is guarded as
string, not array`). `SwitchStmt` and `GotoStmt` are no longer unsupported-syntax cutoffs; `IndirectGotoStmt`
still is, because a computed label cannot be ordered statically.

A `goto` label is a join: the control flow graph resolves each `goto` to its label, and the join intersects the facts
that hold on every incoming path, so a fact survives only when every path carries it and conflicting facts drop
without a cutoff. `spec/fixtures/cruby_c/goto_guard.c` pins a jump over a guard (`after_goto` is still reported), a
forward jump out of a guarded block (`guarded_forward_goto` keeps its guard before the label) and a backward jump
(`backward_goto` is reported, since the loop can reach the access before any guard).
`spec/fixtures/cruby_c/goto_joins.c` pins a forward join that keeps a fact common to both paths and a conflicting
join that drops it and reports the access.
`spec/fixtures/cruby_c/branch_guard.c` pins the label join with facts in force, and
`spec/fixtures/cruby_c/cfg_joins.c` pins the dataflow cases: a guard on both arms surviving a join, a guard on one arm
being dropped, a loop keeping a guard it does not write, a loop write dropping it, and a label reached only by a
guarded jump.

`spec/fixtures/cruby_c/path_writes.c` pins the conservative write rules: a write through a pointer (`*slot = 0`), an
array element (`values[0] = 0`), a struct field (`payload->other = 0`) or a call taking an address or pointer
argument drops the guarded facts so the following access is reported, while a guard on one struct field does not
stand in for another field and a call whose arguments are values or literals keeps the guard.
`spec/fixtures/cruby_c/dynamic_indices.c` pins array elements keyed by a constant or known local index: the element
path stays distinct from the base variable and from another index, assigning the index invalidates the element fact,
a helper guard applies to the element argument, and a complex index falls back to the base variable with a
`cutoff.unsupported_syntax` cutoff naming the reason.
`spec/fixtures/cruby_c/multi_facts.c` pins coexisting facts for one variable (`not array` together with `string`), a
join that keeps the negative fact while dropping the positive one, and the false edge of a conjunction not proving
the negated guard. `spec/fixtures/cruby_c/helper_guards.c` pins a local statement helper that leaves its parameter
guarded, a local predicate helper used as a condition, and `cutoff.unsupported_syntax` cutoffs for a helper that
guards on one path only and for a guard inside an unmodelled `||` condition.
`spec/fixtures/cruby_c/helper_guards_multi.c` pins helpers whose guarded parameter follows a flag, a helper that
guards both parameters, argument matching that leaves a mismatched argument unguarded, and a one-path helper that
still records a cutoff.

`spec/fixtures/cruby_c/switch_guards.c` covers the dispatch, the reversed label, `default`, the guard not
leaking after the switch, fallthrough between labels, and a `break` that ends an arm: a statement after `break` /
`return` inside the arm is no longer read under the arm's guard and reports a finding (`switch_after_break`).
A non-terminating arm whose body falls through to the next label joins paths with different guards: the fallthrough
records a `cutoff.unsupported_syntax` cutoff and drops the guard, so `switch_fallthrough` now reports an
unguarded `RARRAY_LEN` as well as the cutoff.

The wrapper case is left as a documented interprocedural limit. `rb_str_new`, `rb_str_buf_new`, `rb_sym2str`
and `StringValue` only give the model a guarded local when the result is assigned or declared in the same
function (`VALUE str = rb_str_new(...)`, `StringValue(value)`). A wrapper like `oj_safe_string_convert` is
clean inside (its `StringValue` guards the returned value for its own body), but a caller that stores the
wrapper's result in a local gets no type for it, and an inline factory expression such as
`RSTRING_LEN(rb_str_new_cstr("abc"))` or `RSTRING_LEN(rb_sym2str(value))` still produces a finding because
the guard is attached to a variable, not an expression. `spec/fixtures/cruby_c/wrapper_returns.c` pins the
three shapes: the wrapper itself has no findings, the caller of the wrapper is reported, and inline factory
calls are reported. A helper that guards its parameters is modelled (`helper_guards.c`, `helper_guards_multi.c`) for every guarded
parameter position, and returning a guarded or newly constructed value still is not propagated to callers.

Re-measured on the cached gem sources (`json-2.19.9`, `msgpack-1.8.2`, `oj-3.17.3`, Ruby 4.0.10 headers,
Apple clang 21.0.0) with the same include directories as the pilot above:

| Input | Findings before | Findings after | Cutoffs before | Cutoffs after |
| --- | ---: | ---: | ---: | ---: |
| `json-2.19.9` `parser.c generator.c` | 14 | 14 | 28 | 0 |
| `msgpack-1.8.2` `ext/msgpack/*.c` | 67 | 67 | 26 | 0 |
| `oj-3.17.3` `ext/oj/*.c` | 81 | 75 | 226 | 0 |

The six removed `oj` findings are accesses in `case T_STRING`/`case T_ARRAY` branches of `switch
(RB_BUILTIN_TYPE(v))` (`mimic_walk`, `oj_reg_odd`, `make_only_value`, `parse_options_cb`, `opt_decimal_set`,
`opt_missing_class_set`). The remaining findings are wrapper results, struct fields and library calls listed
above.

Every remaining finding is an access the audit cannot justify from the function's own statements, and none of
them is claimed to be a bug. `msgpack` is the clearest case: `msgpack_buffer_append_string` and
`msgpack_buffer_append_string_reference` take a `VALUE` from an internal caller that has already checked it
(`msgpack_packer_write_string_value` guards with `RB_TYPE_P` before calling), so the access is safe but the
check is in another function. `json`'s `rstring_cache_cmp`, `raw_generate_json_string` and `generate_json_array`
have the same shape: the exported entry points guard, the static helpers below them take the payload on trust.
`oj` is the same pattern plus struct fields. Turning these into proved accesses needs return-type inference for
local helpers and struct field types, which is the interprocedural limit described above.

## ZJIT audit

Sample one:

```ruby
def add(a, b)
  a + b
end

def clamp(x)
  if x < 0
    0
  else
    x
  end
end

def label(x)
  x.nil? ? "none" : x.to_s
end

def total(n)
  i = 0
  sum = 0
  while i < n
    sum = add(sum, clamp(i))
    i += 1
  end
  sum
end

puts label(nil)
puts label("x")
puts total(50)
```

Sample two:

```ruby
def widen(x)
  x = x.to_i
  x + 1
end

def choose(flag)
  flag ? 10 : 20
end

def join_pair(a, b)
  a + b
end

def count_up(n)
  total = 0
  i = 0
  while i < n
    total += choose(i.even?)
    i += 1
  end
  total
end

puts widen("3")
puts join_pair("a", "b")
puts count_up(40)
```

Commands:

```bash
ruby --zjit --zjit-call-threshold=1 --zjit-dump-hir /tmp/zjit_sample.rb > /tmp/zjit_sample.hir
./bin/tartan zjit-audit --format json /tmp/zjit_sample.hir
ruby --zjit --zjit-call-threshold=1 --zjit-dump-hir /tmp/zjit_sample2.rb > /tmp/zjit_sample2.hir
./bin/tartan zjit-audit --format json /tmp/zjit_sample2.hir
```

Results: sample one parsed 5 functions and reported 0 candidates; sample two parsed 6 functions and reported 0 candidates. Both commands exited 0. This is a negative result for the modeled straight-line subset: the sample programs did not produce a modeled type mismatch.

## v0.4.0 ZJIT pilot on real test suites

Three real test runs under Ruby 4.0.10 with `--zjit --zjit-call-threshold=1 --zjit-dump-hir`:

| Target | Suite result | HIR functions | Instructions | Candidates before | Candidates after |
| --- | --- | ---: | ---: | ---: | ---: |
| `erb` (CRuby `test/erb/test_erb.rb`) | 40 tests, 3 errors | 1,302 | 16,793 | 107 | 0 |
| `minitest-6.0.0` (`test/minitest/test_minitest_test.rb`) | 64 runs, 0 failures | 857 | 10,838 | 80 | 0 |
| `json` (CRuby `test/json/json_parser_test.rb`) | 51 tests, 1 failure, 4 errors | 849 | 13,446 | 93 | 0 |

The 107 + 80 + 93 findings across all three targets were all `StringConcat` operands typed `String` while the audit demanded `StringExact`. ZJIT's
`zjit/src/hir.rs` asserts `String` for concat strings and yields `StringExact`; the rule now accepts `String` (with
`StringExact` covered by `String`) and still rejects `String` where `StringCopy` requires `StringExact`. Dumps were
extracted from the interleaved test stdout and kept under `/tmp`; the full recipe, counts and recommendation are in
[ZJIT.md](ZJIT.md). No real ZJIT bug was found, and a full test-suite gate is not recommended yet.

A follow-up widening added `Const` literal types, fixed result types from `infer_type` (`NewArray`, `NewHash`,
`ToRegexp`, `ArrayLength`, `IsA`, `BoxBool`, `StringIntern`, `ObjectAlloc`, `AnyToString`, `LoadPC`, the
`BasicObject`-returning calls and loads) and the ZJIT subtype DAG (`StringExact <: String`, `Fixnum <: Integer`,
`TrueClass|FalseClass <: BoolExact`, Ruby values `<: BasicObject <: RubyValue`, C types separate). Re-running the
same three pilot dumps gives 0 candidates and about 98% of typed instructions covered; `corpus/jit` stays at
0 candidates. The remaining frequent instruction is the `CCall`/`CCallWithFrame`/`CCallVariadic` family, whose
type ZJIT copies from the CRuby method annotations: a call reduced from `SendWithoutBlock` carries the annotation and
one reduced from `Send` hardcodes `BasicObject`, so a table copied from those annotations only compares ZJIT with
itself (it produced five false candidates for annotated `String#to_s` calls printed as `BasicObject`). Those
instructions are left out of the transfer-rule check.

## v0.5.0 C extension sweep with sanitizers

Measured 2026-12-30 on the cached gem sources under `~/.cache/tartan/cve-gems` (22 version trees, 455 `.c` files)
with Apple clang 21.0.0 and `./bin/tartan` from the v0.5.0 tree. Every `.c` file was passed to `c-audit` on its own
with the gem tree as `--include`, because a directory argument is not expanded:

```bash
for g in ~/.cache/tartan/cve-gems/*/; do
  for f in $(find "$g" -name '*.c' | sort); do
    ./bin/tartan c-audit --include "$g" --format json "$f"
  done
done
```

| Gem | `.c` files | Functions | Findings | Cutoffs | Findings by access |
| --- | ---: | ---: | ---: | ---: | --- |
| `ccsv-1.1.0` | 1 | 2 | 0 | 0 | — |
| `cgi-0.3.1` | 1 | 13 | 10 | 0 | `RSTRING_LEN` 6, `RSTRING_PTR` 4 |
| `graphql-c_parser-1.1.4` | 3 | 17 | 1 | 0 | `RSTRING_LEN` 1 |
| `json-2.19.9` | 3 | 228 | 10 | 0 | `RSTRING_GETMEM` 3, `RSTRING_LEN` 2, `RSTRING_PTR` 3, `RARRAY_LEN` 2 |
| `msgpack-1.8.2` | 12 | 734 | 55 | 0 | `RSTRING_LEN` 34, `RSTRING_PTR` 12, `RSTRING_GETMEM` 8, `RARRAY_LEN` 1 |
| `oj-3.17.3` | 41 | 39,825 | 122 | 0 | `RSTRING_LEN` 63, `RSTRING_PTR` 42, `RARRAY_LEN` 17 |
| `ox-2.8.2` | 16 | 492 | 32 | 0 | `RSTRING_LEN` 26, `RARRAY_LEN` 3, `RARRAY_PTR` 3 |
| `redcarpet-3.3.2` | 10 | 214 | 4 | 0 | `RSTRING_PTR` 2, `RSTRING_LEN` 2 |
| `yajl-ruby-1.4.3` | 9 | 142 | 0 | 0 | — |
| `zlib-3.2.3` | 1 | 191 | 90 | 0 | `RSTRING_LEN` 59, `RSTRING_PTR` 29, `RSTRING_GETMEM` 2 |

The older versions in the same cache (`cgi-0.3.0`, `graphql-c_parser-1.1.3`, `json-2.19.2/3/8`, `msgpack-1.8.0`,
`oj-3.16.9`, `ox-2.8.1`, `redcarpet-3.3.1`, `yajl-ruby-1.4.1/2`, `zlib-3.2.2`) give the same findings within one or two
per file set: `msgpack-1.8.0` 55, `oj-3.16.9` 121, `zlib-3.2.2` 91. No gem produced a cutoff, and no finding is a
confirmed bug.

**Sanitizer check.** Four extensions were rebuilt with AddressSanitizer and UndefinedBehaviorSanitizer
(`CFLAGS`/`LDFLAGS`/`DLDFLAGS` set to `-fsanitize=address,undefined`) and run with a Ruby driver over the public API:
`msgpack-1.8.2`, `json-2.19.9`, `oj-3.17.3` and `zlib-3.2.3`. All four runs exited 0 with no sanitizer report on
Apple clang. On Linux, UBSan flags `msgpack-1.8.2` `ext/msgpack/buffer.c:425-426` when the driver appends to an empty
`MessagePack::Buffer`: `memcpy(NULL, data, 0)` and `NULL + 0` trip glibc's `nonnull` attribute and the
`pointer-overflow` check. That is an upstream zero-length operation in the pinned gem, not a TARTAN finding; the gate
suppresses `nonnull-attribute` and `pointer-overflow` in that file only so the four drivers stay green on both
platforms.
The sanitizer run is a CI gate: `ruby scripts/check_c_sanitizers.rb --check` downloads the four archives pinned by
SHA-256, builds each extension with `-fsanitize=address,undefined`, runs the committed drivers under
`spec/fixtures/cruby_c/sanitizer_extensions/`, and fails on a sanitizer report or a drift from
`scripts/c_sanitizers.json`. The audit table above is also a snapshot of the cached `cve-gems` trees; the `c-audit`
verdicts are covered in CI by the fixtures in `spec/fixtures/cruby_c/`.
So **no finding from this sweep is sanitizer-confirmed**. Every finding is model-only: an access the audit cannot
justify from the function's own guards. The earlier pilot and the sanitizer fixture (`scripts/c_sanitizers.sh`) show the
audit catches an actual unguarded read on a miniature, but on these real extension APIs the flagged accesses are
wrapper results, struct fields, `switch`-dispatched callers and library calls whose guards the audit does not follow.
`c-audit` is a single-translation-unit, syntactic check: it has no interprocedural inference, and a clean run says
nothing about code paths the driver did not exercise.

## Documented limits

- `c-audit` recognizes `RB_TYPE_P`, `Check_Type`, `rb_check_type`, `StringValue`, `rb_type(x) == T_*` guards, `switch (rb_type(v))`/`switch (RB_BUILTIN_TYPE(v))` case labels and `goto` labels inside one function, string factory results assigned to a local by Ruby C API family prefix, and simple same-translation-unit helper calls whose parameters are left guarded on every return or whose return expression is a guard, matched to call arguments by position. Struct field paths (`s->field`) and array subscripts keyed by a constant or known local variable (`a[0]`, `a[i]`) keep their path in the variable key, while other index expressions fall back to the base variable with a cutoff reason; writes through pointers, array elements, struct fields and pointer/address call arguments drop tracked facts conservatively, and `goto` label joins intersect the facts common to every incoming path. It does not infer types from helper return values (including StringValue wrappers), class-equality checks, caller dispatch, or inline factory expressions, and a guard it cannot model (a helper guarding only some paths, a guard inside an unmodelled `||` condition) is reported as a `cutoff.unsupported_syntax` cutoff instead of being trusted. Real code still produces both false negatives and false positives.
- `c-audit` follows functions defined in the audited translation unit; header inline helpers are audited too, including the guard they carry (for example `rb_num2char_inline` in Ruby 4.0's `char.h`), and unsupported statements such as indirect gotos are recorded as cutoffs.
- `zjit-audit` models the straight-line instruction subset parsed from the dump; programs dominated by calls, blocks, side exits, or unhandled YARV instructions produce few modeled checks and can report zero candidates even when the dump contains many functions. `CCall*` results are not checked because ZJIT derives them from its own CRuby annotations and hardcodes `BasicObject` on the `Send` lowering path, so the only available expectation would be ZJIT's own answer.
- Neither audit is a proof of the audited program; both are triage tools over a subset.
- `c-audit` has no general interprocedural inference: a guard established by a caller, a wrapper return type or a
  struct field through an alias is outside its model, so on real extensions the flagged accesses are model-only and the
  sanitizer runs above found no confirmed memory error.
