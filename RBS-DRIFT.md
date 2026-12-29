# RBS drift on real gems

This report records a drift hunt over five gems whose signatures are already
pinned in `scripts/rbs_corpus.txt` and cached under `~/.cache/tartan/gems` by
`scripts/check_rbs_corpus.rb --fetch`: bigdecimal 4.1.2, prime 0.1.4,
multi_xml 0.9.1, prism 1.6.0 and rbs 4.3.0. The measurements were taken on the
v0.4.0 tree with `bin/tartan` built from source.

## Recipe

```bash
ruby scripts/check_rbs_corpus.rb --fetch --check
mkdir -p /tmp/rbs-drift
for gem in bigdecimal:4.1.2:sig prime:0.1.4:sig multi_xml:0.9.1:sig prism:1.6.0:sig rbs:4.3.0:core; do
  IFS=: read name version dir <<< "$gem"
  cache="$HOME/.cache/tartan/gems/$name-$version"
  ./bin/tartan declarations --gem "$name" --gem-version "$version" \
    -o "/tmp/rbs-drift/$name.json" "$cache/$dir" || true
  ./bin/tartan callers --declarations "/tmp/rbs-drift/$name.json" \
    --format json "$cache/lib" > "/tmp/rbs-drift/$name.callers.json" || true
  RUBYOPT="-I$cache/lib -r$PWD/scripts/check_gem_rbs.rb" \
    TARTAN_GEM_RBS_CHILD=1 \
    TARTAN_GEM_RBS_DECLARATIONS="/tmp/rbs-drift/$name.json" \
    TARTAN_GEM_RBS_OUT="/tmp/rbs-drift/$name.runtime.json" \
    ruby "spec/fixtures/rbs_drift/$name.rb"
done
```

The runtime drivers live in `spec/fixtures/rbs_drift/`: one script per gem that
requires the gem and runs a short sample of its public API. They must load the
gem from the cached tree (with `-I$cache/lib`), because
the installed gem can be a different version: prism 1.6.0 was not installed and
a plain `require "prism"` loads Ruby's bundled 2.3.0, while rbs 4.3.0 needs a
Ruby whose native `rbs_extension.bundle` has the matching arity (Ruby 4.0.3 in
this environment; Ruby 4.0.10 in the repo has rbs 4.1.3 installed).

## Measurements

| Gem | Converted signatures | Caller sites | Proven / cutoff / refuted | Runtime symbols | Runtime violations |
|---|---:|---:|---|---:|---:|
| bigdecimal 4.1.2 | 62 | 745 | 16 / 729 / 0 | 2 | 0 |
| prime 0.1.4 | 15 | 703 | 1 / 702 / 0 | 7 | 0 |
| multi_xml 0.9.1 | 67 | 553 | 16 / 537 / 0 | 15 | 2 |
| prism 1.6.0 | 1444 | 80,608 | 198 / 80,410 / 0 | 4 | 3 |
| rbs 4.3.0 | 1582 | 12,442 | 74 / 12,368 / 0 | 37 | 23 |

Converter diagnostics (overloads, block/proc types, intersections, empty RBS
types) are 64 for bigdecimal, 4 for prime, 4 for multi_xml, 478 for prism and
788 for rbs; overloads, block and procedure types and intersections are omitted
rather than widened, so those methods do not contribute declarations.

## Classification

### Confirmed false positives, fixed

- Lowercase RBS type variables `string` and `int` were parsed as
  `Nominal("string")` and `Nominal("int")`. They appear in the rbs 4.3.0 core
  signatures (`Array#join`, `String#include?`, `String#concat`) and produced the
  five `tartan callers` refutations on rbs. `TypeReader` now maps both names to
  the primitive types, and `spec/tartan/contracts/converter_spec.cr` covers it.
- A method in a reopened primitive class typed `self` as `Nominal("Integer")`
  instead of the primitive type. prime 0.1.4's `Integer#prime_division` passes
  `self` to `Prime.prime_division(value, generator)`, which produced the single
  prime refutation. `Translator` now resolves `self` for primitive owners and
  `spec/tartan/frontends/ruby_spec.cr` covers the reopened `Integer` case.

All five gems have zero static refutations.

### Converter and harness fixes

- RBS type aliases and interface names (`path`, `io`, `interned`, `real`,
  `double`, `boolish`, `_ToS`, `xmlValue`, `xmlHash`) are resolved before
  signatures are read. Every RBS file in the input set is scanned for
  `type NAME = TYPE`, `interface NAME`, class and module owners and their type
  parameters; aliases expand recursively with a cycle guard, interfaces and
  generic parameters become `untyped`, and an undeclared alias-like lowercase
  name becomes `untyped` instead of a nominal class. This removed the alias
  violations that dominated the rbs, multi_xml and bigdecimal counts.
- Relative names inside a reopened namespace are qualified
  (`PseudoPrimeGenerator` inside `Prime` becomes `Prime::PseudoPrimeGenerator`),
  which accounts for the two prime runtime violations disappearing.
- `self` and `instance` resolve to the owner's type (or the primitive for a
  reopened primitive owner), so `Gem::Requirement.create` no longer compares
  literal `self` against the runtime class.
- The runtime harness now checks `Array(...)`/`Hash(...)` element types when
  the element type is concrete, and it checks a positional `Array`/`Hash`
  parameter as one value instead of unwrapping it element by element. That
  unwrapping caused the 27 `Array(String)` violations on multi_xml.
- Branching code merged two `Hash(K, V)` locals into `Hash(K)` because the
  collection union kept only the first type argument; it now unions each
  position, which removed the static refutations that alias expansion exposed
  on multi_xml.

### Remaining runtime violations

Each of the three gems' remaining violations is a signature/implementation disagreement in the pinned gem
signatures or a harness limit, not a converter gap. They stay in the table as reported drift, with the decision
recorded here:

- multi_xml: `MultiXML::Helpers#empty_value?` is declared `(xmlHash hash, xmlValue type) -> bool`. In
  `lib/multi_xml/helpers.rb` the body ends with `(type && hash.size == 1 && !type.is_a?(Hash))`; when `type` is
  `nil`, Ruby evaluates `&&` to `nil`, so the method returns `nil` rather than `false` (2 calls). This is real
  Ruby behaviour in the gem (`nil` is a valid `xmlValue`), not a lost type in the translator; fixing it belongs
  in the gem (`!!` or `bool | nil` in its RBS), outside this repo.
- prism: `Prism::IntegerNode#initialize` and `Prism::ArgumentsNode#initialize` are declared with
  `Prism::Location` and `Array(untyped)`, while the C extension's constructors receive the raw integer offset and a
  single node (3 calls). The bundled RBI is generated from the extension's C signatures and describes the
  internal constructor rather than the Ruby-visible `Prism::ParseResult` API; this is a harness call-shape
  limitation, not a converter gap.
- rbs: `Gem::Requirement#initialize` and `Gem::Requirement.create` declare `*String | Gem::Version` and
  `*String | Gem::Version | Gem::Requirement | nil` while the implementation flattens its arguments and accepts
  arrays of those values, so 23 calls pass an `Array` to a rest parameter. The RBS signature is narrower than
  the implementation, not a converter gap: the harness unwraps the rest array and reports that an element is an
  `Array`, which is exactly what the implementation receives.

No code change was required; `spec/fixtures/rbs_drift/` still reproduces the counts in the table with
`scripts/check_gem_rbs.rb`, and static refutations stay at zero on all five gems.
