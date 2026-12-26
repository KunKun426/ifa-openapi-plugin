# Module 4 — HMI / view configuration

Services (proto package `OpenApiView.v1`):

| Service | RPCs | Purpose |
| --- | --- | --- |
| `OpenApiView.v1.IViewDeviceProtoService` | 64 | the whole HMI project |
| `OpenApiView.v1.IViewProtoService` | 1 | `CreateViewDevice` — create the HMI device itself |
| `OpenApiView.v1.IViewTemplateProtoService` | 1 | `CreateTypesGroup` — create the HMI type group |

Workflow order matters: create the HMI device (or use the one already in the project), then the
type group, then variable tables / linkers, then alarms, records, screens, cycles, plans, scripts
and text lists, and finally compile-and-download.

## 4.1 Device and node tree

| RPC | Request | Notes |
| --- | --- | --- |
| `CreateViewDevice` | `{deviceInfo, group}` | `DeviceInfo{identitymd5, deviceid, name, category}` + a parent `NodeItem` |
| `CreateTypesGroup` | `{name, parent}` | `parent` is a `NodeItem` |
| `GetViewDeviceIdByName` | `{deviceName}` | name → HMI device guid |
| `GetViewChildrenNodes` | `{deviceId, parentId}` | node tree under a parent |
| `DeleteViewNode` | `{deviceId, nodeId}` | |

`DeviceCategory` is an enum (`None = 0`, `Logic = 1`, `View = 2`, `Module = 3`, …); HMI devices use
the view category.

## 4.2 Variable tables and variables

| RPC | Key request fields |
| --- | --- |
| `CreateVarTableGroup` | `{deviceId, parentId, name}` |
| `CreateVarTable` | `{deviceId, parentId, name}` |
| `DeleteVarTableNode` | `{deviceId, nodeId}` |
| `GetAllVarTableNodes` | `{deviceId}` |
| `GetVarTable` | `{deviceId, nodeId}` |
| `QueryVariables` | `{deviceId, nodeId}` → the variables of one table |
| `CreateVariable` | `{deviceId, nodeId, varElement}` → `data` boolean |
| `DeleteVariable` | `{deviceId, nodeId, name}` |

```proto
message VariableElement {
  string name = 1;          string description = 2;   string dataType = 3;
  bool   isStruct = 4;      string alarmGroup = 5;    int32  length = 6;
  string linker = 7;        string plcTag = 8;        string address = 9;
  int32  addressMode = 10;  string samplingPeriod = 11;
  bool   byteConversion = 12; bool holdValue = 13;
  RangeValue highRange = 14; RangeValue lowRange = 15;
  LinearConversion linear = 16; string initialValue = 17;
  string linkerID = 18;     string srcDataTypeVersionGuid = 19;
}
```

`linker` is the name of the connection created in 4.3, and `plcTag` is the PLC-side tag the HMI
variable is bound to. Both are empty for an internal HMI variable.

## 4.3 Linkers (PLC connections)

| RPC | Key request fields |
| --- | --- |
| `CreateLinker` | `{deviceId, linkerItem}` |
| `DeleteLinker` | `{deviceId, name}` |
| `GetAllLinkers` | `{deviceId}` |

```proto
message Linker {
  string name = 1;            int32 linkerType = 2;
  string deviceName = 3;      string deviceDescription = 4;
  string driver = 5;          int32 address = 6;
  bool   isActive = 7;        int32 interval = 8;
  int32  readLen = 9;         int32 writeLen = 10;
  Extension extension = 11;   COMNetwork comNetwork = 12;
  EthernetInfo ethernetInfo = 13;  ComInfo comInfo = 14;
  VerificationSet verificationSet = 15;  USBInfo usbInfo = 16;
  TagGroup tagGroup = 17;
}
```

For an ordinary Ethernet HMI↔PLC link, fill `name`, `linkerType`, `deviceName`, `driver` and the
`ethernetInfo` block. Run `describe OpenApiView.v1.EthernetInfo` for the address fields.

If you only need the HMI talking to a PLC, `DeviceSystem.v1.IDeviceSystemService/ConnectHMIToPLC`
(module 2) is a one-call shortcut that does not require building a `Linker` by hand.

## 4.4 Alarms

| Group | Create | Delete | Get |
| --- | --- | --- | --- |
| Alarm groups | `CreateAlarmGroups` | `DeleteAlarmGroup` | `GetAllAlarmGroups` |
| Alarm levels | `CreateAlarmLevels` | `DeleteAlarmLevel` | `GetAllAlarmLevels` |
| Discrete alarms | `CreateDiscreteAlarms` | `DeleteDiscreteAlarms` | `GetDiscreteAlarms` |
| Analog alarms | `CreateAnalogAlarms` | `DeleteAnalogAlarms` | `GetAnalogAlarms` |

