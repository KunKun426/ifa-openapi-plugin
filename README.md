# iFA OpenAPI automation plugin - install and quick start (English)

A local Codex plugin that drives the Inovance **iFA Evolution** PLC engineering software through the
gRPC OpenAPI that ships inside it (`127.0.0.1:9000`, loopback, no authentication). It can read and
change projects, device trees, PLC programs (ST/DUT/GVL/tasks), HMI projects (variables, screens,
alarms, records), and it can compile, export deliverables and gate them with an acceptance run.

The Chinese install guide is [安装说明.md](安装说明.md); the plugin's own skill starts at
`plugins/ifa-openapi/skills/ifa-openapi/SKILL.md`.

| Item | Value |
| --- | --- |
| Package | `ifa-openapi-plugin` |
| Version | `0.19.0` (see `plugins/ifa-openapi/.codex-plugin/plugin.json`; the `+codex.<stamp>` suffix is Codex's cache key) |
| License | MIT ([LICENSE](LICENSE)) — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) |
| PowerShell Plugin Needs | PowerShell 7+ (`pwsh`), iFA Evolution installed and running, Codex desktop |
| Node.js MCP Server Needs | Node.js ≥ 18 (**no `pwsh` 7, no `npm install`, no vendor DLLs** — uses live gRPC ServerReflection; see [mcp/README.md](mcp/README.md)) |
| Does not need | Python, Excel, Word, any SDK - the plugin writes its own xlsx/docx/PNG deliverables |

