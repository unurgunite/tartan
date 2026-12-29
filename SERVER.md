# Server protocol

`tartan server` serves the same verification `tartan verify` runs, over JSON-RPC 2.0 on a unix socket, so another
process can check many files without spawning the binary per file. The protocol version is `1`; a breaking change bumps
it, and `ping` reports it.

## Transport

One JSON value per line, in both directions. A request is a JSON-RPC 2.0 object with an `id`, a `method` and optional
`params`; a batch is an array of requests on one line, answered by an array of responses in the same order. Requests
without an `id` are notifications and get no response. The server answers connections concurrently and processes each
connection's lines in order.

The socket is `$TARTAN_SOCKET` when set, otherwise `$XDG_CACHE_HOME/tartan/tartan.sock` (default
`~/.cache/tartan/tartan.sock`); `--socket PATH` overrides both. The daemon prints
`tartan server: listening on <path>` once it is bound. `SIGINT` and `SIGTERM` stop it, and the socket file is removed
on exit, so a client can tell a live daemon from a stale file. A bind over a live server fails with exit code `2`; a
stale socket file is replaced. No pid file is written. `--format json` is accepted for symmetry with the other
commands; `json` is the only output format the server speaks, and any other value exits `2`.

`--workspace DIR` names the Lean project root every check uses, which is how a client outside the TARTAN checkout
reaches the built library. Without it the daemon detects the project the same way `tartan verify` does: `lean` when
`lean/lakefile.lean` exists, otherwise the working directory. The daemon does not change its working directory, so a
relative `path` parameter resolves against the directory the daemon was started in, not against `--workspace`; a
client with a different working directory should send an absolute path. Before starting Lean in a workspace without
`lakefile.lean` or `lakefile.toml`, the daemon reports `tartan.toolchain_error` at once instead of letting `lake`
download a toolchain that the generated imports cannot use.

## Methods

### `ping`

No params. Returns:

```json
{
  "version": "0.1.12",
  "protocol": 1
}
```

`version` is the TARTAN release, `protocol` the protocol version above.

### `verify`

Params is an object with either a file or source text:

| Field          | Type    | Notes                                                                                                        |
|----------------|---------|--------------------------------------------------------------------------------------------------------------|
| `path`         | string  | Source file to translate and verify. Its extension picks the frontend.                                       |
| `source`       | string  | Source text to check instead of a file on disk.                                                              |
| `language`     | string  | `ruby` or `crystal`; required with `source` and used when `file` carries no extension.                       |
| `file`         | string  | Name diagnostics report for `source`. Defaults to `source.rb` or `source.cr` by language.                    |
| `declarations`  | string  | Path to a declarations document, the same one `tartan verify --declarations` reads.                          |
| `runtime_report` | string | Optional path to a `tartan runtime --format json` report; verified methods carry `observed` true or false.   |
| `timeout_ms`    | integer | Optional positive deadline for the answer. When it expires the reply is a JSON-RPC error with code `-32000`. |

The result is the file's verification outcome:

```json
{
  "file": "lib/calc.rb",
  "exit_code": 2,
  "reports": [
    {
      "symbol": "Calc#doubled",
      "report": {
        "version": 2,
        "verdict": "proven",
        "diagnostics": [],
        "hypotheses": []
      },
      "types": {
        "params": [],
        "return_type": {
          "kind": "int"
        },
        "inferred_return_type": {
          "kind": "int"
        }
      }
    }
  ],
  "cutoffs": [
    {
      "reason": "missing_contract",
      "symbol": "Calc#add",
      "message": "...",
      "span": {
        "file": "lib/calc.rb",
        "start_line": 8,
        "start_column": 3,
        "end_line": 8,
        "end_column": 12
      }
    }
  ]
}
```

Each `reports[i].report` is the same object `tartan verify --format json` writes for that method (schema version `2`,
documented in [DIAGNOSTICS.md](DIAGNOSTICS.md)), with the method symbol beside it; `version` is not repeated at the top
level. A report for a translated method also carries `types`: the method's `params` (`name` and `type`), its
`return_type`, and `inferred_return_type` from the body, in the same type encoding `tartan ir --format json` uses.
The field is absent on the synthetic `<file>` entry. `cutoffs` lists every cutoff event, method and file cutoffs
together. `exit_code` follows the CLI's rules for a source run: the worst report exit code, or `2` when the file
produced cutoffs and no reports.

