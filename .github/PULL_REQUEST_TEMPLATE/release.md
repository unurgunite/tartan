## Release

Describe the release and what it includes.

## Included

- [ ] All release cards are in `Ready to Merge`.
- [ ] CI is green on the release branch.
- [ ] `shard.yml` and `src/tartan/version.cr` carry the release version.
- [ ] README and release notes are current.

## Verification

- [ ] `./scripts/with_prism.sh crystal spec`
- [ ] `./bin/ameba`
- [ ] `./scripts/with_prism.sh crystal tool format --check src spec bin scripts`
- [ ] `./bin/catalyst --ci src spec bin scripts`
- [ ] `./bin/tartan corpus corpus/crystal` and `./bin/tartan corpus corpus/ruby`
- [ ] `./bin/tartan coverage corpus/crystal corpus/ruby samples/crystal --baseline .tartan/coverage-baseline.json`
- [ ] `cd lean && lake build`
- [ ] `cd lean && lake lint`
- [ ] `axiom-audit` and `nanoda` pass with `sorry` disabled

## Release steps

- [ ] Merge the release branch into `master` with a merge commit.
- [ ] Run the release workflow for `X.Y.Z`; it tags the merge commit as `vX.Y.Z` and publishes the archives and notes.
- [ ] Create the next release branch from `master`.

## Notes

List known limitations, migration notes, or write `None`.
