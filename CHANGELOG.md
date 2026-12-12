# Changelog

TARTAN is Lean-backed type verification for Ruby and Crystal. Every entry below describes a release of the tool, what
it lets you verify that the previous one did not, and what it still refuses. Versions follow the release branches:
`vX.Y.Z` on top of `master`.

A refusal is not a failure. TARTAN reports a *cutoff* when a construct is outside the translated subset, and that
verdict is part of the answer, not an error. The numbers quoted here come from `tartan coverage`, which counts a method
with a `Top` goal as a cutoff rather than a proof.

## [0.1.8] — unreleased

This release is about what the types already know. A collection's literal carries its element type, so calls on it
answer from that instead of asking for a contract; and a verification whose inputs did not change no longer starts a
compiler.

### Added

- Container and constructor types. `array[i]`, `first`, `last`, `at`, `slice`, `pop`, `shift`, `min`, `max` give the
  element or `Nil`; `fetch` gives the element; `join` a string; `size`/`length`/`count` an integer; `empty?` a boolean;
  `to_a` the array back. A hash answers `[]`/`fetch` with its value type, `keys` with an array, `values` with an array
  of its values. A string answers `[]`/`slice`/`at` with a string or `Nil`, `chars`/`split` with an array of strings,
  `to_sym` with a symbol. `<<`, `push`, `unshift`, `append`, `prepend` and `concat` give the collection back, and
  `a[i] = v` evaluates to `v`.
- `Foo.new` is an instance of the class the name denotes, taken as a stated assumption because Ruby lets a class
  replace `new`.
- `raise` has the type with no values (`Bot`), so a method that only raises is not a cutoff.
- A proof cache. The key is the method's canonical payload, the pinned toolchain, the digest of `lean/Tartan` and the
  digest of the emitter sources compiled into the binary, so a changed contract, a signature, a core lemma or a change
  to how modules are written is a miss — nothing has to be remembered or bumped. A file whose methods are all cached
  runs no Lean at all, and `tartan cert` still compiles because the certificate records the axiom list.

### Measured

Over six application gems the number of methods stays at 1,558 while goals other than `Top` go 317 → 373; over Ruby
3.4.13's whole standard library methods stay at 11,458 while goals go 2,174 → 3,172. On docscribe with its signatures
imported, proven goes 228 → 239, open premises 1,480 → 1,229 and the effective ratio 0.1069 → 0.1176.

Cold and warm, on this machine: docscribe's 76 library files take 20.3 s then 0.21 s; the gating corpus run 2.38 s then
0.008 s; `tartan verify` on a small file 3.0 s then 0.014 s. Output is identical either way.

### Limitations

- `Foo.new` is an assumption, not a fact, and a class that replaces `new` with something else would be typed wrongly.
- `a[i] = v` is typed as `v` even when the receiver is unknown: that is Ruby's rule for the expression's value, but the
  write itself is not checked.
- A hash carries the type of its values only; a key read is checked by shape, not against the key's type.
- The cache has no eviction, so `~/.cache/tartan/proofs` grows with the number of distinct methods.
- Everything from 0.1.7 that is still not translated is still not translated: `@x ||= v`, `super`, splat arguments,
  method aliases, `yield`, `while`/`next` and multiple assignment.

## [0.1.7] — 2026-12-11

The release answers one question the previous one left open: when a method's body calls a method of the same file,
TARTAN reads that method's body and takes its type, so the obligation stops being a promise.

### Added

- Calls inside a file are typed from the callee's body. A receiver-less call and a call on `self` resolve against the
  file's own definitions, in passes until nothing new is learned. The answer is used only when that callee needed no
  premise and no cutoff of its own; otherwise the assumption would silently become a fact one level up. Mutual
  recursion keeps the premise, which the tautology rule then reports as a cutoff.
- `include` and `extend` lend their definitions. The chain is walked into the modules those modules include and the
  first definition along it answers, which is the order Ruby searches. A module named by a path (`include Deep::Inner`)
  resolves to the module the file defines under that path.
- `class << self` is translated: its definitions become class methods of the enclosing class, so a service object
  written entirely as a singleton body translates instead of yielding no methods.
- `attr_reader` is answered from the instance variable it reads when every literal assignment to that variable agrees on
  a type.
- A constant named by its path (`Math::PI`) is typed as the class the name denotes.
- `tartan premises` checks the open premises of a file against a running program, and `tartan coverage` reports the
  verdict split for Ruby as well as Crystal.

### Changed

- The callee map is keyed by class, name, arity and kind, so `A#value` and `B#value` no longer union and `def label`
  never answers `def self.label`.
- `COVERAGE.md` documents what the ratios mean on real code and why `proven` plus `conditional` is the number to
  watch.

### Fixed

