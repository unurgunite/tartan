# YARV instruction table and stack effects

TARTAN's frontends stop at the AST, the C source or the ZJIT HIR; none of them sees the bytecode the CRuby VM
executes. `scripts/yarv_insns.rb` reads CRuby's own instruction declarations, prints them as a table and checks stack
depth over `ruby --dump=insns` output. It needs neither a built TARTAN binary nor Lean.

## Pinned source

The instruction table is parsed from `insns.def` in the same CRuby tarball that backs the CRuby corpus
([CRUBY-CORPUS.md](CRUBY-CORPUS.md)): tag `v4.0.3`, unpacked into `~/.cache/tartan/cruby/ruby-4.0.3`. The tarball is
fetched by `scripts/check_cruby_corpus.rb --fetch` and never committed. `TARTAN_CRUBY_CACHE` moves the cache directory
and `--corpus DIR` points at an already extracted tree.

`insns.def` declares each instruction with `DEFINE_INSN` or `DEFINE_INSN_IF` followed by its name, the operand list,
the popped values and the returned values. The parser keeps the operand names, pops, pushes and the attribute pragmas
between the header and the body; `// attr rb_snum_t sp_inc = ...` becomes the `sp_inc` expression and `SUPPORT_JOKE`
instructions carry their condition. CRuby 4.0.3 has 106 definitions; the six operand-unified names declared in
`defs/opt_operand.def` (`getlocal_WC_0`, `getlocal_WC_1`, `setlocal_WC_0`, `setlocal_WC_1`,
`putobject_INT2FIX_0_`, `putobject_INT2FIX_1_`) are added with the base instruction's pops and pushes, giving 112
rows. The load fails with exit code 2 when the parsed count is below the `DEFINE_INSN` count in the file.

## Printing the table

```shell
ruby scripts/yarv_insns.rb --table          # text columns: name, pops, pushes, delta
ruby scripts/yarv_insns.rb --table --json   # the same rows as JSON
ruby scripts/yarv_insns.rb --save           # rewrite scripts/yarv_insns.json
ruby scripts/yarv_insns.rb --check          # fail when the table differs from the baseline
```

`delta` is `pushes - pops` for a fixed-arity instruction and the declared `sp_inc` expression for a variadic one.
The committed `scripts/yarv_insns.json` records the full rows, the source name and the CRuby tree it was read from;
`--check` reports instructions that were added, removed or changed, and fails with exit code 1.

## Checking stack depth

```shell
ruby scripts/yarv_insns.rb                  # audit corpus/ruby and samples/ruby
ruby scripts/yarv_insns.rb PATH...          # audit given Ruby files
ruby scripts/yarv_insns.rb --dump FILE      # audit a saved ruby --dump=insns transcript
ruby scripts/yarv_insns.rb --json           # machine-readable report
ruby scripts/yarv_insns.rb --self-test      # check the harness itself
```

Each Ruby file is compiled with `ruby --disable-gems --dump=insns` and its instruction sequences are walked with
an empty stack. A sequence without branches is a straight pass. A sequence containing `jump`,
`branchif`, `branchunless` or `branchnil` is walked as a graph from the first offset, queuing branch targets with the
depth they carry and skipping already visited offset/depth pairs. Every `leave` must see stack depth 1, and a depth
that would go below zero is reported with the file, the source line from the dump, the instruction sequence, the
opcode and the offset. Any finding is a candidate: reported, exit code 1.

The stack delta comes from the table. Fixed-arity instructions use `pushes - pops`. An instruction whose header uses
`...` in pops or pushes follows its declared `sp_inc`: `send`-like instructions (`send`, `opt_send_without_block`,
`invokesuper`, `invokesuperforward`, `invokeblock`, `opt_duparray_send`, `sendforward`) read `argc` and the `BLOCKARG`
or `FORWARDING` flag from the whole operand text, since a keyword list prints as `kw:[#<Symbol:0x...>]` and its own
`>` would cut a `<calldata!...>` match short. The rest are evaluated over the numeric operands for the small
arithmetic grammar CRuby uses there (`sp_inc` is what `comptime_insn_stack_increase` in CRuby uses too). An opcode
that is not in the table is counted in the `unknown` map of the report (and printed as `unknown: NAME xCOUNT`), gets
delta 0 and is never silently dropped.

