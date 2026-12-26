# Module 9 — End-to-end automation workflow

This is the loop that turns a requirement into a compiled, exported, acceptance-passed project. It
was verified end to end on a real iFA Evolution V1R5C2B5.R.2 installation; every trap listed here
was hit and diagnosed, not guessed.

```
doctor ─► devices inventory ─► snapshot create ─► project new / device add
   │                                                    │
   └─────────────────────────┐                          ▼
                             │              gv-set ─► logic new / logic body
                             │                          │
                             │                          ▼
                             │              logic task-set ─► compile
                             │                          │   ▲
                             │              GetCompileInfo┘   │ fix and retry
                             │                          ▼
                             └──────────────────► project save ─► export ─► accept
```

`blueprint -File plan.json` is this entire diagram in one call — see [§9](#9-one-command-blueprint).

## 0. Always run `doctor` first

```powershell
pwsh -File scripts/ifa.ps1 doctor
```

It reports:

```
[ok]   endpoint      http://127.0.0.1:9000  (live services: 8)
       api dir       D:\iFA Evolution\Bin\Api
[ok]   solution      _ifa_selftest
       path          D:\iFA Evolution Data\Solutions\_ifa_selftest\_ifa_selftest.fasln
[ok]   models        devices=3 plcs=1 hmis=0 logicDevices=1
[ok]   build log     errors=0 warnings=0
[ok]   profiles      19 verified device model(s)
       state dir     %LOCALAPPDATA%\ifa-openapi        (or %TEMP%\ifa-openapi in a sandboxed session)
```

### Or skip the whole loop: `blueprint`

Sections 1–7 describe the loop step by step, which is what you want when something goes wrong or
when you need to see every payload. When it does not, one JSON plan drives all of it:

```powershell
pwsh -File scripts/ifa.ps1 blueprint -File assets/blueprints/button-lamp.json -Out .\deliverables
```

Three ready-to-run plans ship in `assets/blueprints/` (点灯工程 / 报警工程 / 参数设定工程); all three
were run from scratch on 2026-09-16 and each finished with 14 steps and 0 failures. Schema and guard
rails: [§9](#9-one-command-blueprint).

**Why this matters.** `Project.Open` registers the solution but does **not** initialise the
device / logic / view business modules. A project opened programmatically reports
`devices=0 plcs=0 hmis=0 logicDevices=0` and every device or program query returns an empty list
with `code 0 / 成功` — a silent failure that looks like success. Verified on two different
projects. The modules come up when:

* the project is opened through the iFA UI, or
* the project was created in the same session (`project new`).

If `models` is empty, stop and ask the user to open the project in iFA. Do not keep probing.

**And never save in that state.** The empty model is not a cosmetic detail: writing it back deletes
the devices and screens that are on disk. On 2026-09-15 that is exactly how the HMI device of
`主显示屏demo` was wiped (1.9 MB of screen data), and it was only recoverable because a snapshot had
been taken beforehand. The CLI now refuses to save an empty-model project and closes it without
saving instead — see module 10 §10.2.1.

## 1. Build a verified device model registry

There is **no RPC that lists the device catalogue**, and the on-disk catalogue
(`<install>\Repository\Devices\<ver>\*.dvc`, 1325 encrypted blobs) cannot be read. The workaround is
a read-only oracle plus candidate harvesting:

```powershell
pwsh -File scripts/ifa.ps1 devices validate -Model EVO810-A30 -DeviceType 1
# VALID   model=EVO810-A30 deviceType=1 md5=468fdbeeafe5e9f83d039ba03a084d17

pwsh -File scripts/ifa.ps1 devices discover
# harvests model-shaped tokens out of the installed binaries and verifies each one
# checked: 51   verified: 15
```

`GetMd5CodeByDeviceName(deviceModel, deviceType)` returns the md5 that `CreateDevice` needs, and
returns `code 10038 获取Md5码失败` for anything the installation does not know. Verified models are
remembered in `device-profiles.json`, and any device already present in a project is harvested into
the registry by `devices inventory`. After one discovery pass, device selection is fully automatic.

## 2. Snapshot before you touch anything

```powershell
pwsh -File scripts/ifa.ps1 snapshot create -Note "before PLC work"
pwsh -File scripts/ifa.ps1 snapshot list
pwsh -File scripts/ifa.ps1 snapshot restore -Id _ifa_selftest-20260915-180723 -Force
```

Snapshots copy the whole solution directory to the state dir. `restore` closes the project, mirrors
the snapshot back and reopens it. There is no transaction and no undo through the API, so this is
the safety net.

> In a sandboxed session the state dir falls back to `%TEMP%\ifa-openapi` because `%LOCALAPPDATA%`
> is not writable. Set `$env:IFA_OPENAPI_STATE` to force a location. Note that restoring into the
> solution directory needs write access to wherever the solutions live.

## 3. Create or open the project

```powershell
# fully unattended, works from a cold start:
pwsh -File scripts/ifa.ps1 project new -Name MyProject -Argument "D:\iFA Evolution Data\Solutions" -Note "generated"

# existing project: the user must have it open in the IDE (see step 0)
pwsh -File scripts/ifa.ps1 project open "D:\...\MyProject.fasln"
pwsh -File scripts/ifa.ps1 project save
pwsh -File scripts/ifa.ps1 project close -Force      # -Force == save on close
```

A new project starts empty. Adding the PLC is what creates the rack, the power supply, the `Main`
PRG, the `MainTask`, the default variable table, the ports and the program tree:

```powershell
pwsh -File scripts/ifa.ps1 devices add -Model EVO810-A30 -Name PLC_1 -DeviceType 1
```

## 4. Author the logic through the typed RPCs

`CreateSTProgram` / `UpdateSTProgram` (and the FB / FUN / action / method equivalents) are the
reliable path: declarations, body and Chinese comments all round-trip exactly.

```powershell
# global variables
pwsh -File scripts/ifa.ps1 logic gv-set -Plc PLC_1 -Node <gvNodeId> -Spec .\globals.json

# a new POU with declarations and body in one call
pwsh -File scripts/ifa.ps1 logic new -Plc PLC_1 -Name PRG_Blink -Argument PRG -File .\blink.st -Spec .\vars.json

# replace body and/or declarations of an existing POU
pwsh -File scripts/ifa.ps1 logic body -Plc PLC_1 -Node <nodeId> -File .\blink.st -Spec .\vars.json

# read it back (this is the round-trip proof)
pwsh -File scripts/ifa.ps1 logic read -Plc PLC_1 -Node <nodeId>
```

`vars.json` is an array of `{ name, type, documentation, initial, symbol, group }` where `group` is
one of `localVars`, `inputVars`, `outputVars`, `inOutVars`, `tempVars`.

### Traps in this step

* **`logic new` needs the program-manager node as parent**, not one of its children. The CLI
  resolves it by node type (`Logic_ProgramManager`), so localisation cannot break it. Calling the
  RPC with a child node returns `code 20012 父节点必须是编程节点或者文件夹！`.
* **`ImportObjectByText` is a replace-and-mangle operation.** Verified: it replaces the *entire*
  program set (an existing `Main` disappears), stores the text from `Body` onward **including the
  `Body` / `EndBody` / `END_PROGRAM` markers** as the POU body — which then fails to compile with
  `没有定义标识符'Body'` — and collapses comment blocks to `(**)`. Use it only if you deliberately
  want to replace everything, and prefer the typed RPCs.
* `ExportSTSourceFile` output *is* the documented import dialect, but that does not make
  `ImportSTSourceFile` lossless either. Verify by reading back.

## 5. Bind POUs to a task

There is no `UpdateTask` RPC, so the deterministic recipe is delete-and-recreate:

```powershell
pwsh -File scripts/ifa.ps1 logic task-set -Plc PLC_1 -Argument MainTask -Name "Main,PRG_Second"
```

### Traps in this step

* **`AddPRGCallToEtherCATTask` only works for EtherCAT tasks.** On a project whose default task is
  a plain cyclic task it fails with `code 20032 查找EtherCATTask失败！`.
* **`ImportObjectByText`'s `AddTaskPouList` mangles multiple names.** Passing two names produced one
  task POU literally named `"Main","PRG_Second"`, which the compiler then rejects with
  `名称"Main","PRG_Second"不符合IEC 61131-3标准`.
* **The `watchdog` block is mandatory.** Omitting it makes `CreateTask` throw a server-side
  `NullReferenceException`.
* **The watchdog must be at least twice the task period, and iFA snaps the period.** Requesting a
  10 ms period produced a stored period of 20 ms, so a 20 ms watchdog was rejected with
  `看门狗应不小于2倍任务周期`. `Set-IfaTask` therefore uses `max(100, interval * 10)`.
* A task with **no** POUs compiles "successfully" with `0 错误, 0 警告` while compiling nothing.
  Always check the task really has its POUs (`logic tree` prints the task and its POU list) before
  treating a clean build as evidence.

## 6. Compile and self-repair

```powershell
pwsh -File scripts/ifa.ps1 compile -Plc PLC_1 -TimeoutSec 600
```

Exit code `0` = zero errors, `4` = errors found. Real output from a deliberate mistake:

```
PLC      : PLC_1
elapsed  : 1s
errors   : 1
warnings : 0
summary  : 构建完成--1错误,0警告：不能下载！
result   : FAILED

ERRORS
  [ERROR] @第8行，第1列 没有定义标识符'nope_var'
```

The engine of the repair loop:

* `GetCompileInfo` returns `{id, parentID, name, type, info, dateTime}` per line. `type` is
  `INFO` / `WARNING` / `ERROR`; `name` carries the location (`第6行，第1列`); `info` carries the
  message. That is enough to locate and fix the offending statement.
* `GetCompileInfoFilter` advertises the UI presets `All / Error / Warning / Infor / ErrorWarning /
  ErrorInfor / WarningInfor` — but `GetCompileInfoRequest` is empty, so **filtering is client-side**.
* **Never infer severity from the text.** The success summary is
  `构建完成——0 错误，0 警告。`; a naive `match '错误'` classifies it as an error. The `type` field is
  authoritative.
* **Poll the log.** It is written shortly *after* `Compile` returns; reading it immediately can
  return an empty list. `Invoke-IfaCompile` polls until the summary line appears.
* `Compile` fails fast (about 1 s) on a type error and returns
  `code 10045 编译失败或取消，请检查当前工程。` — the detail is in the log, not in the response.

## 7. Deliver and gate

```powershell
pwsh -File scripts/ifa.ps1 project save
pwsh -File scripts/ifa.ps1 export -Out .\deliverables
pwsh -File scripts/ifa.ps1 accept -Out .\deliverables
```

`export` writes a timestamped folder with one `.st` per POU, the global variable tables as JSON, the
task list, the PLCopen XML, the compile report, `manifest.json` and a human-readable
`deliverables.md`.

It also writes the tables as spreadsheets - `tables.xlsx` (one sheet per table: 设备 / PLC任务 /
PLC全局变量 / PLC对象 / HMI变量 / HMI报警 / HMI记录 / HMI文本列表) and `tables\*.csv`, one file per
table. Narrow or drop them with `-Format xlsx` / `-Format csv` / `-Format none`. The workbook is
written by the plugin itself (`New-IfaXlsx`, minimal OOXML, no Excel and no Python needed) and read
back before the command reports success; the CSVs are UTF-8 with BOM so Excel opens them correctly.
`tables -Out <file.xlsx|folder>` produces the same thing on its own.

`accept` gates the hand-off and returns exit code `0` / `6`:

```
acceptance: PASSED
  endpoint               ok     live services: 8
  solution-open          ok     _ifa_selftest
  has-plc                ok     1 PLC(s)
  compile-zero-errors    ok     errors=0 (fresh build)
  pou-readable           ok     2 POU(s) round-trip readable
  deliverables           ok     .\deliverables\20260915-181252
```

`accept` runs a **fresh** compile by default; `-SkipCompile` reuses the existing log.

## 8. HMI data plane

Same shape, one spec file, with an offline schema check before anything is sent:

```powershell
pwsh -File scripts/ifa.ps1 hmi apply -Spec .\hmi-spec.json -DryRun   # validates only
pwsh -File scripts/ifa.ps1 hmi apply -Spec .\hmi-spec.json -Hmi HMI_1
```

`-DryRun` maps every generated request onto the real protobuf message and reports per item without
touching iFA — it caught a generator bug (absent optional sections serialised to `[null]`) before
any live call.

Spec sections: `linkers`, `varTables` (with `variables`), `alarmGroups`, `alarmLevels`,
`discreteAlarms`, `analogAlarms`, `records`, `textLists` (with `textListItem`), `cycles`, `plans`,
`scriptGroups`, `screens`. The field-level schemas for variables, alarms, linkers, records, formulas,
text lists, scripts and schedule tasks are also described by iFA itself in
`<install>\Bin\config\ExImport\*.json` — those files give the exact key names, Chinese headers,
defaults and type conversions.

**HMI device:** `CreateViewDevice`/`CreateTypesGroup` are not implemented, but the device *is*
creatable — `devices add -Model IT9156E -DeviceType 1` goes through
`DeviceSystem.../CreateDevice` with the model's md5 and iFA then builds the whole View tree
(`画面` / `变量` / `连接` / `报警` + `默认变量表`). Verified 2026-09-16.

**Limits that remain** (module 10): `CreateVarTable`, `CreateGraphSymbol` and
`BindVariableToPixel` are unusable, `CreateLinker` once terminated `iFA.exe`, the start page has to
be set once in the IDE, and a generated event's `functions` array is emptied by the verifier. The
workaround for screen content is the page-file channel (`hmi page-build` / `page-new` /
`page-import`), which is verified end to end.

## 9. One command: `blueprint`

```powershell
pwsh -File scripts/ifa.ps1 blueprint -File plan.json [-Project <name>] [-Out <dir>]
                                            [-DryRun] [-KeepOpen] [-ContinueOnError]
                                            [-NoSnapshot] [-RollbackOnFailure]
```

A plan is the whole job. Every section is optional, every step is idempotent, and each step is
printed with what it did - so a re-run against the same project continues where it left off instead
of failing on `已存在`:

```json
{
  "title": "点灯工程（PLC 闪烁 + HMI 按钮控制）",
  "solution": { "mode": "new", "name": "点灯工程", "folder": "D:\\iFA Evolution Data\\Solutions" },
  "devices":  [ { "model": "EVO523", "name": "PLC_1", "deviceType": 0 },
                { "model": "IT9156E", "name": "HMI_1", "deviceType": 1 } ],
  "logic": {
    "globals": [ { "name": "bEnable", "type": "BOOL", "initial": "TRUE", "documentation": "点灯使能" },
                 { "name": "bLamp",   "type": "BOOL", "documentation": "灯输出" } ],
    "units":   [ { "kind": "PRG", "name": "Main",
                   "variables": [ { "name": "fbT", "type": "TON" } ],
                   "body": "fbT(IN := bEnable, PT := T#500ms);\n..." } ],
    "tasks":   [ { "name": "MainTask", "pous": [ "Main" ] } ]
  },
  "hmi":     { "device": "HMI_1", "networkDefault": true,
               "recipes": [ { "template": "button-lamp",
                              "set": { "page": "主画面", "variable": "bLamp" } } ] },
  "compile": { "plc": true, "hmi": true, "allowHmiIssues": true },
  "deliver": { "out": "deliverables", "export": true, "accept": true }
}
```

| Field | Meaning |
| --- | --- |
| `solution.mode` | `new` (create), `open` (open `path`), `current` (use whatever is open) |
| `devices[]` | `model` + `name` (+ `deviceType`, default 0 = PLC); an existing name is skipped |
| `logic.globals[]` | appended to the PLC's 默认变量表 by read-modify-write (never silently dropped) |
| `logic.units[]` | `kind` `PRG`/`FB`/`FUN`, `body` (ST), `variables[]`; an existing unit is rewritten to match the plan |
| `logic.tasks[]` | `MainTask` is extended with `pous[]`, existing POUs are kept |
| `hmi.recipes[]` | a packaged recipe (`hmi templates`) plus its `-Set` overrides |
| `compile` | `plc` / `hmi` build, and `allowHmiIssues` for the known start-page issue |
| `deliver` | `out` folder, `export` (deliverables) and `accept` (the acceptance gate) |

Exit codes: `0` clean, `7` a step failed (the failed steps are listed at the bottom, and
`blueprint-report.json` lands next to the deliverables). `-DryRun` validates the plan and touches
nothing. `-Project <name>` replays a plan into an existing project - handy for scratch projects and
for comparing a plan against a project that is already half built - and `-Plc` / `-Hmi` override
the plan's device names, which is what makes a plan portable to a project that named its devices
differently.

### A batch of projects

```powershell
pwsh -File scripts/ifa.ps1 blueprint -File plan.json -Batch batch.json -Out .\batch
```

```json
{ "projects": [ { "name": "点灯工程A", "set": { "page": "主画面_A", "label": "按下_A" } },
                { "name": "点灯工程B", "set": { "page": "主画面_B" } } ] }
```

`{{placeholder}}` is substituted in the plan **text** per project before it is parsed (an
unsubstituted placeholder is an error, not something iFA gets to choke on), and the runner also
provides `{{name}}` and `{{index}}`. Each project is opened if it exists and created if it does not,
its artefacts go to `<Out>\<project>`, and the summary to `<Out>\batch-report.md` +
`batch-report.json`. A failing project does not stop the batch - that is the point of running N of
them - so read the report to see which step failed for which project. Measured 2026-09-17: two
projects from scratch, 15 steps each, 0 failures, PLC build 0 errors, acceptance 6/6.

**Where a new project goes** is resolved, not assumed: the plan's `solution.folder` if its drive/UNC
root exists on this machine, else `$env:IFA_SOLUTIONS_ROOT`, else the folder of the project that is
open (or was last opened), else iFA's usual `D:\iFA Evolution Data\Solutions`. That is what makes the
shipped examples portable - they name the usual D: folder, and a colleague whose iFA or solutions
live elsewhere gets a warning line and the fallback instead of a path error.

### Guard rails

* **A pre-existing project is snapshotted before the first write** (`-NoSnapshot` skips it). On
  failure the run prints the `snapshot restore` command, or performs the rollback itself with
  `-RollbackOnFailure`. A project the run *created* is not snapshotted: there is nothing to protect
  and the close+reopen a snapshot needs is what wedges iFA (`10014`).
* **An unloaded model stops the run.** If the plan wants PLC or HMI work but no PLC / HMI is
  visible, the `models` step fails instead of letting every later step skip itself and reporting a
  hollow success.
* **The plan describes the product, not the delta.** An existing POU is rewritten from the plan's
  `body` + `variables`, and an existing task keeps its POUs and gains the plan's.

### Traps found by running the three examples (2026-09-16)

* **A fresh GVL ships with an empty placeholder row.** iFA's 默认变量表 in a brand-new project
  contains one variable with no name and no type. A read-modify-write that carried it back into the
  table made iFA render `: ;` in the declaration area and the next compile failed with
  `变量声明区 发现非预期的记号':'` — while the identical content compiled clean in a project whose
  table had already been rewritten. `Get-IfaGlobalVarsTable` now filters the placeholder, and both
  read-modify-write call sites skip empty entries; after the fix the same plan compiled with 0
  errors from scratch.
* **Relative paths belong to the caller, not to iFA.** iFA resolves a relative path against *its*
  working directory: `-Out .\analysis\x.item` produced the file under
  `D:\iFA Evolution\Bin\analysis\x.item`, and a follow-up `hmi page-import` answered
  `30009 导入文件不可用` for the folder it had just exported. The CLI now absolutises
  `-Out` / `-File` / `-Spec` / `-JsonFile` (and the folder for `project new`) against the directory
  it was started in.
* **The start page still costs one IDE click**, so a brand-new HMI finishes with exactly one
  verifier issue; that is what `allowHmiIssues` is for. A full blueprints run looks like:

```
blueprint: assets/blueprints/param-setpoint.json
  [ok  ] plan.validate      2 device(s), 1 unit(s), 1 recipe(s)
  [ok  ] solution           created '参数设定工程'
  [ok  ] devices: PLC_1     created EVO523 (md5 b0ed94ea1929bc09f27e53e70a649010)
  [ok  ] devices: HMI_1     created IT9156E (md5 3e71b3f985641e85f78b2e81b92780b1)
  [ok  ] logic.globals      added 4 variable(s) to '默认变量表'
  [ok  ] logic.unit: Main   wrote body and declarations (1 variable(s))
  [ok  ] logic.task: MainTask  already runs [Main]
  [ok  ] hmi.recipe: param-grid  page '参数设定' created (4 variable(s))
  [ok  ] hmi.networkDefault  network configuration reset for 'HMI_1'
  [ok  ] compile.plc        errors=0 warnings=0
  [ok  ] compile.hmi        verifier reported 1 issue(s) (allowed by the plan)
  [ok  ] deliver.export     wrote .\analysis\p7\param-deliverables\20260916-195159
  [ok  ] deliver.accept     6 check(s), failed:
  [ok  ] finish             project saved and closed

blueprint: 14 step(s), 0 failed
```

## What this loop can and cannot promise

| Promise | Status |
| --- | --- |
| Requirement → new project → devices → ST logic → task binding → zero-error build → exports | verified end to end |
| Repair loop driven by compiler diagnostics with line/column | verified on both a failing and a passing build |
| Existing project, opened by the user, edited and compiled | verified (requires the IDE to have initialised the modules) |
| Snapshot rollback | verified: close → mirror → reopen, byte-identical (5 files / 155,859 bytes) |
| Automatic HMI screen design | possible through the page-file channel (`hmi page-build` / `page-new` / `page-import`, 14 packaged recipes) — see module 11; one IDE click (起始画面) and one per generated button event remain |
| One command for the whole job | `blueprint -File plan.json` — verified from scratch on three shipped plans (14 steps, 0 failed each, PLC build 0 errors, acceptance 6/6) |
| Unattended download to real hardware | possible through `DownloadData`, but it writes to a physical device — always confirm first |

## Verified capability sweep (2026-09-15)

### Hardware-route sweep (same day, second pass)

Everything that looked like it might work without physical hardware was exercised. Result: the
RPCs exist and validate their input, but none of them can be driven to success from the API alone.

| RPC | Payload tried | Result |
| --- | --- | --- |
| `AddInputOutputModule` | `iOTypeName` = `GL10`, `GL20` (+ 5 more earlier) | `10004 创建本地IO失败` — every name |
| `AddNetworkSlaveModule` | `portName='LAN1'`, `slaveTypeName='GL20'` | `10005 创建分布式IO失败` |
| `AddServoSystem` | `servoTypeName` = `MD630N`, `MD630S`, `SV660NDK` on `LAN1` / `EIP3` / empty | `10006 创建伺服驱动器失败` |
| `CreateAndBindAxisToServo` | `axisName='Axis_Test'`, empty axis/servo type | `20036 PLC或者伺服的名字不能为空！` |
| `BindVarToIOChannel` | `iOTypeName='GL20'`, empty channel | `20044 PLC或模块名称或通道名称或变量名称不能为空！` |
| `InstallUserLibrary` | non-existent path | `20055 Failed to install the library, File does not exist` |
| `UninstallUserLibrary` | non-existent library | `20056 ... library does not exist` |
| `GetSelectedDeviceFilter` | `isSelectedDevice` false / true | ✅ works — returns `["显示所有设备","PAC","PC","PLC","HMI"]` and `["显示所有兼容的设备"]` |
| `GetDeviceList`, `GetDeviceLicenseReq`, `GetDeviceFingerprint`, `SetDataItem`, `RemoveDataItem` | no device connected | `success:false` / empty — they need a real device code |

Reading this table:

* the last five are **implemented and validating**, not broken — they simply need a real device or a
  real library archive, so they stay unverified until hardware is attached;
* the three `Add*` module RPCs are the exception: they fail with dedicated creation errors for
  every discoverable model name and port, and the inputs that would make them succeed are not
  discoverable through the API (the md5 oracle validates `GL20` as a type-3 model, yet
  `AddInputOutputModule` still refuses it). Treat them as unusable rather than "needs the right name";
* **no call in this pass changed the device tree** — the orphan racks seen earlier came from the
  first attempt on a freshly created project, not from these repeats.

The module model names used above were harvested from iFA's own language resources
(`Bin\Language\**`), which turned out to be a better source than the executables: it yields
`GL10`, `GL20`, `MD600/MD630*`, `MD800*`, `SV630NDK`, `SV660NDK`, `IS810NK`, `IT9000` and friends.

### The save-prompt deadlock — read this before switching projects

Closing or switching away from a project that has **unsaved changes** makes iFA raise a modal
"注意 / 是否要保存当前项目?" prompt. What was measured on iFA Evolution V1R5C2B5.R.2:

| Observation | Result |
| --- | --- |
| Window class | `HwndWrapper[iFA;;<guid>]` — a **WPF window**, not a Win32 `#32770` dialog |
| UI Automation descendants | **0** — nothing to invoke |
| Child window handles | **0** — `EnumChildWindows` + `BM_CLICK` sees no buttons |
| `WM_CLOSE`, posted `WM_KEYDOWN VK_RETURN` / `VK_ESCAPE` | ignored |
| Synthetic keystrokes **and** synthetic mouse clicks | dropped before they reach the dialog |
| `WM_SYSCOMMAND` / `SC_CLOSE` | **works** — but it is the title-bar X, i.e. 取消, so the operation is cancelled |
| Effect on the IDE | main window disabled, UI thread wedged |
| Effect on the API | the triggering RPC (`CloseProject`) never returns; **other** RPCs still answer |

**Why input is dropped:** iFA runs **elevated**. Opening its process token from a non-elevated
process fails with error 5 (`拒绝访问`), and Windows' UIPI silently discards injected input from a
lower-integrity process. That is why neither keystrokes nor mouse clicks land, even when the dialog
is confirmed foreground and the coordinates are right. A helper running elevated would be able to
click, which is the only way to auto-answer the prompt; from a normal process the best available
action is `SC_CLOSE`, which cancels.

**`isSave=false` is unreliable.** `CloseProject{isSave:'false'}` returns `code 0` even when it did
nothing: on a modified project it raises the prompt, and once the prompt is cancelled the project is
still open while the call reports success. The CLI therefore verifies `HasActiveProject` after every
close and fails loudly instead of reporting a false success.

**`Project.Save` does not clear iFA's modified flag.** Measured: edit → `Project.Save` →
`CloseProject{isSave:'false'}` still raised the prompt, while a freshly opened, never-edited project
did not. So after any OpenAPI edit iFA keeps considering the project modified for the rest of the
session, and a *user-initiated* project switch will still prompt even though the work is on disk.

Because the prompt cannot be answered from outside, the only recovery is restarting `iFA.exe`.
Prevention is the whole fix:

* `project close` now defaults to `isSave=true`; `-Discard` opts into "don't save" and should only
  be used with a human present.
* `project open` and `project new` first close the current project themselves with an explicit save
  policy, so iFA never has to ask during the switch.
* `-NoCloseCurrent` skips that preflight, and is only safe when you know the open project is clean.
* `Project.Open` on its own did **not** raise the prompt in testing (a switch took 0.7 s), so the
  dangerous path is `CloseProject` with `isSave='false'` on a dirty project.

### The adopted policy: finish with the project closed

Saving is not enough, because `Project.Save` does not clear iFA's modified flag — the project stays
"modified" for the rest of the session and the prompt comes back on the next switch, including a
switch the *user* makes in the IDE. The working answer is to leave iFA with **no project open**:

```powershell
pwsh -File scripts/ifa.ps1 project finish      # save, then close, both verified
```

Measured behaviour of the three entry points:

| Command | Effect |
| --- | --- |
| `project finish` | saves, closes, verifies the project is really gone — iFA ends with nothing open |
| `logic ... -CloseWhenDone` | same, appended to a single mutating command |
| `$env:IFA_CLOSE_WHEN_DONE = '1'` | makes that the default for every mutating command in the session |

With nothing open there is nothing to save, so a later project switch cannot prompt. The trade-off
(accepted by the user) is that the project has to be reopened to keep working in the IDE.

`scripts/popup-watch.ps1` detects such a dialog (run it escalated — a sandboxed command runs as a
different account and cannot see any window), but treat it as a smoke detector, not a fire
extinguisher.

A single script, `selftest/verify-capabilities.ps1`, exercises the parts that had been implemented
but never run against a live installation. Result on a throwaway project: **12/14 on the first
pass**, both failures diagnosed, one fixed and one confirmed unsupported.

| Capability | Command | Result |
| --- | --- | --- |
| User library listing | `logic libs` | ✅ `[]` on a project with no libraries |
| Program group | `logic group -Plc PLC_1 -Name Grp_Cli` | ✅ returns the new `Logic_Folder` guid |
| Function (FUN) | `logic fun -Plc PLC_1 -Name FUN_Cli -ReturnType INT -Text '...' -Spec vars.json` | ✅ exports as `FUNCTION FUN_Cli : INT ... END_FUNCTION` |
| Function block (FB) | `logic new -Argument FB` | ✅ exports as `FUNCTION_BLOCK PUBLIC FB_Cli ... END_FUNCTION_BLOCK` |
| Method on a FB | `logic method -Parent <fb> -Name M_Cli -ReturnType BOOL -Spec vars.json` | ✅ |
| Action on a FB | `logic action -Parent <fb> -Name A_Cli -Text '...'` | ✅ |
| DUT (struct) + variables | `logic dut -Name DUT_Cli -Argument STRUCT -Spec dut-vars.json` | ✅ both variables `成功` |
| DUT instance in a program | `logic dut-declare -Name DUT_Cli -Argument Main` | ✅ `logic doc-get` shows `Ax: DUT_Cli;` in Main |
| Node document read | `logic doc-get -Node Main` | ✅ returns the node's source |
| Node document / source write | `logic doc-set -Node Main -File x.st -Format ST` | ✅ — but the text must be *valid content of that format*: plain prose returns `20013 导入对象文本格式不正确！` |
| ST source round trip | `logic read` → `logic import` → `logic read` | ✅ identical after whitespace normalisation (138 B → 139 B) |
| Compile with FUN + FB + method + action + DUT present | `compile` | ✅ 0 errors, 0 warnings |
| Snapshot rollback | `snapshot restore -Id <id> -Force` | ✅ `Reopened: true`, byte-identical |
| Local I/O module | `AddInputOutputModule {plcName, iOTypeName, count}` | ❌ `code 10004 创建本地IO失败` for every type name tried |

### Traps found in this sweep

* **`AddInputOutputModule` is destructive when it fails.** Five different `iOTypeName` values all
  returned `10004 创建本地IO失败`, and **each attempt still created a new 机架 plus an
  `EVO800-PS-S3R5` power supply** in the device tree. The valid local-I/O type names are not
  enumerable through the API, and the `GetMd5CodeByDeviceName` oracle does not predict them either
  (`GL20` validates as a type-3 model yet is still rejected here). Do not call this RPC
  speculatively.
* **`DeleteDevice` can take the wrong device with it.** After those orphan racks had accumulated,
  deleting one orphan rack (`机架2`) also removed `PLC_1` from the device tree, even though only the
  rack's guid was passed. The likely mechanism is a device-tree rebuild over an inconsistent
  structure, but the practical rule stands: **clean up failures before you delete anything, and
  snapshot first.**
* **The first device creation after `project new` fails.** `CreateDevice` regularly answers
  `10003 设备创建失败` on the first call while still creating the rack and power supply; the same
  call a moment later succeeds. `New-IfaPlc` now verifies the device actually appeared and retries
  up to three times.
* **`snapshot restore` is slow and needs the modules re-initialised afterwards.** The reopen takes
  roughly two minutes on this machine, and after it the business modules are unloaded again (see
  10.2) — the user has to touch the project tree before the API can see devices.
* **Logic RPCs want guids, not names.** Passing `-Node Main` to a raw RPC returns
  `20002 无效的参数！`. The CLI now resolves names to guids for `read`, `doc-get` and `doc-set`.
