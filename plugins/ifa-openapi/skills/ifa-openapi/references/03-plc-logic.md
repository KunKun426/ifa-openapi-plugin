# Module 3 — PLC logic programming

Service: `OpenApiLogic.v1.ILogicDeviceService` (73 RPCs, proto package `OpenApiLogic.v1`)

This is the module that turns a device tree into a running program. It covers program
organisation, POUs, structured-text units, data types, global variable tables, tasks, hardware
modules, axis/I/O binding, user libraries, and both PLCopen XML and raw ST source import/export.

Two different addressing styles appear here:

* **guid style** — `deviceId` + `nodeId` / `parentNodeId`, used by `Get*`, `Create*`, `Update*`.
* **name style** — `plcName` + `pouName` / `dutName` / `varName`, used by the convenience RPCs
  (`CreateSTPOUByName`, `AddVariableToDUTByName`, `ImportObjectByText`, …).

Get the PLC list first; almost everything else needs a `deviceId` from it.

## 3.1 Device discovery

| RPC | Request | Notes |
| --- | --- | --- |
| `GetAllLogicDevices` | `EmptyRequest` | All PLC devices. Returns `code 20001 获取PLC设备失败！` when the open solution has no PLC. |
| `GetLogicDeviceByName` | `ByNameRequest{name}` | |
| `GetLogicDeviceById` | `ByIdRequest{deviceId}` | |
| `GetLogicDeviceIdByName` | `ByNameRequest{name}` | → `ByStringResponse.data` |
| `GetLogicChildrenNodes` | `ByIdWithParentRequest` | `deviceId` + parent node → node tree |
| `DeleteLogicNode` | `ByIdsRequest{deviceId,nodeId}` | |

```proto
message OpenApiLogic.v1.ILogicDevice { string identity = 1; string name = 2; bool isOnline = 3; }
message OpenApiLogic.v1.ByIdRequest       { string deviceId = 1; }
message OpenApiLogic.v1.ByIdsRequest      { string deviceId = 1; string nodeId = 2; }
message OpenApiLogic.v1.ByNameRequest     { string name = 1; }
```

## 3.2 Program organisation

| RPC | Key request fields |
| --- | --- |
| `CreateProgramGroup` | `deviceId`, `parentNodeId`, `groupName` → new group guid |
| `GetProgramNodes` | `deviceId` → program node tree |

## 3.3 POUs and structured text

Every ST unit is a `ProgramUnit` plus a body. The enums used by all of them:

```proto
enum ProgramLanguage { default01 = 0; sT = 1; }
enum ProgramType     { default1 = 0; program = 1; functionBlock = 2; function = 3; }
enum ProgramAccess   { none = 0; public = 1; internal = 2; final = 3; }
enum VarsGroupType   { varUnknown = 0; localVars = 1; inOutVars = 2; inputVars = 3;
                       outputVars = 4; globalVars = 5; tempVars = 6; ExternalVars = 7; }
```

```proto
message ProgramUnit {
  string identity = 1; string name = 2;
  ProgramLanguage programLanguage = 3; ProgramType programType = 4;
  repeated VariablesGroup variablesGroups = 5;   // declares the interface + locals
  repeated AttributeMember attributes = 6;
  uint32 VarsGroupCount = 7; string Documentation = 8;
}
message Variable {
  string name = 1; string type = 2; IValue initialvalue = 4; string documentation = 5;
  string address = 6; bool isRetain = 7; bool isConstant = 8;
  SymbolType symbol = 9; repeated AttributeMember attributes = 10; string varType = 11;
}
```

| Unit kind | Create | Update | Get |
| --- | --- | --- | --- |
| Program (PRG) | `CreateSTProgram` | `UpdateSTProgram` | `GetSTProgram` |
| Function (FUN) | `CreateSTFunction` | `UpdateSTFunction` | `GetSTFunction` |
| Function block (FB) | `CreateSTFunctionBlock` | `UpdateSTFunctionBlock` | `GetSTFunctionBlock` |
| Action | `CreateSTAction` | `UpdateSTAction` | `GetSTAction` |
| Method | `CreateSTMethod` | `UpdateSTMethod` | `GetSTMethod` |

