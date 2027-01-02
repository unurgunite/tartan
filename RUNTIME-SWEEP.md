# Runtime observation sweep over the gem corpus

Measured 2026-12-30 with `./bin/tartan` from the v0.5.0 tree, Ruby 4.0.10 and the cached gem trees under
`~/.cache/tartan/ruby-corpus` (65 gems). This report records what `tartan runtime --declarations` observed on 16 of
those gems, and triages each violation by hand. It is a sample of the tool on real APIs, not a scan for bugs.

The sweep is checked against `scripts/runtime_sweep.json` by `ruby scripts/check_runtime_sweep.rb --fetch --check`
(CI runs it in the RBS corpus job). The script pins the 16 gem versions through `scripts/ruby_gem_corpus.txt` and the
signatures through commit `4c79a6c51162eb00619eaed6fa65241c0f1c421e` of `ruby/gem_rbs_collection`; `--check` fails when
the observed, violated, matched or unobserved counts change, when a violation row (kind, symbol, parameter, expected
type, observed class and reason) is added or removed, when the per-gem violation kind counts change, or when the set of
matched symbols changes. `--self-test` exercises those comparisons without tartan or network access.

## Recipe

RBS for the gems comes from the `ruby/gem_rbs_collection` repository, not from the gems themselves, because the
cached gem trees do not ship signatures. The drivers are committed under `spec/fixtures/runtime_sweep/` and load the
gem from the cached tree:

```bash
# one command: fetch pinned inputs if missing, then compare with the baseline
ruby scripts/check_runtime_sweep.rb --fetch --check

# what the script runs per gem (gem versions in scripts/ruby_gem_corpus.txt)
./bin/tartan declarations --gem <name> --gem-version <version> \
  -o <decl>.json <gem_rbs_collection>/gems/<name>/<rbs-version>
lib="$HOME/.cache/tartan/ruby-corpus/<name>-<version>/lib"
./bin/tartan runtime --paths "$lib" --declarations <decl>.json \
  --format json -- ruby -I "$lib" spec/fixtures/runtime_sweep/<driver>.rb
```

`concurrent-ruby` uses `lib/concurrent-ruby` as its lib root; the other gems use `lib`.

Every `tartan declarations` conversion exited 1 with converter warnings (overloads, blocks, intersections), and the
resulting document was still used. `regexp_parser`, `regexp_parser`'s own driver, `concurrent-ruby` and `rake` are
the only drivers that needed a rewritten line to load; the driver bodies are otherwise short API samples.

## Measurements

| Gem | RBS | Observed methods | Violated methods | Matches | Unobserved |
| --- | --- | ---: | ---: | ---: | ---: |
| addressable | 2.10 | 97 | 0 | 28 | 119 |
| ast | 2.4 | 11 | 0 | 4 | 7 |
| builder | 3.3 | 24 | 0 | 8 | 11 |
| concurrent-ruby | 1.1 | 170 | 2 | 17 | 886 |
| csv | 3.3 | 80 | 3 | 16 | 141 |
| diff-lcs | 2.0 | 34 | 3 | 4 | 116 |
| erubi | 1.13 | 10 | 0 | 9 | 13 |
| excon | 1.12 | 19 | 0 | 9 | 226 |
| i18n | 1.10 | 55 | 3 | 38 | 244 |
| jwt | 3.3 | 128 | 4 | 43 | 203 |
| rack | 2.2 | 48 | 1 | 29 | 692 |
| rake | 13.4 | 11 | 2 | 1 | 338 |
| regexp_parser | 2.13 | 83 | 0 | 0 | 408 |
| thor | 1.5 | 103 | 2 | 15 | 420 |
| tzinfo | 2.0 | 100 | 12 | 29 | 252 |
| zeitwerk | 2.8 | 17 | 0 | 2 | 129 |

Total: 990 observed methods, 32 violated methods, 252 matches, 4,205 unobserved. Violations are repeated per call in
the JSON, so the counterexample count is lower than 19; the table below lists each group once.

## Triage

Each group of violations was re-run by hand against the gem without the observer, or read against its source. The
classes are: **declaration drift** (the RBS disagrees with the implementation), **converter limit** (the runtime
comparison does not know a subtype, module or type variable the declaration uses), and **collector limit** (the
observer itself binds the wrong parameter).

