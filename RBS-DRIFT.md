# RBS drift on real gems

This report records a drift hunt over five gems whose signatures are already
pinned in `scripts/rbs_corpus.txt` and cached under `~/.cache/tartan/gems` by
`scripts/check_rbs_corpus.rb --fetch`: bigdecimal 4.1.2, prime 0.1.4,
multi_xml 0.9.1, prism 1.6.0 and rbs 4.3.0. The measurements were taken on the
v0.3.1 tree with `bin/tartan` built from source.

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
done
```

The runtime half loads each gem's `lib` directory and drives it under
`scripts/check_gem_rbs.rb` in child mode:

```bash
RUBYOPT="-I$cache/lib -r$PWD/scripts/check_gem_rbs.rb" \
  TARTAN_GEM_RBS_CHILD=1 \
  TARTAN_GEM_RBS_DECLARATIONS=/tmp/rbs-drift/$name.json \
  TARTAN_GEM_RBS_OUT=/tmp/rbs-drift/$name.runtime.json \
  ruby your_driver.rb
```

Drivers must load the gem from the cached tree (with `-I$cache/lib`), because
the installed gem can be a different version: prism 1.6.0 was not installed and
a plain `require "prism"` loads Ruby's bundled 2.3.0, while rbs 4.3.0 needs a
Ruby whose native `rbs_extension.bundle` has the matching arity (Ruby 4.0.3 in
this environment; Ruby 4.0.10 in the repo has rbs 4.1.3 installed).

## Measurements

| Gem | Converted signatures | Caller sites | Proven / cutoff / refuted | Runtime symbols | Runtime violations |
|---|---:|---:|---|---:|---:|
| bigdecimal 4.1.2 | 62 | 745 | 15 / 730 / 0 | 2 | 0 |
| prime 0.1.4 | 15 | 703 | 0 / 703 / 0 | 6 | 2 |
| multi_xml 0.9.1 | 67 | 553 | 14 / 539 / 0 | 15 | 69 |
| prism 1.6.0 | 1444 | 80,608 | 56 / 80,552 / 0 | 4 | 9 |
| rbs 4.3.0 | 1582 | 12,442 | 69 / 12,373 / 0 | 51 | 2,312 |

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

After both fixes all five gems have zero static refutations.

### Converter limitations, follow-up

- RBS type aliases and interface names (`path`, `io`, `interned`, `real`,
  `double`, `boolish`, `_ToS`, `xmlValue`, `xmlHash`) are emitted as nominal
  names, so the runtime harness reports them as violated against ordinary Ruby
  values. This dominates the rbs, multi_xml and bigdecimal runtime counts.
- Generic parameters (`E`, `T`, `K`, `Prism::node`) stay nominal in element
  positions, and the runtime harness checks only the collection class for
  `Array(...)`/`Hash(...)` arguments.
- `self` return types in signatures such as `Gem::Requirement.create` remain
  literal `self` in the runtime harness and are reported as violated.
- Reopened owners declared with a qualified name lose their namespace in the
  converter (`Prime::PseudoPrimeGenerator` is compared against
  `PseudoPrimeGenerator`), which accounts for the two prime runtime violations.

These are converter/harness limitations rather than confirmed RBS drift: no
gem signature in the sample was shown to disagree with its implementation.
