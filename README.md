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
| Version | `0.16.4` (see `plugins/ifa-openapi/.codex-plugin/plugin.json`; the `+codex.<stamp>` suffix is Codex's cache key) |
| License | MIT ([LICENSE](LICENSE)) — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) |
| Needs | PowerShell 7+ (`pwsh`), iFA Evolution installed and running, Codex desktop |
| Does not need | Python, Node, Excel, Word, any SDK - the plugin writes its own xlsx/docx/PNG deliverables |

> **Unofficial / non-affiliation notice:** This is an independent open-source tool, not affiliated
> with or endorsed by Shenzhen Inovance Technology Co., Ltd. (汇川技术). Vendor PDF manuals,
> extracted fault-code tables, and generated `.proto`/RPC dumps are **not** bundled here; see
> [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
>
> **How this differs from MCP servers:** Instead of wrapping iFA in a Node.js or Python MCP server,
> this ships as a zero-dependency PowerShell 7 Codex plugin/skill that reads protobuf descriptors
> straight from your local iFA installation, supports end-to-end JSON blueprints (including
> multi-project batching), and writes xlsx/docx/PNG deliverables and acceptance reports directly.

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
no API at all. Two steps stay manual even in the parts that do work: the HMI **start page** (one IDE
click) and each generated button's **click action** (the verifier empties imported event functions).
The per-RPC verdicts, including which operations need a person in front of the machine, are in
`references/10-known-limitations.md`, `17-documented-vs-api-coverage.md` and
`21-dangerous-interfaces.md` inside the plugin.

## Uninstall

```powershell
codex plugin remove ifa-openapi@ifa-openapi-plugin
```

Then delete the unpacked folder. The plugin writes no registry keys; its state lives in
`%LOCALAPPDATA%\ifa-openapi` (snapshots, page scratch) and `%USERPROFILE%\ifa-openapi` (the popup
watcher's launcher and log).