All `Create*` variants take `{ deviceId, parentNodeId, <unit> }` and return the new guid as a
string. All `Update*` variants take `{ deviceId, nodeId, <unit> }` and return a boolean. All
`Get*` variants take `{ deviceId, nodeId }`.

Name-based shortcuts:

| RPC | Key request fields |
| --- | --- |
| `CreateSTPOUByName` | `{plcName, pouType, pouName}` → `StPOUInfo{plcName,pouType,pouName,objGuid}` |
| `ReplaceStPOU` | `StPouTextRequest` — replace a POU body by text |
| `GetNodeItemXml` / `UploadNodeItemXmlInfo` | read/write a single node as PLCopen XML |

Note the field name in `STProgramUnitCreateRequest` is `sTFunction` (capital T), an artefact of the
original proto field name.

## 3.4 Data units (DUT) and data types

| RPC | Key request fields |
| --- | --- |
| `CreateDUTByName` | `DUTObjInfoRequest` → `DUTObjInfoResponse` |
| `AddVariableToDUTByName` | `{plcName, dutName, varName, varType}` |
| `DeclareDUTInPRG` | `DeclareInfoRequest` — declare a DUT instance inside a program |
| `BindVarToMCPower` | `BindVarInfoRequest{plcName,pouName,dutName,varName}` |
| `CreateAliasType` / `UpdateAliasType` / `GetAliasType` | alias types |
| `CreateEnumType` / `UpdateEnumType` / `GetEnumType` | enum types (`EnumMember`) |
| `CreateUnionType` / `UpdateUnionType` / `GetUnionType` | union types |
| `CreateStructType` / `UpdateStructType` / `GetStructType` | struct types (`StructMember`) |

## 3.5 Global variable tables

| RPC | Key request fields |
| --- | --- |
| `CreateGlobalVarsTable` | `{deviceId, parentNodeId, globalVarsTable}` → guid |
| `UpdateGlobalVarsTable` | `{deviceId, nodeId, globalVarsTable}` → bool |
| `GetGlobalVarsTable` | `{deviceId, nodeId}` → `GlobalVarsTableResponse` |

## 3.6 Tasks

| RPC | Key request fields |
| --- | --- |
| `CreateTask` | `{deviceId, parentNodeId, task}` → guid |
| `DeleteTask` | `{deviceId, nodeId}` |
| `GetAllTasks` | `ByIdRequest{deviceId}` → `TaskListResponse` |
| `AddPRGCallToEtherCATTask` | `{plcName, prgName}` → attaches a program to the EtherCAT task |

`Task` carries `TaskSettings`, `Watchdog`, `BusTask` and `TaskPou` sub-structures. Run
`describe OpenApiLogic.v1.Task` before building one.

## 3.7 Hardware modules, axes and I/O binding

| RPC | Key request fields |
| --- | --- |
| `GetHardwareNodes` | `ByIdRequest{deviceId}` → node tree |
| `GetModuleInfo` | `ByIdsRequest` → `ModuleInfoResponse` |
| `CreateModuleInfo` | `{deviceId, parentNodeId, moduleInfo}` → guid |
| `DeleteHardwareModules` | `ModuleIfoDeleteRequest` |
| `CreateAndBindAxisToServo` | `{plcName, axisName, axisType, servoName}` |
| `BindVarToIOChannel` | `{plcName, iOTypeName, channelName, varName}` |

## 3.8 User libraries

| RPC | Key request fields |
| --- | --- |
| `GetAllUserLibraries` | empty → `ListUserLibraryResponse` |
| `InstallUserLibrary` | `UserLibraryRequest{libPath}` |
| `UninstallUserLibrary` | `UninstallUserLibRequest{libName, version}` |

