# ADR 0002: Explicit hypotheses as `Prop` parameters and a four-valued verdict

- Status: Accepted
- Date: 2026-12-07

## Context

v0.0.9 lowers an unknown method on a known receiver to a `Top`-typed opaque call. That is sound, because `Top` is
provable from anything, but it is information destroying in exactly the way `T.untyped` is: the caller learns nothing
and the check degenerates into a tautology. The alternative that most tools take, a custom axiom, is forbidden here.

There is a third option. What cannot be proved yet can be stated. An unproved assumption becomes a premise of the
theorem, visible in the statement and in the certificate, and it can be discharged later when the dependency itself is
verified.

## Decision

### Hypotheses are theorem premises

The IR gains `IR::Hypothesis`, carrying a provider, a contract signature, the Lean proposition it becomes, and a stable
identifier. `IR::Method` carries `hypotheses`. When a frontend meets a call whose contract is declared `hypothesis` in
the contract manifest, or whose receiver is known but the method is unknown, it records a hypothesis instead of
emitting `Top`.

The emitter lifts every hypothesis into a `Prop` parameter of the generated theorem:

```lean
theorem User_greet_sound
    (h_hyp_0 : ∀ (k : Tartan.Ty), Tartan.Subtype k Tartan.Ty.symbolTy →
      Tartan.Subtype (ext_I18n_t k) Tartan.Ty.stringTy) :
    Tartan.Subtype (User_greet name) Tartan.Ty.stringTy := ...
```

No axiom is introduced. A premise is a hypothesis the reader can see, count and eventually close.

Two premise shapes exist today, both in `lean/Tartan/Hypotheses.lean` as inductives with no constructors, so nothing
inside a proof can fabricate one:

- `Tartan.CallTyping symbol ty` — the call with this symbol returns a value of type `ty`. A frontend records it when a
  contract is declared `hypothesis`, or when a receiver is known but the method is not.
- `Tartan.ConstantValue name ty` — the constant `name` holds a value of type `ty` for the whole run. A frontend records
  it when it types a constant read from that constant's single assignment in the file. The file says what the value is;
  it cannot say that nothing reassigns it later, so that part is stated instead of assumed.

A call into the same file needs no premise at all: the callee's body has a type, and typing it answers the call. The
answer is only taken when the callee's own translation produced no premise and no cutoff, because a type derived from an
assumption would carry that assumption into every caller as a fact — the same failure as dropping a premise, one level
up. Calls are resolved in passes until a pass learns nothing new, so a body that calls a method typed by an earlier
pass resolves; mutual recursion never settles and keeps the premise, which the tautology rule then turns into a cutoff.
An imported signature outranks a computed type, because the point of importing it is to check the body against it. A
call on `self` is the same call: `self.foo` inside `Calc` targets `Calc`'s own method, so it resolves through the same
map, keyed by name, arity and kind — `def label` and `def self.label` are different methods and are never merged. A
bare `self` is typed as the class the method belongs to.

The key is scoped to the class, not to the file, because two classes that both define `value` are two methods: the map
stores the class the definition belongs to alongside the name, so `A#use` and `B#use` get their own answers instead of a
union of the file. `class << self` is not a separate scope either — its definitions are class methods of the enclosing
class and are spliced in as such. A class that mixes a module in (`include` for instances, `extend` for the class) is
the one case where a method really does come from elsewhere in the file, so a call with no definition in the class
falls back to the modules it mixed in. The chain is followed into the modules those modules include, and it is walked
rather than unioned: the first definition along it answers, because that is the one Ruby finds. The class's own
definition still wins, and if the class defines the name but its body taught nothing the answer is unknown rather than
the module's type — reporting the mixin's type for a method the class overrides would be wrong. A module named by a
path (`include Deep::Inner`) is the module the file defines under that path, so it is followed like a bare name.

`prepend` is not modelled, and it is the one mixing-in that a call cannot be answered through even in a single file: a
prepended module comes before the class's own method, so a class that prepends anything does not take its own type for
a name it defines, and the call stays a cutoff rather than naming a method Ruby would not call. Answering it from the
class's definition would be plausible and wrong, which is the class of mistake this whole map exists to avoid.

An `attr_reader` is a method the tree does not contain, so it is answered separately: the declaration names an
instance variable, and if every literal assignment to that variable in the class agrees on a type, that is the
reader's type. It is a real answer for a reader of a string or an integer set in `initialize` and no answer at all when
the variable is built by a call, and it is never extended to a writer, which returns what was assigned rather than what
is stored.

