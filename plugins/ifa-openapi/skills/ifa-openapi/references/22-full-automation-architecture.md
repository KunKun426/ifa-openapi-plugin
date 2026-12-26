# 22 — Four-Plane Full-Automation Architecture & True Ceiling

This reference documents how `ifa-openapi-plugin` (`v0.18.0+`) maximizes safe automation across
everything Inovance **iFA Evolution** supports — and honestly marks where automation stops.

## Why four planes instead of "just more gRPC wrappers"

An audit against a live iFA Evolution `V1R5C3B5.R.2` (`V1.5.3.5`) instance on `2026-12-26` showed
**221 live RPCs** across **7 gRPC services** (`414` messages, `15` enums, `15 ms` reflection load):

| Service | Live RPCs | Curated in `mcp/` (v0.17.0) | Referenced in PowerShell |
| --- | ---: | ---: | ---: |
| `DeviceSystem.v1.IDeviceSystemService` | 54 | 5 | 37 |
| `General.v1.IGeneralService` | 1 | 0 | 0 |
| `OpenApiLogic.v1.ILogicDeviceService` | 66 | 6 | 44 |
| `OpenApiView.v1.IViewDeviceProtoService` | 80 | 10 | 55 |
| `OpenApiView.v1.IViewProtoService` | 1 | 0 | 0 |
| `OpenApiView.v1.IViewTemplateProtoService` | 1 | 0 | 0 |
| `Project.v1.IProjectService` | 18 | 7 | 11 |
| **Total** | **221** | **28** *(now searchable/callable: **221/221**)* | **147** |

No single interface covers the whole IDE, so full automation is organized into four planes:

### Plane 1 — Live gRPC OpenAPI (`127.0.0.1:9000`, zero-dependency Node.js MCP + PowerShell CLI)
- **Dynamic coverage of all 221+ RPCs** via `ifa_search_rpcs` + `ifa_call_catalog_rpc`, backed by
  `mcp/lib/risk-policy.mjs` (per-RPC `readonly` / `edit` / `full` tiers, live schema field
  validation, popup-watch heartbeat checks, modal-risk & crash-risk refusals).
- **High-level curated workflows**:
  - Project & device management, controller catalog (`GetAllControllerDeviceTypeInfos`), MD5 lookup
    (strips extra quotes automatically), safe HMI–PLC linking (`ConnectHMIToPLC`).
  - PLC Logic: ST round-trip workspace (`ifa_st_workspace_export` / `apply` with SHA-256 drift
    detection and compile-gated rollback), `ExportSTSourceFileWithRelated`, native typed DUT CRUD
    (`Struct` / `Enum` / `Alias` / `Union`), GVLs, tasks, user libraries, and project IP settings
    (`GetDeviceIPInProject` / `SetDeviceIPInProject`).
  - HMI Data & Screen Plane: alarms (with mandatory `activeColor` / `recoverColor` / `confirmColor`
    validation), records, text lists, plans/cycles, linkers, variable tables, variables (with safe
    numeric bounds), native V1.5.3.5 screen element CRUD, declarative layout planner/executor
    (`ifa_hmi_apply_layout` with bounds & overlap checks), screen properties, and GraphSymbol
    (faceplate) discovery.
- **Version drift monitoring**: `ifa_compat_probe` (100% read-only) emits a capability matrix across
  all four planes so upgrading iFA never silently breaks assumptions.

### Plane 2 — Official File Exchange (`tc6_0201` PLCopen XML & local `Config\ExImport`)
- **PLCopen XML (`mcp/lib/plcopenxml.mjs`)**: offline zero-dependency builder, inspector, and differ
  for IEC 61131-3 `tc6_0201` (matching iFA's local `Api\Schema\XML\tc6_xml_v201.xsd` and
  `GetPlcNodeItemsToXml` exports). Bidirectional XML import with LD/FBD/SFC bodies still requires
  targeted live verification.
- **Local `Config\ExImport` (`mcp/lib/eximport.mjs`)**: reads schemas strictly from the user's own
  local `Bin\Config\ExImport\` directory (never bundled in this OSS repo) covering tables
  (`Variable`, `Alarm`, `Event`, `Formula`, `FormulaDataRecord`, `Record`, `Script`, `TextList`,
  `Cycle`, `Linker`, `ScheduleTask`, `ScadaConfig`, `ITP*`) and `GraphImport/*` control schemas, and
  generates strict UTF-8 BOM RFC-4180 CSVs.

### Plane 3 — Simulation & Runtime Verification (`PLCSim` + `FA.VariableSimulator`)
- Local installation probe (`ifa_sim_probe_local`, read-only) detects `PLCSim\PLCSimulate.exe`,
  `PLCSafeSimulate.exe`, `PLCSimControl.exe`, Web Diagnostics (`index.html`), `DiagCode.json`,
  embedded OPC UA server metadata (`InovanceOpcUaServer` in `ServerConfig.ini`), and
  `FA.VariableSimulator.exe`.
- Declarative simulation test-plan validator & assertion evaluator (`mcp/lib/sim-plan.mjs`,
  `ifa_sim_validate_plan`) defines `opcua` / `modbus` cases (`eq`, `ne`, `gt`, `gte`, `lt`, `lte`,
  `approx`).
- **Status boundary**: live headless `PLCSim` launch and live OPC UA / Modbus execution drivers are
  **not yet verified**; they are scoped for the next live milestone.

### Plane 4 — Elevated Windows Popup Handling & IDE-Only Operations (True Ceiling)
- `Bin\iFA.exe` runs elevated, so Windows UIPI drops messages from non-elevated shells.
- `scripts/popup-watch.ps1` **parses with 0 errors on both PowerShell 5.1 and PowerShell 7**, writes
  `%USERPROFILE%\ifa-openapi\popup-watch.state.json`, and requires a one-time elevated scheduled
  task (`-RegisterTask`). MCP checks that state file via `ifa_popup_watch_status` and refuses
  known unattended modal traps (`CloseProject(save=false)`, `AddSubDevice`, interactive
  online/download RPCs) unless the watcher is active or `allowModalRisk: true` is passed.
- **Currently IDE-only (unless an explicit, authorized elevated WPF UIA helper is added later)**:
  - HMI start page selection (`运行配置` — `30015`) and button click event actions (verifier clears
    imported event functions).
  - Hardware IO / network slave / servo rack additions (`AddInputOutputModule` family removed in
    V1.5.3.5; `AddSubDevice` blocked by `失败: 当前设备不支持DI_1组态`).
  - Safety PLC, motion control / CAM tables / axis groups, drive parameterisation, online watch &
    forcing, project security/users/passwords, firmware & project upgrades, and HMI runtime
    simulation launch.
