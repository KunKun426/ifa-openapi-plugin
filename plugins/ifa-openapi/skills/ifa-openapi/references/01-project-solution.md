# Module 1 — Project and solution

Service: `Project.v1.IProjectService` (20 RPCs, proto package `Project.v1`)

Everything in iFA hangs off a *solution* (`*.fasln`). The IDE works on exactly one open solution
at a time, and most other services (`DeviceSystem`, `OpenApiLogic`, `OpenApiView`) fail with a
business error until a solution is open. This module is therefore the entry point for every
workflow.

## RPCs

| RPC | Request | Response | Notes |
| --- | --- | --- | --- |
| `HasActiveProject` | `EmptyProjectRequest` | `Common.v1.BoolResponse` | `data == true` when a solution is open. Cheapest possible health check. |
| `Open` | `OpenProjectRequest` | `SolutionInfoResponse` | `solutionPath` is the absolute path of a `*.fasln` file. |
| `CreateStandardProject` | `CreateProjectRequest` | `SolutionInfoResponse` | `slnFolder`, `slnName`, `author`, `description`. |
| `CreateLibProject` | `CreateLibRequest` | `SolutionInfoResponse` | Library variant: `libSlnFolder`, `libSlnName`, `author`, `description`. |
| `Save` | `SaveProjectRequest` | `SolutionInfoResponse` | `savePath`; pass the existing solution path to save in place. |
| `CloseProject` | `CloseProjectRequest` | `Common.v1.BoolResponse` | `isSave` is a string, e.g. `"true"` / `"false"`. |
| `GetSolutionSummary` | `EmptyProjectRequest` | `ResourceSummaryResponse` | The richest overview: metadata, product versions and root resources. |
| `GetResourceSummaryreturns` | `EmptyProjectRequest` | `Common.v1.BoolResponse` | ⛔ **not implemented** (gRPC status 12). Oddly named leftover. |
| `GetProjectResourceGroup` | `EmptyProjectRequest` | `GetProjectResourceGroupResponse` | Root `Common.v1.NodeItem` tree of the project explorer. |
| `GetProjectTreeAllNodeItem` | `EmptyProjectRequest` | `ProjectNodeItemResponse` | Full node tree. |
| `GetProjectTreeExportNodeItem` | `EmptyProjectRequest` | `ProjectNodeItemResponse` | Only nodes that can be exported. |
| `CreateFolderNode` | `CreateFolderNodeRequest` | `ProjectNodeItemResponse` | `businessId`, `deviceId`, `parentNodeId`, `folderName`. |
| `CreateResourceGroup` | `CreateResourceGroupRequest` | `Common.v1.DeviceGroupItemResponse` | `group` name plus an optional parent `DeviceGroupItem`. |
| `GetRootDevices` | `EmptyProjectRequest` | `Common.v1.BoolResponse` | ⛔ **not implemented** (gRPC status 12). |
| `GetDeviceDataSet` | `EmptyProjectRequest` | `Common.v1.BoolResponse` | ⛔ **not implemented** (gRPC status 12). |
| `GetDevicePorts` | `EmptyProjectRequest` | `Common.v1.BoolResponse` | ⛔ **not implemented** (gRPC status 12). |
| `GetProtocols` | `EmptyProjectRequest` | `Common.v1.BoolResponse` | ⛔ **not implemented** (gRPC status 12). |
| `GetDeviceLogicalLinks` | `EmptyProjectRequest` | `Common.v1.BoolResponse` | ⛔ **not implemented** (gRPC status 12). |
| `GetPlcs` | `EmptyProjectRequest` | `Common.v1.ListDeviceFileInfoResponse` | Every PLC device in the solution. |
| `GetHmis` | `EmptyProjectRequest` | `Common.v1.ListDeviceFileInfoResponse` | Every HMI device in the solution. |

> Those five loaders all return gRPC status 12, so the model is never loaded that way. Device data
> comes from `DeviceSystem.v1` (`GetDeviceItems`, `GetAllDeviceInfos`) instead — and only once iFA
> has initialised its business modules. See `10-known-limitations.md` and run `doctor`.

## Payload shapes

```proto
message OpenProjectRequest   { string solutionPath = 1; }
message SaveProjectRequest   { string savePath     = 1; }
message CloseProjectRequest  { string isSave       = 1; }
message CreateProjectRequest { string slnFolder = 1; string slnName = 2; string author = 3; string description = 4; }

message SolutionInfoResponse { int32 code = 1; string message = 2; Common.v1.SolutionInfo data = 3; }
message Common.v1.SolutionInfo {
  string name = 1; string path = 2; string creater = 3;
  string description = 4; string createTime = 5; string modifiedTime = 6;
}

message ResourceSummaryResponse { int32 code = 1; string message = 2; Common.v1.ResourceSummary data = 3; }
message Common.v1.ResourceSummary {
  repeated Common.v1.iFAProduct      ProductsField  = 1;   // name + version of each installed iFA product
  Common.v1.SolutionHead             HeadField      = 2;   // iFAVersionField, Name, SlnPath, Auther, dates, SlnType
  Common.v1.SolutionResources        ResourcesField = 3;   // RootInfos[] + ElementRelation[]
}

message Common.v1.RootElement {
  string elementIDField = 1;   // node guid
  string nameField      = 2;   // device name, e.g. HMI_1
  int32  bsnsIDField    = 3;   // business id, 4 = HMI
  int32  typeField      = 4;
  string contextField   = 5;   // JSON blob: ParentId, Id, Business, DeviceType{Type,Id,Version}, Name, ObjectID, ...
}

message Common.v1.NodeItem {
  string identity = 1; string name = 2; string description = 3;
  int32  type = 4; repeated Common.v1.NodeItem children = 5;
  uint32 businessID = 6; string deviceId = 7;
}

message Common.v1.DeviceGroupItem {
  string Identity = 1; string sName = 2; string DeviceId = 3;
  int32  Type = 4;     string Description = 5;
}
```

