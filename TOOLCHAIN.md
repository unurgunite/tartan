# Toolchain

TARTAN reads sources with Crystal and prism, builds Lean modules, and audits C
with Clang. A finding must not depend on which machine produced it, so every
tool that can change an answer has one pinned version. This page records those
versions, where each one is pinned, and what may drift.

## The pinned matrix

| Tool | Version | Where it is pinned | Used for |
|------|---------|--------------------|----------|
| Crystal | 1.22.3 | `.github/actions/crystal-check/action.yml`, release workflow | building TARTAN, `crystal spec`, ameba, catalyst |
| Lean 4 | 4.36.0 | `lean-toolchain` and `lean/lean-toolchain` (checked by CI `Versions`) | the kernel, `lake build`, `lake lint` |
| Batteries | v4.36.0, rev `b4b25a3886a16daacaf6615c2eea7170a6e8f458` | `lean/lake-manifest.json` | the Lean standard-library additions TARTAN imports |
| elan | installed by `scripts/bootstrap_lean.sh` | `lean/lean-toolchain` | fetching and selecting the Lean toolchain |
| libprism | 2.2.0, built from source | `scripts/build_prism.sh` (`PRISM_VERSION`) | the Ruby frontend's parser |
| Clang driver for `c-audit` | `clang-14` on Linux, Apple clang on macOS | `TARTAN_CLANG` in `.github/actions/crystal-check/action.yml` and the `C tooling` job | reading the C AST that becomes a finding |
| clang-format | 18.1.8 | `.c-tooling-versions` | formatting the C fixtures |
| clang-tidy | 18.1.8 | `.c-tooling-versions` | `bugprone-*` and `performance-*` checks |
| cppcheck | 2.23.0 | `.c-tooling-versions` | warning, style and performance checks |
| Ruby for the C headers | the one `ruby/setup-ruby` installs (4.0 in CI) | `C tooling` job | `spec/fixtures/cruby_c/real_headers.c` |
| CRuby for the C fixtures | 3.4.5 | `CrubyC::CRUBY_VERSION` | the bodies adapted into `cruby_subset.c` |
| CRuby for the corpus | v4.0.3 | `scripts/check_cruby_corpus.rb` (`TAG`) | `scripts/cruby_corpus.txt` agreement baseline |
| Ruby for the helper scripts | whatever `ruby` resolves to, 2.6-safe syntax | `scripts/*.rb` | `check_agrees.rb`, `check_round_trip.rb`, `check_cruby_corpus.rb`, `zjit_fixtures.rb`, `yjit_fixtures.rb`, `check_not_weakened.rb`, `check_self_coverage.rb`, `install_clang_wheels.rb` |

## Why the C tools come from two places

`c-audit` asks Clang for a JSON AST, so the compiler that produced the AST is
part of the answer. That one is pinned to `clang-14` the same way the rest of
the C audit is, and `scripts/lint_c.sh` and the `C tooling` job both read
`TARTAN_CLANG` rather than `clang` so a machine with several compilers cannot
silently pick another one.

`clang-format` and `clang-tidy` have no such tie to the AST, but their findings
did drift between the Clang 18 of an Ubuntu runner and the Clang 23 of a local
Homebrew install. They are therefore installed from their published wheels at the
versions in `.c-tooling-versions` by `scripts/install_c_tools.sh` (unpacked by
`scripts/install_clang_wheels.rb`), which runs on Linux and macOS alike, so
both sides compare the same tool. `cppcheck` is built
from its release tarball for the same reason: the Homebrew and Ubuntu packages
are different releases and report different things.

`scripts/c_tooling.sh` sources `.cache/c-tools/env.sh` when it exists, so a
developer who ran the installer gets the pinned binaries without exporting
anything. `--strict` fails when a pinned tool is missing instead of skipping
it, which is how CI runs, and `--self-test` audits a deliberately broken fixture
so a blind clean cannot pass as a good result.

## What a Ruby header set means

`spec/fixtures/cruby_c/*.c` parse against `ruby_stub.h`, so they need no Ruby
installation. `real_headers.c` is the opposite: it includes `<ruby.h>` and is
checked against the headers of the Ruby that runs the check, which is why the
`C tooling` job installs Ruby before running it. The fetched CRuby source tree
is not usable for this: `include/ruby/internal/config.h` includes
`ruby/config.h`, which only `configure` generates. The audit corpus in
`CRUBY-CORPUS.md` parses without `configure` because those files include
internal headers rather than `ruby.h`.

## What may drift, and what that costs

Both Ruby versions in the matrix are deliberate: `3.4.5` labels the release the
C fixture bodies were adapted from, `v4.0.3` is the corpus the agreement baseline
counts against. Changing either is a baseline change, not a version bump, and
`scripts/cruby_corpus.txt` plus `CrubyC::CRUBY_VERSION` have to move together.

The Crystal version carries its own LLVM, which differs per platform build. That
is fine because nothing in TARTAN reads that LLVM; the C side always goes through
the pinned Clang.

`scripts/measurements.txt`, `scripts/benchmarks.txt`, `scripts/self_coverage.txt`
and `scripts/cruby_corpus.txt` are the recorded results of the gates above. They
are baselines, so a tool upgrade that changes a number is a decision to make
explicitly, not a check to relax.