> **Unofficial / non-affiliation notice:** This is an independent open-source tool, not affiliated
> with or endorsed by Shenzhen Inovance Technology Co., Ltd. (汇川技术). Vendor PDF manuals,
> extracted fault-code tables, and generated `.proto`/RPC dumps are **not** bundled here; see
> [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
>
> **Two interfaces in one repo:**
> 1. **PowerShell 7 Codex Plugin & CLI** (`plugins/ifa-openapi/`) — end-to-end JSON blueprints, multi-project batching, popup watcher / self-heal, and direct xlsx/docx/PNG deliverables & acceptance reports.
> 2. **Zero-dependency Node.js MCP Server** (`mcp/`) — works with Claude Desktop, Cursor, OpenCode, Codex, etc. over stdio using live gRPC `ServerReflection` (no `pwsh` 7, no vendor DLLs). Covers **221/221 live RPCs** via searchable catalog + safety preflight (`readonly` / `edit` / `full`, modal/crash/color guards, `popup-watch` heartbeat check), native ST workspace round-trip with rollback, declarative HMI layout engine (V1.5.3.5+), PLCopen XML `tc6_0201` builder/differ, local `Config\ExImport` schema/CSV builder, and read-only `PLCSim`/OPC UA probe. See [mcp/README.md](mcp/README.md) and [references/22-full-automation-architecture.md](plugins/ifa-openapi/skills/ifa-openapi/references/22-full-automation-architecture.md).

## Install

**Easiest:** double-click **`install.cmd`** (or run `pwsh -File install.ps1`). It checks `pwsh` and
`codex`, registers this folder as a local plugin marketplace, installs the plugin, runs `doctor` if
iFA is up, and prints what to do next.

**Manually** (three steps):

1. Unpack this folder somewhere short and ASCII, e.g. `D:\ifa-plugin`. The structure should be

   ```
   ifa-openapi-plugin\
   ├─ install.cmd / 安装.cmd / install.ps1 / README.md / 安装说明.md
   ├─ LICENSE / THIRD_PARTY_NOTICES.md / .gitignore
   ├─ .agents\plugins\marketplace.json      ← marketplace registration
   └─ plugins\ifa-openapi\                  ← the plugin
   ```

2. Register the marketplace:

   ```powershell
   codex plugin marketplace add "D:\ifa-plugin\ifa-openapi-plugin"
   ```

3. Install it:

   ```powershell
   codex plugin add ifa-openapi@ifa-openapi-plugin
   ```

4. Open a **new Codex session** - skills are loaded when a session starts.

## Verify

```powershell
$ifa = "D:\ifa-plugin\ifa-openapi-plugin\plugins\ifa-openapi\scripts\ifa.ps1"
pwsh -NoProfile -File $ifa doctor                 # endpoint + open project + models
pwsh -NoProfile -File $ifa selftest -SkipWrites   # checks that need no writes (optional vendor-derived checks auto-skip)
```

*(Optional)* Generate local protocol references (`07-method-index.md`, `08-message-catalog.md`,
`ifa_grpc_methods.csv`, `ifa_grpc_api.txt`) from your own installed iFA Evolution assemblies (these
generated files are ignored by `.gitignore`):

```powershell
pwsh -NoProfile -File "D:\ifa-plugin\ifa-openapi-plugin\plugins\ifa-openapi\scripts\dump-descriptors.ps1"
```

If `doctor` cannot find the API directory, point it at yours once:
`$env:IFA_OPENAPI_API_DIR = "D:\iFA Evolution\Bin\Api"`.

If a blueprint complains about the project folder: the shipped examples create new projects under
iFA's usual `D:\iFA Evolution Data\Solutions`. When your solutions live elsewhere, set
`$env:IFA_SOLUTIONS_ROOT = "<your solutions folder>"` once - the runner falls back in this order:
the plan's folder (when its drive exists) → `IFA_SOLUTIONS_ROOT` → the folder of the open project.

## First things to try

```powershell
# one JSON plan -> a finished, compiled, exported, accepted project
pwsh -NoProfile -File $ifa blueprint -File "<plugin>\skills\ifa-openapi\assets\blueprints\button-lamp.json" -Out .\deliverables

# the tables people actually ask for
pwsh -NoProfile -File $ifa tables -Out .\tables.xlsx

# everything a reviewer needs
pwsh -NoProfile -File $ifa export -Out .\deliverables
pwsh -NoProfile -File $ifa accept -Out .\deliverables
```

In Codex you can just ask in plain language ("what project is open in iFA, and what devices does it
have?"). The full command list is in `plugins/ifa-openapi/skills/ifa-openapi/references/20-command-reference.md`.

## Optional one-time setup (one UAC prompt each, then silent)

```powershell
# restart iFA without a UAC prompt every time (used by the self-heal)
pwsh -NoProfile -File "<plugin>\scripts\restart-ifa.ps1" -RegisterTask

# let the plugin answer iFA's modal dialogs during long runs
pwsh -NoProfile -File "<plugin>\scripts\ifa.ps1" watch-popups register
```

Both register manual-start scheduled tasks (no triggers), so nothing runs while you are not using
them. Undo with `schtasks /delete /tn ifa-openapi-start-ifa /f` and
`schtasks /delete /tn ifa-openapi-popup-watch /f`.

## What it cannot do

The OpenAPI is not the whole IDE. Safety PLC, motion control / CAM, drive parameterisation, online
monitoring and forcing, project protection and users, firmware/project upgrades and simulation have
no API at all. On iFA **V1.5.3.5 (`V1R5C3B5.R.2`)**, native HMI screen element-level CRUD RPCs
(`CreateScreenElement`, `GetScreenElements`, `GetScreenElementProperty`,
`UpdateScreenElementProperty`, `DeleteScreenElements`) are available and verified; on older builds
use the file-channel builder. Two steps remain manual unless scripted via UIA: the HMI **start page**
and each generated button's **click action**. See the current effective status summary at the top
of `references/10-known-limitations.md`, plus `17-documented-vs-api-coverage.md` and
`21-dangerous-interfaces.md`.

### Roadmap (P2)

- Optional PLCSIM + Modbus TCP runtime assertion step inside `accept` reports.
- Modular split of `ifa.ps1` / `IfaOpenApi.psm1` into focused PowerShell sub-modules.
- Optional elevated UIA helper for the remaining HMI start-page / click-action steps.

## Uninstall

```powershell
codex plugin remove ifa-openapi@ifa-openapi-plugin
```

Then delete the unpacked folder. The plugin writes no registry keys; its state lives in
`%LOCALAPPDATA%\ifa-openapi` (snapshots, page scratch) and `%USERPROFILE%\ifa-openapi` (the popup
watcher's launcher and log).
