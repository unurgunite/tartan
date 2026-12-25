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

The cutoffs are mostly `cutoff.unsupported_syntax` from `switch` and `goto` statements, which the audit records instead of guessing.

## v0.3.1 pilot on installed C extension gems

Second pass on the gems installed with Ruby 4.0.10 (`json-3.3.2`, `msgpack-1.8.7`, `oj-3.17.8`) using the same
`Apple clang 21.0.0` driver and the headers under `$(ruby -rrbconfig -e 'print RbConfig::CONFIG["rubyhdrdir"]')`
and `rubyarchhdrdir`. No gem sources are committed; the cache stays outside the repository.

| Input | Functions | Findings | Cutoffs |
| --- | ---: | ---: | ---: |
| `json-3.3.2` `parser.c generator.c` | 418 | 30 | 60 |
| `msgpack-1.8.7` `ext/msgpack/*.c` | 1548 | 91 | 25 |
| `oj-3.17.8` `ext/oj/*.c` | 45030 | 157 | 228 |

The CRuby header inline helper `rb_num2char_inline` (40 findings in the `oj` text dump and 1 each in `json` and
`msgpack`) is a false positive in the same shape as `RB_TYPE_P`: the access sits after `RB_TYPE_P(x, RUBY_T_STRING)`
through the header's own constant-folding branch, and the audit only keeps `if`/loop guards from the audited file.
Most of the remaining findings are the same classes as before: constructor and converter results (`rb_str_buf_new`,
`rb_str_new`, `oj_safe_string_convert`), `switch (rb_type(v))` dispatch, and kernel conversions
(`StringValue`, `StringValuePtr`, `rb_check_type`). No finding looked like a confirmed
gem bug in this pass; the strongest candidate for a later check is the `oj` `custom.c`/`dump.c` wrapper
`oj_safe_string_convert`, which calls `StringValue(rstr)` in `oj.h` and then hands `rstr` to `RSTRING_PTR`/`RSTRING_LEN`.

Model changes from this pilot:

- `rb_check_type` and `StringValue` are now recognized as guards alongside `Check_Type` and `RB_TYPE_P`.
- `RSTRING_GETMEM(str, ptr, len)` is audited as a payload access on its first argument (it expands to
  `RSTRING_PTR` and `RSTRING_LEN` in real CRuby headers); `spec/fixtures/cruby_c/real_guards.c` pins both.
- The `RB_TYPE_P` macro expansion in real headers is a comma expression over `RSTRING_PTR`/`RSTRING_LEN`, which the
  AST walker still visits as ordinary calls; findings inside `rb_num2char_inline` stay visible rather than being
  filtered, so a reviewer can classify them.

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

## Documented limits

- `c-audit` recognizes `RB_TYPE_P`, `Check_Type`, `rb_check_type` and `StringValue` guards in local control flow. It does not infer types from constructors, class-equality checks, caller dispatch, or `switch` branches, so real code produces both false negatives and false positives. The `RB_TYPE_P` constant-folding branch in Ruby 4.0 headers means `rb_num2char_inline` is reported as unguarded.
- `c-audit` follows functions defined in the audited translation unit; header inline helpers can be reported with their header span, and unsupported statements are recorded as cutoffs.
- `zjit-audit` models the straight-line instruction subset parsed from the dump; programs dominated by calls, blocks, side exits, or unhandled YARV instructions produce few modeled checks and can report zero candidates even when the dump contains many functions.
- Neither audit is a proof of the audited program; both are triage tools over a subset.
