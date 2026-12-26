# 17 - What the manuals describe vs what the OpenAPI can actually do

Written 2026-09-15, in answer to "can this plugin do everything the iFA help system documents?".

**No.** The help system describes the whole IDE (4903 pages, 20 chapters); the OpenAPI is a
loopback gRPC surface with 228 declared RPCs across 10 services, of which 7 services are live and 12
RPCs are declared but unimplemented. Whole product areas - motion control, drive parameterisation,
safety PLC, online debugging, project protection, firmware/project upgrade - have **no API at
all**, and a handful of the RPCs that do exist are broken or destructive.

Legend: `verified` = we ran it against a live iFA and checked the result · `untested` = the RPC
exists and looks usable, we have not proven it · `broken` = it fails or damages the project ·
`IDE only` = nothing in the API, a human has to do it.

## Chapter by chapter

| Help chapter | API surface | Status |
| --- | --- | --- |
| 1 版本说明 (p80) | - | n/a - information |
| 2 关于 iFA Evolution (p100) | - | n/a |
| 3 安装与卸载 (p111) | device licence RPCs only (`GetDeviceLicenseReq`, `ActiveDeviceLicense`, `RemoveDeviceLicense`) | software install/licence/upgrade: `IDE only` |
| 4 软件界面布局 (p120) | - | n/a - this is the GUI |
| 5 系统设置 (p141) | - | `IDE only` (default screen size, PLC options, online settings) |
| 6 项目部署 (p151) → 6.1 创建项目 | `CreateStandardProject`, `CreateLibProject` | `verified` |
| 6.2 配置设备 | `CreateDevice`, `CreateDeviceByTypeName`, `Delete/Rename/Copy/Paste/ReplaceDevice`, `AddSubDevice` family, `AssignPort`, `ConnectHMIToPLC`, `CreateLink` | device create/delete/copy: `verified`; port/link/sub-device: `untested`; `CreateLink` crashed iFA once: `broken` |
| 6.3 建立网络 (p163) | `ChangeHMINetWorkToDefault` | `broken` - it wipes the device store on the next save; set LAN IP/subnet in the IDE instead (module 11 §11.13.1) |
| 7 项目管理 (p171) | `Open`, `Save`, `CloseProject`, `HasActiveProject`, `GetSolutionSummary`, `CreateFolderNode`, PLCopen XML + ST source import/export | open/save/close/summary: `verified`; ST source export/import: `verified`; PLCopen XML: `untested`; 另存为/备份/打包/移除/查找替换/跨项目使用/项目升级: `IDE only` (the CLI's `snapshot` command covers backup/rollback) |
| 8 项目安全保护 (p191) | - | `IDE only` (the data lives in `sln.data`, which is a plain LiteDB we can read with `tools/ldb.ps1`, but no RPC writes it) |
| 9 PLC 编程 (p213) | `OpenApiLogic.v1.ILogicDeviceService` (73 RPCs): POU/FUN/FB, methods, actions, DUT, global var tables, tasks, program groups, data types, hardware nodes, axis/IO binding, user libraries, ST/XML import/export | ST-centric authoring: `verified` (module 09); CFC/SFC bodies: `IDE only`; online debugging/watch/force: `IDE only` |
| 10 安全 PLC 编程 (p815) | - | `IDE only` (the product ships a Logic-Safety module; no OpenAPI service) |
| 11 库使用 (p1303) | `GetAllUserLibraries`, `InstallUserLibrary`, `UninstallUserLibrary`, `CreateLibProject` | list: `verified`; install/compile/source library editing: `untested`/`IDE only` |
| 12 可视化设计 (p1314) | `OpenApiView.v1.IViewDeviceProtoService` (64 RPCs) | see the breakdown below |
| 13 维护升级 (p1660) | `FlashDevice`, `Upload` | HMI firmware upgrade / project upgrade: `IDE only`; `FlashDevice`: `untested` |
| 14 诊断 (p1690) | `Compile`, `GetCompileInfo`, `GetCompileInfoFilter`, `GetDeviceList`, `GetDeviceFingerprint`, `DeviceOnline/Offline` | compile + diagnostics: `verified`; device diagnostics: `untested`; HMI runtime diagnostics: `IDE only` |
| 15 运动控制 (p1711) | `CreateAndBindAxisToServo`, `BindVarToIOChannel`, `BindVarToMCPower` | `untested`, and they need real hardware; CAM tables / axis groups / HIC: `IDE only` |
| 16 驱动设置 (p1791) | - | `IDE only` (Drive business has no OpenAPI service) |
| 17 常用指令 (p1974, ~2700 pages) | - (it is knowledge, not an operation) | usable through ST authoring; look names up with `docs search <name>` |
| 18 HMI 系统函数 (p4669) | - (knowledge) | usable inside HMI cycle scripts; see reference 15 |
| 19 硬件设备 (p4717) | model discovery (`GetDeviceProfiles` in our CLI), `ScanDevice*`, `CreateDeviceByTypeName`, `AddInputOutputModule` family | model list + HMI/PLC device creation: `verified`; I/O module / network slave / servo system addition: `broken` (10004/10005/10006, and each failure leaves an orphan rack behind) |
| 20 附录 (p4738) | - | knowledge; `docs` searches it |

### 12 可视化设计 in detail

| Manual section | API | Status |
| --- | --- | --- |
| 12.1 创建连接 | `ConnectHMIToPLC` (verified - creates a working EtherNet/IP linker), `CreateLinker` (crashes iFA), `HMILinkPLCAndCompileDownload` | `verified` / `broken` / `untested` |
| 12.2 使用变量 | `QueryVariables`, `CreateVariable`, `DeleteVariable`, `GetVarTable`, `CreateVarTableGroup` | variables: `verified`; `CreateVarTableGroup` with a valid `parentId`: `verified` (the older "NullReference" note was a bad-parent artefact); `CreateVarTable` itself: `untested` |
| 12.3 创建画面 / 组态画面 / 管理画面 | `CreateGraph`, `CreateGraphByName`, `CreateGraphGroup`, `DeleteGraph`, `ExportGraphPage`, `ImportGraphPage`, `ExportNodeDataToFile`, `ImportNodeDataFromFile`, `GetExportNodeItems` | page create/export/import and content injection: `verified` (module 11) |
| 12.3.5 图素/控件 | element-level writers: `CreateGraphSymbol` (30012), `BindVariableToPixel` (30005), `SetGraphSymbolVariable` | `broken` / `untested`; **element content goes in through the page file channel instead** |
| 12.3.7 事件 / 12.3.8 动画 | - (stored inside the page file) | `verified` via the page format (reference 16 is the manual's side) |
| 12.5 报警 / 12.6 记录 / 12.7 配方 / 12.9 文本列表 / 12.10 脚本 / 12.11 计划任务 | `CreateAlarmGroups/Levels/Discrete/Analog`, `CreateRecords`, `Export/ImportFormula`, `CreateTextLists/Items`, `Export/ImportScript`, `CreatePlans`, `CreateCycles`, `CreateScriptGroup` | `untested` - they are implemented and look complete, but nothing in this project exercises them yet |
| 12.12 监控运行配置 (p1609) | - | `IDE only` - start page, screen saver, passwords, preload. The start page is the "one click" documented in module 11 §11.13 |
| 12.15 运行画面 / 12.16 仿真 (p1622/1644) | - | `IDE only` - the API cannot start the simulator; it can only compile and read the diagnostics |
| 12.17 下载 | `HMICompileDownload`, `HMILinkPLCAndCompileDownload`, `BeforeDownloadData`/`DownloadData`/`AfterDownloadData` | `untested` (needs a panel on the network) |
| 12.18 跨项目复用 HMI 程序 (p1655) | - | `IDE only` |

## The short version

* **Solidly automatable today**: project lifecycle, device tree, device model discovery and HMI/PLC
  device creation, PLC logic in ST (POUs, FBs, methods, actions, DUTs, GVLs, tasks, groups), compile
  with structured diagnostics, snapshots, deliverables/acceptance, HMI variables, HMI screens
  through the page file channel, HMI data check, offline manual search.
* **Now exposed as CLI commands and self-tested** (2026-09-15, `tools/selftest-hmi-objects.ps1`):
  alarm groups/levels, records, text lists + items, plans, cycles, variable tables, script groups
  and the HMI->PLC linker. Each write re-reads its object (`hmi alarms|records|textlists|plans|
  cycles|vartable`, `devices rename/ports/networks`); the two alarm families that iFA accepts and
  drops fail loudly on purpose. Still unexercised: formulas, scripts, scans, downloads, axis/IO
  binding, user-library install, PLCopenXML.
* **Broken**: `CreateLinker` (crashes), `CreateLink` (crashed once), `CreateVarTable(Group)`,
  `CreateGraphSymbol`, `BindVariableToPixel`, `AddInputOutputModule`/`AddNetworkSlaveModule`/
  `AddServoSystem`, `ChangeHMINetWorkToDefault`, plus the 12 unimplemented RPCs.
  Confirmed by the 2026-09-15 probe run as well: `CreateAlarmLevels` (**kills iFA** with a minimal
  payload), `GetPLCopenXmlPath` (unimplemented), `ExportFormula`/`ImportFormula` (unimplemented),
  `GetAllPlans`/`GetAllCycles` (read path fails while the write path works).
* **No API at all (IDE only)**: safety PLC, motion/CAM/axis groups, drive parameterisation, online
  monitoring and forcing, project protection/users/roles, firmware and project upgrade, run
  configuration, simulation, cross-project reuse, software licensing.

## How to close the gaps that can be closed

1. **Element-level screen content** - already solved by the file channel (module 11). What is still
   missing is the *type code* for each control; put the control on a screen once, export the page and
   read `EleType`. `references/13-hmi-control-catalogue.md` has a table to extend.
2. **Run configuration / start page** - one click in the IDE per HMI device; `hmi page-new` prints
   the instruction. Nothing else in the API reaches it.
3. **Unverified RPC families** - pick a section (alarms, records, scripts, ...), run it against a
   throwaway project and record the outcome in this file; the plumbing already exists in the CLI.
4. **No-API areas** - drive them through the IDE, and keep the OpenAPI for everything around them
   (prepare files, read state, verify results). Say so to the user up front instead of promising
   full automation.

Note: vendor manual excerpts (former references 12 and 14-16) and the full-text cache are not
bundled in the open-source build; `docs search` works once you supply your own local manual cache.

**The probe runs are now a command.** `ifa.ps1 selftest` re-runs everything above (26 checks:
offline assets, live reads, live writes, the known-broken RPCs) and diffs the result against the
2026-09-15 measurements, so after an iFA upgrade one run says whether anything regressed, was fixed,
or drifted at the protocol level. Exit code 3 = something changed; the report lands in `-Out`.

## Probe run 2026-09-15 - the untested bucket, measured

`tools/probe-unverified.ps1` was written for exactly this: it creates a throwaway project
(`_ifa_verify`), adds one HMI (IT9156E) and one PLC (EVO523), then calls each untested RPC once and
records the business result. Raw report: `analysis/unverified-probe-20260915-2211.md`.

**Newly verified (worked first try, in a real project):**

| Family | RPCs confirmed |
| --- | --- |
| 12.5 报警 | `CreateAlarmGroups` + `GetAllAlarmGroups`, `GetDiscreteAlarms` + `CreateDiscreteAlarms`, `GetAnalogAlarms` + `CreateAnalogAlarms`, `GetAllAlarmLevels` |
| 12.6 记录 | `GetAllRecords` |
| 12.9 文本列表 | `GetAllTextLists`, `CreateTextListItems`, `GetAllTextListItems` |
| 12.10 脚本 | `CreateScriptGroup` |
| 12.10 周期 / 12.11 计划任务 | `CreateCycles`, `CreatePlans` |
| 12.1/12.2/12.3 | `GetAllLinkers`, `CreateVarTableGroup`, `CreateGraphGroup`, `GetAllGraphNodes` |
| 6.2 设备 | `GetDeviceItem`, `GetDevicePortItems`, `RenameDevice` (renamed and renamed back) |
| 6.3 网络 | `GetNetworkInterfaces`, `GetCommuteInterfaces`, `GetSelectedInterFace`, `GetSelectedDeviceFilter`, `GetCommunicationTypes` |
| 14 诊断 | `GetDeviceList`, `GetCompileInfoFilter` |
| 7 项目管理 | `GetProjectTreeExportNodeItem` |
| 9 PLC | `GetHardwareNodes`, `GetAllTasks`, `GetOpenXmlExportNodeItems`, `GetPLCExportNodeItems`, `GetAllUserLibraries` |

**Newly broken / dangerous:**

| RPC | What happened | Verdict |
| --- | --- | --- |
| `CreateAlarmLevels` | called with a minimal payload (name/displayName/level) it **terminated iFA** - the process disappeared and port 9000 refused connections. The level record carries nested `activeColor`/`recoverColor`/`confirmColor` objects, so this is the same unvalidated-null story as `CreateVariable`. | `broken` - do not call without the full payload, and expect a restart if it fails |
| `ExportFormula` / `ImportFormula` | `NotImplementedException` ("The method or operation is not implemented") | `broken` - add these two to module 10's unimplemented list (配方 data has to move through the IDE) |
| `GetPLCopenXmlPath` | gRPC status 12 `UNIMPLEMENTED` | `broken` - another entry for module 10 |
| `GetAllPlans` / `GetAllCycles` | twice: `ExImportStrategy::exportAPI: execute fail` - the read path internally exports and that fails | `broken` (the `CreatePlans` / `CreateCycles` side works, so the data can be written but not read back through the API) |
| `ExportScript` / `ImportScript` | `30005 系统内部错误`, with a script *group* as the target and no real script file | `untested` - needs a genuine script file; the file format is not documented in the manual |

**Parameter problems on our side (not defects), still to be retried:**

* `CreateRecords` - `type = 0` is rejected: `Invalid enum integer value: 0 for enum type RecordType`;
  try 1/2/3.
* `CreateTextLists` - `selectItem = ""` gives `Input string was not in a correct format`; try `"0"`.
* `GetDeviceFingerprint` / `GetDeviceLicenseReq` - the request fields are `device_code` / `sn_code`,
  not `deviceId`; feed a code from `GetDeviceList`.
* `CreateProgramGroup` - `20012 父节点必须是编程节点或者文件夹！` with the PLC root as parent;
  pass a real program node id and it should work.
* `BindVarToIOChannel` (`20045 通过模块名称找不到对应的模块`) and `CreateAndBindAxisToServo`
  (`20038 通过伺服名称找不到对应的伺服`) - correct validation errors; both need real IO/servo
  hardware in the device tree, so they stay `untested` until such a project exists.

The probe list also deliberately skips `CreateLinker`, `CreateLink`, `ChangeHMINetWorkToDefault`,
the `AddInputOutputModule` family and `ImportObjectByText`; pass `-IncludeRisky` only when a restart
of iFA is acceptable.

### Round 2 and 3 - the corrections

`tools/probe-round2.ps1` (report `analysis/unverified-probe-round2-20260915-2217.md`) fixed the
parameter mistakes and re-checked the round-1 data. Corrections and new facts:

| Item | Round-1 verdict | Round 2/3 verdict |
| --- | --- | --- |
| `CreateAlarmLevels` | killed iFA with `name/displayName/level` | **works** with a complete payload - `activeColor`/`recoverColor`/`confirmColor` are mandatory nested objects. The crash was the missing-null pattern again, not a broken RPC |
| `GetAllPlans` / `GetAllCycles` | "read path fails" | **works** - round 1 hit the exporter while the objects were still unsaved. Read them after a save |
| `CreateRecords` | `type = 0` rejected | `type` 1 or 2 with **`strategy = 1`** (0 is invalid) creates a record; note iFA already ships `操作记录_1` (type 3) |
| `CreateTextLists` | `selectItem = ""` -> format error | `selectItem = "0"` **works**; `CreateTextListItems` + `GetAllTextListItems` verified (note: iFA resolves item text through a text-resource id, not the literal string) |
| `CreateVarTable` / `GetVarTable` | unverified / "NRE" | both **work** - `CreateVarTable {deviceId,parentId,name}` returns the new node id, `GetVarTable {deviceId,nodeId}` reads it back |
| `CreateVarTableGroup` | "NRE" | **works** with a valid parent (`CreateVarTable` above proves the family is fine; the old note came from a bad `parentId`) |
| `CreateProgramGroup` | `20012` | **works** with the real program-manager node (`Get-IfaProgramManagerNode`) |
| `GetDeviceFingerprint` / `GetDeviceLicenseReq` | `Unknown field` | field is `device_code` (fingerprint) and `device_code`+`sn_code` (licence); licence answers `success:false` with no device attached |
| `CreateDiscreteAlarms` / `CreateAnalogAlarms` | reported success | **still suspicious**: they return `code 0 / data true` but `GetDiscreteAlarms` / `GetAnalogAlarms` stay empty afterwards, even with an alarm group, a level and a variable present. Treat as "accepts and drops" until someone reproduces a working payload |

### RPCs that open IDE dialogs (do not call unattended)

`BeforeDownloadData` and `DeviceOnline` do not answer politely when no device is present: each
blocked for ~45 s and then made the IDE open its **设备扫描** window (a WPF window titled
`设备扫描`, which a human has to cancel - `SC_CLOSE` closes it, which means "cancel").

So the online/download family (`DeviceOnline`, `DeviceOffline`, `BeforeDownloadData`,
`DownloadData`, `HMICompileDownload`, `ScanDevice*`) is **interactive**: with real hardware on the
network it presumably works, without it the IDE ends up with a modal dialog. Keep them out of
unattended runs, and if you must call them, pass a short `-TimeoutSec` and expect the dialog.

### Round 4 - `ConnectHMIToPLC` is safe (the linker family is not uniformly broken)

`ConnectHMIToPLC {hmiName, plcName}` answered `code 0` in **1.8 s**, iFA stayed up, and the HMI grew
a real linker. Read it back with `GetAllLinkers`:

```json
[{ "name": "Connection_1", "linkerType": 2, "deviceName": "PLC_1",
   "driver": "汇川技术,InovanceEtIPDev,EtherNet/IP Tags,ProtocolEip,DriveEIP",
   "address": -1, "isActive": true, "readLen": 1994,
   "ethernetInfo": { "ipAddress": "127.0.0.1", "port": 44818, "connectTimeout": 3000 } }]
```

Notes:

* it is a **DeviceSystem** RPC, not an OpenApiView one - the View service has no such method;
* it fills in the whole driver/ethernet structure itself, which is exactly what `CreateLinker` (the
  full-object form) fails to do - that one killed iFA. So: link an HMI to a PLC with
  `ConnectHMIToPLC`, and never hand-build a linker;
* the defaults point at `127.0.0.1:44818` (EtherNet/IP over loopback). Change the address
  afterwards in the IDE, or accept it for a simulation;
* after linking, the HMI data check reports only the usual "fresh HMI" issues (start page, LAN
  IP/subnet) - the linker adds no new errors.

## Full-surface test 2026-09-16 - what the three suites prove

The plugin is now covered by three suites, and the split matters when judging a green run:

| Suite | Scope | Result (2026-09-16) |
| --- | --- | --- |
| `ifa.ps1 selftest` | 37 checks: shipped assets, protocol drift against a fresh descriptor dump, every read family, the verified writes, delete round-trips, name/GUID resolution, snapshot create/list, known-broken calls | all PASS / expected business failures |
| `tools/selftest-hmi-objects.ps1` | 26 checks: HMI object writes (alarms, records, text lists, plans, cycles, var tables, script group, linker) + device commands | 26/26 ok |
| `tools/fulltest.ps1` | 81 steps: discovery, all reads, PLC authoring (PRG/FB/method/action/FUN/DUT/GVL/task), the page lifecycle (blank/spec/export/import/template), compile, snapshot, export, accept | 81/81 ok on the installed copy |

### Coverage, not "no bugs"

Against the 224 RPCs the live server advertises, the plugin wraps roughly 95; the remaining 129 are
listed, grouped and ordered in `ROADMAP.md`. The suites prove that everything *wrapped* behaves as
documented - they say nothing about the 129 that were never called.

### Defects this round found and fixed (all in the plugin, all now guarded by a test)

| Defect | Symptom |
| --- | --- |
| Half of the `logic` commands ignored the documented "name or guid" | `logic body/pou/gv-get/gv-set/method/action/import` answered `20002 无效的参数`, or the misleading "not an ST POU" |
| `hmi page-import` demanded `-Out` while its own message said "-Out is unused" | the documented `hmi page-import -File <folder>` could never work |
| `snapshot restore` closed the project with `isSave=false` | on a modified project iFA raises its save prompt, the RPC blocked for its whole 120 s deadline and the project stayed open |
| **`snapshot restore` reported success while copying nothing** | robocopy prints `ERROR 5 Access is denied` and still returns exit code 0; the old "exit < 8 = ok" check passed. Now `Test-IfaRobocopySuccess` scans the output and is unit-tested |
| `hmi var-add` left numeric ranges empty | the HMI verifier reports 无法找到上限绑定变量信息 and one such variable fails the whole HMI compile; ranges now default to the data type's bounds |
| `logic doc-set` / `logic import` require a *complete* ST document | fragments answer 20013/20016 with no explanation; both now carry an actionable hint |
| `logic attach` only knew EtherCAT tasks | `20032 查找EtherCATTask失败` on a standard project; it now falls back to rewriting the task's POU list |
| The plugin could create but never delete | `DeleteLogicNode`, `DeleteViewNode`, `DeleteVariable`, `DeleteAlarmGroup/Level`, `DeleteRecords` were unused, so every automation run leaked objects - added `logic delete`, `hmi delete -Kind <8 kinds>`, `hmi node-delete`, `hmi var-delete` |

### iFA-side limits confirmed this round

* `DeleteTextLists` **and** `DeleteTextListItems` answer `30013 删除的项不存在` for lists that exist and
  have items - text lists can only be removed in the IDE (`selftest` pins this as a known-broken
  check so a future fix shows up as CHANGED);
* a compile with errors makes iFA raise its own `编译` dialog while the API also returns the error
  list. Other failures measured (delete 30013, unknown model, unknown RPC) do not pop anything up;
* `snapshot restore` copies files itself, so it needs a process allowed to write to the solutions
  folder - a sandboxed session must run it escalated, and it now fails loudly when it cannot;
* the HMI verifier keeps reporting the same 5 unavoidable errors on a fresh HMI (empty start page,
  LAN1/LAN2 IP and subnet) - check your local iFA Evolution help system (run configuration) and
  module 11 §11.13.1 for background.

## Rounds 5-9 (2026-09-16, later the same day) - what changed in the matrix

The engine work (P1-P6) and then the combination layer (P7), unattended reliability (P8) and the
deliverables (P9) moved several rows of the tables above. Everything here was measured on a live iFA,
and each item is covered by a suite or a tool that can be re-run.

| Capability | Before | Now |
| --- | --- | --- |
| Requirement in, deliverable out | aspirational | `blueprint -File plan.json` runs solution → devices → logic → tasks → HMI recipes → compile → export → accept from one plan. Three shipped plans were each run from scratch: 14 steps, 0 failures, PLC build 0 errors, acceptance 6/6 |
| HMI device creation | "cannot be created" (10.3.2 corrected it, the matrix had not) | `devices add -Model IT9156E -DeviceType 1` → iFA builds the whole View tree |
| HMI screens | "cannot be generated" | page-file channel + 14 recipes, and now `hmi page-shot` / `export` also emit a PNG per page (redrawn from the page file - no screenshot route exists) |
| Start page | open | still IDE-only; `hmi net-default` closed the other half of that error pair. `blueprint` carries `compile.allowHmiIssues` for exactly this |
| Error answers | numeric codes | every business code the references mention has an actionable hint (`explain`), guarded by the `error-code-hints` self-test check |
| Deliverables | ST, JSON, PLCopen XML, Markdown | plus `tables.xlsx` (8 sheets), `tables\*.csv` (UTF-8 BOM), `pages\*.png`, and an `acceptance-report.docx` (+ `.md`, and `.pdf` when Word is present) - all written by the plugin itself, with no Office, Python or image library required |
| Restarting a wedged IDE | manual, needs a UAC click each time | `restart-ifa.ps1` registers one scheduled task (one UAC prompt, ever) and then restarts silently; `tests-selfheal.ps1` verifies the recovery |
| `10014 获取资源失败` wedge | "close the project or restart iFA" | `Invoke-IfaCall` recognises the signature (the code **and** the IDE shell still showing a project), restarts iFA, waits until it really accepts a project, reopens the remembered solution and re-issues the call - once per process, with a 10-minute cooldown |
| Transport failures | a stale pooled connection after an iFA restart failed the next call | retried (≤3, with backoff and a rebuilt connection) - but a **deadline is never retried**, because the request may still be running inside iFA |
| iFA's modal dialogs during unattended runs | a human had to click | `popup-watch.ps1` answers them (RETURN → ESCAPE → SC_CLOSE) when the IDE's shell window is disabled, which is the measured signature of "a modal is blocking"; it never touches the shell window, and it follows iFA across a restart |
| Sheet 30013 / Save-As / folder-vs-`.fasln` | scattered notes | consolidated in `10-known-limitations.md` §10.7 with the measurements behind each |

Current suite totals: **`selftest` 40 checks, `selftest-hmi-objects.ps1` 26 checks, `fulltest.ps1`
135 steps** (all against the installed plugin copy), plus `test-selfheal.ps1` and
`test-popup-watch.ps1` as focused tools. `tools/run-all-tests.ps1 -IncludeSelfHeal` runs all four and
prints one verdict.
