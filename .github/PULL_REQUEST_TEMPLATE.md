## Summary

Describe the change and why it is needed.

## Verification

- [ ] `./scripts/build_prism.sh` ran once for this checkout
- [ ] `./scripts/with_prism.sh crystal spec`
- [ ] `./bin/ameba`
- [ ] `./scripts/with_prism.sh crystal tool format --check src spec bin scripts`
- [ ] `./bin/catalyst --ci src spec bin scripts`
- [ ] `./bin/tartan corpus corpus/crystal` and `./bin/tartan corpus corpus/ruby`
- [ ] `./bin/tartan coverage corpus/crystal corpus/ruby samples/crystal --baseline .tartan/coverage-baseline.json`
- [ ] `cd lean && lake build`
- [ ] `cd lean && lake lint`
- [ ] No `sorry`, `admit`, or custom `axiom`
- [ ] Version updated in `shard.yml` and `src/tartan/version.cr` when this is a release

## Scope

- [ ] The branch targets the active release branch.
- [ ] No external tracker references in code, commits, or this description.
- [ ] The change is limited to the stated scope.
- [ ] A change that widens the frontend, converter, contracts or Lean model states the observation, the proposition
      and the equivalence argument from `EXPERIMENTS.md`.

## Risks

List known limitations, follow-up work, or write `None`.