- The emitter reserves Lean's own declaration keywords. A method named `show` or `private` emitted `def show := ...`,
  which Lean rejects, and `initialize` collides with the name Lean generates for `deriving` handlers. Both produced
  modules Lean could not parse, reported as `search_limit_exceeded` instead of being proved.
- A constant path that is not all constants (`foo::Bar`) is reported as a cutoff rather than reaching the translator as
  an error.

### Limitations

- A class that prepends a module gets no answer for a name it defines itself, even when the prepended module does not
  touch that name. Answering from the class's own body would name a method Ruby does not call.
- Mixins are followed to a depth of eight edges.
- A `Math::PI` value is `Nominal "Math::PI"`, not `Float`: it says what the name is, so a call on it still needs a
  contract.
- A reader over a variable assigned only through a setter with a parameter stays a cutoff.
- `@x ||= v`, `super`, splat arguments, method aliases, `yield`, `while`/`next` and multiple assignment are not
  translated yet. Each is recorded with its reason in `src/tartan/frontends/ruby/subset.cr`.

### Measured

Over 609 gems (20,747 library files): 117,508 methods reached, 19,029 goals other than `Top`, 7,399 open premises.
Over Ruby 3.4.13's whole `lib/ruby/3.4.0` (981 files): 11,458 methods and 2,174 meaningful goals. Over docscribe's
`lib/`: 2,515 coverage entries, 231 proven, 12 conditional, 0 refuted.

## [0.1.6] — 2026-12-11

### Changed

- A method whose goal normalizes to `Top` is no longer reported as proven. `Subtype x top` holds for every `x`, so such
  a theorem proves nothing; the method is now `cutoff.missing_contract` with the `tartan.vacuous_goal` diagnostic and
  no certificate bundle.
- A method held up only by premises that restate its own goal is a cutoff, not conditional
  (`tartan.tautological_premises`). A premise from a contract or a declaration is distinguishable and still counts.
- `unproven_hypotheses_total` sums the premises of every entry, including cutoffs. Before, only conditional entries
  were counted, so the total collapsed to a handful.

### Fixed

- `tartan coverage` expands `.rb` as well as `.cr`, so a Ruby project can be covered at all.
- The Ruby corpus is part of the coverage baseline gate.

## [0.1.5] — 2026-12-11

### Added

- A declaration may only add information. A signature whose parameters are not all bindable (rest, keyword rest, block)
  is declined instead of costing a method that translated fine without the document; the unused declaration is
  reported.
- An arity mismatch between the source and its declared signature stays a loud cutoff, because declining it would drop
  the declared return type too and make the obligation a tautology.

### Changed

- `src/tartan/frontends/ruby/subset.cr` enumerates every prism node the frontend does not translate, with a
  construct-level reason. The reason string is the cutoff message, and a spec holds the map to prism's generated table
  in both directions.

## [0.1.4] — 2026-12-10

### Added

- Ruby blocks are translated: block parameters are bound from the receiver's element type, and the call's type comes
  from a structural table over the receiver and method name.
- Collection literals carry their element type (`Array(Int)`, `Hash(String)`), and `tartan premises` understands it.
- `--declarations -` reads the declaration document from stdin, so a producer can pipe it.

## [0.1.3] — 2026-12-10

### Added

- `tartan premises <source.rb>` turns the open premises of a file into assertions against a running program and reports
  each as held, violated, missing or untyped. A violated premise is a real finding; a program that crashes under a
  check is reported as an error rather than a violation.
- A JIT differential harness (`scripts/jit_diff_pilot.rb`) runs programs and whole test suites under YARV, YJIT and
  ZJIT and compares observations, not just output text.
- A constant is typed from a wider range of initializers: collection literals become `Array`/`Hash`, and constants are
  resolved in dependency order so a constant that names another constant gets its type.

## Earlier releases

| Version | What it added |
| --- | --- |
| 0.1.2 | Optional and keyword parameters, arbitrary `if` conditions, instance variables, constants with a stated stability premise, unused-declaration warnings |
| 0.1.1 | Verification against declared types from an imported declaration document instead of the inferred ones |
| 0.1.0 | The Ruby frontend: prism binding, serialized-tree decoder, node mapping, Ruby contract manifest |
| 0.0.12 | Coverage that proves every method and a baseline gate |
| 0.0.11 | Certificate bundles, the cert command, and the macOS job kept off the release path |
| 0.0.10 | Crystal soundness corpus, declarative stdlib contracts, cutoff taxonomy |
| 0.0.9 | The Crystal frontend |
| 0.0.8 | Emitter proof search and tactic coverage |

## Exit codes

`0` every obligation holds, `1` a refuted obligation (a counterexample), `2` an execution, parse or toolchain error,
`3` undischarged premises under a strict flag, `4` a coverage gate failed.
