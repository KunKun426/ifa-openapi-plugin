---
name: ifa-openapi
description: Drive the Inovance iFA Evolution PLC programming software (汇川 iFA Evolution) through its built-in gRPC OpenAPI on 127.0.0.1:9000. Use when the user asks to inspect or change an iFA project, solution, device tree, hardware configuration, PLC program (ST/DUT/GVL/task), HMI project (screens, variables, alarms, scripts), or to compile, download, scan for devices, or read diagnostics. Also use for questions about which capabilities the iFA OpenAPI exposes.
---

# iFA Evolution OpenAPI

> 中文读者：先看 [references/00-quick-start.md](references/00-quick-start.md)（安装 → doctor → 一键蓝图 →
> 交付物 → 常见问题，十分钟走完）。下面是完整的英文参考。
>
> 版本历史与每一轮修了什么：`CHANGELOG.md`（插件根目录）。
>
> English readers: everything below is English; the ten-minute version is
> [references/00-quick-start.en.md](references/00-quick-start.en.md).

iFA Evolution ships a gRPC service endpoint inside the running application. Everything the
engineering IDE can do through its own dialogs is reachable as an RPC on that endpoint, so this
skill lets you inspect and modify an iFA project from the outside.

## Coverage - read this before promising anything

That first sentence is aspirational. The OpenAPI is **not** the whole IDE: it covers project and
device management, PLC logic in ST, HMI variables/screens and compilation, but safety PLC, motion
control and CAM, drive parameterisation, online monitoring/forcing, project protection and users,
run configuration, simulation, firmware/project upgrade and cross-project reuse have **no API at
all**, and a handful of RPCs are broken or destructive. The chapter-by-chapter matrix - with what
has actually been verified against a live iFA, what is merely implemented, and what fails - is
[references/17-documented-vs-api-coverage.md](references/17-documented-vs-api-coverage.md). Check it
before telling a user that a task can be automated end to end.

### The self-test (run this after any iFA upgrade)

```powershell
pwsh -File scripts/ifa.ps1 selftest -Out .\analysis\selftest     # needs iFA + an open project
pwsh -File scripts/ifa.ps1 selftest -SkipWrites                  # offline groups only
```

40 checks in four groups - `offline` (shipped assets, docs cache, `explain`, the offline template
builders, plus two integrity guards: every text asset must really be text, and the generated
manual extracts must still be deduplicated - plus a unit test of `Test-IfaRobocopySuccess`, the
function that stops `snapshot restore` from believing a failed copy), `live` (endpoint, registered
services, **schema drift** against the shipped RPC list, every read family, and `snapshot
create`/`list`), `live-write` (the nine verified write commands, the two alarm families that iFA
accepts and drops (expected exit 5), delete round-trips for the HMI objects, a `logic` name/GUID
round-trip and a page create/delete round-trip) and `known-broken` (`ExportFormula`,
`GetPLCopenXmlPath`, and `DeleteTextListItems`). Each check carries the result measured on
2026-09-15, so the report is a diff: **PASS** = unchanged, **CHANGED** = a regression *or* a
fix, **SKIP** = needs a project/hardware that was not there.

Exit code 0 means nothing changed, 3 means something did; the markdown + JSON report lands in `-Out`
(default: the state dir under `selftest/`). The write checks create uniquely named objects
(`bSelf<stamp>`, `AG_`/`AL_`/`Rec_`/`TL_`/`Plan_`/`Cy_`/`VT_`/`SG_` + the same stamp) in the open
project - point the suite at a scratch project.

### Performance

One CLI invocation costs ~0.6 s before it does any work (pwsh start + module + schema), and
**`batch -JsonFile cmds.json` is the fix for sequences** - one process, one schema load, one
connection: measured 3 commands 2.49 s -> 1.14 s. Per-phase numbers, and the two optimisations
that were measured and deliberately rejected: [references/18-performance.md](references/18-performance.md).
## Endpoint facts

| Item | Value |
| --- | --- |
| Address | `http://127.0.0.1:9000` (from `QuickProServerStartPort` in `iFA.dll.config`) |
| Transport | HTTP/2 cleartext (h2c), no TLS, no authentication |
| Scope | Loopback only — the endpoint stops working when iFA Evolution is closed |
| Advertised services | 7 public services + `grpc.reflection.v1alpha.ServerReflection` |
| RPCs | 224 public unary RPCs (no streaming) |
| Schema source | `FA.Platform.OpenApi.Protocol.dll`, `FA.View.OpenApi.Protocol.dll`, `FA.Logic.OpenApi.Protocol.dll` under `<install>\Bin\Api` |

