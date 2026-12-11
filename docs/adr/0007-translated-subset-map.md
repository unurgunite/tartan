# 0007 — The translated subset is an explicit map

- Status: Accepted
- Date: 2026-12-11
- Milestone: M3

## Context

The Ruby frontend translates what it recognises and records a cutoff for everything else. "Everything else" was
implicit: a node the adapter did not name fell through to a generic message built from the node's class name, so the
supported subset lived only in the adapter's source and the cutoff text described prism rather than Ruby.

Two things break when the subset is implicit. A prism release adds node types — 152 in 2.2.0 — and nothing fails: the
new node becomes a cutoff nobody chose, and its message is a class name. And the adapter drifts the other way: when it
starts handling a node, the older expectation that the node was unsupported stays behind in a spec or a document.

The subset also needs a shape a reader can act on. Measured over 1,497 gem `lib` directories (91,037 files), the
frontend reached 92,949 methods and recorded 145,264 cutoffs. Ranking cutoffs by message is what turns into a work
order, and that ranking is only trustworthy if each message names a construct.

## Decision

`src/tartan/frontends/ruby/subset.cr` lists every prism node type the adapter does not translate, with the reason and
the construct it stands for: `MultiWriteNode` reads "multiple assignment is not modelled", not the class name.

Three specs hold the map to reality and fail on drift in either direction: every node type in the generated table is
either named by the adapter or listed with a reason; no listed node is one the adapter already names; no listed name is
absent from prism's table. A new prism release therefore fails a spec rather than silently shrinking the subset, and a
node that gains support must lose its stale entry.

The reason text is the cutoff message, so the diagnostics a user reads and the map a developer maintains are one
string.

## Consequences

Adding a node type to the subset costs one line and one sentence, and forgetting costs a red test. Upgrading prism
turns into a reviewable diff of what the new version can express.

The map is descriptive, not a plan: a reason says why a construct is unsupported, not when it will be. `reason` also
answers for a node nobody has decided about yet ("X is not translated yet"), which is what makes the failure mode of a
new prism version a cutoff rather than a crash.

Ranking cutoffs by message counts the first unsupported construct of each method, not every construct in the file, so
the ordering overstates what one fix buys. It is used as a work order, never as an estimate.
