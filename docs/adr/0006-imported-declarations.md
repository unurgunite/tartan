# ADR 0006: Imported declarations instead of a built-in type checker

- Status: Accepted
- Date: 2026-12-09

## Context

Until v0.1.0 a Ruby method had no declared type. The frontend turned an untyped parameter into `Top` and, when the
method had no annotation, used the type inferred from its own body as the goal. That theorem is true by construction:
`Tartan.Subtype (f x) (inferred)` with `inferred` computed from the same expression says nothing about the program. A
method that returns `Int` where its documentation, its callers and its RBS signature all say `String` still proves.

The obvious repair is to give TARTAN a type checker. RBS and Sorbet both already have one, both are mature, and both
describe Ruby well enough that reimplementing either would take a subsystem of its own. Crystal's `rbs` gem grammar
alone needs interfaces, type aliases, generics with variance, singleton types, intersection types and inter-file
references.

## Decision

### A signature is an input document, not a parser

TARTAN accepts a declarations file, `--declarations PATH`, with the schema in `CONTRACTS.md`. A producer outside this
repository turns RBS or Sorbet into that document: `docscribe-tartan`, a script, or a person with a text editor. TARTAN
never parses RBS, never links a Ruby runtime, and never imports the producer.

The direction matters. `docscribe-tartan` is a client of TARTAN, not a dependency of it, so a change on either side
cannot break the other's build and TARTAN keeps working on a machine with no Ruby installed.

### The declared type is the goal

`IR::Method.return_type` is the obligation. A declaration supplies it, an annotation in the source overrides it, and
the inferred body type is only what the proof has to show is below it. The two are now different values, which is what
makes a mismatch visible: the emitter either proves the pair or names the pair it cannot prove.

The same rule applies to parameters. A declared parameter type replaces `Top`, so `value + 1` resolves through the
contract set instead of becoming a dynamic-dispatch cutoff.

### Only bindable signatures are used

`required`, `optional` and `keyword` parameters are bound: a default value is evaluated at call time, so inside the
body an optional parameter already has its declared type, and a keyword parameter is passed by name rather than by
position. A `rest`, `keyword_rest` or `block` parameter changes the calling convention the IR does not model, so such a
signature is declined: the method is translated from the source, the parameter keeps the type the source binder gives
it, and the declined signature is reported as unused. Refusing the method instead would let a document remove a
translation the source supports, which is the opposite of what importing declarations is for. Measured on a project
whose signatures name a rest parameter, that difference was five methods out of 694.

A signature is also refused when it disagrees with the source on the number of parameters. Binding a stale signature
would line the declared list up against the wrong locals and produce a confidently wrong type, which is worse than a
cutoff, and the mismatch is the cheapest evidence that a producer has drifted from the code.

### Declarations do not enter the certificate identity separately

The declared types are part of `IR::Method`, so they are already inside `method_id` and `ir_sha256`. A certificate
therefore identifies the goal it proved without a second digest field. The `source` and `source_version` fields travel
in the declarations document for a human reader, not for hashing.

## Consequences

Positive:

- a language with no annotations gets a real obligation without a type checker inside TARTAN;
- the Ruby frontend finds discrepancies between what a method promises and what it does, which is the point of the
  project, instead of proving its own inference;
- the trusted base grows by a JSON reader and a lookup, not by a parser;
- a producer that is wrong about the source produces a visible mismatch, not a silent pass.

Negative:

- correctness now depends on someone else's mapping, so a bad producer shows up as a false finding. The experiment
  that measures this (compare declared and inferred types over a stdlib sample, hand-check the first mismatches) is the
  way to find out how often that happens;
- an unmatched declaration is reported unused rather than failing the run, so a renamed method loses its obligation
  unless the producer notices the warning;
- the type language has to keep growing as producers meet more of RBS. It is deliberately smaller than RBS and has no
  intersection types, no type variables and no variance.

## Alternatives rejected

**Parse RBS in Crystal.** Weeks of work, a second type checker in the trusted base, and it would still be behind the
`rbs` gem the moment a new construct appeared.

**Link the `rbs` gem through a Ruby subprocess.** Makes TARTAN depend on a Ruby installation, which is exactly what the
static prism link avoids, and turns a verification run into two runtimes.

**Use Sorbet's own checker to decide the goal.** Sorbet answers a different question, over a whole project with its own
configuration, and its answer would become an unverified premise rather than a stated obligation.
