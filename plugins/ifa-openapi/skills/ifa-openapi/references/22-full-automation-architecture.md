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
  `GetPlcNodeItemsToXml` exports). **Empirically verified on V1.5.3.5 (`2026-12-26`)**:
  - **ST POUs**: import, re-export, and 0-error compile verified.
  - **LD (Ladder Diagram) POUs (`ldRungs`)**: import, re-export (`"languages":["LD"]`), and 0-error
    compile verified.
  - **FBD & SFC POUs**: silently skipped by `UploadPLCNodeItemsXmlInfo` (`code=0`, not created).
- **Local `Config\ExImport` (`mcp/lib/eximport.mjs`)**: reads schemas strictly from the user's own
  local `Bin\Config\ExImport\` directory (never bundled in this OSS repo) — **156** JSON files
  detected locally (`16` top-level tables, `57` `GraphImport`, `75` `I2F`, `8` locale overrides) —
  and generates strict UTF-8 BOM RFC-4180 CSVs preserving `Key`/`Header`/`ColumnIndex`/`Convert`.

### Plane 3 — Simulation & Runtime Verification (`PLCSim` + Modbus TCP + Deliverables)
- Local installation probe (`ifa_sim_probe_local`, read-only) detects `PLCSim\PLCSimulate.exe`,
  `PLCSafeSimulate.exe`, `PLCSimControl.exe`, Web Diagnostics (`index.html`), `DiagCode.json`,
  embedded OPC UA server metadata (`InovanceOpcUaServerProduct v2.15.17`), and
  `FA.VariableSimulator.exe`.
- Declarative simulation test-plan validator & assertion evaluator (`mcp/lib/sim-plan.mjs`),
  **zero-dependency Modbus TCP client & plan runner (`mcp/lib/modbus-tcp.mjs`, `ifa_modbus_run_plan`)**
  covering FC01–FC06/FC15/FC16 + `hr32f`/`hr32i`/`hr16s`, and **zero-dependency OpenXML `.xlsx` +
  Markdown + JSON acceptance bundle writer (`mcp/lib/xlsx-writer.mjs`, `mcp/lib/report.mjs`,
  `ifa_report_write`)**.
- **Status boundary**: Modbus TCP client & plan runner are verified against an in-process mock
  server; live headless `PLCSim` startup and live OPC UA execution drivers are **not yet verified**.

### Plane 4 — Elevated Windows Popup Handling & IDE-Only Operations (True Ceiling)
- `Bin\iFA.exe` runs elevated. Measured `2026-12-26`: a non-elevated WPF UIA session sees top-level
  `HwndWrapper[iFA;...]` only (**0 children / 0 descendants** due to Windows UIPI).
- `scripts/popup-watch.ps1` runs natively on both **Windows PowerShell 5.1** and **`pwsh` 7.7.0**,
  writes `%USERPROFILE%\ifa-openapi\popup-watch.state.json`, automatically follows iFA restarts, and
  protects unattended modal-risk calls (`ifa_popup_watch_status`).
- `scripts/ifa-uia.ps1` provides an opt-in WPF UIA inspector / `-InvokeName -Confirm` helper for
  elevated sessions only.
- **Verified V1.5.3.5 progress vs older notes**:
  - `CreateStructType`/`Enum`/`Alias`/`Union` + `Get*`/`Update*` under `编程` (`Logic_ProgramManager`): **verified (`code=0`)**.
  - `CreateSTMethod`/`Get`/`Update` and `CreateSTAction`/`Get`/`Update`: **verified (`code=0`)**.
  - `DeleteTextLists`: **fixed in V1.5.3.5** (`code=0`, list removed).
  - `CreateDiscreteAlarms`: **persists after save+read** (note `Alarm_alarmSort` validation warning).
  - `UpdateScreenProperty` & `UpdateScreenElementProperty`: **verified** (`Size`, `BackGroundColor`, `TextContent`, `HotKey`).
  - `SetDeviceIPInProject`: returns `code=0` with `LAN1` `Logic_Port_EtherNet` identity, yet
    `GetDeviceIPInProject` remained `192.168.1.88` even after save+close+reopen on `EVO523-0808TN(TP)`.
  - 6 Project RPCs (`GetDeviceDataSet`, `GetDeviceLogicalLinks`, `GetDevicePorts`, `GetProtocols`,
    `GetRootDevices`, `GetResourceSummaryreturns`): gRPC `12 UNIMPLEMENTED`.
  - Empty `deviceId` on `GetOpenXmlExportNodeItems`: hung and triggered an iFA restart (now guarded
    in `risk-policy.mjs`).
- **True IDE-only ceiling (unless elevated UIA is explicitly automated later)**:
  - HMI start page selection (`运行配置` — `30015`) and button click event actions (verifier clears
    imported event functions).
  - Hardware IO / network slave / servo rack additions (`AddInputOutputModule` family removed in
    V1.5.3.5; `AddSubDevice` blocked by `失败: 当前设备不支持DI_1组态`).
  - FBD & SFC program bodies (silently skipped by `UploadPLCNodeItemsXmlInfo`).
  - Safety PLC, motion control / CAM tables / axis groups, drive parameterisation, online watch &
    forcing, project security/users/passwords, firmware & project upgrades, and HMI runtime
    simulation launch.
