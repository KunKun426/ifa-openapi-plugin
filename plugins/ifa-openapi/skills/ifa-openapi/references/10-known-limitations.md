# Module 10 — Known limitations

Read this before promising a user anything. Historical probe logs below span two iFA builds
(`V1R5C2B5.R.2` in 2026-09 and `V1R5C3B5.R.2` / V1.5.3.5 in 2026-12); **always trust the current
effective summary table right below** over older chronological notes.

## Current effective status summary (read this first)

| Capability | Status (`V1R5C2B5.R.2`) | Status (`V1R5C3B5.R.2` / V1.5.3.5, probed 2026-12-26) | Recommended approach |
| --- | --- | --- | --- |
| Live gRPC ServerReflection (`127.0.0.1:9000`) | Live (7 services) | Live (7 services, 221 RPCs) | Zero-dependency Node.js MCP (`mcp/server.mjs`) or `ifa.ps1` |
| PLC ST round-trip (`ExportSTSourceFile` / `ImportSTSourceFile`) | Verified | **Verified** (8 ms export, 25 ms import, byte-exact readback) | `logic` CLI or MCP `ifa_st_workspace_export` / `apply` |
| PLCopen XML export (`GetPlcNodeItemsToXml`) & import (`UploadPLCNodeItemsXmlInfo`) | Untested | **Verified ST + LD** (`tc6_0201` export 13 ms; ST & **LD** import, re-export as `LD`, and compile with `0` errors). **FBD & SFC silently skipped** (`code=0`, not created). Empty `deviceId` on `GetOpenXmlExportNodeItems` hung/restarted iFA | Use `ifa_plcopenxml_build` (`stBody` / `ldRungs`) + `UploadPLCNodeItemsXmlInfo` (always pass valid `deviceId`) |
| PLC native typed DUT CRUD & ST Method/Action (`Struct`/`Enum`/`Alias`/`Union`, `Get/UpdateSTMethod`, `Get/UpdateSTAction`) | Not tested | **Verified** (`code=0` create/get/update under `编程` `Logic_ProgramManager` node; `OpenApiLogic.v1.Variable` uses `type`, not `dataType`) | Use `ifa_plc_dut_create` / `ifa_plc_dut_get` / `ifa_plc_create_pou` |
| `SetDeviceIPInProject` / `GetDeviceIPInProject` | Not tested | **Read verified; write caveat**: on `EVO523-0808TN(TP)`, `SetDeviceIPInProject` returns `code=0` with `LAN1` `Logic_Port_EtherNet` identity, yet `GetDeviceIPInProject` still reads `192.168.1.88` even after save+close+reopen | Treat IP writes as unverified / confirm in IDE |
| `DeleteTextLists` / `CreateDiscreteAlarms` | `30013` / accepted & dropped | **Fixed in V1.5.3.5**: `DeleteTextLists` removes lists (`code=0`); `CreateDiscreteAlarms` persists after save+read (note `Alarm_alarmSort` enum warning; `description` becomes resource GUID) | Always re-read alarms after save |
| `ExportFormula` / 6 Project RPCs (`GetDeviceDataSet`, `GetDeviceLogicalLinks`, `GetDevicePorts`, `GetProtocols`, `GetRootDevices`, `GetResourceSummaryreturns`) | `NotImplementedException` / untested | `ExportFormula` now hits `ExImportStrategy::exportAPI` (`code=2` with empty `formulaId`); the 6 Project RPCs return gRPC `12 UNIMPLEMENTED` | Avoid the 6 dead Project RPCs |
| HMI `UpdateScreenProperty` & `UpdateScreenElementProperty` & `GraphSymbol` | Absent | **Verified**: `Size`/`BackGroundColor` updated on screen; `TextContent`/`Size`/`HotKey` updated & read back on button; `GetAvailableGraphSymbolElement` returns `53` types without a project open | Use `ifa_hmi_screen_property_*`, `ifa_hmi_apply_layout`, `ifa_hmi_symbol_elements_get` |
| Non-elevated WPF UIA (`scripts/ifa-uia.ps1`) | N/A | **UIPI ceiling measured**: non-elevated shell sees `0` UIA children / `0` descendants under elevated `Bin\iFA.exe`; `popup-watch.ps1` runs natively on both PS 5.1 & `pwsh` 7.7.0 | Run `popup-watch.ps1` elevated; run `ifa-uia.ps1` elevated only with explicit authorization |
| HMI screen element-level CRUD (`CreateScreenElement`, `GetScreenElements`, `GetScreenElementProperty`, `UpdateScreenElementProperty`, `DeleteScreenElements`) | **Absent** (64 RPCs on View) | **Verified** (80 RPCs on View! Button `301` / circle `103` created, `Size` updated `108,36` → `180,64`, circle deleted & verified) | On V1.5.3.5+ use native element RPCs (MCP `ifa_hmi_*_element*`); on older builds use file-channel `hmi page-build` |
| HMI available control discovery (`GetAvailableGraphElement`) | Absent | **Verified** (returns live `typeId` + Chinese control name, incl. `770 审计视图`) | Prefer live discovery over static tables |
| `GetAllControllerDeviceTypeInfos` / `GetMd5CodeByDeviceName` | Not documented | **Verified** (`GetAllControllerDeviceTypeInfos` works with no project open; `GetMd5CodeByDeviceName` wraps MD5 in extra quotes — strip them! `GL20-1600END` returns MD5 under `deviceType` `1`, `4`, `5`, unknown returns `10038`) | Use `ifa_controller_types` / `ifa_get_md5` |
| `AddInputOutputModule` / `AddNetworkSlaveModule` / `AddServoSystem` / `AddInputOutputModuleOfCoupler` | Failed (`10004/10005/10006`) + left orphan racks | **Removed** from the V1R5C3B5.R.2 protocol DLLs (along with `GetNetworkInterfaces` and `GetDeviceList` on `DeviceSystem`, caught by local `pwsh` 7.7.0 `selftest`) | Configure IO/servos/slaves in the IDE |
| `AddSubDevice` | Failed (`code=2`) + debris (`IfaOpenApi.psm1` had a `portId` bug, fixed to `parentId` in v0.17.0) | **Blocked by modal dialog (`失败: 当前设备不支持DI_1组态`)** → 30 s timeout × 2 on `Inovance_Bus` + `GL20-1600END` (`deviceType` 4/5 MD5s); tree unchanged | Do **not** run unattended; elevated WPF modal blocks the RPC until dismissed |
| `ChangeHMINetWorkToDefault` (`hmi net-default`) | **Risky** (clears 4 LAN errors on page-less HMI, but later page ops can wipe `HMIEntity` in `devicedata.ldb` — see `11-hmi-page-format.md` §11.13.1) | Not re-tested; treat as risky | Configure LAN IP/subnet in the IDE (`alarm-engineering.json` defaults `networkDefault: false`) |
| HMI start page & button click event | IDE-only (`30015` on 运行配置; verifier clears generated events) | Still IDE-only unless native property path proves otherwise | Finish page content first, then set start page / click action in the IDE |
| Modal WPF dialogs (`编译`, unsaved close, failed device ops) | Require elevated helper (UIPI) | Confirmed on 2026-12-26: `CloseProject(isSave="false")` raised `注意: 项目已修改 / 是否保存对当前项目所做的更改?`; `AddSubDevice` raised `失败: 当前设备不支持DI_1组态` (×2). `Bin\iFA.exe` runs elevated, so non-elevated shells cannot dismiss them | Register `ifa.ps1 watch-popups register`, always pass `isSave=true` when closing, avoid speculative failing RPCs |