A straight-line walk stops at the first `leave`: CRuby emits an unreachable `putnil; leave` after an explicit
`return`, which is not part of any path.

Exit codes: 0 every dump balances and the table matches, 1 a stack candidate or a baseline difference was found, 2 a
missing corpus, missing file or option error.

## Translating bytecode into IR

`tartan yarv-audit` reads YARV bytecode and checks call sites against a declarations document, the same way
`tartan callers` checks source call sites.

```shell
ruby scripts/yarv_dump.rb --cross-check my_script.rb > dump.json
./bin/tartan yarv-audit --declarations decls.json my_script.rb
./bin/tartan yarv-audit --declarations decls.json --format json my_script.rb
./bin/tartan yarv-audit --declarations decls.json --dump dump.json
```

`scripts/yarv_dump.rb` compiles the file with `RubyVM::InstructionSequence.compile_file(path).to_a`, flattens every
nested iseq into a list of objects (id, name, type, path, locals, params, catch table, label map and instructions),
and records each instruction's opcode, operands, source line and call metadata (`mid`, `flag`, `orig_argc`). Symbols
are tagged so a symbol operand cannot be confused with a string. Every path is stored relative to the working
directory (a path outside it gets a leading `..`), so the same checkout produces the same JSON anywhere. `--cross-check` compares every iseq's opcode list
with `ruby --dump=insns` and exits 1 on a mismatch; `--self-test` builds a small file and verifies that a tampered
opcode is caught.

`tartan yarv-audit` only needs Ruby when it compiles a `.rb` source; `--dump` audits a saved JSON dump without
looking for a Ruby binary at all. When Ruby is required and missing, the CLI exits 2 with `ruby is not on PATH`.

`src/tartan/frontends/yarv/parser.cr` reads that JSON into `Document`, `Iseq` and `Instruction` values, and
`translator.cr` turns each method iseq into `Tartan::IR::Method`: locals become `Var`, assignments become `Assign`,
literals keep their primitive type, `getlocal`/`setlocal` use the VM slot numbering (`index = locals.size + 2 - slot`),
call-like instructions become `IR::Call` with the callee's owner from the receiver type, `branchunless`/`branchif`
fold a simple diamond or a pair of returning arms into `IR::Branch`, and `leave` becomes `IR::Return`. Every produced
method is checked with `IR::Validator`; a method whose body fails validation is a tool error (exit 2), never a silent
skip.

Call sites reuse `Tartan::Callers.analyze_call_sites`: argument types are the stack types the translator inferred
(literals, declared parameter types, call results), and each site is proven, refuted with a witness, or a cutoff
when no declaration matches. Calldata that contradicts the declaration's arity is reported as refuted with a
witness instead of a cutoff. When `ARGS_SIMPLE` is set on an arithmetic or comparison call, an Integer receiver
with a Float argument is reported as an `args_simple` candidate. A user-class receiver is reported when the
declarations document gives that class its own method for the operator (`Money#+`). When the declarations have no
entry for that operator at all, the assumption stays unverified and is recorded as a `cutoff.missing_contract`
event for the method (`ARGS_SIMPLE operator assumption on <class>#<op> has no declaration`), so an override that
the declarations do not mention is visible in the report instead of being dropped. Candidates carry the source line
and a `ruby --disable-gems --dump=insns` repro.

Exit codes: 0 no refuted call and no candidate, 1 a refuted call or a candidate, 2 a parse, option, file or tool
error. Text output prints one line per call site, candidate and method cutoff, then the summary
`yarv-audit: N methods, P proven, R refuted, C cutoff, S candidates, M method cutoffs, I instructions`; JSON carries
`version`, `files`, `methods`, `call_sites`, `cutoffs`, `candidates` and `summary`.

## Limits

