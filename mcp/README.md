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
| `readonly` *(default)* | Discovery, reflection, project/device/controller-type queries, MD5 lookup, ST/XML export, compile info, HMI screen/element/variable read | Zero mutations |
| `edit` | All `readonly` + `ifa_compile`, `ifa_import_st`, `ifa_st_workspace_export`, `ifa_st_workspace_apply`, `ifa_hmi_create_graph`, `ifa_hmi_create_element`, `ifa_hmi_update_element_property`, `ifa_project_save` | Save refuses empty device models unless `force: true`; ST apply rolls back on import/compile error |
| `full` | All `edit` + `ifa_hmi_delete_elements`, `ifa_project_create`, `ifa_project_close`, `ifa_rpc_call` | Destructive/raw calls require `confirm: true` |

## Run tests (offline, no iFA required)

```powershell
node mcp/test/run-tests.mjs
```

The test suite spins up an in-process mock HTTP/2 gRPC + `ServerReflection` server and verifies protobuf wire encoding/decoding, reflection discovery, retry-vs-timeout rules, ST workspace drift detection & rollback, and full MCP stdio JSON-RPC 2.0 handshake and permission gating.