A constant named by its path (`Math::PI`) is likewise translated as a value of the class the name denotes, because
that is what the name says and nothing more. It is not a lookup the map can answer; it is the type the source writes
down, so a call on that value still needs a contract like any other object of an unknown class.

Collections answer from their element type rather than from a contract, because the type argument already says what the
elements are: a read gives the element or `Nil`, a write gives the value, and `<<` gives the collection back. `Foo.new`
is where an assumption enters: Ruby lets a class replace `new`, so "an instance of the class it names" is a stated
assumption, not a fact, and it is only taken when the file does not type the name as something else. `raise` returns
nothing, so its type is `Bot`, and no assumption is involved there.

A premise has to say something, and a `CallTyping` whose `ty` is the enclosing method's own goal does not: the
frontend fills an unresolved call's type with the caller's promise, so the theorem reads "if this call returns what I
promised, then I return it". Such a premise is still emitted, because the proof needs it, but a method whose premises
are all of that shape is a `cutoff` with reason `missing_contract` rather than `conditional`. The alternative — dropping
the premise and letting the goal become `Top` — would hide a real call behind a goal that says nothing, which is the
problem the vacuous-goal rule already names. One premise backed by a declared signature or a contract keeps the method
conditional; the rule removes tautologies, not assumptions.

### Hypothesis identity and discharging

`hypothesis_id = "hyp:sha256:" + sha256(canonical_json{provider, symbol, arity, canonical_contract_signature})`.

No file path and no TARTAN version enters the identity, so the same external contract keeps the same id across
projects, releases and machines. In M3 a project level contract lock file will map these ids to certificate ids, and
it will attach to this identity without a schema migration.

The identity is content addressed, so the same external contract always has the same id across projects and releases.
A hypothesis is discharged when a certificate verifying a matching contract exists; the manifest then records
`discharged: true` and `discharged_by_cert: <cert_id>`. Because the store is keyed by `cert_id` (ADR 0001), discharge
lookup is a cache lookup and needs no extra index.

Discharge chains cannot be circular by construction, because a certificate may only reference hypothesis ids that are
not its own. A chain that cannot terminate simply stays conditional, which is an honest result.

### Verdict is four-valued, exit codes stay compatible

Verdicts are always four-valued in the JSON report and in the manifest: `proven`, `conditional`, `refuted`, `cutoff`.

- `proven`: no open hypotheses and only the permitted axioms.
- `conditional`: proved under N at least 1 open hypotheses.
- `refuted`: the obligation is false, which today means the inferred and declared types are different primitives. A
  module Lean rejects for any other reason is a limit of the run, not a finding, and is recorded as
  `cutoff.search_limit_exceeded`.
- `cutoff`: no obligation was formed, because of a reason from ADR 0003.

CLI exit codes keep the existing meaning and add one strict mode:

| Code | Meaning                                                                                                                          |
|:-----|:---------------------------------------------------------------------------------------------------------------------------------|
| 0    | `proven`, or `conditional` under the default policy                                                                              |
| 1    | `refuted`, a type soundness violation was found                                                                                  |
| 2    | parse, toolchain, IO or internal failure, and any `cutoff` when strict                                                           |
| 3    | `conditional` with open hypotheses under `--strict` or `--deny-assumptions`, or when open hypotheses exceed `--max-hypotheses N` |
| 4    | a coverage gate failed (ADR 0003), added after the verdict codes                                                                 |

The default policy accepts conditional results because a conditional certificate is still a true statement about the
program: it says the method is well typed whenever its assumptions hold. Strict mode is for CI that wants a hard floor.

`--max-hypotheses` is unset by default, which means no limit. The project CI does not pass `--strict`: the gate that
shipped is the coverage baseline (ADR 0003), which records `unproven_hypotheses_total` and fails when it grows, so open
premises are ratcheted down instead of being switched off in one step. `--strict` and `--max-hypotheses N` stay
available for a caller that wants a hard floor.

## Consequences

Positive:

- no silent escape hatch: every unproved step is a printed premise and a countable number;
- multi-module and multi-gem verification becomes progressive: prove the leaf, discharge the callers;
- the zero-axiom rule survives intact, because premises are binders and not axioms.

Negative:

- `IR::Method`, the serializer, the validator and the emitter all grow a hypothesis channel, and the canonical IR schema
  changes, so cached entries from v0.0.9 do not carry over;
- the coverage report must expose open hypotheses, otherwise the number is invisible (ADR 0003);
- exit code 3 is new API surface and needs documentation and specs.