- The check covers stack depth only; operand values, types and exception edges are out of scope.
- The bytecode translator supports straight-line code, forward if/else diamonds and `while`/`until` loops
  (translated to `IR::Loop` from the initial `jump` to the condition block, the body and the backward
  `branchif`/`branchunless`), including loops nested inside another loop's body. Loop local types are computed by
  repeating the body and condition translation with the widened entry types until the locals stop growing, so a
  variable that depends on its previous iteration is typed at a fixed point; a body that keeps widening for four
  rounds is a cutoff. `break` out of a loop, other backward branches, `jump` outside a diamond or loop, rescue and
  ensure catch tables, block and yield bodies, splat and block-argument calls, and `opt_*` instructions outside the
  documented call list are cut off per method with `cutoff.unsupported_syntax`. Cut-off methods produce no IR, so
  they are not counted as checked call sites.
- Block iseqs are not translated into methods; a `send` with a block operand still records the call with `block` set,
  and the missing block declaration is a normal call-site cutoff.
- Calldata flags are decoded from `flag` bits as documented in CRuby 4.0.3 `vm_callinfo.h` (ARGS_SIMPLE 0x10, BLOCKARG
  0x02, SPLAT 0x01); keyword and forwarding flags are not modelled and make the call unsupported when they change
  the argument count.
- Exception flow is not modelled: a raising call does not split the stack into a normal and an exceptional path.
- The dump is produced by the local Ruby; the pinned instruction table in `scripts/yarv_insns.json` still comes from
  CRuby 4.0.3, so a newer Ruby can emit opcodes unknown to that table.
- The YARV frontend has no Lean semantics of its own; it reuses the IR and the call-site comparison, and an
  `args_simple` candidate is a triage hint, not a proof of miscompilation. A user-class receiver is flagged when
  the declarations define the operator on that class; when they do not, the assumption is recorded as a
  `cutoff.missing_contract` method cutoff, since the dump cannot show whether the class inherits or overrides it.
- `leave` is assumed to return the value on top of the frame, so its entry depth is 1 on every path.
- Only `jump`, `branchif`, `branchunless` and `branchnil` are treated as control flow; other transfers such as
  `throw` or `opt_case_dispatch` are walked as straight-line instructions.
- The `sp_inc` expression evaluator accepts arithmetic, comparisons, ternary and the named operands; an expression
  outside that grammar contributes delta 0.
- The table is pinned to CRuby 4.0.3; a newer local `ruby` can emit opcodes the pinned table does not know, and those
  appear in the unknown counter rather than as failures.

## Self-test and CI

`--self-test` asserts that the parsed table matches the `DEFINE_INSN` count, that swapping `opt_plus`'s pushes is
caught as a candidate, that a synthetic dump with an extra `pop` yields exactly one candidate, and that the keyword
`BLOCKARG` case, the dead code after `leave` and an instruction whose pops use `...` (`opt_case_dispatch`) are
counted correctly.
`spec/tartan/yarv_insns_spec.cr` covers the baseline, a substituted baseline row, an unknown opcode, the extra-pop
candidate's source line and the clean audit over `corpus/ruby` and `samples/ruby`. CI runs `ruby
scripts/yarv_insns.rb --check` and the audit in the CRuby corpus job, where the pinned tree is already cached.

`scripts/yarv_dump.rb --self-test` checks the flattened dump, the `--cross-check` comparison and that a tampered
opcode is rejected; `spec/tartan/check_yarv_dump_spec.cr` pins those cases on `corpus/ruby/proven_refl.rb`.
`spec/tartan/frontends/yarv_spec.cr` covers parsing, validator-clean IR, a proven call site, a refuted argument with
witness, a wrong-calldata-argc dump, an `ARGS_SIMPLE` candidate, branch translation, loop and rescue cutoffs, JSON and
CLI exit codes. CI runs `scripts/yarv_dump.rb --self-test` plus `tartan yarv-audit` over `corpus/ruby` and
`samples/ruby` in the same Ruby 4.0 CRuby corpus job.
