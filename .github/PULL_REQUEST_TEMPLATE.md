## Summary

Describe the change and why it is needed.

## Verification

- [ ] `crystal tool format --check src spec bin`
- [ ] `crystal spec`
- [ ] `./bin/ameba`
- [ ] `./bin/catalyst --ci src spec bin`
- [ ] `cd lean && lake build`
- [ ] `cd lean && lake lint`
- [ ] No `sorry`, `admit`, or custom `axiom`
- [ ] Version updated in `shard.yml` and `src/tartan/version.cr` when this is a release

## Scope

- [ ] The branch targets the active release branch.
- [ ] No external tracker references in code, commits, or this description.
- [ ] The change is limited to the stated scope.

## Risks

List known limitations, follow-up work, or write `None`.
