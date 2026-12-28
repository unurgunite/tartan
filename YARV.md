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

## Limits

- The check covers stack depth only; operand values, types and exception edges are out of scope.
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