The protocol assemblies are the single source of truth. Never guess a field name — read it from
the assemblies with the bundled tool (`ifa-grpc.ps1 describe <message>`), or run
`scripts/dump-descriptors.ps1` locally to generate `references/07-method-index.md`,
`references/08-message-catalog.md` and `references/ifa_grpc_methods.csv`.

## The tool

Two tools ship with this plugin.

**`scripts/ifa.ps1` — the automation CLI.** This is what you should reach for. It wraps the whole
OpenAPI surface plus the higher level operations (readiness check, device model discovery,
snapshots, compile with structured diagnostics, ST authoring, HMI specs, deliverables, acceptance).

**`scripts/ifa-grpc.ps1` — the raw dynamic client.** Same engine, one RPC at a time, for anything
the CLI does not cover.

> Some pages reference `tools/…` and `analysis/…` paths. Those belong to the development workspace
> this plugin was built in (`tools/bench.ps1`, `tools/fulltest.ps1`, `tools/cleanup-scratch.ps1`, the
> probe scripts) - they are *not* part of the plugin, so a machine that only installed the plugin
> simply will not have them. Everything the plugin itself needs ships in `scripts/` and
> `skills/ifa-openapi/`.

**`scripts/restart-ifa.ps1` — recovery.** Restarts the IDE and waits for the endpoint to answer
again. `Bin\iFA.exe` carries a `requireAdministrator` manifest (the outer `iFA.exe` is `asInvoker`),
so every direct launch raises a UAC prompt: run `-RegisterTask` **once** and it registers a
scheduled task that starts the IDE with the full token, after which restarts are silent. That is
what clears the `10014 获取资源失败` wedge - the IDE showing `项目未找到或不存在` for every solution
- without a human. The script saves and closes the open project first unless `-Force`.

**`scripts/popup-watch.ps1` — the unattended answer to iFA's modal dialogs.** A failed build, an
un-openable project and a dirty-project close all raise a modal on iFA's UI thread; nothing outside
can click it unless the process runs with iFA's elevation, so this one is started through its own
scheduled task (`-RegisterTask`, one UAC prompt). `ifa.ps1 watch-popups <register|start|stop|status>`
drives it, and `compile` / `hmi compile` / `blueprint` start it automatically for the duration of the
command once the task exists (silent no-op otherwise, `-NoWatchPopups` opts out). Measured
2026-09-16: it dismissed the `注意` dialog of a bad `Project.Open`, the RPC that had been blocked
returned immediately, and the next `project open` worked - no IDE restart needed.

### Recovery, both layers, on by default

* **Transport retry** (`Invoke-IfaRawRpc`): a pooled HTTP/2 connection goes stale whenever iFA
  restarts - which this plugin does to itself - so a call that never delivered a response, and gRPC
  status 14 UNAVAILABLE, are retried up to 3 times with a backoff and a rebuilt connection. **A
  deadline/timeout is never retried** (the request may still be running inside iFA, and re-sending a
  write could apply it twice), and neither is any business code: those are answers.
* **Wedge self-heal** (`Invoke-IfaCall` -> `Invoke-IfaSelfHeal`): the failure the API cannot clear is
  iFA holding an empty project, answering `10014 获取资源失败` to everything. When that code arrives
  *and* the IDE's shell window still shows a project (the two together are the signature - 10014 is
  also the normal answer when simply nothing is open), the plugin restarts the IDE through
  `restart-ifa.ps1`, waits until it is really ready, reopens the remembered solution and lets the
  original call through. One attempt per process plus a 10-minute cooldown, so it can never become a
  restart loop; `-NoSelfHeal` / `$env:IFA_NO_SELF_HEAL=1` and `-NoRetry` / `$env:IFA_NO_RETRY=1` turn
  each half off.
* `tools/test-selfheal.ps1` verifies both halves (predicate quiet when it must be, recovery real when
  it is needed). Measured 2026-09-16: heal restarted the IDE and reopened the project on the first
  attempt, with no human action.

### Spreadsheet deliverables

`tables` (and `export`, which now calls it) writes an `.xlsx` **without Excel, Python or any SDK**:
`New-IfaXlsx` builds the seven OOXML parts through `System.IO.Compression`, and `Test-IfaXlsx` reads
the zip back before the command reports success - the same write-then-verify rule as every other
writer here. Strings are inline strings and numbers are written as numbers, so a variable table
arrives as a table rather than as text.

```powershell
pwsh -File scripts/ifa.ps1 tables -Out .\tables.xlsx          # 8 sheets
pwsh -File scripts/ifa.ps1 tables -Out .\tables -Format csv  # one CSV per table, UTF-8 BOM
pwsh -File scripts/ifa.ps1 export -Out .\deliverables -Format xlsx   # sources + just the workbook
```

Two details worth knowing: a sheet with no data (an HMI with no alarms yet) still carries its header
row, and the CSV files are written UTF-8 **with BOM** so Excel shows Chinese correctly on a
double-click.