## 3.9 Import / export (PLCopen XML and ST source)

| RPC | Key request fields | Purpose |
| --- | --- | --- |
| `GetPLCExportNodeItems` | `GetPLCExportNodeItemsRequest` | nodes that can be exported |
| `GetOpenXmlExportNodeItems` | `ByIdRequest` | PLCopen XML export candidates |
| `GetOpenXmlExportNodeItemsHier` | `ByIdRequest` | hierarchical variant |
| `GetPlcNodeItemsToXml` | `ByIdRequest` | node tree as an XML string |
| `GetNodeItemXml` | `ByIdsRequest` | one node as XML |
| `UploadPLCNodeItemsXmlInfo` | `{deviceId, xmlString}` | import a whole PLC from XML |
| `UploadNodeItemXmlInfo` | `{deviceId, nodeId, xmlString}` | import one node |
| `GetNodeItemInfo` / `UploadNodeItemInfo` | `XmlWithPathRequest` | file-based variant |
| `ExportSTSourceFile` | `{deviceId, nodeId}` | ST source as a string |
| `ExportSTSourceFileWithRelated` | `{deviceId, nodeId}` | include related POUs |
| `ImportSTSourceFile` | `{deviceId, nodeId, stString}` | import ST source text |
| `ImportObjectByText` | `{plcName, objectTextList[], AddTaskPouList[]}` | import several ST objects at once |
| `GetNodeDocumentString` / `UploadNodeDocumentString` / `UploadNodeNewDocumentString` | documentation text per node |

`ImportObjectByText` is the highest-leverage RPC in this module: send real IEC 61131-3 ST source
for one or more units plus the list of POU names to attach to a task, all in one call.

## Recipes

Discover PLCs and their program tree:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/GetAllLogicDevices
pwsh -File scripts/ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/GetProgramNodes --json '{"deviceId":"<id>"}'
```

Create a function block and write its body:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/CreateSTFunctionBlock --json @'
{
  "deviceId": "<plc-guid>",
  "parentNodeId": "<group-guid>",
  "sTFunctionBlock": {
    "language": "sT",
    "type": "functionBlock",
    "access": "public",
    "body": "IF Start THEN\n  Counter := Counter + 1;\nEND_IF;",
    "programUnit": {
      "name": "FB_Counter",
      "programLanguage": "sT",
      "programType": "functionBlock",
      "variablesGroups": [
        { "type": "inputVars",  "variables": [ { "name": "Start", "type": "BOOL" } ] },
        { "type": "outputVars", "variables": [ { "name": "Counter", "type": "INT" } ] }
      ]
    }
  }
}
'@
```

Import ST source from a file (avoids all the nested structures):

```powershell
$st = Get-Content -Raw .\MyLogic.st
pwsh -File scripts/ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/ImportObjectByText `
  --json (@{ plcName = 'PLC_1'; objectTextList = @($st); AddTaskPouList = @('PRG_Main') } | ConvertTo-Json -Depth 5)
```

Export a unit for review or for version control:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFileWithRelated `
  --json '{"deviceId":"<id>","nodeId":"<node-guid>"}' --OutFile .\export\PRG_Main.st