Create variants take `{deviceId, listAlarmGroup[]}` (batch — send the whole list in one call).
`AlarmsGroup` carries `AlarmColorDef`; `DiscreteAlarm` / `AnalogAlarm` carry their own delete
companions (`DiscreteAlarmDelete`, `AnalogAlarmDelete`) used by the delete RPCs.

## 4.5 Data records

| RPC | Key request fields |
| --- | --- |
| `CreateRecords` | `{deviceId, listRecord[]}` of `Record` |
| `DeleteRecords` | `{deviceId, listRecord[]}` of `RecordDelete` |
| `GetAllRecords` | `{deviceId}` |

## 4.6 Screens and screen symbols

| RPC | Key request fields |
| --- | --- |
| `CreateGraphGroup` | `{deviceId, name}` |
| `CreateGraph` | `{deviceId, parentId, name}` |
| `CreateGraphByName` | `{deviceName, parentName, name}` |
| `DeleteGraph` | `{deviceId, nodeId}` |
| `GetAllGraphNodes` | `{deviceId}` |
| `ExportGraphPage` | `{deviceId, name, folderPath}` | writes a screen file to disk |
| `ImportGraphPage` | `{deviceId, parentId, filePath}` |
| `CreateGraphSymbol` | `{deviceName, screenName, name, version}` |
| `SetGraphSymbolVariable` | `{deviceName, screenName, name, plcName, prgName, dutName}` |
| `CreateVarAndPublish` (RPC `GraphSymbolCreateVarAndPublish`) | `{deviceName, plcName, dutName, name, version}` |
| `BindVariableToPixel` | `{deviceId, graphicName, varName, pixelName}` |
| `ImportGraphSymbol` | `{deviceId, graphSymbolFilePath}` |

`ExportGraphPage` / `ImportGraphPage` are the practical route for moving screens between projects,
because they avoid describing every element as JSON.

## 4.7 Cycles, plans, scripts and text lists

| Feature | Create | Delete | Get |
| --- | --- | --- | --- |
| Cycle scripts | `CreateCycles` | `DeleteCycles` (`listCycleName[]`) | `GetAllCycles` |
| Scheduled plans | `CreatePlans` | `DeletePlans` (`listPlan[]` of `PlanName`) | `GetAllPlans` |
| Script groups | `CreateScriptGroup` | — | — |
| Script import/export | `ImportScript` | — | `ExportScript` |
| Text lists | `CreateTextLists` | `DeleteTextLists` | `GetAllTextLists` |
| Text list items | `CreateTextListItems` | `DeleteTextListItems` | `GetAllTextListItems` |

`CreateTextListItems` takes `{deviceId, testListName, listTextListItem[]}` — note the field really
is spelled `testListName`.

## 4.8 Whole-node import / export, formulas, compile and download

| RPC | Key request fields | Purpose |
| --- | --- | --- |
| `GetExportNodeItems` | `{deviceId}` | nodes that can be exported |
| `ExportNodeDataToFile` | `{deviceId, nodeId, filePath}` | export a node's data to a file |
| `ImportNodeDataFromFile` | `{deviceId, nodeId, filePath}` | import it back |
| `ExportFormula` / `ImportFormula` | `{deviceId, filePath}` | bulk formula transfer |
| `HMILinkPLCAndCompileDownload` | `{hmiName, plcName, plcIPAddress, hmiIPAddress}` | link, compile and download in one call |
| `HMICompileDownload` | `{hmiName, hmiIPAddress}` | compile and download an already-linked HMI |
| `ChangeHMINetWorkToDefault` | `{deviceName}` | reset the HMI network settings |

## Recipes

Locate the HMI device and list its variable tables:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/GetViewDeviceIdByName --json '{"deviceName":"HMI_1"}'
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/GetAllVarTableNodes --json '{"deviceId":"<hmi-guid>"}'
```

Create a variable table and a variable bound to a PLC tag:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/CreateVarTable `
  --json '{"deviceId":"<hmi-guid>","parentId":"<group-guid>","name":"VT_Main"}'
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/CreateVariable `
  --json '{"deviceId":"<hmi-guid>","nodeId":"<vtable-guid>","varElement":{"name":"Start","dataType":"BOOL","linker":"Linker_1","plcTag":"PLC_1.PRG_Main.Start"}}'
```

Create a screen and export it:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/CreateGraphByName `
  --json '{"deviceName":"HMI_1","parentName":"Screens","name":"MainScreen"}'
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/ExportGraphPage `
  --json '{"deviceId":"<hmi-guid>","name":"MainScreen","folderPath":"D:\\export"}' --TimeoutSec 300
```

Compile and download the HMI (long-running; confirm with the user first — this writes to the
panel):

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiView.v1.IViewDeviceProtoService/HMICompileDownload `
  --json '{"hmiName":"HMI_1","hmiIPAddress":"192.168.1.89"}' --TimeoutSec 900