| Gem | Symbol | Observed vs declared | Class | Manual check |
| --- | --- | --- | --- | --- |
| concurrent-ruby | `Concurrent.global_io_executor` | returns `Concurrent::CachedThreadPool`, declared `Concurrent::ExecutorService` | converter limit | `CachedThreadPool.ancestors` includes `Concurrent::ExecutorService`; the runtime check does not know the include relation |
| csv | `CSV#read` | returns `Array` or `CSV::Table`, declared `Rows` | converter limit | `Rows` is a class type variable in `class CSV[out Elem, out Rows]`, not instantiated by the converter |
| diff-lcs | `Diff::LCS#patch` | returns `Array`, declared `self` | converter limit | the instance method is added to `Array` and `String` by `diff/lcs/array`; the RBS renders `self` in a module as the module's own name |
| diff-lcs | `Diff::LCS::Change#initialize`, `ContextChange#initialize` | `action` observed as `Integer` and `NilClass`, declared `String` | collector limit | the implementation takes `*args`; the collector checks every rest item against the first declared parameter |
| i18n | `I18n::Backend::Simple::Implementation#lookup` | `scope` observed `nil`, declared `Array[untyped]` | declaration drift | `lookup(locale, key, scope = [], options = {})` is called with an explicit `nil` scope by i18n itself |
| i18n | `I18n::Base#config=` | returns `Fiber`, declared `I18n::Config` | declaration drift | the setter's last expression is `value.owner = Fiber.current`, so it returns the `Fiber` |
| i18n | `I18n::Utils.deep_merge!` | returns `Concurrent::Hash`, declared `Hash[untyped, untyped]` | converter limit | `Concurrent::Hash < Hash` is true; the nominal check does not follow it |
| jwt | `JWT::JWA.register_algorithm` | argument `JWT::JWA::Hmac` etc., declared `JWT::JWA::SigningAlgorithm` | converter limit | `SigningAlgorithm` is an RBS `module` that the classes `include`; the converter models modules as nominals without a subtype edge |
| rack | `Rack::Lint#check_content_type` | returns `Rack::Utils::HeaderHash`, declared `nil` | declaration drift | `check_content_type(200, {})` returns the empty headers hash; the RBS says `-> nil` |
| rake | `Rake.application` | returns `nil`, declared `Rake::Application` | declaration drift | the reentrant call made by `Rake::Application.new` sees `@application` unset and returns `nil` |
| thor | `Thor.baseclass` | returns `Class` (`Thor`), declared `Tartan.Ty.nominal "Thor"` | converter limit | source returns the class constant `Thor`; the inferred type names the class, the runtime compares the `Class` object |
| thor | `Thor::LineEditor.best_available` | returns `Class`, declared `Basic | Readline` | converter limit | the source returns the class object, RBS declares an instance |
| tzinfo | `TZInfo::DataSource#timezone_identifier_encoding` | returns `Encoding`, declared `Array[String]` | declaration drift | the method body is `Encoding::UTF_8` |
| tzinfo | `TZInfo::DataSource.get` | returns `TZInfo::DataSources::ZoneinfoDataSource`, declared `TZInfo::DataSource` | converter limit | a subclass; the nominal check does not follow it |
| tzinfo | `TransitionsDataTimezoneInfo#period_for` | returns `TZInfo::TransitionsTimezonePeriod`, declared `TZInfo::TimezonePeriod` | converter limit | a subclass of `TimezonePeriod` |
| tzinfo | `TransitionsDataTimezoneInfo#periods_for_local` | returns `Array`, declared `TZInfo::TimezonePeriod` | converter limit | converter does not instantiate the declared collection element |
| tzinfo | `TimestampWithOffset#set_timezone_offset` | argument observed as `TZInfo::Timestamp`, declared `TZInfo::TimezoneOffset` | collector limit | the class method `.set_timezone_offset(timestamp, timezone_offset)` is bound to the instance declaration by name, so `timestamp` is checked against `timezone_offset` |

So of the 17 triage rows (19 violated methods, because two rows cover two methods each), 5 rows are declaration drift
in the collection signatures (i18n ×2, rack, rake, tzinfo ×1), 10 are converter limits and 2 are collector limits.
None is a confirmed bug in the gem. With procedure types carried as structural `Proc` types, more calls now reach
a declared type and are checked: the sweep observes 32 violated methods (the new groups are additional subclasses,
module-included classes and `Encoding` returns listed in `scripts/runtime_sweep.json`) and 252 matches. The source of the
i18n `scope` and `config=` observations was checked by calling the methods directly outside the observer:

```bash
ruby -I ~/.cache/tartan/ruby-corpus/i18n-1.15.2/lib -e \
  'require "i18n"; p I18n.send(:config=, I18n::Config.new).class'   # Fiber
ruby -I ~/.cache/tartan/ruby-corpus/tzinfo-2.0.6/lib -e \
  'require "tzinfo"; p TZInfo::DataSource.get.send(:timezone_identifier_encoding)'  # #<Encoding:UTF-8>
```

## Limits

- Observation depends on the driver: a method is compared only when the driver calls it. The 16 drivers here are
  short samples of public APIs, and 4,205 declared methods were never observed. **Absence of violations is not
  absence of bugs**, and the 0-violation gems above are unobserved, not clean.
- The declarations come from `gem_rbs_collection` versions that can be older than the cached gem (concurrent-ruby 1.1
  against 1.3.8, i18n 1.10 against 1.15.2, excon 1.12 against 1.13.0), so some drift may be a stale signature rather
  than a wrong one.
- The runtime check compares actual classes to nominal types without subtype or module inclusion edges, and does not
  instantiate class type variables. Several of the groups above are that limit, not a disagreement about values.
- The collector resolves a method by owner and name and does not always keep the class-method/instance split, which
  produced the `tzinfo` `set_timezone_offset` parameter violation.