```

## Practical notes

## 3.10 What the 2026-09-16 pass added (P3 of ROADMAP.md)

Everything below was driven against a live project; the "measured" column is what the server
actually answered.

| Command | RPC | Measured |
| --- | --- | --- |
| `logic type-create\|type-get\|type-update -Kind alias\|enum\|union\|struct` | `Create/Get/Update{Alias,Enum,Union,Struct}Type` | all four create and read back. `Update*Type` rejects a payload without `identity` (`20013 无效的GUID`), so the command reads the type, merges the `-Spec` fields onto it and writes it back - a partial spec (one changed field) then works |
| `logic pou-new -Name <n> [-Argument PRG\|FB\|FUN]` | `CreateSTPOUByName` | works; returns `objGuid` |
| `logic gvl-create -Name <n>` | `CreateGlobalVarsTable` | works - a second variable table next to 默认变量表 |
| `logic node-doc-upload -Name <n> -File <st>` | `UploadNodeNewDocumentString` | works, but **the node name comes from the document**, not from `-Name`: uploading a document whose `PROGRAM` name already exists answers `20012 [Main]名称已存在！` |
| `logic method-get/set`, `logic action-get/set` | `GetSTMethod`/`UpdateSTMethod`/`GetSTAction`/`UpdateSTAction` | implemented; the payload is the whole Method/Action object |
| `logic pou-replace -Node <prg> -Variable <v> [-Format <type>]` | `ReplaceStPOU` | implemented |
| `logic device [-Name\|-Id]`, `logic device-id -Name`, `logic children [-Parent]`, `logic hardware-nodes` | `GetLogicDeviceByName/ById/IdByName`, `GetLogicChildrenNodes`, `GetHardwareNodes` | all work; `hardware-nodes` returns the port tree, `children` the node children |
| `logic libs` / `logic lib-install -File <archive>` / `logic lib-uninstall -Name <lib> [-Format <ver>]` | `GetAllUserLibraries`, `InstallUserLibrary`, `UninstallUserLibrary` | read works; install needs a real library archive (the command rejects a missing file itself); uninstall answers `20056 ... does not exist` for an unknown library |
| `logic module-info -Node <hardwareNode>` | `GetModuleInfo` | implemented; needs a *module* node - a port (LAN1) answers `20002 无效的参数` |
| `logic module-add -Name <n> [-Spec] [-Parent]`, `logic module-delete -Node <n> -Force` | `CreateModuleInfo`, `DeleteHardwareModules` | implemented; needs real hardware |
| `logic xml-tree [-WithRelated]` | `GetOpenXmlExportNodeItems(Hier)` | works; the flat form lists every node PLCopen XML export covers, `-WithRelated` the tree |
| `logic node-xml [-Out <file>]` | `GetNodeItemXml` | works; returns the **full PLCopen XML** of one node (types, body, path structure, objectId, deviceType) |
| `logic node-xml-set -Node <n> -File <xml>` | `UploadNodeItemXmlInfo` | works - a read → write round-trip of the same node compiles with 0 errors |
| `logic xml-node-export/-import -Node <n> -Out/-File` | `GetNodeItemInfo` / `UploadNodeItemInfo` | both work (this is the file-based channel of the same data) |
| `logic st-export -Node <n> [-WithRelated] [-Out]` | `ExportSTSourceFile(WithRelated)` | **works** on this build (`PROGRAM ... END_PROGRAM`), despite the module's older note calling the export family unreliable - the broken siblings are `ExportFormula` (HMI) and `GetPLCopenXmlPath` |
| `logic bind-io`, `logic axis-bind`, `logic mc-power-bind` | `BindVarToIOChannel`, `CreateAndBindAxisToServo`, `BindVarToMCPower` | implemented with parameter validation; without real hardware they answer `20045 通过模块名称找不到对应的模块` / `20038 通过伺服名称找不到对应的伺服`, which is a correct input error rather than a plugin failure |

One habit worth keeping: after editing a POU, `logic node-xml` is the cheapest way to see exactly
what iFA stores for it - it is the same document the IDE's PLCopen XML export produces.

- `GetAllLogicDevices` returning `code 20001` is normal for a solution that contains only HMIs.
  Report it rather than retrying.
- Enums are accepted either as names (`"sT"`, `"functionBlock"`) or as numbers (`1`, `2`) by the
  JSON parser. Names are clearer in generated code.
- Creation RPCs return the new node guid in `data` as a string. Capture it — the `Update*` and
  `Get*` calls need it.
- Compile and download live in module 2 (`DeviceSystem.v1`), not here. Authoring logic here and
  compiling there is the intended split.
- After a batch of logic edits, call `Project.v1.IProjectService/Save` so the user sees the change
  in the IDE and on disk.
