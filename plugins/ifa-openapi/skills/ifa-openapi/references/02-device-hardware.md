# Module 2 — Device and hardware configuration

Service: `DeviceSystem.v1.IDeviceSystemService` (64 RPCs, proto package `DeviceSystem.v1`)

This is the largest service and covers everything the *Device* / *Network configuration* views of
the IDE do: building the device tree, populating racks and couplers, wiring ports together,
scanning the network for real hardware, compiling, downloading, flashing and licensing.

Most RPCs address a node by one of three identifiers:

| Identifier | Meaning | Where to get it |
| --- | --- | --- |
| `deviceId` | guid of a device node | `GetDeviceItems`, `GetAllDeviceInfos`, `GetPlcs`, `GetHmis` |
| `plcName` / `deviceName` | human name, e.g. `PLC_1` | `GetDeviceItems` (`name`) |
| `parentNodeId` / `parentDeviceId` | parent node, nil guid = solution root | `GetDeviceItems` (`identity`) |

## 2.1 Create, copy, rename and delete devices

| RPC | Key request fields |
| --- | --- |
| `CreateDevice` | `name`, `md5Code`, `parentNodeId` — create from a device template md5 |
| `CreateDeviceByTypeName` | `typeName`, `deviceName`, `deviceVersion`, `parentNodeId` — create by name |
| `DeleteDevice` | `deviceId` |
| `RenameDevice` | `name`, `deviceId` |
| `CopyDevice` | `deviceId` (then `PasteDevice` with the target `deviceId`) |
| `PasteDevice` | `deviceId` |
| `ReplaceDeviceType` | `deviceId`, `deviceTypeMd5Code` |
| `GetMd5CodeByDeviceName` | `deviceModel`, `deviceType` → `DeviceMD5Response.data` |
| `GetAllDeviceInfos` | empty → every device file in the project |
| `GetDeviceItems` | empty → the device tree as `Common.v1.DeviceItemInfo` |
| `GetDeviceItem` | `deviceName` → a single device |
| `GetDevicePortItems` | `deviceId` → the ports of that device |
| `OpenConfigurationView` | `deviceId` → focus the IDE on that device's configuration page |

```proto
message Common.v1.DeviceItemInfo {
  string identity = 1;    // == deviceId
  string name = 2;
  string deviceMD5 = 3;
  int32  diviceType = 4;  // sic: typo is in the protocol
  string rootDeviceId = 5;
  string description = 6;
}
```

## 2.2 Racks, modules and sub-devices

| RPC | Key request fields |
| --- | --- |
| `AddInputOutputModule` | `plcName`, `iOTypeName`, `count` |
| `AddInputOutputModuleOfCoupler` | same idea, for a coupler's I/O |
| `AddNetworkSlaveModule` | `plcName`, `portName`, `slaveTypeName`, `count` |
| `AddServoSystem` | `plcName`, `portName`, `servoTypeName`, `count` |
| `AddSubDevice` / `DeleteSubDevice` / `CopySubDevice` / `PasteSubDevice` | `deviceId` (and target ids) |
| `MoveSubDevice` / `InsertSubDevice` / `ExchangeSubDevice` | source and target node ids |
| `AssignPort` | `portId`, `parentDeviceId` |
| `UnAssignPort` | `portId` |
| `AddProtocolToPort` / `RemoveProtocolFromPort` | port id plus protocol type |
| `GetLinksByPort` | `portId` → `DeviceLinkItem` list |
| `CreateLink` | `sourcePortId`, `sourceProtocolType`, `targetPortId`, `targetProtocolType` |
| `DeleteLink` | link id |
| `ConnectHMIToPLC` | `hmiName`, `plcName` — the one-call way to wire HMI↔PLC |

```proto
message Common.v1.DeviceLinkItem {
  string sourceDeviceId = 1; string targetDeviceId = 2;
  string sourcePortId = 3;   string targetPortId = 4;
  string linkId = 5;         string linkName = 6;
  string sourceHomeDiviceName = 7; string targetHomeDiviceName = 8;
  int32  homePortType = 9;
}
```

## 2.3 Network discovery and connecting to real hardware