> **Chronological archive below:** Sections 10.1–10.9 preserve the original 2026-09 probe notes for
> traceability. Where an older note says "no element-level API" (§10.3) or "network config can be
> automated" (§10.9.6), the summary table above supersedes it.

## 10.1 Declared but not implemented

These exist in the protocol assemblies, so they appear in `services`, `methods` and the reference
index — but the running server does not serve them.

### Whole services (missing from `health` → gRPC status 12 `UNIMPLEMENTED`)

| Service | RPCs |
| --- | --- |
| `Application.v1.IFaApplicationService` | `RunAsWindow`, `RunAsServer` |
| `General.v1.ISentryResponseService` | `KillApp` |
| `Test.v1.ITestService` | `AddFunc` |

Use `health` to confirm: it prints "Declared but NOT registered".

### Individual RPCs inside registered services

Verified with gRPC status 12:

| Service | RPC |
| --- | --- |
| `Project.v1.IProjectService` | `GetDeviceDataSet` |
| `Project.v1.IProjectService` | `GetDevicePorts` |
| `Project.v1.IProjectService` | `GetProtocols` |
| `Project.v1.IProjectService` | `GetDeviceLogicalLinks` |
| `Project.v1.IProjectService` | `GetResourceSummaryreturns` |
| `Project.v1.IProjectService` | `GetRootDevices` |

So 6 of the 20 `Project` RPCs are dead. Do not build a workflow on them; use
`GetSolutionSummary`, `GetProjectTreeAllNodeItem` and the `DeviceSystem` query RPCs instead.

Verified with `NotImplementedException` (gRPC status 2):

| Service | RPC |
| --- | --- |
| `OpenApiView.v1.IViewProtoService` | `CreateViewDevice` |
| `OpenApiView.v1.IViewTemplateProtoService` | `CreateTypesGroup` |

That means the two View-template services are effectively unusable, and an HMI device can only be
created from the iFA UI or copied from an existing project.

**Do not trust the protocol files alone.** Always confirm an operation with a real call before
designing around it.

Added by the 2026-09-15 probe run (throwaway project, `tools/probe-unverified.ps1`,
`analysis/unverified-probe-20260915-2211.md`; the full table is in module 17):

| Service | RPC | What it answers |
| --- | --- | --- |
| `DeviceSystem.v1.IDeviceSystemService` | `GetPLCopenXmlPath` | gRPC status 12 `UNIMPLEMENTED` |
| `OpenApiView.v1.IViewDeviceProtoService` | `ExportFormula`, `ImportFormula` | `NotImplementedException` - 配方 data only moves through the IDE |
| `OpenApiView.v1.IViewDeviceProtoService` | `ExportScript`, `ImportScript` | `30005 系统内部错误` for a script group / missing file; the script file format is undocumented, so this stays unknown |

The probe run also **killed the IDE once**: `CreateAlarmLevels` with a minimal payload
(`name`/`displayName`/`level`) terminated `iFA.exe` and closed port 9000. The round-2 pass showed the
call itself is fine - it needs the nested `activeColor`/`recoverColor`/`confirmColor` objects. That is
the unvalidated-null pattern again (the same reason `CreateVariable` needed
`highRange`/`lowRange`/`linear`): several write RPCs dereference optional sub-objects without
checking, and the process dies instead of answering with an error. Run the probe script's crash
detection (it checks the endpoint after every call and stops instead of cascading) whenever you
explore a write RPC for the first time.

Two more findings from the same run:

* `CreateDiscreteAlarms` / `CreateAnalogAlarms` answer `code 0 / data true` but the alarms are **not
  there** afterwards (`GetDiscreteAlarms` / `GetAnalogAlarms` stay empty). Accepted-and-dropped is
  worse than an error - verify the read-back before trusting them.
