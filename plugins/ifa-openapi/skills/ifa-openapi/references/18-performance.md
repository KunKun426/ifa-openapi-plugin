# 18 - Performance: where the milliseconds go

This was section "Performance notes" of SKILL.md. It is measured reference material, not a rule,
so it lives here: `tools/prof.ps1` prints the per-phase breakdown and `tools/bench.ps1` the
per-command totals, both reproducible.

## What one invocation costs (measured 2026-09-17, after the optimisation pass)

| Phase | Cost | Can it be removed? |
| --- | --- | --- |
| `pwsh` process start | ~155-170 ms | No - the floor for any script-based CLI |
| parse `ifa.ps1` + `IfaOpenApi.psm1` | ~40 ms | Only by shrinking the sources; measured, so not guessed |
| module import (define ~200 functions, export) | ~38 ms | No - and it is no longer 343 ms (see below) |
| schema init: `LoadFrom` + descriptor walk | ~180 ms | Partly - see the rejected options |
| first RPC (TCP + HTTP/2 + JIT warm-up) | ~130-155 ms | No, unless the client becomes resident |
| every RPC after that | ~2-4 ms | - |
| `docs` search: gunzip + decode + scan | ~40 ms | No - the cache has to be decompressed |

End to end (`tools/bench.ps1`, same machine, before -> after this pass):
`doctor` 949 -> 886 ms, `hmi nodes` 1042 -> **772 ms**, `discover` 865 -> **615 ms**,
`selftest -SkipWrites` 1798 -> 1645 ms, `docs search` 469 ms and `explain` 383 ms (those two skip the
module on purpose). A `compile` that used to pay two extra process spawns for the popup watcher is
**~1.1 s faster**.

**Read the deltas, not the absolutes.** Measured under load (four test suites, packaging and several
`pwsh` processes running) the same commands come out ~25% slower - `doctor` around 1.1 s - and an A/B
of the working tree against the installed copy showed them equal within noise. The comparison above
is before/after *with the same tool on the same project*, and the control group is built in: the
commands that skip the module (`docs search`, `explain`, `page-build`) did not move at all, while the
ones that import it dropped by ~250 ms.

## The three fixes this pass made

* **The C# window probe was compiled on every invocation.** The `Add-Type` that reads iFA's window
  titles (needed only by the wedge self-heal and `restart-ifa`) sat at module level, so each command
  paid ~100 ms of `csc` plus the import cost: module import measured **343 ms**. It is now compiled
  lazily on first use (`Initialize-IfaWindowProbe`), which took the import to **38 ms** and is why
  `hmi nodes` and `discover` dropped by ~250 ms. The cold path still pays it once (~340 ms) and every
  later call costs ~4 ms - and no command that does not look at window titles pays anything.
* **The watcher was started and stopped by spawning `pwsh` twice** (~530-675 ms each, measured).
  The task plumbing now lives in the module and the CLI calls it in-process: `schtasks /run` and
  `/end` cost **16 ms each**. `popup-watch.ps1 -Start/-Stop/-Status` delegates to the same functions,
  so there is still one implementation.
* **The state root is cached per process.** `Get-IfaStateRoot` probes writability by creating a
  directory and writing/deleting a file - ~9 ms of real I/O - and it was called again for every use
  site. The answer cannot change while a command runs, so it is resolved once.

## Measured and deliberately NOT done

* **Loading only the protocol assembly a command needs** (Platform / View / Logic): the descriptor
  walk costs 70/39/28 ms per assembly, so a project- or device-only command could save ~65 ms - but
  then `TypeRegistry` is partial and a cross-assembly field reference fails at the JSON parser
  instead of failing loudly. That risk lands on the schema resolver every command depends on.
* **A resident helper process** holding the schema and the connection: it would remove the ~470 ms
  fixed cost per invocation, but only for runs of a single command per process. `batch` already
  covers sequences (3 commands 2.49 s -> 1.14 s), and the complexity (lifecycle, staleness, another
  port) is not worth that.
* **Caching reflection type lists** to skip `Assembly.GetTypes()`: measured at 3-5 ms per assembly,
  so the cache file's staleness risk outweighs it.
* **Memoising `Get-IfaPlcList` / `Get-IfaHmiList`**: they are called several times per command, but
  the whole write-verify discipline depends on re-reading state after a change; a stale list would
  make "verify the object exists" lie.
* **Splitting the CLI into smaller files** to cut parse time: parse is ~40 ms of a ~600 ms
  invocation, i.e. not where the time is.

### Performance notes (measured 2026-09-16)

Where a command's milliseconds actually go - `tools/prof.ps1` prints this table, `tools/bench.ps1`
prints the per-command totals:

| Phase | Cost | Can it be removed? |
| --- | --- | --- |
| `pwsh` process start | ~180 ms | No - it is the floor for any script-based CLI |
| parse + bind this script | ~60 ms | Only by shrinking the source |
| import `IfaOpenApi.psm1` | ~24 ms *in-process* | Already skipped by `docs`, `explain`, `batch` and the offline page builders |
| schema init: `LoadFrom` + descriptor walk | ~220 ms | Partly - see below |
| first RPC: TCP + HTTP/2 + JIT warm-up | ~140 ms | No, unless the client becomes resident |
| every RPC after that | ~2 ms | - |
| `docs search`: gunzip + decode + scan | ~40 ms | No - the cache has to be decompressed |

Two levers were measured and deliberately *not* taken:

* **Loading only the protocol assembly a command needs** (Platform / View / Logic). The descriptor
  walk costs 70/39/28 ms per assembly, so a project- or device-only command could save ~65 ms - but
  it means resolving types from a partial `TypeRegistry`, where a cross-assembly field reference
  fails at the JSON parser instead of failing loudly. That risk lands on the schema resolver that
  every command depends on, for ~9% of one command. Not worth it.
* **A resident helper process** holding the schema and the connection would remove the ~440 ms
  fixed cost of every invocation. For a sequence of N commands that is already what `batch` does
  (N x 600 ms -> 600 ms + N x small), so the daemon would only help a *single* command per run.
  The complexity (lifecycle, staleness, another port) is not worth that.

* **One CLI process costs ~0.6 s** before it does any work (PowerShell start 0.16 s + module
  import + `Assembly.LoadFrom` of Google.Protobuf and the three protocol assemblies). That is the
  floor for every `ifa.ps1` invocation; it cannot be removed, only amortised.
* **Use `batch -JsonFile cmds.json` for sequences.** One process, one schema load, one HTTP/2
  connection: measured 3 commands 2.49 s -> 1.14 s, and the self-test's nine write commands went
  from ~5.4 s (nine processes) to ~0.9 s (one). Commands that intentionally `exit` non-zero (the
  known-drop alarm writes) must stay in their own process.
* **RPCs reuse one connection.** `Invoke-IfaRawRpc` used to build a fresh
  `SocketsHttpHandler`/`HttpClient` per call, i.e. a TCP + HTTP/2 handshake each time: the first RPC
  cost 131 ms and *every* later one repeated it. Now the handler is cached per endpoint and the
  per-call deadline rides on a `CancellationTokenSource`: first call ~136 ms, every later call
  **1 ms**. The client is dropped and rebuilt automatically if a pooled connection goes stale.
* `Resolve-IfaMethod` memoises its lookups (it used to linear-scan up to 73 methods per RPC).
* **Measured and rejected:** caching the reflection type list to skip `Assembly.GetTypes()` -
  `GetTypes()` costs only 3-5 ms per assembly, so the cache file was not worth its staleness risk.
  `tools/bench.ps1` reproduces every number above, so re-measure before optimising anything else.

