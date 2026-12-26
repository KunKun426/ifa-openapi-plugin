# Quick start (English)

For anyone picking this plugin up for the first time: from "installed" to "a finished project" in
about ten minutes. The Chinese version of this page is [00-quick-start.md](00-quick-start.md); it
also exists so that a Chinese-speaking colleague can read the same steps.

## 1. What has to be there

| Requirement | Why | How to check |
| --- | --- | --- |
| PowerShell 7+ (`pwsh`) | the plugin is PowerShell, and Windows PowerShell 5.1 cannot load the protocol assemblies | `pwsh -v` shows 7.x |
| Inovance iFA Evolution, running | the plugin drives **the iFA on this machine** over its loopback gRPC endpoint (`127.0.0.1:9000`) | just open the application |
| Codex desktop | the plugin installs into Codex | - |

No Python, Node, Excel or SDK is required.

## 2. First command is always `doctor`

```powershell
$ifa = "<plugin>\scripts\ifa.ps1"
pwsh -NoProfile -File $ifa doctor
```

You want `[ok] endpoint`. `solution: no solution is open` is not an error - the plugin can create a
project, or open one with `project open <path>`. If `models` reports `devices=0`, iFA has not
initialised the project: open it once in the IDE (or let a command do it) and run `doctor` again.

## 3. The fastest path: one blueprint

One JSON file describes a whole job - new project, devices, PLC logic, task binding, HMI screens,
compile, deliverables and acceptance - and one command runs it:

```powershell
pwsh -NoProfile -File $ifa blueprint `
  -File "<plugin>\skills\ifa-openapi\assets\blueprints\button-lamp.json" -Out .\deliverables
```

Three plans ship: `button-lamp`, `alarm-engineering`, `param-setpoint`. `-DryRun` validates without
touching iFA, `-Project <name>` replays into an existing project, `-Plc` / `-Hmi` override the
device names a plan expects. Add `-Batch batch.json` to run the same plan over N projects.

## 4. The commands that carry most jobs

```powershell
pwsh -NoProfile -File $ifa project list                   # which project is open
pwsh -NoProfile -File $ifa devices inventory              # device tree
pwsh -NoProfile -File $ifa logic tree -Plc PLC_1          # POUs and tasks
pwsh -NoProfile -File $ifa compile -Plc PLC_1             # structured errors with line/column
pwsh -NoProfile -File $ifa tables -Out .\tables.xlsx      # variable/alarm/record tables
pwsh -NoProfile -File $ifa export -Out .\deliverables     # ST + XML + workbook + CSV + page PNGs
pwsh -NoProfile -File $ifa accept -Out .\deliverables     # gate + Word report (-ReportPdf for PDF)
pwsh -NoProfile -File $ifa explain 30013                  # numeric answer -> what to do
```

## 5. What a deliverable folder contains

`export` writes a timestamped folder with `logic\` (one `.st` per POU, global variable tables, task
list, PLCopen XML), `tables.xlsx` (devices / PLC tasks / globals / PLC objects / HMI variables /
alarms / records / text lists), `tables\*.csv`, `pages\*.png` (one image per screen, redrawn from
the page file - not a screenshot), `compile-report.json`, `manifest.json` and `deliverables.md`.
`accept` adds `acceptance-report.docx` and `.md` (plus `.pdf` when Word is installed).

## 6. When something goes wrong

| Symptom | What to do |
| --- | --- |
| `Could not reach the iFA gRPC endpoint` | iFA is not running, or its OpenAPI module did not start |
| `10014 获取资源失败` with the IDE showing 项目未找到或不存在 | the plugin **restarts iFA, reopens the project and re-issues the call** by itself; manually: `scripts\restart-ifa.ps1` |
| `30013 删除的项不存在` | iFA-side: text lists can only be removed in the IDE |
| the IDE pops a save/build/notice dialog | the plugin starts its popup watcher for `compile` / `blueprint` once `watch-popups register` has been run |
| an error code means nothing to you | `pwsh -NoProfile -File $ifa explain <code>` |

## 7. Two limits to know before promising anything

1. **The HMI start page costs one IDE click** (right-click the page → 设为起始画面). The API creates
   pages, but the run configuration stores the page's internal id and iFA reassigns it when content
   is imported, so this one step cannot be automated. A blueprint allows it via
   `compile.allowHmiIssues`.
2. **A generated button's click action is written by the IDE**: the verifier empties the `functions`
   array of any event that arrives in an imported file, so each button needs one action set by hand.

Safety PLC, motion control / CAM, online monitoring and forcing, downloads to hardware, and user
management are not in the protocol at all - see [10-known-limitations.md](10-known-limitations.md),
[17-documented-vs-api-coverage.md](17-documented-vs-api-coverage.md) and, for the operations that
touch real hardware, [21-dangerous-interfaces.md](21-dangerous-interfaces.md).
