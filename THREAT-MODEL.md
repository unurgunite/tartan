# Threat model

TARTAN runs as a developer tool, a CLI and a local daemon that both read source
code and certificates written by others. This note states what it trusts, what
it limits, and what remains out of scope.

## Assets and trust boundaries

- **Source files and declarations** (`--declarations`, `verify` input) are
  untrusted input. They are parsed, not executed; the frontends never eval
  code.
- **Certificate bundles** are untrusted input. A bundle is a manifest and a
  Lean module someone else wrote or edited; `tartan cert --check` checks it
  without trusting the tool that produced it.
- **The Lean toolchain** (`lake`, `lean`, the core library) is trusted. TARTAN
  executes it for every proof run, so a hostile toolchain on `PATH` is outside
  the boundary.
- **The daemon socket** is a local unix socket with mode `0600`. Any process
  running as the same user can send requests; the daemon is not a privilege
  boundary between local accounts.

## Limits in place

- Every `lake env lean` run has a wall-clock deadline (`LeanRunner.run` and
  `--timeout`). A run that passes it is killed.
- The compiler process gets a minimal environment: `PATH`, `HOME`, `TMPDIR`,
  `ELAN_HOME` and a fixed `C` locale, with everything else cleared. Tokens,
  proxies and `TARTAN_*` overrides from the daemon's environment do not reach
  generated code.
- The daemon caps a request line at 8 MiB (`TARTAN_MAX_REQUEST_BYTES`) and
  drains the rest of an oversized line before answering `-32600`, so a client
  cannot grow the process without bound on one connection. At most 8 requests
  run at once (`TARTAN_MAX_INFLIGHT`); over that the daemon answers `-32005`
  rather than queueing more Lean processes. A timed-out `verify` answers
  `-32000`, and its slot is released when the error is sent.
- Certificate manifests are untrusted: the proof file they name must be a plain
  file inside the bundle directory, so a manifest cannot point the checker at
  another file on disk.
- Emitted Lean escapes identifiers and string literals before writing modules.

## Out of scope / known gaps

- There is no memory limit on the Lean process; a runaway proof is bounded by
  wall time and the operating system, not by an RSS cap.
- The Lean runner does not isolate the process from the filesystem or the
  network: generated code is Lean source plus the core library, and a proof
  judged by TARTAN is expected to be untrusted only in the sense that the
  certificate check recompiles it. Lean's own sandboxing is not enabled.
- Imported contracts (`TARTAN_CONTRACTS`, `contracts/*.json`) and Lean core
  modules in the workspace are trusted inputs; a modified workspace can prove
  anything, which is why the certificate manifest records the core and
  contracts digests and reports them as stale when they change.
- Declaration paths are opened with the daemon's own privileges. A client that
  can talk to the socket can already ask it to read any file the user can read,
  so the path is not restricted.