### `verify_method`

Same params as `verify` plus a required `symbol`: the method's symbol in the
same spelling reports use (`name` at the top level, `Owner#name` for an
instance method, `Owner.name` for a class method). `timeout_ms`,
`declarations` and `runtime_report` apply as they do for `verify`.

A `runtime_report` is parsed once per file stamp: the daemon keeps the parsed
symbol set until the file's modification time or size changes, so repeated
requests against a large report do not re-read it, and a rewritten report is
picked up on the next request without restarting the daemon.

The result has the shape of a `verify` result narrowed to that one method: one
`reports` entry carrying `symbol`, `report` and `types`, the method's own
`cutoffs`, and `exit_code` taken from its report. A symbol the file does not
translate (never defined, or stopped at a cutoff) is a `-32602` error rather
than an empty result.

### `infer_method`

Same params as `verify_method`. Returns the declared and inferred types without
a verdict and without running Lean:

```json
{
  "file": "lib/calc.rb",
  "symbol": "Calc#doubled",
  "types": {
    "params": [],
    "return_type": {
      "kind": "int"
    },
    "inferred_return_type": {
      "kind": "int"
    }
  }
}
```

`types` is the same object `verify` attaches to a report entry. A file that
cannot be read or parsed is answered with `-32603`, and an unknown symbol with
`-32602`.

A failure that stopped the whole file (missing file, parse error, internal error) is still a result, with one report
whose `symbol` is the file name and whose diagnostic code is the one `tartan verify --format json` prints for the same
failure. JSON-RPC errors are reserved for the protocol itself:

| Code     | Meaning                                                                                                                                                                                                         |
|----------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `-32700` | The line is not JSON.                                                                                                                                                                                           |
| `-32600` | The request is not a JSON-RPC request object, or its line is over the byte cap (8 MiB by default).                                                                                                              |
| `-32601` | Unknown method.                                                                                                                                                                                                 |
| `-32602` | Invalid params: missing `path`/`source`, missing or unknown `language`, `params` not an object, a `timeout_ms` that is not a positive integer, a missing/unknown `symbol` on `verify_method`/`infer_method`, or a `runtime_report` that cannot be read or parsed. |
| `-32000` | The request ran past `timeout_ms`.                                                                                                                                                                              |
| `-32005` | Every in-flight slot is taken (`TARTAN_MAX_INFLIGHT`, 8 by default).                                                                                                                                            |
| `-32603` | Unexpected server failure.                                                                                                                                                                                      |

## Limits

A request line is capped at `TARTAN_MAX_REQUEST_BYTES` (8 MiB by default); a longer line is discarded up to its
newline and answered with `-32600`, and the connection stays open for the next request. A value below 1024 or one
that does not parse falls back to the default.

At most `TARTAN_MAX_INFLIGHT` requests run at once (8 by default). A request that arrives when every slot is taken is
answered with `-32005` instead of being queued, so a client sees that the daemon is over capacity; the connection
stays open. A slot is held for the length of the dispatch, so a check that outlives its `timeout_ms` releases its
slot when the error is sent even though Lean keeps running.

`timeout_ms` bounds how long the daemon waits, not how long the check runs. Fibers are cooperative and a Lean run
cannot be interrupted, so the check keeps going after the error is sent and its proof still lands in the cache. A
client that retries the same request therefore usually gets the answer on the second try.

## Caching and batching

Every `verify` goes through the same proof cache as the CLI (`tartan cache stats` shows it), so a second request for an
unchanged method, from the same connection or another one, reports the same result without starting Lean. A contract or
toolchain change changes the cache key as it does for the CLI.

Sending N files as one batch array on one connection avoids N process starts and N socket dials; a client that only
needs one file sends one request. The daemon itself keeps no per-request state apart from the parsed `runtime_report`
cache, which is keyed by path, modification time and size and is refreshed when the file changes.

`runtime_report` is accepted by `verify`, `verify_method` and `infer_method` and marks the reports it names as
`observed`. The client-side integration in docscribe-tartan is out of scope for v0.4.0 and waits for a separate
decision; this server is intentionally unaware of who writes the report.