* The online/download family (`DeviceOnline`, `DeviceOffline`, `BeforeDownloadData`, `DownloadData`,
  `HMICompileDownload`, `ScanDevice*`) is **interactive**: with no device attached each call blocks
  ~45 s and then makes the IDE open its `设备扫描` dialog, which a human has to cancel. Keep them out
  of unattended runs.

And the linker family is **not** uniformly broken: `CreateLinker` (which takes a whole linker object)
terminated iFA, but `DeviceSystem.v1.IDeviceSystemService/ConnectHMIToPLC {hmiName, plcName}` is safe
and verified - it answered in 1.8 s and produced a working EtherNet/IP linker (`Connection_1`,
driver `InovanceEtIPDev`, `127.0.0.1:44818`). Wire an HMI to a PLC with `ConnectHMIToPLC` and never
hand-build a linker. Note it lives on the **DeviceSystem** service, not on the View service.

## 10.9 Project creation is fragile - do not loop it

Measured on 2026-09-15 while building the object self-test:

* `project new` (`CreateStandardProject`) does create the solution, but it comes up with an **empty
  device model** (`doctor` reports `devices=0 plcs=0 hmis=0`). That is normal: adding devices in
  that state works.
* **Do not follow `project new` with `project open`.** Re-opening the project that iFA just created
  makes it raise a modal dialog titled `注意` and leaves the solution manager wedged: every later
  call answers `10014 获取资源失败` and even `HasActiveProject` fails, until a human closes the
  dialog and usually restarts the IDE.
* **Do not retry `CreateStandardProject` / `CreateDevice` in a loop.** After a handful of
  create/delete project cycles the IDE starts answering `10003 设备创建失败` and then pops
  `引导文件损坏`, which wedges the API the same way. The recovery is: close the dialog, restart iFA.

The practical rule for the self-test and for any automation: **create the scratch project once,
finish (save+close) it when done, and reuse an existing project instead of creating one per run.**

### 10.9.1 Alarm levels 1-3 belong to iFA

`CreateAlarmLevels` answers `30014 新增的项已存在` for `level` 1, 2 and 3, and
`GetAllAlarmLevels` does not list them either - they are the built-in levels. The first level you
can create is **4**, and after that **every level number is single-use**: creating a *different*
level name with `level = 4` a second time fails the same way. `hmi alarm-level-add` defaults to
`-Level 4`; a repeated run has to pick a fresh number (the workspace self-test derives one from the
clock).

### 10.9.2 A CLI trap worth remembering

PowerShell variable names are case-insensitive, so a local `$out` silently collides with the CLI's
`[string]$Out` parameter: the value is converted to a string and the next indexing operation fails
with "Unable to index into an object of type System.String". The same trap bit `$group` against
`[string]$Group` (it turned a node object into its `@{...}` text, so `CreateGraph` got an empty
parent id) and `$parent` against `[string]$Parent`. Local variables in this CLI are therefore named
`$summary`, `$graphGroup`, `$parentId` and similar. Check for a name clash first whenever a new
parameter is added.

## 10.2 The module initialisation constraint

`Project.v1.IProjectService/Open` registers the solution but does not initialise the
device / logic / view business modules. Consequences observed:

| After a programmatic `Open` | Result |
| --- | --- |
| `GetSolutionSummary` | works (reads the `.fasln`) |
| `GetProjectTreeAllNodeItem` | works, but only the generic nodes (`添加设备`, `网络组态`, `安全设置`, `语言和资源`, `本地接口`) — no devices |
| `GetDeviceItems` / `GetAllDeviceInfos` | `[]` |
| `GetPlcs` / `GetHmis` | `[]` |
| `GetAllLogicDevices` | `code 20001 获取PLC设备失败！` |
| `GetProgramNodes` | `code 20001 获取PLC设备失败！` |

The modules come up when the project is opened through the iFA UI, or when it was created in the
same session. `doctor` detects this and tells you to ask the user to open the project.

**Practical rule:** unattended runs should either start from `project new`, or require the user to
have the target project open in the IDE.

### 10.2.1 Why this is dangerous, not just inconvenient

Saving while the model is empty **destroys data**. Observed on 2026-09-15:

