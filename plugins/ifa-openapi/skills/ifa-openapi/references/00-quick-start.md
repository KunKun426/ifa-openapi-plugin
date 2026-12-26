# 快速上手（中文）

给第一次用这套插件的人：从"装上"到"出一条成品"，十分钟内能走完。

> English version of this page: [00-quick-start.en.md](00-quick-start.en.md).

## 1. 先决条件

| 需要 | 为什么 | 怎么确认 |
| --- | --- | --- |
| PowerShell 7+（`pwsh`） | 插件本体是 PowerShell 脚本，Windows PowerShell 5.1 加载不了解析程序集 | `pwsh -v` 显示 7.x |
| iFA Evolution（已启动） | 插件操作的是**你这台机器上**的 iFA，通过本机 `127.0.0.1:9000` 的 gRPC 接口 | 打开软件即可 |
| Codex 桌面版 | 插件装进 Codex 才能对话调用 | — |

不需要装 Python、Node、Excel 或任何 SDK。

## 2. 第一步永远是 `doctor`

```powershell
$ifa = "<插件目录>\scripts\ifa.ps1"
pwsh -NoProfile -File $ifa doctor
```

要看到 `[ok] endpoint`。若 `solution` 是 `no solution is open` 说明还没打开工程——这**不是**错误，
插件可以新建工程，也可以 `project open <路径>`。若 `models` 显示 `devices=0`，说明 iFA 没把工程
初始化好，在 iFA 界面里打开一次即可。

## 3. 最快的一条命令：一键蓝图

一份 JSON 描述整个工程，一条命令出成品（新建工程 → 建设备 → 写 PLC 程序 → 绑任务 → 生成 HMI
画面 → 编译 → 导出交付物 → 验收）：

```powershell
pwsh -NoProfile -File $ifa blueprint `
  -File "<插件目录>\skills\ifa-openapi\assets\blueprints\button-lamp.json" -Out .\deliverables
```

三份现成示例：`button-lamp`（点灯）、`alarm-engineering`（报警）、`param-setpoint`（参数设定）。
`-DryRun` 只校验计划不动 iFA；`-Project <工程名>` 回放到既有工程；`-Plc` / `-Hmi` 覆盖设备名。

## 4. 常用命令速查

```powershell
pwsh -NoProfile -File $ifa project list                   # 当前打开的是哪个工程
pwsh -NoProfile -File $ifa devices inventory              # 设备清单
pwsh -NoProfile -File $ifa logic tree -Plc PLC_1          # PLC 程序树与任务
pwsh -NoProfile -File $ifa compile -Plc PLC_1             # 编译（失败会给出带行列号的错误）
pwsh -NoProfile -File $ifa tables -Out .\tables.xlsx      # 变量/报警/记录表 → Excel
pwsh -NoProfile -File $ifa accept -Out .\deliverables     # 验收 + 出 Word 报告
pwsh -NoProfile -File $ifa export -Out .\deliverables     # 交付物（源码/XML/工作簿/CSV/画面 PNG）
```

## 5. 交付物里有什么

`export` 会写出一个带时间戳的目录：

* `logic\` — 每个 POU 一份 `.st`、全局变量表 JSON、任务表、PLCopen XML
* `tables.xlsx` — 8 张表（设备 / PLC任务 / PLC全局变量 / PLC对象 / HMI变量 / HMI报警 / HMI记录 / HMI文本列表）
* `tables\*.csv` — 同样内容的 CSV（UTF-8 带 BOM，Excel 双击不乱码）
* `pages\*.png` — 每个 HMI 画面的图（按页面文件重绘，不是截图）
* `compile-report.json`、`manifest.json`、`deliverables.md`

`accept` 另外写出 `acceptance-report.docx` / `.md`（加 `-ReportPdf` 还能出 PDF）。

## 6. 出问题怎么办

| 现象 | 处理 |
| --- | --- |
| `Could not reach the iFA gRPC endpoint` | iFA 没开，或它的 OpenAPI 模块没起来 |
| 报 `10014 获取资源失败`，界面弹"项目未找到或不存在" | 插件会**自动**重启 iFA、重开工程、重发命令；想手动来一条：`scripts\restart-ifa.ps1` |
| 报 `30013 删除的项不存在` | iFA 自身缺陷：文本列表只能在 IDE 里删 |
| 弹出"是否保存当前项目"、编译窗、注意窗 | 插件在编译/蓝图期间会自动起弹窗监视器（需先 `watch-popups register` 一次） |
| 看不懂某个错误码 | `pwsh -NoProfile -File $ifa explain 30013` |

## 7. 两条"必须知道"的限制

1. **HMI 起始画面要在 IDE 里点一次**（右键画面 → 设为起始画面）。API 建画面可以，但运行配置里存的是
   页面内部 id，导入内容后 iFA 会重分配，所以这一步拦不住。蓝图里用 `allowHmiIssues` 放行这一条。
2. **画面里按钮的点击动作（事件）由 IDE 写入**：生成的文件导入后，iFA 校验器会清空事件的
   `functions` 数组，所以每个按钮要在 IDE 里补一次动作。

其它能力边界（安全 PLC、运动控制、在线监视/强制、下载烧录、用户权限等协议里根本没有的）见
`references/10-known-limitations.md` 与 `references/17-documented-vs-api-coverage.md`。
