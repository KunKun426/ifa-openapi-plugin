# 21 - Dangerous and interactive interfaces: what can be half-automated

Every RPC the OpenAPI exposes can be listed live with `ifa-grpc.ps1 methods` (or generated locally
to `references/07-method-index.md` via `scripts/dump-descriptors.ps1`), and module
[10](10-known-limitations.md) lists the ones that are broken. This file answers a narrower question
that comes up before letting anyone else drive the plugin: **for the operations that can move real
hardware, open a dialog or destroy data, what can a script do, what needs a human, and what is the
guard?**

The four verdicts used below:

| Verdict | Meaning |
| --- | --- |
| **safe** | called by the plugin today, with read-back verification |
| **guarded** | the plugin can call it, but only behind an explicit switch, a snapshot, or both |
| **half** | the API call works but something in the middle needs a human (a dialog, a physical device, a licence) |
| **no** | unusable from the API on this build, or a documented iFA-side failure |

## Destructive or irreversible

| Operation | RPC(s) | Verdict | What stands in the way | How to use it anyway |
| --- | --- | --- | --- | --- |
| Delete a device (takes its children with it) | `DeleteDevice` | **guarded** | once took an unrelated `PLC_1` with it | `devices delete -Force`; snapshot first (`snapshot create`), never batch device mutations |
| Replace a device type | `ReplaceDeviceType` | **half** | same-model works and verifies; a cross-model replace is refused (`10019`) | delete + re-add for a model change, or do it in the IDE |
| Close a project with unsaved work | `CloseProject` | **safe** | `isSave` decides; `isSave=false` raises the save prompt which blocks the RPC | the CLI always saves first (`project finish`) and refuses to save an empty model |
| Restore a snapshot (mirrors files over the solution) | `snapshot restore` | **guarded** | writes to the solutions folder itself, so a sandboxed session cannot do it; a failed copy used to report success | `snapshot restore -Id <id>`, run escalated; verified by reading back a marker file |
| Replace the whole program set from text | `ImportObjectByText` | **guarded** | it *replaces* every POU not in the text, stores `Body`/`EndBody` as part of the body and strips comments | prefer `logic body` / `logic new` / `logic import`; `logic bulk` warns and is only run in tests behind a snapshot |
| Delete text lists | `DeleteTextLists`, `DeleteTextListItems` | **no** | answer `30013 删除的项不存在` even for lists that exist | remove them in the IDE; cleanup tools exclude them on purpose |
| Kill iFA | `KillApp` (`ISentryResponseService`) | **no** | the service is not registered (gRPC 12) | `restart-ifa.ps1` (a process restart, not this RPC) |

## Device tree, modules and links

| Operation | RPC(s) | Verdict | What stands in the way | How to use it anyway |
| --- | --- | --- | --- | --- |
| Add an I/O / slave / servo module | `AddInputOutputModule`, `AddInputOutputModuleOfCoupler`, `AddNetworkSlaveModule`, `AddServoSystem` | **guarded** - `devices module-add -Force [-Kind module|coupler|slave|servo]` | iFA refuses every type name that can be discovered (`10004` / `10005` / `10006`), and a failure *can* leave an orphan rack behind | the command makes **one** attempt, snapshots first, compares the device list before/after and removes whatever appeared, then reports the code with its hint. Measured 2026-09-17: attempt → `10004 创建本地IO失败` → **nothing left** in either the device list or the hardware-node tree; the cleanup stays as the guard for the cases where debris does appear |
| Create a linker (HMI ↔ PLC connection) | `CreateLinker` | **no** - `devices link-create` refuses and says why | terminated `iFA.exe` once | `hmi link-plc`, which wraps `ConnectHMIToPLC` - the family is not uniformly broken |
| Create a generic link | `CreateLink` | **no** | no verification path, same crash history | do it in the IDE |
| Assign / unassign a port | `AssignPort` / `UnAssignPort` | **half** | `AssignPort` works, `UnAssignPort` answers `10032` - an API assignment is a one-way trip | plan the assignment before making it |
| Add a protocol to a port | `AddProtocolToPort` | **no** | `10022` for every discoverable driver, and the reverse call then has nothing to remove | configure in the IDE |
| Axis / I/O / library bindings | `CreateAndBindAxisToServo`, `BindVarToIOChannel`, `InstallUserLibrary`, `UninstallUserLibrary` | **half** | implemented, but each needs real hardware or a real library archive (`20036`, `20044`, `20055`, `20056` in a simulated project) | on a machine with the hardware/archive they are worth trying; the plugin wraps all four with read-back |

## Interactive: dialogs, scans and real hardware

| Operation | RPC(s) | Verdict | What stands in the way | How to use it anyway |
| --- | --- | --- | --- | --- |
| Scan the network for devices | `ScanDevice`, `ScanAllDevice`, `ScanDeviceByIP`, `CancelScanDevice` | **half** | iFA opens its own device-scan window and the RPC waits on it | run with `popup-watch.ps1` started (it answers the IDE's dialogs) and expect the scan result, not a silent call; on a machine with real devices, confirm the list before using it |
| Connect to a device by IP | `ConnectDeviceByIp` | **half** | touches the network and can change the IDE's online state | same as above; verify with `DeviceOnline` afterwards |
| Go online / offline | `DeviceOnline`, `DeviceOffline` | **half** | talks to real hardware | confirm the target IP first; these do not change the project, only the IDE's connection state |
| Download to a PLC | `BeforeDownloadData`, `DownloadData`, `AfterDownloadData` | **half** | writes to physical hardware through the IDE's own download dialog | compile to zero errors first, have the popup watcher running, and only ever do it with the machine in front of you |
| Upload from a PLC | `Upload` | **half** | reads from hardware, and can overwrite the open project's device configuration | snapshot first; prefer doing it in the IDE |
| Flash firmware | `FlashDevice` | **half** | rewrites device firmware; a wrong target bricks a device | no automation wrapper; handle in the IDE with the vendor's procedure |
| Licence and fingerprint | `GetDeviceLicenseReq`, `ActiveDeviceLicense`, `RemoveDeviceLicense`, `GetDeviceFingerprint`, `ConfirmDevice`, `SwitchToOtherAgent` | **half** | licence operations need the real device, and `SwitchToOtherAgent` is about *multiple iFA instances* | read-only `GetDeviceFingerprint` is safe; the rest are IDE operations |

## What this means for unattended runs

1. **Everything written above as "half" needs a person in front of the machine** - the API call may
   return fine, but the thing it does (scan, download, licence) is not verifiable from here.
2. **Never loop a device mutation.** The failures are not idempotent: they leave racks, power
   supplies and orphan modules behind. Snapshot first, mutate once, re-read `GetDeviceItems`.
3. **The popup watcher is what makes the dialog-bearing operations survivable.** Registered once
   (`watch-popups register`), the plugin starts it for `compile`, `hmi compile` and `blueprint`
   automatically, and any long manual operation can start it explicitly.
4. **The rest of the surface is safe by construction**: every write the plugin exposes is followed
   by a read-back, and every "accept-and-drop" family (discrete/analog alarms) is documented with
   the exit code that says it failed.
