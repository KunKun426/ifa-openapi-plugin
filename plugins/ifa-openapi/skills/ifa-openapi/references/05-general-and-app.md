# Module 5 — General service, application control and capability boundaries

The protocol assemblies define ten services, but only seven are registered on the live server. This
file documents the general-purpose service and — just as importantly — the three services you must
**not** plan around.

## 5.1 `General.v1.IGeneralService` (1 RPC, registered)

| RPC | Request | Response |
| --- | --- | --- |
| `DataExport` | `General.v1.InoDataObjectID` | `General.v1.InoDataObjectStream` |

```proto
message InoDataObjectID {
  int32  Business = 1;   // business domain, e.g. 4 = view/HMI
  int32  Type     = 2;   // object type inside that domain
  string Identity = 3;   // node / object guid
  string Prefix   = 4;   // optional prefix selector
}
message InoDataObjectStream {
  string ObjectType = 1;
  string DataFomat  = 2;   // sic: the value here tells you how to read DataStream
  bytes  DataStream = 3;
}
```

This is the generic escape hatch of the OpenAPI: instead of modelling a node type field by field,
ask for the raw data object and interpret `DataStream` according to `DataFomat`. Use it when the
typed RPCs for a node type do not exist.

```powershell
pwsh -File scripts/ifa-grpc.ps1 describe General.v1.InoDataObjectID
pwsh -File scripts/ifa-grpc.ps1 call General.v1.IGeneralService/DataExport `
  --json '{"Business":4,"Type":1,"Identity":"<node-guid>","Prefix":""}'
```

The response contains raw bytes, so the JSON formatter renders `DataStream` as base64. Decode it
with the format named in `DataFomat`.

## 5.2 Services defined but **not** registered

`health` reports the live service list. These three never appear in it, and calling them returns
gRPC status 12 (`UNIMPLEMENTED`):

| Service | RPCs | What it would have done |
| --- | --- | --- |
| `Application.v1.IFaApplicationService` | `RunAsWindow`, `RunAsServer` | switch the IDE process between window and server mode |
| `General.v1.ISentryResponseService` | `KillApp` | terminate the iFA process |
| `Test.v1.ITestService` | `AddFunc` (`Numbers{A,B}` → `Sum{S}`) | smoke test |

They are leftovers from development. If a user asks for "restart iFA" or "run iFA headless", the
OpenAPI cannot do it — tell them plainly and use the normal process controls instead. Likewise,
`GetPlcs` returning an empty list is not an OpenAPI limitation; it reflects the open solution.

### Individual RPCs that are declared but not implemented

The gap is not limited to whole services. These are inside services that *are* registered and still
return gRPC status 12 (`UNIMPLEMENTED`):

`Project.v1.IProjectService`: `GetDeviceDataSet`, `GetDevicePorts`, `GetProtocols`,
`GetDeviceLogicalLinks`, `GetResourceSummaryreturns`, `GetRootDevices` — 6 of its 20 RPCs.

And these return `NotImplementedException` (gRPC status 2):

`OpenApiView.v1.IViewProtoService/CreateViewDevice` and
`OpenApiView.v1.IViewTemplateProtoService/CreateTypesGroup`, which is why an HMI device cannot be
created through the API.

Full list and consequences: [10-known-limitations.md](10-known-limitations.md).

## 5.3 Capability boundaries — what the OpenAPI cannot do

Knowing the edges is as useful as knowing the surface. None of the following exist in the API:

| Missing capability | Why | Workaround |
| --- | --- | --- |
| Streaming / subscriptions | All 224 RPCs are unary | Poll the relevant `Get*` RPC |
| Runtime variable reading or forcing (online watch) | Only authoring and download are exposed | Use the IDE's own online view, or the `SetDataItem`/`RemoveDataItem` device data set RPCs |
| Authentication, users, project permissions | The endpoint is loopback-only and unauthenticated | Not needed for local automation; do not expose the port |
| Undo / redo across RPCs | Each RPC acts on the live document | Snapshot the project (copy the `.fasln` folder) before bulk edits |
| Creating a device from scratch without a template | `CreateDevice` needs an `md5Code`; `CreateDeviceByTypeName` needs a real type name | Use an existing project as a template, or copy a device with `CopyDevice`/`PasteDevice` |
| Project/version control operations | No Git/SCM RPCs | Export with the XML/ST/JSON export RPCs and manage files yourself |
| Anything outside iFA | The service only knows the open solution | Handle files, Git, e-mail etc. with ordinary tools |

## 5.4 Cross-module map

Where to go for a given user request:

| User asks for | Module |
| --- | --- |
| "What is open? What's in the project?" | 1 (`Project.v1`) |
| "Open / save / create a project" | 1 |
| "Add a PLC / I/O module / servo" | 2 (`DeviceSystem.v1`) |
| "Wire HMI to PLC", "configure ports" | 2 (or 4.3 for a full `Linker`) |
| "Scan the network for devices" | 2 |
| "Compile / download / go online" | 2 (PLC), 4.8 (HMI) |
| "Write a program / function block / variable table / task" | 3 (`OpenApiLogic.v1`) |
| "Import or export PLCopen XML / ST source" | 3.9 |
| "Create a screen / HMI variable / alarm / recipe / text list" | 4 (`OpenApiView.v1`) |
| "Get the raw data object for a node" | 5 (`General.v1`) |
