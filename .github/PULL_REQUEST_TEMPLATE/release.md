## Release

Describe the release and what it includes.

## Included

- [ ] All release cards are in `Ready to Merge`.
- [ ] CI is green on the release branch.
- [ ] `shard.yml` and `src/tartan/version.cr` carry the release version.
- [ ] README and release notes are current.

## Verification

- [ ] `crystal tool format --check src spec bin`
- [ ] `crystal spec`
- [ ] `./bin/ameba`
- [ ] `./bin/catalyst --ci src spec bin`
- [ ] `cd lean && lake build`
- [ ] `cd lean && lake lint`
- [ ] `axiom-audit` and `nanoda` pass with `sorry` disabled

## Release steps

- [ ] Merge the release branch into `master` with a merge commit.
- [ ] Tag the merge commit as `vX.Y.Z`.
- [ ] Publish the GitHub Release with notes and artifacts.
- [ ] Create the next release branch from `master`.

## Notes

List known limitations, migration notes, or write `None`.