### The acceptance report

`accept` writes the verdict as a document, not just console lines:

```powershell
pwsh -File scripts/ifa.ps1 accept -Out .\deliverables            # + acceptance-report.docx and .md
pwsh -File scripts/ifa.ps1 accept -Out .\deliverables -ReportPdf # + .pdf, when Word is installed
pwsh -File scripts/ifa.ps1 accept -Out .\deliverables -Format md # markdown only
```

`New-IfaDocx` writes the .docx the same dependency-free way `New-IfaXlsx` writes the workbook (five
OOXML parts, no Office and no Python), and `Test-IfaDocx` reads it back. The PDF is a convenience:
with Word installed the report is converted through COM (absolute paths only - Word resolves a
relative one against its own directory), and without Word the .docx is still complete and can be
printed to PDF from any editor. The report carries the verdict, every check with its detail, the
compile summary, the device inventory and the deliverable paths.

`explain <code>` covers every business code the references mention: `selftest`'s `error-code-hints`
check fails if a code appears in module 10 / 17 / 19 without a hint row, so a bare number cannot
survive a release.

### Screen images

```powershell
pwsh -File scripts/ifa.ps1 hmi page-shot  -Name 主画面 -Out .\主画面.png [-Scale 1.5]
pwsh -File scripts/ifa.ps1 hmi page-shots -Out .\pages          # every page of every HMI
pwsh -File scripts/ifa.ps1 export -Out .\deliverables           # ... also writes pages\*.png
```