```

## Practical notes

## 4.9 What the 2026-09-16 pass added (P4 of ROADMAP.md)

The delete half of the View service is now wrapped, which is what makes an automation run
repeatable instead of accumulating objects:

| Command | RPC | Measured |
| --- | --- | --- |
| `hmi delete -Kind graph -Node <page>` | `DeleteGraph` | works, verified against the HMI tree |
| `hmi delete -Kind cycle -Name <n>` | `DeleteCycles` | works. **`listCycleName` is a repeated field** - a bare string makes the JSON parser answer "Repeated field value was not an array" |
| `hmi delete -Kind plan -Name <n>` | `DeletePlans` | works; `listPlan` is repeated too, so the payload is `[{ name }]` |
| `hmi delete -Kind discrete-alarm / analog-alarm` | `DeleteDiscreteAlarms` / `DeleteAnalogAlarms` | the request shape is right (verified: the server no longer rejects it) but the alarms themselves do not exist on this project - iFA drops them at creation time. `triggerMode` is an enum the schema does not expose, so it is sent only when the caller passes `-Level`; the default value 4 is rejected with `Invalid enum integer value: 4 for enum type DiscreteTriggerMode` |
| `hmi delete -Kind linker -Name <n>` | `DeleteLinker` | works |
| `hmi graph-nodes`, `hmi children -Node <parent>` | `GetAllGraphNodes`, `GetViewChildrenNodes` | both work; `GetAllGraphNodes` lists the *screens*, a new group appears under 画面 |
| `hmi graph-group-add`, `hmi vartable-group-add` | `CreateGraphGroup`, `CreateVarTableGroup` | both work and are verified through the child list |
| `hmi device-id -Name <hmi>` | `GetViewDeviceIdByName` | works |
| `hmi linkers` | `GetAllLinkers` | works (also tolerates the empty-list throw) |
| `hmi net-default -Hmi <name>` | `ChangeHMINetWorkToDefault` | **risky — prefer setting LAN IP/subnet in the IDE**: on a fresh page-less HMI it clears the four `LAN1/LAN2 IP地址/子网掩码为空` errors, but subsequent page operations can leave `devicedata.ldb` with an empty `HMIEntity` store (see `11-hmi-page-format.md` §11.13.1 and `10-known-limitations.md` summary) |
| `hmi script-export -Name <script> -Out <file>` / `hmi script-import -Name <script> -File <f> [-Node <parent>]` | `ExportScript` / `ImportScript` | implemented; the export writes a file, the import needs the script's parent node (defaults to 脚本) |
| `hmi formula-import -File <archive>` | `ImportFormula` | implemented - note that its sibling `ExportFormula` is broken (`business-fail:2`), so a formula archive has to come from the IDE |
| `hmi download -Text <panel IP> [-Plc <plc> -Model <plcIP>] -Force` | `HMICompileDownload` / `HMILinkPLCAndCompileDownload` | implemented; compiles and pushes to a real panel, so `-Force` is required |
| `hmi symbol-add / symbol-bind / symbol-publish / pixel-bind / symbol-import` | `CreateGraphSymbol`, `SetGraphSymbolVariable`, `GraphSymbolCreateVarAndPublish`, `BindVariableToPixel`, `ImportGraphSymbol` | implemented. This family has crashed iFA before (`BindVariableToPixel` was one of the broken writers), so treat it as guarded: snapshot first and expect `30005`/`30012` style refusals |

**Reading a list that became empty throws.** After the last cycle (or plan, text list, ...) is
deleted, the server's export strategy fails instead of returning `[]`:

```
code=2 ExImportStrategy::exportAPI: execute fail. errorInfo:Execute export failed.
```

`hmi cycles` / `plans` / `records` / `textlists` now report an empty list in that case - it is an
empty list, and there is nothing the caller can do about the server's serialiser.

`tools/cleanup-scratch.ps1` uses all of this to remove what a test run leaves behind; on 2026-09-16 it
deleted 151 accumulated objects from the scratch project (50 cycles, 50 plans, 24 alarm groups, 25
alarm levels, 2 folders) in one pass. Records and text lists still cannot be cleaned up: their
delete RPCs are broken (`DeleteTextLists` answers `30013`, `DeleteRecords` is device-wide).

- Field names here are inconsistent by design: some messages use `parentId`, others `parentName`,
  others a nested `NodeItem parent`. Always confirm with `describe` before a batch of calls.
- `CreateVariable` takes the table's guid in `nodeId`; `CreateVarTable` takes the *group's* guid in
  `parentId`. Mixing them returns a business error.
- Batch create RPCs (`CreateAlarmGroups`, `CreateRecords`, `CreateTextLists`, `CreateCycles`,
  `CreatePlans`) accept a list and are much faster than looping one element at a time.
- The RPC `GraphSymbolCreateVarAndPublish` does not match its request name
  (`CreateVarAndPublishRequest`). Use the RPC name, not the message name, when calling.
- `ImportGraphPage` and `ImportNodeDataFromFile` read from disk, so the file must already exist on
  the machine running iFA — not on a remote host.