| RPC | Key request fields |
| --- | --- |
| `GetCommuteInterfaces` | empty → candidate network interfaces |
| `GetNetworkInterfaces` | empty → NIC details |
| `GetCommunicationTypes` | empty → supported communication types |
| `GetSelectedInterFace` | empty |
| `GetSelectedDeviceFilter` | `isSelectedDevice` |
| `ScanDevice` | `deviceId`, `selectedDeviceType`, `selectedInterFace` |
| `ScanAllDevice` | `selectedDeviceType`, `selectedInterPort` |
| `ScanDeviceByIP` | target IP |
| `CancelScanDevice` | empty |
| `ConnectDeviceByIp` | `deviceId`, `ipAdress` (sic), `port` |
| `FlashDevice` | `deviceId`, `ipAdress`, `port`, `isFlash` — **writes firmware/hardware state** |
| `GetDeviceList` | empty → `AuthDeviceInfo` list (`device_code`, `ip_address`, `mac_address`, `sn_code`, …) |
| `GetDeviceFingerprint` / `GetDeviceLicenseReq` / `ActiveDeviceLicense` / `ConfirmDevice` / `RemoveDeviceLicense` | device licensing flow; returns `license_req_code` |
| `SetDataItem` / `RemoveDataItem` | edit entries in the device data set |
| `SwitchToOtherAgent` | `index` — switch between running iFA instances/agents |

Discovery results come back as `Common.v1.ScanDeviceItem`:

```proto
message Common.v1.ScanDeviceItem {
  string deviceName = 1; string deviceType = 2; string serialNumber = 3;
  string iP = 4; int32 port = 5;
  bool isFlash = 6; bool isSubDevice = 7;
}
```

`isFlash == true` means the device still needs a firmware flash — that is the flag `FlashDevice`
consumes.

## 2.4 Compile

| RPC | Key request fields |
| --- | --- |
| `Compile` | `deviceId` |
| `CancleCompile` | empty (name typo is in the protocol) |
| `GetCompileInfoFilter` | empty → filter values for the compile log |
| `GetCompileInfo` | empty → `Common.v1.CompileInfoItem` list |
| `AICompile` | `deviceName` → AI-assisted compile |
| `Upload` | `ipAddress`, `port`, `sessionGuid` |

```proto
message Common.v1.CompileInfoItem {
  int32 id = 1; int32 parentID = 2; string name = 3;
  string type = 4; string info = 5; string dateTime = 6;
}
```

Compile is synchronous from the caller's point of view but can take minutes on a large project.
Always raise `-TimeoutSec`, then read `GetCompileInfo` for the log tree.

## 2.5 Download, upload and online state

| RPC | Key request fields |
| --- | --- |
| `DeviceOnline` / `DeviceOffline` | `deviceId` |
| `BeforeDownloadData` | `deviceId` → `ListDownloadItemResponse` |
| `DownloadData` | `repeated Common.v1.DownloadItem data` |
| `AfterDownloadData` | `repeated Common.v1.DownloadItem data` |
| `GetPLCopenXmlPath` | `deviceId` → path of the exported PLCopen XML |

```proto
message Common.v1.DownloadItem {
  string oriID = 1; string message = 2; string stage = 3; string State = 4;
  string actionDescribe = 5; repeated string actionDescribes = 6; string actionType = 7;
}
```

The download protocol is a three-step conversation: call `BeforeDownloadData` to get the item list,
send the user-confirmed selection back with `DownloadData`, then close with `AfterDownloadData`.
**Downloading writes to physical hardware** — confirm with the user before the first step.

## Recipes

Read the device tree:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/GetDeviceItems
pwsh -File scripts/ifa-grpc.ps1 call Project.v1.IProjectService/GetPlcs
```

Add a PLC by type and then an I/O module (illustrative type names — the real ones come from the
installed device repository; ask the user or read them back with `GetDeviceItems` after the IDE
creates one):

```powershell
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/CreateDeviceByTypeName `
  --json '{"typeName":"AM401","deviceName":"PLC_1","deviceVersion":"","parentNodeId":"00000000-0000-0000-0000-000000000000"}'
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/AddInputOutputModule `
  --json '{"plcName":"PLC_1","iOTypeName":"GL10-1600END","count":1}'
```

Scan the network, then inspect a result:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/GetCommuteInterfaces
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/ScanAllDevice --json '{"selectedDeviceType":0,"selectedInterPort":0}' --TimeoutSec 300
```

Bind an HMI to a PLC without touching ports manually:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call DeviceSystem.v1.IDeviceSystemService/ConnectHMIToPLC `
  --json '{"hmiName":"HMI_1","plcName":"PLC_1"}'
```