| Step | State |
| --- | --- |
| `project open 主显示屏demo` (programmatic) | solution open, `GetHmis` / `GetDeviceItems` return `[]` |
| the CLI then closed/saved that project | iFA wrote the empty view model back to disk |
| result | `View\` emptied — the HMI device folder `394a1efe-…` and its 10 files / 1.9 MB were **deleted** |
| recovery | `snapshot restore` of a 30-minute-old snapshot restored it byte-for-byte (39 files, 8,021,574 bytes) |

The CLI now guards this in three places:

* `Get-IfaModelGuard` / `Assert-IfaSafeToSave` — `project save` and `project finish` **refuse** when
  the open project's device/logic/view model is empty (`-Force` overrides, for a genuinely empty
  project);
* `Close-IfaCurrentProject` — closing or switching away from such a project uses `isSave=false`, so
  the on-disk state is left alone, and it verifies the project actually closed;
* `$script:projectCreatedHere` — a project created by `project new` in the same command is allowed
  to save, because an empty model is legitimate there.

**Take a snapshot before touching any existing project.** That snapshot is the only reason this
incident was recoverable.

## 10.3 HMI screen content cannot be generated

> **Danger — the HMI writer RPCs are unstable and can kill the IDE.** See 10.3.1 before calling any
> `OpenApiView` create/update RPC. A test run on 2026-09-15 terminated `iFA.exe` outright.

Three independent reasons, all verified:

1. **No element-level API.** Filtering the 64 `IViewDeviceProtoService` methods for
   `Element|Widget|Control|Position|Property|Draw|Move|Layout` matches exactly one RPC,
   `SetGraphSymbolVariable`. You can create a screen *container* (`CreateGraph`,
   `CreateGraphByName`, `CreateGraphGroup`), import/export a page file, and bind variables inside an
   existing symbol — but there is no way to place a button, set coordinates or set control
   properties.
2. **The on-disk screen format is opaque.** `View\<guid>\graphics\graphics.ino` is 135–184 KB in
   every real project sampled, and the longest printable ASCII run in the whole file is 10–12
   bytes. No JSON, no readable strings. It cannot be authored from outside.
3. **The only escape hatch is file import.** `ImportGraphPage` / `ImportGraphSymbol` take files
   produced by iFA itself. The page export format turned out to be readable JSON — see 10.3.1 — but
   the element schema is still unknown.

**What to tell the user:** the plugin can create a page *container* (`CreateGraphByName` works) and
can export a page to readable JSON, but it **cannot** place a button, a lamp or any other element on
a page, and the writer RPCs that a data-plane workflow would need are broken — see 10.3.1. Do not
promise a generated HMI screen or a generated variable table in this build.

Above all, do not repeat the claim that the HMI data plane can be generated automatically: a live
test showed `CreateVarTableGroup`, `CreateVarTable` and `CreateVariable` all failing with
server-side null-reference exceptions, and one of the surrounding calls terminated the IDE.

### 10.3.1 The exported page format *is* readable — and the writer RPCs crash the IDE

Two findings from the same test run (2026-09-15), both important.

**Good news: `ExportGraphPage` produces plain JSON.** Exporting a page writes a *folder* named after
the page:

| File | Content |
| --- | --- |
| `page` | page definition: `{"k":[<property names>],"v":{"a":{<index>:<value>},"d":[],"l":[...],"t":[]}}` |
| `common` | `{"k":[],"v":{"ds":"1920,1080"}}` — device screen size |
| `events` | `{"k":[],"v":{"e":[],"i":[]}}` — event bindings |
| `textResource` | `{"k":[],"v":{"rs":"{\"deviceId\":...,\"operationType\":11,...}"}}` |
| `resources` | `[]` |
| `type` | `0` |

The encoding is columnar: `k[i]` is the property name, its value lives at `v.a["<i+1>"]`. Verified
against the real export — `k[8]="Name"` → `v.a["9"]="测试_按钮灯"`, `k[13]="Size"` →
`v.a["14"]="1920,1080"`, `k[0]="BackGroundColor"` → `v.a["1"]="dbdfe7"`. `v.l` holds the 16 layers
(same key list); `v.d` is the element list, empty on a fresh page.

So the file channel is readable and writable, and `ImportGraphPage` can push a folder back in. What
is missing is the **element schema**: `v.d` entries do not expose a key list until an element
exists, and no page containing a button or a lamp could be found on this machine.

**Consequence:** export a page that already contains the controls you want (draw them by hand
once), then the structure can be learned and reproduced. Until then, element generation is not
achievable.

**Bad news: the HMI writer RPCs are broken and dangerous.** Every call below was made against a live
HMI project (one HMI device, one empty page):

| RPC | Result |
| --- | --- |
| `CreateVarTableGroup` | `code 2 Object reference not set to an instance of an object.` |
| `CreateVarTable` | `code 2 Object reference not set to an instance of an object.` |
| `CreateVariable` | `code 2` — four different field combinations, all identical |
| `CreateGraphSymbol` | `code 30012 创建失败` |
| `BindVariableToPixel` | `code 30005 系统内部错误` |
| `CreateLinker` | **`iFA.exe` terminated during this call**; the endpoint then refused connections |

`CreateGraphByName` was the one HMI writer that worked (`code 0`; the page appeared in the tree as
node type 306).

Because three server-side null-reference exceptions immediately preceded the crash, it cannot be
attributed to `CreateLinker` alone — but the conclusion is the same: **treat the `OpenApiView`
create/update RPCs as unsafe.** They fail with server-side null references, produce no verifiable
result, and at least one call sequence terminates the IDE.

### 10.3.2 Correction (later testing): two of those conclusions were wrong

Re-testing on a freshly created project changed the picture. Read this before believing §10.3.1's
"broken" list:

| RPC | Earlier verdict | Actual behaviour |
| --- | --- | --- |
| `CreateVariable` | "throws NRE, broken" | **Works** — the NRE only happens when the payload omits the nested `highRange` / `lowRange` / `linear` objects. `hmi var-add` builds a correct payload and returns `code 0`. |
| `CreateVarTableGroup` | "throws NRE, broken" | **Works** on a fresh project — returns the new group guid. |
| `HMI device creation` | "impossible, `CreateViewDevice` is unimplemented" | **Possible** — `DeviceSystem.v1.../CreateDevice` with the HMI model's md5 works. Verified with `IT9156E` (md5 `3e71b3f985641e85f78b2e81b92780b1`), which produced `HMI_1` with `diviceType 2` and a complete View node tree. `CreateViewDevice` itself does indeed throw `NotImplementedException`. |
| `CreateVarTable` | "throws NRE" | still NRE — no working payload found |
| `CreateGraphSymbol` / `BindVariableToPixel` | "fail" | still fail (`30012` / `30005`) |
| `CreateLinker` | "crashed iFA" | still **untested since**, treat as unsafe |

The lesson: a null-reference from a protobuf request usually means a **missing nested message**, not
a broken implementation. Build the payload from a real read (`GetVarTable`, `ExportNodeDataToFile`)
before concluding an RPC is dead.

**If you must experiment with them anyway:**

* run `snapshot create` first. iFA also writes its own `<solution>.recovery` copy on an abnormal
  exit, so a crashed run is recoverable;
* never batch them — call one and read the state back;
* do not reference devices that do not exist in the project (a payload naming a non-existent PLC is
  a plausible crash trigger);
* warn the user that the IDE may need a restart.

**Recommendation:** do not build automated workflows on the View writer RPCs in this build. The
PLC/logic side (`OpenApiLogic`, `DeviceSystem`, `Project`) is stable and is where automation pays
off.

## 10.4 Language limits

`enum ProgramLanguage { default01 = 0; sT = 1; }` — structured text is the only language the typed
authoring RPCs know. Ladder, FBD, SFC and CFC cannot be written through
`CreateSTProgram` / `CreateSTFunctionBlock` / `CreateSTFunction`.

The theoretical route for other languages is PLCopen XML import
(`UploadPLCNodeItemsXmlInfo`, `UploadPLCNodeItemInfo`) — **not verified**. Treat "generate ladder
diagram" as unsupported until that is proven.

## 10.5 No online / runtime capability

| Missing | Consequence |
| --- | --- |
| Variable watch or force | the plugin cannot read or drive live PLC values |
| Oscilloscope / trace (`Logic_TaskMonitor` node exists but has no RPC) | no waveform capture |
| Simulation (`FA.VariableSimulator.exe`, `PLCSim`) | no behaviour verification without real hardware |

The strongest verification available is **static**: zero-error compile plus a round-trip read of
what was written. Say so explicitly rather than implying the logic was tested.

The compile log does report resource usage (`生成的代码大小`, `全局数据大小`, `当前公开变量数量`),
which is useful as a sanity check on a build.

## 10.6 Downloads and licensing touch real hardware

`DeviceOnline` / `DeviceOffline`, `BeforeDownloadData` / `DownloadData` / `AfterDownloadData`,
`Upload`, `FlashDevice`, `ActiveDeviceLicense`, `RemoveDeviceLicense`,
`HMILinkPLCAndCompileDownload` and `HMICompileDownload` all act on physical devices. Compiling is
safe; downloading goes through the user first.

`AddPRGCallToEtherCATTask`, `CreateAndBindAxisToServo` and `BindVarToIOChannel` change the project's
hardware mapping and should be treated as risky edits.

## 10.7 Other operational notes

| Topic | Detail |
| --- | --- |
| No transaction, no undo | use `snapshot create` before a batch of edits |
| One project at a time | the IDE holds a single open solution; switching projects disrupts the user's session |
| Endpoint lifetime | the server lives inside `iFA.exe`; it disappears when the IDE closes |
| Long operations | compile / download have no progress callback; `compile` polls the log, other calls just need a large `-TimeoutSec` |
| Diagnostic text is Chinese | error `info` strings are localised; match on structure (`type`, `name`) rather than English wording |
| Field-name typos are load-bearing | `ipAdress`, `diviceType`, `CancleCompile`, `AICompileRequset`, `testListName`, `sTFunction`, `AddTaskPouList` — the JSON parser is strict |
| Unofficial interface | not a supported API; an iFA upgrade can move things. `schema` re-extracts the protocol from the new installation |
| Sandboxed sessions | `%LOCALAPPDATA%` may not be writable, so state falls back to `%TEMP%\ifa-openapi`. Lookups search **all** candidate roots, so a snapshot taken in one mode is visible in the other. Writes into the solution directory need permission |
| `snapshot restore` / `snapshot create` | both close the project (saved first), move files, then reopen. Reopening is slow and is the step that can wedge the API - give it time and never close→reopen the same project back to back. Measured 2026-09-16: right after `snapshot create` the reopen *did* leave the business modules loaded (`doctor`: `devices=2 plcs=1 hmis=1`), which is what the blueprint's pre-write snapshot relies on; if `doctor` ever shows `plcs=0` after a reopen, that is case 10.2 - `blueprint` now fails its `models` step instead of writing into an empty model |
| **Starting the IDE needs administrator** | `D:\iFA Evolution\Bin\iFA.exe` carries a `requireAdministrator` manifest (the outer `iFA.exe` is `asInvoker`, so the launcher itself starts quietly and the prompt appears one moment later). Every `Start-Process` therefore raises "允许此应用对你的设备进行更改" and some has to click 是 - which is the one manual step in an otherwise unattended recovery. Fix, measured 2026-09-16: register a scheduled task once with `/RL HIGHEST /IT` (`scripts/restart-ifa.ps1 -RegisterTask`, one UAC prompt), then start the IDE with `schtasks /run` - the scheduler supplies the elevated token and **no prompt appears**. Killing it does not need elevation, and a hard kill makes iFA write a `coreclr 0xc0000005` report; the IDE comes back normally |
| **This session's writes inside `%LOCALAPPDATA%` / `%APPDATA%` are invisible to other processes** | measured 2026-09-16 while building the popup watcher: a probe file written here into `%LOCALAPPDATA%\ifa-openapi` answered `Test-Path False` for a process started by the Task Scheduler, while the identical probe under `%USERPROFILE%`, `%TEMP%`, `Documents` and `%ProgramData%` answered `True`. Recognise it by the symptom: a task whose action is `pwsh -File <path under AppData>` exits with **64** (pwsh's "cannot parse the command line" code) because pwsh never sees the file, and `-Command` with an inline cmdlet from the same task works fine. Consequence: anything a *scheduled task* has to read or write lives in `%USERPROFILE%\ifa-openapi` (`popup-watch.ps1` keeps its launcher, log and state file there), while the plugin's own state - snapshots, page folders - stays in `%LOCALAPPDATA%\ifa-openapi` |
| `schtasks /create /tr` mangles a quoted program path | `/tr` takes one string and splits it itself; passing `"<pwsh>" -File "..."` made it store the quotes **inside** the executable path (`Path = ["C:\...\pwsh.exe"]`, read back through the Task Scheduler COM API). The COM interface (`Schedule.Service` -> `RegisterTaskDefinition`) takes `Path` and `Arguments` separately and is what `popup-watch.ps1` uses. It also lets the task be registered manual-start only (`Triggers = 0`) with `DisallowStartIfOnBatteries = false` and `MultipleInstances = ignore-new` |
| **Answers to iFA's dialogs need administrator too** | posting `VK_RETURN` / `SC_CLOSE` to an elevated window from a medium-integrity process is dropped (UIPI). `scripts/popup-watch.ps1 -RegisterTask` registers a manual-start task for it, same pattern as the restart task. Two measurements shaped the design: while such a dialog is up, iFA's **main window reports `IsWindowEnabled = false`** (so "main disabled" is the safe signal that a modal is blocking, and the watcher requires it before touching anything), and a transient build mask disappears by itself in ~0.6 s (so nothing is touched until the dialog has been visible for a few seconds). Nobody can be *forced* to see it: registered without a trigger, so it consumes nothing until `watch-popups start` / a `compile` / a `blueprint` asks for it |
| **`Project.Save` with another path is Save-As** | `Save {"savePath": "X:\..."}` answers 成功, points the solution at that path, starts an auto-backup that fails and raises 项目自动备份失败 - and iFA remembers the bogus path across a restart, so the next startup pops 项目文件未找到或不存在. The CLI's `project save` always passes the *current* path; do not call the RPC with a made-up one "just to check" (learned the expensive way on 2026-09-16) |
| **`Project.Open` wants the `.fasln`, never the folder** | a folder path reaches iFA unchanged, which answers `10014 获取资源失败` and pops 项目文件未找到或不存在. The CLI resolves a folder to the single `.fasln` inside it, and so does `Resolve-IfaSolutionFilePath` for module callers (the self-heal used to feed iFA a folder and spent ten attempts being refused before that was spotted) |
| **The first Open after a restart can be refused** | right after the port listens, `GetPlcs` already answers `code 0` while `Project.Open` still answers `10014` for some tens of seconds. The self-heal therefore polls (up to 10 attempts, 10 s apart) instead of guessing a delay - but it stops immediately if an attempt *times out* rather than being refused, because a call that is still queued inside iFA is the shape that wedges it |
| First device after `project new` | `CreateDevice` often fails once with `10003 设备创建失败` while still creating the rack and PSU; `New-IfaPlc` verifies and retries |

## 10.8 Device-tree operations that behave badly on failure

### 10.8.0 iFA's modal dialogs cannot be answered from outside

Before anything else in this section: **iFA raises WPF windows, not Win32 dialogs, and they cannot be
dismissed programmatically.** Measured on the "是否要保存当前项目?" prompt:

| Mechanism | Result |
| --- | --- |
| Window class | `HwndWrapper[iFA;;<guid>]` (WPF) |
| UI Automation descendants | 0 |
| Child window handles | 0 (`EnumChildWindows` finds no buttons) |
| `WM_CLOSE`, posted `WM_KEYDOWN VK_RETURN` / `VK_ESCAPE` | ignored |
| Synthetic keystrokes and synthetic mouse clicks | dropped (UIPI — iFA runs elevated) |
| `WM_SYSCOMMAND` / `SC_CLOSE` | works, but it is 取消: the operation is cancelled |
| Outcome without help | UI thread wedged; the triggering RPC never returns |

So there is no "auto-click the popup" solution for iFA itself. Any workflow that could raise a modal
dialog must avoid raising it: that is why `project close` saves by default and `project open` /
`project new` pre-close the current project. `scripts/popup-watch.ps1` can at least *detect* one so
you know why a call went silent — run it escalated, because a sandboxed command runs as a different
account and sees no windows at all.

**Which calls raise a dialog (measured 2026-09-16).** A watcher was run escalated while the suspect
commands were replayed one at a time:

| Command | Dialog? | Details |
| --- | --- | --- |
| `hmi compile` / `compile` with errors | **yes** | window title `编译`; iFA reports the failed build itself. Posted `VK_RETURN` closed it |
| `hmi delete -Kind textlist -Force` → `30013` | no | server-side error only |
| `devices validate -Model <unknown>` | no | server-side error only |
| `call <unknown RPC>` | no | server-side error only |
| `project open` (current project pre-closed with `isSave=true`) | no | returns in ~2 s |
| `snapshot restore` on a *dirty* project | **yes, and it blocks** | see below — fixed |

So a compile that fails is the one normal, repeatable source of a popup: the API returns the error
list *and* the IDE shows its own dialog. Keep the project compile-clean, or run the watcher
alongside, otherwise an unattended run stops at the next mutating call.

**`snapshot restore` used to hang for its full timeout.** It closed the project with `isSave=false`;
on a project iFA considers modified that raises the save prompt, and the `CloseProject` RPC then
never returns — measured: 120.8 s then `The operation was canceled`, with the project still open and
the project files *not* restored. It now closes with `isSave=true` (the same thing `project finish`
does, ~1.5 s), checks the business result, and verifies `HasActiveProject` is false **before**
mirroring files back, so a failed close can no longer be followed by a robocopy over a live project.

**…and it used to report success while copying nothing.** The mirror is a `robocopy /MIR`, and
robocopy **returns exit code 0 even when it fails**: writing into a folder the session may not touch
produced

```
2026/09/16 13:04:01 ERROR 5 (0x00000005) Accessing Destination Directory D:\...\_ifa_selftest\
Access is denied.
```

with `$LASTEXITCODE = 0`. The old check (`exit code -lt 8` = success) therefore passed, `restore`
printed `{ "Robocopy": 0 }` and the probe file it was supposed to remove was still on disk after
reopening the project. Fixed twice over:

* `Invoke-IfaRobocopy` now also scans the output for `ERROR <n>` / `Access is denied` and reports
  `Ok = $false`, so a failed copy can never look like a success again;
* `Restore-IfaSnapshot` surfaces that as a hard error that says the project on disk is unchanged —
  verified by re-running a marker experiment (create `RESTORE_PROBE`, snapshot, delete nothing,
  restore, grep the disk).

One environment rule falls out of this: **the API can write anywhere because iFA does the writing,
but our own file operations are subject to the caller's permissions.** In a sandboxed session
(Codex desktop) `robocopy` cannot touch `D:\iFA Evolution Data\Solutions`, so `snapshot restore`
must be run escalated; the same applies to any future operation that copies files itself. Run it
escalated and the same command returns `Robocopy: 3` (files copied) and the rollback really happens.

The one path that *would* let a tool click the buttons is running the helper **elevated**: UIPI only
blocks input from a lower integrity level, so an admin helper can drive an admin iFA. That needs a
one-time UAC consent (or a scheduled task created with highest privileges), which is a decision for
the user, not something to set up silently.

Also note **`Project.Save` does not clear the modified flag** — iFA keeps treating the project as
modified after an OpenAPI edit, so a user-initiated project switch will still show this prompt even
though everything has been written to disk.

Both were observed in the same verification run; treat device-tree edits as the riskiest part of the
API after the HMI writer RPCs.

**`AddInputOutputModule` leaves debris behind.** With five different `iOTypeName` values it answered
`code 10004 创建本地IO失败` every time — yet **each failed call still added a new `机架` and an
`EVO800-PS-S3R5` power supply** to the device tree. The valid local-I/O type names cannot be
enumerated (no catalogue RPC, encrypted `.dvc` blobs), and the md5 oracle does not predict them
either: `GL20` validates as a deviceType-3 model but is still rejected here. Do not call this RPC
speculatively; there is no way to discover a working argument set from the API alone.

### 10.8.1 The whole module-addition family fails, and the rest of the hardware route needs real devices

A second sweep covered everything hardware-adjacent that might still work without a device:

| RPC | Result | Reading |
| --- | --- | --- |
| `AddInputOutputModule` | `10004 创建本地IO失败` (`GL10`, `GL20`, and five more names) | unusable |
| `AddNetworkSlaveModule` | `10005 创建分布式IO失败` | unusable |
| `AddServoSystem` | `10006 创建伺服驱动器失败` (`MD630N`/`MD630S`/`SV660NDK`, ports `LAN1`/`EIP3`/empty) | unusable |
| `CreateAndBindAxisToServo` | `20036 PLC或者伺服的名字不能为空！` | implemented, needs a real servo |
| `BindVarToIOChannel` | `20044 ...不能为空！` | implemented, needs a real I/O module |
| `InstallUserLibrary` | `20055 ... File does not exist` | implemented, needs a real library archive |
| `UninstallUserLibrary` | `20056 ... library does not exist` | implemented, needs an installed library |
| `GetSelectedDeviceFilter` | ✅ returns `["显示所有设备","PAC","PC","PLC","HMI"]` / `["显示所有兼容的设备"]` | usable |
| `GetDeviceList`, `GetDeviceLicenseReq`, `GetDeviceFingerprint`, `SetDataItem`, `RemoveDataItem` | `success:false` with no device attached | implemented, needs a real device code |

So the honest status of the hardware route is: **one family is unusable (the three `Add*` module
RPCs), everything else is implemented but unverified because it needs a physical device or a
library archive.** None of these calls changed the device tree, so they are safe to probe again
once hardware is available.

**`DeleteDevice` removed an unintended device.** After the orphan racks had accumulated, deleting
`机架2` (passing only that rack's guid) also removed `PLC_1` from the device tree. The most likely
cause is a device-tree rebuild over an inconsistent structure, but the practical rule is what
matters:

* snapshot before any device add/delete;
* never leave failed `AddInputOutputModule` / `AddSubDevice` calls unresolved — the orphans are what
  make the tree inconsistent;
* after any device mutation, re-read `GetDeviceItems` and confirm exactly what changed.

`DeleteTask`, `DeleteLogicNode` and the program-level deletes were not affected in this run.

### 10.9.2 Which deletes actually work (measured 2026-09-16)

The View service has a full delete family, and the plugin now wraps it (`hmi delete -Kind …`), but
on this iFA build only some of them do anything. The plugin verifies every deletion by reading the
node/table back, so a silent failure is reported instead of being swallowed:

| Object | RPC | Result |
| --- | --- | --- |
| HMI page / folder node | `DeleteViewNode` | **works** (verified by create → delete → tree read-back) |
| Variable in a table | `DeleteVariable` | **works** |
| Alarm group | `DeleteAlarmGroup` | **works** |
| Alarm level | `DeleteAlarmLevel` | **works** (levels ≥ 4; 1-3 are built in) |
| Variable table | `DeleteVarTableNode` | **works once the node is persisted**; it looked like accept-and-drop while the table existed only in iFA's memory (see the flush note below) |
| Text list / its items | `DeleteTextLists` / `DeleteTextListItems` | `30013 删除的项不存在` even for a list that exists and has items |
| Plans / cycles / discrete alarms / analog alarms / records | `DeletePlans`, `DeleteCycles`, `DeleteDiscreteAlarms`, `DeleteAnalogAlarms`, `DeleteRecords` | take **only `deviceId`** - they are device-wide bulk deletes. They are therefore not exposed without an explicit confirmation, and the self-test never calls them |

Consequences to keep in mind:

* a scratch project accumulates one variable table, one plan, one cycle, one record, one text list
  and one script group per `selftest` run, and they cannot be removed through the API;
* `tools/cleanup-scratch.ps1` removes what *is* removable (pages, variables, plus the `FT_*` nodes
  it recognises) and leaves the rest;
* **project-tree folders and resource groups can never be deleted through the API** - there is no
  delete RPC for them at all, so `project folder-add` / `project resource-group-add` say so in their
  output. Create them deliberately.

### 10.9.3 The `Load…` family in the Project service is not implemented

**`Project.Save` does not flush the PLC program store to disk (measured 2026-09-16).** A POU
created through the API was absent from the solution directory after the CLI's auto-save, and
appeared the moment the project was *closed* (the store is written on close/`CloseProject`, not on
`Save`). Two consequences the plugin had to work around:

* `snapshot create` used to copy an open project, so the copy could miss everything created since
  the project was opened - and `snapshot restore` then rolled the project back to an *older* state
  than the snapshot claimed. It now saves + closes + copies + reopens (`-NoReopen` to skip the
  reopen). Verified with a marker probe: create `RB_Probe` → snapshot → delete → restore → the POU
  is back, which is how the bug was found in the first place.
* several deletes looked like "accept-and-drop" (`DeleteVarTableNode`, and the text-list family)
  while the node/table existed only in memory. On a persisted node `DeleteVarTableNode` really
  deletes; the text-list RPCs stay broken regardless (they answer 30013 even for a flushed list).

### 10.9.5 The HMI start page: three independent dead ends (measured 2026-09-16)

The "set the start page once in the IDE" limitation was re-tested against every plausible route.
None of them can write 运行配置 → 常规 → 起始画面:

1. **The node-data channel refuses the node.** `hmi node-export -Node <运行配置 guid>` answers
   `30015 不能导出该节点`; `ExportNodeDataToFile` is hard-coded to reject the run-configuration node,
   so the export → edit → import route cannot even start. (`hmi nodes` does not list 运行配置 for the
   same reason - it only sees ExportNodeItems - but the node is in `project tree`, and passing its
   guid reaches the same refusal.)
2. **The service has no write RPC for it.** Of the 66 RPCs in `OpenApiView.v1`, the only write-class
   calls are `ChangeHMINetWorkToDefault` (network configuration) and `SetGraphSymbolVariable`
   (graphic-symbol binding). There is nothing for the run configuration.
3. **The project store cannot be edited by hand.** `View\<device>\*.ino` are compressed/encrypted
   blobs (random magic bytes, no readable strings) and the plaintext-looking `Repository\Devices\
   devicedata.ldb` contains the LAN configuration but no start-page field.

So: generate the device, the variables, the pages and (now) the network configuration through the
API, then set the start page with one right-click in the IDE. Everything after that is automated.

### 10.9.6 The network configuration CAN be automated

`ChangeHMINetWorkToDefault` (`hmi net-default -Hmi <name>`) fixes the four
`LAN1/LAN2 IP地址为空 / 子网掩码为空` verifier errors that every fresh HMI produces. Measured twice on
throwaway HMIs: a fresh device with one page and one variable reported **4 issues** before the call
and **1** after (the remaining one is the missing start page - for a brand-new device the verifier
reports `编译失败，错误信息：获取设备类型失败` instead, and that is the same symptom: the user's own
fresh HMI compiled cleanly as soon as they set the start page by hand).

### 10.9.4 Device edits: what iFA refuses (measured 2026-09-16)

The editing half of `DeviceSystem` is now wrapped, and about half of it is rejected by iFA itself:

| RPC | Answer | Notes |
| --- | --- | --- |
| `DeleteDevice`, `CopyDevice`, `PasteDevice` | work | delete verifies the tree afterwards; the clipboard paste produced `PLC_T1_1` |
| `ReplaceDeviceType` | `10019 设备类型替换失败` when the model actually changes | same-model replacement succeeds and verifies. The first cross-model attempt raised iFA's `失败` modal and **blocked the RPC for 150 s** |
| `CreateDeviceByTypeName` | `10003 设备创建失败` | use `CreateDevice` with an md5 (`devices add`) |
| `AddSubDevice`, `InsertSubDevice` | server exception (`code=2`), **and devices are added anyway** | a rejected `AddSubDevice` put two `EVO800-PS-S3R5` into the tree. The plugin now diffs the inventory and removes what a failed call added |
| `UnAssignPort` | `10032 取消端口分配失败` | `AssignPort` succeeds |
| `AddProtocolToPort` | `10022 添加协议到端口失败` | so `RemoveProtocolFromPort` has nothing to work on |

Two operating rules follow: do device edits in a **throwaway project with a snapshot**, and run the
popup watcher alongside them (`失败` modals block the API until dismissed - see §10.8.0).

`GetResourceSummaryreturns`, `GetDeviceDataSet`, `GetRootDevices`, `GetDevicePorts`, `GetProtocols`
and `GetDeviceLogicalLinks` all return gRPC **status 12 UNIMPLEMENTED** on this build, even with a
project open (`project refresh` prints that table). The equivalent data comes from the DeviceSystem
service (`GetDeviceItems`, `GetNetworkInterfaces`, `GetDeviceList`) - use those.
