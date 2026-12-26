# iFA OpenAPI MCP Server (zero-dependency Node.js)

A lightweight **Model Context Protocol (MCP)** server over stdio that drives **Inovance iFA Evolution** directly through its live **gRPC ServerReflection** endpoint (`http://127.0.0.1:9000`).

## Why this exists alongside the PowerShell plugin

- **Zero external dependencies**: pure Node.js ≥ 18 built-ins (`http2`, `fs`, `path`, `crypto`). No `npm install`, no vendor DLL loading, and **no PowerShell 7 (`pwsh`) required**.
- **Live schema reflection**: fetches all live protobuf service/message/enum descriptors directly from the running IDE (`~10–180 ms` once per session, `~1–5 ms` per RPC afterwards), automatically tracking version differences (such as the HMI element-level APIs added in V1.5.3.5 / V1R5C3B5.R.2).
- **Safe by default**: defaults to `IFA_MODE=readonly`. Editing and destructive/raw operations require opting into `edit` or `full`, and destructive calls additionally require `confirm: true`.
- **Native ST round-trip workspace**: exports a PLC's ST objects to local `.st` files with SHA-256 baseline drift detection and compiles with automatic rollback on failure.

## Quick configuration

Add to your MCP client config (Claude Desktop, Cursor, OpenCode, etc.):

```json
{
  "mcpServers": {
    "ifa-openapi": {
      "command": "node",
      "args": ["D:/ifa-plugin/ifa-openapi-plugin/mcp/server.mjs"],
      "env": {
        "IFA_ENDPOINT": "http://127.0.0.1:9000",
        "IFA_MODE": "readonly"
      }
    }
  }
}
```

### Permission modes (`IFA_MODE`)

| Mode | Tools exposed | Safety guard |
| --- | --- | --- |
| `readonly` *(default)* | Discovery, reflection, **full 221+ RPC catalog search (`ifa_search_rpcs`) & safe read-only dynamic calls (`ifa_call_catalog_rpc`)**, `ifa_compat_probe`, `ifa_popup_watch_status`, project/device/port/protocol/controller-type queries, MD5 lookup, ST/related-ST/XML export, DUT/GVL/task/library/IP read, compile info, HMI screen/element/variable/alarm/record/textlist/plan/cycle/linker/GraphSymbol read, PLCopen XML builder/inspector/diff, local `Config\ExImport` schema & CSV builder, local `PLCSim`/`VariableSimulator` probe & test-plan validator | Zero mutations; write/delete/interactive RPCs blocked |
| `edit` | All `readonly` + `ifa_compile`, `ifa_import_st`, `ifa_st_workspace_export`, `ifa_st_workspace_apply`, `ifa_plc_create_pou`, `ifa_plc_dut_create`, `ifa_plc_gvl_create`, `ifa_plc_task_create`, `ifa_plc_ip_set`, `ifa_device_create`, `ifa_device_rename`, `ifa_connect_hmi_to_plc`, `ifa_hmi_create_graph`, `ifa_hmi_create_element`, `ifa_hmi_update_element_property`, `ifa_hmi_apply_layout`, `ifa_hmi_screen_property_update`, `ifa_hmi_vartable_create`, `ifa_hmi_variable_create`, `ifa_hmi_alarm_level_create`, `ifa_project_save`, `ifa_report_write` | Save refuses empty device models unless `force: true`; ST apply rolls back on import/compile error; `ifa_hmi_alarm_level_create` enforces mandatory colors; `ifa_hmi_variable_create` fills numeric bounds; `ifa_report_write` writes Markdown/JSON/OpenXML `.xlsx` bundles |
| `full` | All `edit` + `ifa_hmi_delete_elements`, `ifa_hmi_variable_delete`, `ifa_device_delete`, `ifa_plc_delete_node`, `ifa_project_create`, `ifa_project_close`, `ifa_modbus_run_plan`, `ifa_rpc_call` | Destructive/raw/Modbus-write calls require `confirm: true`; modal-risk ops (e.g. `CloseProject(save:false)`, `AddSubDevice`, interactive online/download RPCs) require active `popup-watch` or `allowModalRisk: true`; crash-risk RPCs (`CreateLinker`, `CreateLink`, `ChangeHMINetWorkToDefault`) require `allowCrashRisk: true`; empty `deviceId` rejected on `ILogicDeviceService` |

### Client configuration examples

**Codex (`~/.codex/config.toml`)**:
```toml
[mcp_servers.ifa-openapi]
command = "node"
args = ["D:/ifa-plugin/ifa-openapi-plugin/mcp/server.mjs"]
env = { IFA_ENDPOINT = "http://127.0.0.1:9000", IFA_MODE = "readonly" }
```

**Cursor (`.cursor/mcp.json`) / OpenCode / Cindy**: same `mcpServers` JSON structure shown above — set `IFA_MODE` to `edit` or `full` only when you intentionally want mutations.

See [references/22-full-automation-architecture.md](../plugins/ifa-openapi/skills/ifa-openapi/references/22-full-automation-architecture.md) for the four-plane coverage map.

## Run tests (offline, no iFA required)

```powershell
node mcp/test/run-tests.mjs
```

The test suite spins up an in-process mock HTTP/2 gRPC + `ServerReflection` server and verifies protobuf wire encoding/decoding, reflection discovery, retry-vs-timeout rules, ST workspace drift detection & rollback, and full MCP stdio JSON-RPC 2.0 handshake and permission gating.