## Practical notes

## 2.6 Device-tree editing (added 2026-09-16, measured on a throwaway project)

`devices delete|copy|paste|replace-type|create-by-type|sub-*|port-*|protocol-*|links|link-delete|
data-set|data-remove` now wrap the editing half of `DeviceSystem`. What actually works on this
build, measured on a purpose-built `_ifa_devtest` project (never on a project worth keeping):

| Command | RPC | Measured result |
| --- | --- | --- |
| `devices copy -Id <guid>` | `CopyDevice` | works - fills iFA's device clipboard |
| `devices paste -Id <deviceGuid>` | `PasteDevice` | works - pastes a copy next to the source (`PLC_T1` -> `PLC_T1_1`) |
| `devices delete -Id <guid> -Force` | `DeleteDevice` | **works**, verified by re-reading the inventory. Refuses without `-Force` because deleting a device once took an unrelated PLC with it |
| `devices replace-type -Id <guid> -Model <sameModel>` | `ReplaceDeviceType` | works (verified `deviceMD5`), but only as a no-op: replacing with a *different* model answers `10019 设备类型替换失败` - and the first attempt raised iFA's `失败` modal and blocked the RPC for 150 s |
| `devices create-by-type -Model <typeName>` | `CreateDeviceByTypeName` | `10003 设备创建失败`; use `devices add -Model <model>` (`CreateDevice` + md5) instead |
| `devices sub-add` / `sub-insert` | `AddSubDevice` / `InsertSubDevice` | **code=2 server exception**, and the failed call still put devices into the tree. The command now diffs the inventory and deletes whatever the failed call added |
| `devices sub-delete/copy/paste/move/exchange` | ... | implemented, but not verifiable here: no sub-device can be created on this build to operate on |
| `devices protocol-add` | `AddProtocolToPort` | `10022 添加协议到端口失败` |
| `devices protocol-remove` | `RemoveProtocolFromPort` | not reachable (nothing can be added first) |
| `devices port-assign` | `AssignPort` | succeeds (re-assigning a port to its current owner) |
| `devices port-unassign` | `UnAssignPort` | `10032 取消端口分配失败` |
| `devices ports` / `links` | `GetDevicePorts`? no - `GetPortsByDevice` + `GetLinksByPort` | both work; a port row carries `portID`, `portType`, `portMD5`, `homeDiviceID` |
| `devices comm-interfaces` / `selected-interface` / `comm-types` / `compile-filter` | `GetCommuteInterfaces` / `GetSelectedInterFace` / `GetCommunicationTypes` / `GetCompileInfoFilter` | all work; `comm-types` returns `{3 以太网, 1 USB}`, `compile-filter` the severity filters |
| `devices data-set` / `data-remove` | `SetDataItem` / `RemoveDataItem` | take `device_code` + `sn_code` (from `GetDeviceList`, not from the project tree) and answer `{success, message}` instead of `{code, ...}` |
| `devices ai-compile -Name <deviceName>` | `AICompile` | takes the device *name*, returns `compileInfo` |

**Safety rules that came out of this pass:**

1. Device mutations belong in a **throwaway project**, and `snapshot create` comes first;
2. the module-addition family (`AddInputOutputModule`, `AddSubDevice`, ...) leaves debris on
   failure - the plugin now removes what a failed `sub-add`/`sub-insert` added, by diffing the
   inventory before and after;
3. run the popup watcher (`ifa.ps1 watch-popups register`) alongside device edits: `失败` modals
   from a rejected edit block the RPC until they are dismissed.

- Several request fields carry spelling mistakes inherited from the protocol (`ipAdress`,
  `diviceType`, `CancleCompile`, `AICompileRequset`). They are **required verbatim** — the JSON
  parser is strict. Run `describe <Message>` when in doubt.
- `plcName`-based RPCs (`AddInputOutputModule`, `AddServoSystem`, `AddNetworkSlaveModule`) take the
  device *name*, while `Compile`, `DeviceOnline` and the download RPCs take the *guid*. Mixing them
  up produces a business error, not a transport error.
- `GetDeviceList` reports discovered hardware with authorisation fields (`device_code`, `sn_code`,
  `feature_info_xml`); `GetDeviceItems` is the project tree. They are not interchangeable.