## Recipes

Ask what the user is working on:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call Project.v1.IProjectService/HasActiveProject
pwsh -File scripts/ifa-grpc.ps1 call Project.v1.IProjectService/GetSolutionSummary
```

Real output from a project named `主显示屏demo`:

```json
{
  "code": 0, "message": "成功",
  "data": {
    "ProductsField": [
      { "name": "FA.Platform.Frame.Business.Logic", "version": "V1R6C2SPC21B5" },
      { "name": "FA.Platform.Frame.Business.View",  "version": "V1R5C2SPC8B5" },
      { "name": "FA.Platform.Frame.Business.Drive", "version": "V1R5C2SPC8B5" }
    ],
    "HeadField": {
      "iFAVersionField": "V1R5C2B5.R.2", "Name": "主显示屏demo",
      "SlnPath": "D:\\iFA Evolution Data\\Solutions\\主显示屏demo\\主显示屏demo.fasln",
      "Auther": "LiuYukun", "SlnType": 0
    },
    "ResourcesField": {
      "RootInfos": [ { "nameField": "HMI_1", "bsnsIDField": 4, "typeField": 1,
                       "contextField": "{\"Id\":\"394a1efe-...\",\"Business\":4,...}" } ],
      "ElementRelation": []
    }
  }
}
```

Open a solution before doing anything else:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call Project.v1.IProjectService/Open `
  --json '{"solutionPath":"D:\\iFA Evolution Data\\Solutions\\demo\\demo.fasln"}' --TimeoutSec 300
```

Save after a batch of edits — the IDE keeps changes in memory until `Save`:

```powershell
pwsh -File scripts/ifa-grpc.ps1 call Project.v1.IProjectService/Save `
  --json '{"savePath":"D:\\iFA Evolution Data\\Solutions\\demo\\demo.fasln"}'
```

## Practical notes

## Commands added 2026-09-16 (P1 of ROADMAP.md)

| Command | RPC | Notes |
| --- | --- | --- |
| `project tree [-RawJson]` | `GetProjectTreeAllNodeItem` (or `GetProjectTreeExportNodeItem` with `-WithRelated`) | the whole project tree in one object: PLC, HMI, hardware, library, tasks, every child node with `identity`/`name`/`type`. This is the fastest way to discover node ids, and it is what `project folder-add` resolves its parent from |
| `project new-lib` | `CreateLibProject` | library project (`libSlnFolder`/`libSlnName`), same shape as `project new` |
| `project folder-add -Name <n> [-Parent <id>]` | `CreateFolderNode` | measured: `businessId` must be **1** (0 answers "Succeed." and creates nothing) and `parentNodeId` must be a real node - the default is the project root. Verified by read-back. **Folders can never be deleted through the API** |
| `project resource-groups [-RawJson]` | `GetProjectResourceGroup` | returns the resource-group root only; created groups show up in `project tree` (type 102), not here |
| `project resource-group-add -Name <n>` | `CreateResourceGroup` | `pareGroupItem` is required despite the proto - omitting it throws `InoNodeItem is null`. The command fills it from the resource-group root |
| `project refresh` | the six `Load…` RPCs | probe: on this build all six answer gRPC 12 UNIMPLEMENTED |

- `GetSolutionSummary` returns everything above in one call. The four "Load…" calls
  (`GetDeviceDataSet` / `GetDevicePorts` / `GetProtocols` / `GetDeviceLogicalLinks`, plus
  `GetRootDevices` and `GetResourceSummaryreturns`) are **UNIMPLEMENTED** here - see §10.9.3.
- `contextField` in `RootElement` is an embedded JSON document. Parse it as JSON; do not regex it.
  `Business` values seen so far: `4` = HMI. `DeviceType.Type` `4101` corresponds to the HMI_1 device
  type in the demo project.
- The root element id is the nil guid `00000000-0000-0000-0000-000000000000`; treat that as "project
  root" when you pass `parentNodeId`.
- `GetPlcs` / `GetHmis` return `Common.v1.DeviceFileInfo` entries
  (`sDeviceId`, `sName`, `sIdentityMD5`, `iCategory`). `sDeviceId` is the `deviceId` that the
  device, logic and view services expect; `sName` is the name used by RPCs that take `plcName` /
  `deviceName`.