There is no usable screenshot route - the API cannot select a page in the IDE and the IDE is a
different, elevated process - so `Export-IfaPageImage` redraws the exported page file instead:
background, every element's box with its text, fill colour (the first state of a colour animation,
which is what makes a lamp look like a lamp) and its type name, on a 50-pixel grid, with a footer
that says it is a redraw. `Get-IfaPageModel` does the decoding (properties resolved by name through
the file's own `k` table, never by index) and is useful on its own for inspecting a page.

Page node types matter here: **306** is a page, while 309 弹出式画面 and 311 模板画面 look like pages by
name but are their *container folders* - exporting one answers `30003 节点不存在`. `-NoPageImages`
turns the images off for `export`.

Both load the live schema out of the installed protocol assemblies, so payloads are plain JSON and
there is no generated code to keep in sync with the installed iFA version. Resolve them relative to
this file: `../../scripts/ifa.ps1` from the skill directory. Always invoke them with `pwsh`
(PowerShell 7+); Windows PowerShell 5.1 cannot load the assemblies.

```powershell
pwsh -NoProfile -File <plugin>\scripts\ifa.ps1 doctor
pwsh -NoProfile -File <plugin>\scripts\restart-ifa.ps1 -RegisterTask   # one UAC prompt, once
pwsh -NoProfile -File <plugin>\scripts\restart-ifa.ps1                # then: silent restart
pwsh -NoProfile -File <plugin>\scripts\ifa.ps1 health
pwsh -NoProfile -File <plugin>\scripts\ifa.ps1 env -Out .\env.json
pwsh -NoProfile -File <plugin>\scripts\ifa.ps1 devices inventory
pwsh -NoProfile -File <plugin>\scripts\ifa.ps1 compile -Plc PLC_1
pwsh -NoProfile -File <plugin>\scripts\ifa.ps1 export -Out .\deliverables
pwsh -NoProfile -File <plugin>\scripts\ifa.ps1 accept -Out .\deliverables
```

The full subcommand list - five families, ~130 subcommands - is in
[references/20-command-reference.md](references/20-command-reference.md). The ones that carry most
jobs:

```powershell
pwsh -File scripts/ifa.ps1 doctor                     # always first: endpoint + open project + modules
pwsh -File scripts/ifa.ps1 project open <path>        # or: project new -Name X
pwsh -File scripts/ifa.ps1 devices inventory          # device tree
pwsh -File scripts/ifa.ps1 logic tree -Plc PLC_1      # POUs + tasks
pwsh -File scripts/ifa.ps1 compile -Plc PLC_1         # structured diagnostics, exit 4 on errors
pwsh -File scripts/ifa.ps1 tables -Out .\tables.xlsx  # variable/alarm/record tables
pwsh -File scripts/ifa.ps1 export -Out .\deliverables # ST + XML + workbook + CSV + page PNGs
pwsh -File scripts/ifa.ps1 accept -Out .\deliverables # gate + Word/PDF report
pwsh -File scripts/ifa.ps1 blueprint -File plan.json  # requirement in, deliverable out
pwsh -File scripts/ifa.ps1 explain 30013              # numeric answer -> plain language
```
Creation and deletion are now symmetric, which matters for repeatable runs: `logic delete -Node
<name|guid>` removes a POU/folder/variable table and `hmi delete -Kind ...` covers HMI nodes,
variables, text lists, records, alarm groups and alarm levels (`tools/cleanup-scratch.ps1` uses
them to undo a test run). Two exceptions are iFA-side: `DeleteTextLists` / `DeleteTextListItems`
answer `30013 删除的项不存在` even for lists that exist, so text lists still have to go through the
IDE; and `logic group` folders plus POUs are only removable while the project is open.

**Every write command verifies itself.** After creating an object the CLI re-reads the list it
belongs to and throws when the object is not there, because iFA is known to answer `成功` and drop
the object (`CreateDiscreteAlarms`/`CreateAnalogAlarms`) or to die on a missing nested object
(`CreateAlarmLevels`). Pass `-NoVerify` only when you deliberately want the raw server answer.

The workspace tool `tools/selftest-hmi-objects.ps1` drives every one of those commands against a
live iFA and reports a pass/fail table (26 checks, re-runnable - it names its objects uniquely).
Run it after an iFA upgrade:

```powershell
pwsh -File tools/selftest-hmi-objects.ps1 -ProjectName _ifa_selftest -ReuseProject -KeepProject
```

Two commands are *expected* to exit 5: `alarm-discrete-add` / `alarm-analog-add`, because iFA
accepts those alarms and then drops them (module 10).

`logic read`, `logic body`, `logic doc-get` and `logic doc-set` accept either a node guid or a node
name (`-Node Main`), so you rarely need to look ids up by hand.

Raw client:

```powershell
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 health
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 services
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 methods Project.v1.IProjectService
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 describe Project.v1.IProjectService/Open
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 describe Project.v1.OpenProjectRequest
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 call Project.v1.IProjectService/HasActiveProject
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/GetDeviceItems --json '{}'
pwsh -NoProfile -File <plugin>\scripts\ifa-grpc.ps1 call Project.v1.IProjectService/Open --json '{"solutionPath":"D:\\path\\to\\x.fasln"}'
```

Useful switches: `-Endpoint` (default `http://127.0.0.1:9000`), `-ApiDir` (default auto-detected
by probing the usual install roots and then `D:\`, `C:\Inovance`, `C:\Program Files`,
`C:\Program Files (x86)` one level deep), `-JsonFile` for large payloads, `-OutFile` to capture
output, `-TimeoutSec` for long operations such as compile or download. On a machine where iFA is
installed somewhere unusual, set `$env:IFA_OPENAPI_API_DIR` to its `...\Bin\Api` folder instead of
passing `-ApiDir` on every call.

Start every session with **`doctor`**, not `health`. `doctor` checks the endpoint, the open
solution, and — critically — whether the device/logic/view business modules are actually loaded.
`Project.Open` alone does **not** initialise them, so a project can be open while every device and
program query silently returns nothing. If `doctor` reports the models as empty, stop and ask the
user to open (or activate) the project in the iFA UI; do not keep probing.

## Working rules

1. **`doctor` before anything else**, then **read before you write.** Call the `Get*` RPC for the area first. Device, node, program and
   variable creation all need real ids (`deviceId`, `nodeId`, `parentNodeId`, `plcName`) taken
   from a previous response.
2. **`code` is not an error code you can ignore.** Almost every response is
   `{ code, message, data }`. `code == 0` and `message == "成功"` means success; anything else
   (for example `20001 获取PLC设备失败！`) is a business-level failure even though gRPC returned
   status 0. Report the message to the user instead of retrying blindly.
3. **Confirm before mutating the user's project.** Delete, replace, download, flash, license and
   `CloseProject` RPCs change real state, sometimes on physical hardware. State exactly what you
   are about to call and get agreement first. Call `Save` afterwards when the user expects the
   change to persist.
4. **One thing at a time.** These RPCs drive the live IDE. Do not fire several mutating calls in
   parallel, and re-read state after a mutation instead of assuming it worked.
5. **Prefer the narrow RPC.** `GetDeviceItems` beats `GetAllDeviceInfos` when you only need the
   tree, and `QueryVariables` beats `GetAllVarTableNodes` for a single table.
6. **Never present the transport as internet-facing.** It is a loopback management interface with
   no authentication; do not expose it or script it against a remote host.
7. **Snapshot before a batch of edits.** `snapshot create` copies the whole solution directory
   aside; `snapshot restore` brings it back. There is no transaction and no undo through the API.
   **`snapshot create` saves and closes the project before copying and reopens it afterwards**,
   because `Project.Save` does not flush the PLC program store: a POU created through the API is
   missing from the solution directory until the project is closed (measured 2026-09-16). A copy
   taken while the project stays open therefore misses everything created since it was opened, and
   restoring it rolls the project back further than intended.
   Two caveats, both measured: `restore` mirrors files **itself**, so it needs a process allowed to
   write to the solutions folder (a sandboxed session must run it escalated - it now fails loudly
   instead of pretending); and a restore is only as good as the snapshot, so create one before the
   first write, not after.
8. **Use the typed RPCs for authoring.** `logic body` / `logic new` update a POU through
   `UpdateSTProgram` & friends and round-trip perfectly. `ImportObjectByText` does **not**: it
   replaces the entire program set, stores the `Body`/`EndBody` wrapper as part of the body (which
   then fails to compile) and strips comments. See module 7.
9. **Treat device-tree edits as risky.** `AddInputOutputModule` fails with `10004` for every type
   name that can be discovered, and **each failure still adds an orphan rack + power supply**.
   Deleting one of those orphans once took an unrelated `PLC_1` with it. Snapshot first, never
   batch device mutations, and re-read `GetDeviceItems` after each one. See module 10 §10.8.
   The whole module-addition family is unusable from the API (`AddInputOutputModule` `10004`,
   `AddNetworkSlaveModule` `10005`, `AddServoSystem` `10006`), while the axis / I/O-channel /
   user-library RPCs are implemented but need real hardware or a real library archive — they answer
   with input-validation errors instead. See module 10 §10.8.1.
10. **Never leave iFA holding a modified project.** Closing or switching away from one makes iFA
    show "项目已修改 - 是否保存对当前项目所做的更改?", and that dialog cannot be answered from
    outside: iFA runs elevated, so Windows drops synthetic keystrokes and mouse clicks, UI
    Automation exposes no children, and the only message that gets through (`SC_CLOSE`) means
    cancel. Worse, `Project.Save` does **not** clear iFA's modified flag, so saving is not enough.
    Therefore:

    * every mutating command auto-saves (skip with `-NoSave`, which leaves the project dirty);
    * **end every task that changed the project with `project finish`** — it saves, closes and
      verifies, leaving iFA with nothing open, which is what stops the prompt from ever appearing
      when the user switches projects afterwards;
    * `-CloseWhenDone` on a single command does the same, and `$env:IFA_CLOSE_WHEN_DONE = '1'` makes
      it the default for the whole session;
    * `project open` / `project new` close the current project explicitly first, and `project close`
      saves by default — pass `-Discard` only with a human present.

    See module 9 §"The save-prompt deadlock" for the measurements behind this.

11. **NEVER save a project whose model is empty.** This is the most destructive mistake available
    here. `Project.Open` does not initialise the business modules, so a programmatically opened
    project reports `devices=0 plcs=0 hmis=0 logicDevices=0` while its data sits untouched on disk.
    Saving in that state writes the empty model back and **deletes the existing devices and
    screens** — on 2026-09-15 this wiped the HMI device of `主显示屏demo` (1.9 MB of screen data),
    which had to be recovered from a snapshot.

    The CLI now enforces this: `save` / `finish` refuse when the model is empty, and closing or
    switching away from such a project uses `isSave=false` (never touching the disk) with a warning.
    `-Force` overrides the refusal and should only be used when the project really is empty.
    Before any write to an existing project, run `doctor` and confirm `models` is loaded; if it is
    not, ask the user to open the project in the iFA UI instead of pushing ahead.

## Module map

The OpenAPI surface, module by module. Each row points at the reference that has the payloads,
per-RPC verdicts and traps - read that before driving the module, and use `describe <method>` for
exact field names.

| Module | RPCs | Reference | Headline limits |
| --- | --- | --- | --- |
| Project and solution · `Project.v1.IProjectService` | 20 | [01](references/01-project-solution.md) | six `Load…`/`GetRootDevices`-style RPCs answer gRPC 12 (unimplemented); `Open` wants the `.fasln`, never the folder |
| Device and hardware · `DeviceSystem.v1.IDeviceSystemService` | 64 | [02](references/02-device-hardware.md) | `AddInputOutputModule` / `AddNetworkSlaveModule` / `AddServoSystem` are unusable and each failure leaves an orphan rack; `CreateLinker` once killed `iFA.exe`; `ConnectHMIToPLC` is the safe linker route; scanning / download / flash touch real hardware and open dialogs |
| PLC logic · `OpenApiLogic.v1.ILogicDeviceService` | 73 | [03](references/03-plc-logic.md) | ST is the only language; the typed writers round-trip, `ImportObjectByText` replaces the whole program set and strips comments |
| HMI / view · `OpenApiView.v1.*` | 66 | [04](references/04-hmi-view.md) | `CreateViewDevice` is unimplemented (create the device through `DeviceSystem…/CreateDevice` with the model md5); `CreateVarTable`, `CreateGraphSymbol`, `BindVariableToPixel` fail; `CreateVariable` needs `highRange`/`lowRange`/`linear`; the page-file channel (`page-export` / `page-new` / `page-import` / `node-import`) is the proven route for screen content |
| General and unregistered · `General.v1.*` | 3 | [05](references/05-general-and-app.md) | `DataExport` works; `Application.v1`, `ISentryResponseService` and `Test.v1` are **not registered** - never plan around them |
| Transport and tooling | - | [06](references/06-transport-and-tooling.md) | h2c details, retry/self-heal behaviour, re-extracting the schema after an iFA upgrade, reading a raw `grpc-status` |
| End-to-end automation | - | [09](references/09-automation-workflow.md) | the verified requirement-to-deliverable loop, the `blueprint` plan schema, and every trap found the hard way |
| Known limitations | - | [10](references/10-known-limitations.md) | unimplemented RPCs, the module-initialisation constraint, HMI start page, dialogs, Save-As |
| HMI page file format | - | [11](references/11-hmi-page-format.md) | the columnar encoding, the 104-property table, element codes, button events, lamp animation |
| Performance | - | [18](references/18-performance.md) | where the ~0.6 s per invocation goes, and why `batch` is the answer for sequences |
| Error codes | - | [19](references/19-error-codes.md), `explain` | business codes with actionable hints (guarded by a self-test), 2523 runtime fault codes |
| Command reference | - | [20](references/20-command-reference.md) | every subcommand, grouped by family |
| Dangerous interfaces | - | [21](references/21-dangerous-interfaces.md) | device deletion, module/link/port families, scan/download/licence: safe / guarded / needs a human / unusable |
## Reference index

| File | Contents |
| --- | --- |
| [00-quick-start.md](references/00-quick-start.md) | 中文快速上手：安装、doctor、一键蓝图、交付物、常见问题 |
| [00-quick-start.en.md](references/00-quick-start.en.md) | The same quick start in English |
| [01-project-solution.md](references/01-project-solution.md) | Solution lifecycle, summary payloads, tree nodes |
| [02-device-hardware.md](references/02-device-hardware.md) | Device tree, racks, links, scan, compile, download, license |
| [03-plc-logic.md](references/03-plc-logic.md) | PLC discovery, POUs, DUTs, ST units, tasks, XML and ST import/export |
| [04-hmi-view.md](references/04-hmi-view.md) | HMI devices, variables, alarms, screens, scripts, HMI download |
| [05-general-and-app.md](references/05-general-and-app.md) | `DataExport`, unregistered services, capability boundaries |
| [06-transport-and-tooling.md](references/06-transport-and-tooling.md) | h2c details, tooling, re-extraction, troubleshooting |
| `07-method-index.md` / `08-message-catalog.md` / `ifa_grpc_methods.csv` | *(Not bundled in open-source builds; ignored by git)* Run `scripts/dump-descriptors.ps1` locally against your installed iFA `Bin\Api` to generate them |
| [09-automation-workflow.md](references/09-automation-workflow.md) | The verified end-to-end automation loop and every trap in it |
| [10-known-limitations.md](references/10-known-limitations.md) | Unimplemented RPCs and hard capability limits |
| [11-hmi-page-format.md](references/11-hmi-page-format.md) | Decoded HMI page/event JSON format, element codes, lamp and button patterns |
| [13-hmi-control-catalogue.md](references/13-hmi-control-catalogue.md) | Empirically mapped `EleType` codes for all 51 selectable toolbox controls (no vendor manual prose bundled) |
| [17-documented-vs-api-coverage.md](references/17-documented-vs-api-coverage.md) | Chapter-by-chapter matrix: manual vs API, verified / untested / broken / IDE-only |
| [18-performance.md](references/18-performance.md) | Where the ~0.6 s per invocation goes, what `batch` saves, and the two optimisations that were measured and rejected |
| [19-error-codes.md](references/19-error-codes.md) | Business-code dictionary, 2523 runtime fault codes, and the `explain` command |
| [20-command-reference.md](references/20-command-reference.md) | Every CLI subcommand, grouped by family |
| [21-dangerous-interfaces.md](references/21-dangerous-interfaces.md) | The dangerous/interactive RPCs with a verdict each: safe / guarded / half (needs a human) / no - and what stands in the way |
| `references/help/element-types.tsv` | Source table of the 51 empirically mapped `EleType` codes |

Vendor PDF manuals, verbatim manual extracts, extracted fault-code tables and generated `.proto`
catalogs are **not** bundled in the open-source build (see `THIRD_PARTY_NOTICES.md`). Use
`ifa-grpc.ps1 describe <message>` for live schema inspection, or run `scripts/dump-descriptors.ps1`
locally to generate `07-method-index.md` / `08-message-catalog.md` / `ifa_grpc_methods.csv`.
If you supply your own local manual cache under `references/help/<pdf>.tsv(.gz)`, `docs search`,
`docs page` and `docs outline` work offline.

## Learning from the manuals

The plugin no longer depends on a screen exported out of a real project to author pages:

* `assets/blank-page/` is a built-in, element-free screen (16 layers, 104-property table) - use it
  with `hmi page-new -Hmi X -Name 画面1 -Blank`, or point `-File` at any page folder;
* `references/13-hmi-control-catalogue.md` holds the **harvested `EleType` table for all 51
  placeable controls** (with the naming differences between the manual and the file: 圆形 → `圆`,
  文本 → `文本域`, 表格 → `表格视图`, 用户登录 → `登录控件`), so an element can be authored without
  copying a page;
* `docs search <关键字>` / `docs page <n>` / `docs outline [-Match x]` work offline **only if** you
  place your own extracted manual cache under `references/help/<pdf>.tsv(.gz)` (vendor manuals are
  not bundled in the open-source build).

### Generating screens without a sample project

`hmi page-build -Spec <spec.json> -Out <folder>` turns a small declarative spec (elements with type
code, position, size, text, brush, colour animation, click event) into a complete page folder, and
`hmi page-new -Name <page> -Spec <spec.json>` creates that page in the open HMI and fills it in one
call. The element bodies are cloned from `assets/element-templates/templates.json`, so all ~40
properties per control come from the IDE itself. Module 11 §11.14 has the spec and the two details
that silently break events (`GraphicsEventIDList` must be an *array*).

### Requirement recipes

`hmi templates` lists the packaged recipes (`assets/templates/*.json`) - **14 of them**:
`button-lamp`, `indicator-panel`, `numeric-setpoint`, `alarm-view` (the original four) plus
`trend-chart`, `gauge-panel`, `bar-panel`, `ring-gauge`, `param-grid`, `recipe-panel`,
`login-panel`, `alarm-history`, `textlist-panel` and `clock-panel`. Each is a parameterised page
(+ its variables):

```powershell
pwsh -File scripts/ifa.ps1 hmi template-apply -Hmi HMI_1 -Template indicator-panel `
  -Set 'list=bRun,bFault,bReady;page=状态面板'
pwsh -File scripts/ifa.ps1 hmi template-build -Template button-lamp -Out .\build\button-lamp
```

`-Set` takes `key=value` pairs separated by `;` - repeating `-Set` is rejected and a comma is not
split when the CLI is started with `pwsh -File`. `template-build` only writes the folder (no iFA,
useful as a smoke test); `template-apply` creates the variables and the page in one call.

`hmi recipe-validate [-Template <id>] [-Out <dir>]` expands and builds every recipe without touching
iFA and fails (exit 5) if one produces an unexpanded `{{placeholder}}` or an unknown element type -
that is the guard that keeps the library honest when a new recipe is added.

### One command for the whole job

`blueprint` runs the loop in
[references/09-automation-workflow.md](references/09-automation-workflow.md) §9 from a single JSON
plan: `solution` (new / open / current), `devices`, `logic` (globals, units, tasks), `hmi`
(networkDefault + packaged recipes), `compile` and `deliver` (export + accept). Every step is
idempotent and reports what it did, so re-running a plan against the same project continues where it
left off. A pre-existing project is snapshotted before the first write unless `-NoSnapshot`, and
`-RollbackOnFailure` restores it when a step fails; `-Plc` / `-Hmi` override the plan's device names
so one plan can replay into a differently named project.

```powershell
pwsh -File scripts/ifa.ps1 blueprint -File assets/blueprints/button-lamp.json -Out .\deliverables
pwsh -File scripts/ifa.ps1 blueprint -File plan.json -DryRun          # validate only
pwsh -File scripts/ifa.ps1 blueprint -File plan.json -Project scratch -Hmi HMI_1
```

All three shipped plans (点灯工程 / 报警工程 / 参数设定工程) were run from scratch on 2026-09-16:
14 steps, 0 failures each, PLC build 0 errors, acceptance 6/6 checks. What one of them still leaves
to a human is the start page click (module 10 §10.9.5) - that is what `compile.allowHmiIssues` is
for.

**A batch of them at once** - the same plan over N projects, with `{{placeholders}}` fed per project:

```powershell
pwsh -File scripts/ifa.ps1 blueprint -File plan.json -Batch batch.json -Out .\batch
```

```json
{ "projects": [ { "name": "点灯工程A", "set": { "page": "主画面_A" } },
                { "name": "点灯工程B", "set": { "page": "主画面_B" } } ] }
```

Each entry is opened if it exists and created if it does not; per-project deliverables land in
`<Out>\<project>` and the summary in `<Out>\batch-report.md` (+ `.json`) - which projects passed,
which step failed for the ones that did not, and where their artefacts are. A failing project does
not stop the batch (that is the point: you want to know which of the N worked); `-StopOnError` gives up
at the first one. Measured 2026-09-17: two projects from scratch, 15 steps each, 0 failures, PLC build
0 errors, acceptance 6/6. That run also found the batch-specific trap every automation hits once:
**the first device of the first project on a cold IDE answers `10003 设备创建失败`** - `New-IfaPlc`
now retries four times with a growing pause (1.5 s / 3 s / 6 s) instead of three quick ones.

**Screen events are the one thing a recipe cannot finish**: elements, bindings, colour animations and
alarm views generate perfectly, but iFA's verifier empties the `functions` array of any event that
comes from a generated file (module 11 §11.14). Every recipe that defines a click action says so in
its notes - plan one IDE click per button, or clone a page the IDE itself wrote.

## Recipes

Verified against a running iFA Evolution (project `主显示屏demo`).

Find out what is open and what it contains:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call Project.v1.IProjectService/GetSolutionSummary
# -> { "code": 0, "data": { "HeadField": { "Name": "主显示屏demo", "SlnPath": "...fasln" }, ... } }
```

Compile a PLC before downloading it:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/Compile --json '{"deviceId":"<id>"}' --TimeoutSec 600
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/GetCompileInfo --json '{}'
```

Author a function block in structured text:

```powershell
# 1. find the PLC            -> OpenApiLogic.v1.ILogicDeviceService/GetAllLogicDevices
# 2. create the unit         -> /CreateSTFunctionBlock {"deviceId","parentNodeId","stFunctionBlock":{...}}
# 3. write the body          -> /UpdateSTFunctionBlock
# 4. attach it to a task     -> /AddPRGCallToEtherCATTask
```

Export or import an ST source file instead of editing nodes field by field:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFile --json '{"deviceId":"<id>","nodeId":"<guid>"}'
pwsh -File scripts/ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/ImportSTSourceFile --json '<see references/03-plc-logic.md>'
```

Wire an HMI to a PLC and download it:

```powershell
pwsh -File scripts/ifa-grpc.ps1 describe OpenApiView.v1.HMILinkPLCAndCompileDownloadRequest
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/HMILinkPLCAndCompileDownload `
  --json '{"hmiName":"HMI_1","plcName":"PLC_1","plcIPAddress":"192.168.1.88","hmiIPAddress":"192.168.1.89"}' --TimeoutSec 900
```

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `Could not reach the iFA gRPC endpoint` | iFA Evolution is not running, or it is running with the OpenAPI module disabled. Check `health` after starting the IDE. |
| `Open ... failed: code=10014 获取资源失败`, and the IDE pops `项目未找到或不存在` | iFA is holding an **empty project (空项目)** left behind by an earlier failed open, and then refuses every new one — `HasActiveProject` and `GetSolutionSummary` answer 10014 too. Close the project in the IDE (or restart iFA) and retry; the CLI prints this hint itself. |
| The same wedge, but nobody is at the keyboard | Run `pwsh -File <plugin>\scripts\restart-ifa.ps1`: it saves and closes whatever is open, restarts the IDE and waits for the endpoint. Register its scheduled task once (`-RegisterTask`, one UAC prompt) and every later restart is silent - `Bin\iFA.exe` needs administrator, so a direct `Start-Process` would prompt every time. |
| The IDE pops `路径包含非法特殊字符` | `Project.Open` wants the **`.fasln` file**; a bare folder path reaches iFA unchanged. `project open` now resolves a folder to the single `.fasln` inside it, so pass either. |
| `Unknown service` | You used a C# interface name. The wire name is the proto package name, e.g. `FAGrpc.v1.IProjectService` is exposed as `Project.v1.IProjectService`. |
| `gRPC call failed: status 12` | Unimplemented. The service exists in the assemblies but is not registered — see module 5. |
| `code` non-zero with gRPC status 0 | Business failure. Read `message`; usually a required id is missing or no project/PLC is open. |
| `Cannot find an overload` or assembly load errors | The script was run with Windows PowerShell 5.1. Use `pwsh`. |
| Field name rejected by the JSON parser | The parser is strict about names. Run `describe <message>` and use the exact `camelCase` JSON name, or its proto name. |
| Exports land in the wrong place / `hmi page-import` says `30009 导入文件不可用` for a folder you just exported | iFA resolves a *relative* path against its own working directory. The CLI absolutises `-Out` / `-File` / `-Spec` / `-JsonFile` (and `project new`'s folder) against the directory it was started in, so this only shows up if you call the raw RPCs yourself - pass absolute paths there. |
