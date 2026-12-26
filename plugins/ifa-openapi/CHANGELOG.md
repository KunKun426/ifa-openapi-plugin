# Changelog - iFA OpenAPI 自动化插件

版本号形如 `0.11.0+codex.20260916144004`：前面是语义化版本，`+codex.<时间戳>` 是 Codex 的缓存
标识（每次改动都要换，否则客户端不会重新加载）。安装后可用
`pwsh -File scripts/ifa.ps1 doctor` 确认能连上 iFA，用 `selftest` 确认能力没退化。

每一条都对应一次真机实测；没有实测过的能力不会写在这里。

## 0.19.0 - 2026-12-26 (突破 LD 梯形图双向往返 + 原生 DUT/Method/Action + Modbus TCP 客户端 + 零依赖 XLSX 验收报告 + UIA 边界实测)

* **突破“仅支持 ST”上界（V1.5.3.5 受控真机实测通过）**：
  * `mcp/lib/plcopenxml.mjs` 新增 **`ldRungs` 梯形图（LD）生成**；实测 `UploadPLCNodeItemsXmlInfo` 成功导入 **ST 与 LD** POU、`GetPlcNodeItemsToXml` 回导标识 `"languages":["LD"]` 且 `Compile(PLC_1)` **0 错误**；同时确认 **FBD/SFC 会被静默跳过**（`code=0` 但未生成）。
  * 实测验证 `CreateStructType`/`Enum`/`Alias`/`Union` + `Get*`/`Update*`（父节点为 `编程` `Logic_ProgramManager`）、`CreateSTMethod`/`Get`/`Update`、`CreateSTAction`/`Get`/`Update`、`ExportSTSourceFileWithRelated`、`DeleteTextLists`（**V1.5.3.5 已修复，不再报 `30013`**）、`CreateDiscreteAlarms`（保存后可回读持久化）、`UpdateScreenProperty`（`Size`/`BackGroundColor`）、`UpdateScreenElementProperty`（`TextContent`/`Size`/`HotKey`）及 `GetAvailableGraphSymbolElement`（无工程返回 `53` 种）。
  * 记录实测限制：`SetDeviceIPInProject` 对 `EVO523-0808TN(TP)` 返回 `code=0` 但重开后仍回读 `192.168.1.88`；6 个 `Project` 服务接口返回 gRPC `12 UNIMPLEMENTED`；`GetOpenXmlExportNodeItems` 传空 `deviceId` 会导致 iFA 卡死并重启（**已在 `risk-policy.mjs` 增加非空 `deviceId` 拦截**）；修复 `ifa_device_create` 中 `hit?.version` 应读 `hit?.versions?.[0]` 的 bug；`error-codes.tsv` 增补 `10043` 并更新 `30013` 说明。
* **零依赖 Modbus TCP 与验收交付闭环（Node.js ≥ 18，无需 `pwsh` 7 / Excel / Python）**：
  * 新增 `mcp/lib/modbus-tcp.mjs`（FC01–FC06/FC15/FC16、`coil`/`di`/`hr`/`hr16s`/`ir`/`hr32i`/`hr32f`、`ifa_modbus_run_plan`）；
  * 新增 `mcp/lib/xlsx-writer.mjs` 与 `mcp/lib/report.mjs`（`ifa_report_write` 直出 `acceptance-report.md` / `.json` / 多工作表 `.xlsx`）。
* **平面 4 提权 UIA 边界与辅助工具**：
  * 新增 `plugins/ifa-openapi/scripts/ifa-uia.ps1`（兼容 PS 5.1 与 `pwsh` 7，实测非提权会话受 UIPI 隔离只能看到顶层 `HwndWrapper[iFA;...]`、`0` 子控件）；
  * 实测 `popup-watch.ps1` 在 Windows PowerShell 5.1 下可正常 `-ListWindows` / `-Status`，且在 iFA 重启时自动追踪新 PID；
  * `mcp/test/run-tests.mjs` 扩充至 **17 项**离线测试（新增 LD Rung、空 `deviceId` 守卫、OpenXML `.xlsx` 验收包、Mock Modbus TCP 服务端测试）。

## 0.18.0 - 2026-12-26 (四平面全覆盖架构 + 动态 221-RPC 目录 + 弹窗预检护栏 + PLCopenXML / ExImport / 仿真规划)

* **动态全量 gRPC API 覆盖（221/221 live RPCs）**：
  * 新增 `mcp/lib/risk-policy.mjs`：统一对 7 个服务全部 221+ RPC（含未来新增接口）进行 `readonly` / `edit` / `full` 分级、反射字段名预校验、`popup-watch.state.json` 心跳探测、弹窗阻塞拦截（`CloseProject(save=false)`、`AddSubDevice`、在线/下载/扫描 RPC）、崩溃/丢数据拦截（`CreateLinker`、`CreateLink`、`ChangeHMINetWorkToDefault`）以及 `CreateAlarmLevels` 必填颜色对象守卫；
  * 新增 `mcp/lib/rpc-catalog.mjs`：`ifa_search_rpcs` + `ifa_call_catalog_rpc`（`readonly` 模式下即可安全调用全部只读 RPC，无需切到 `full`）以及纯只读 `ifa_compat_probe` 四平面能力矩阵探测；
  * 新增 `mcp/lib/extra-tools.mjs`：补齐 PLC（`PRG/FB/FC/Method/Action/Group`、`Struct/Enum/Alias/Union` 原生 DUT CRUD、GVL、Task、用户库、`ExportSTSourceFileWithRelated`、`Get/SetDeviceIPInProject`）、Device/Project（创建/改名/删除、端口、协议、树节点、`ConnectHMIToPLC`）、HMI 数据面与 V1.5.3.5 原生屏/GraphSymbol 属性读写（报警、记录、文本列表、计划、周期、连接、变量表、变量安全上下限、`Get/UpdateScreenProperty`、`GetAvailableGraphSymbolElement`）。
* **声明式 HMI 页面布局引擎（`mcp/lib/hmi-layout.mjs`）**：`ifa_hmi_apply_layout` 支持别名映射、网格自动排版、画布越界与元素重叠离线检测、`dryRun: true` 预览以及落屏后回读校验。
* **格式交换与仿真规划模块（零依赖离线可用）**：
  * `mcp/lib/plcopenxml.mjs`：IEC 61131-3 `tc6_0201` XML 构建、摘要检查与差分对比（`ifa_plcopenxml_build` / `ifa_plcopenxml_inspect`）；
  * `mcp/lib/eximport.mjs`：运行时只读读取本机 `Bin\Config\ExImport\*.json`（不随包分发厂商文件），生成带 UTF-8 BOM 的严格校验 CSV（`ifa_eximport_list` / `inspect` / `build_csv`）；
  * `mcp/lib/sim-plan.mjs`：只读探测本机 `PLCSim`、内嵌 `InovanceOpcUaServer`（`ServerConfig.ini`）、Web 诊断与 `FA.VariableSimulator.exe`（`ifa_sim_probe_local`），并提供声明式 OPC UA / Modbus 测试用例校验与断言引擎（`ifa_sim_validate_plan`）。*注：无头拉起 `PLCSim` 及真实 OPC UA / Modbus 驱动仍待真机实测验证。*
* **文档与 CI 维护**：
  * 新增 `references/22-full-automation-architecture.md`，完整记录 221-RPC 实测缺口审计、四平面架构及自动化上限边界；确认 `popup-watch.ps1` 在 Windows PowerShell 5.1 下 AST 解析为 0 错误；
  * 修正下方 `0.17.0` 记录中的 CI 参数（实际执行 `selftest -SkipWrites -SkipLive`）；
  * `.github/workflows/ci.yml` 升级 `actions/checkout@v7` 与 `actions/setup-node@v7` 以消除 Node 20 弃用告警；
  * `mcp/test/run-tests.mjs` 扩充至 **13 项**纯离线单测/集成测试。

## 0.17.0 - 2026-12-26 (零依赖 Node.js MCP Server + CI + V1.5.3.5 实测发现 + 文档一致性清理)

* **新增零依赖 Node.js 动态反射 gRPC + MCP Server（`mcp/`）**：
  * 纯 Node.js ≥ 18 内置模块（`http2`、`fs`、`path`、`crypto`），无需 `npm install`、无需加载厂商 DLL、无需 PowerShell 7；
  * 通过 `grpc.reflection.v1alpha.ServerReflection` 在线拉取全部 7 个服务 / 221 RPC / 414 Message / 15 Enum；
  * 内置 3 级安全权限分级 `IFA_MODE=readonly|edit|full`（默认 `readonly`），破坏性/原始 RPC 调用强制要求 `confirm: true`，`ifa_project_save` 内置空设备模型防误覆盖守卫；
  * 新增 **原生 ST 往返工作区**（`ifa_st_workspace_export` / `ifa_st_workspace_apply`）：按对象导出 `.st` + SHA-256 基线清单、写回前漂移检测、编译门禁失败自动回滚、自动跳过 `SYS_VAR`；
  * 新增离线测试套件 `mcp/test/run-tests.mjs`（内置 Mock HTTP/2 gRPC + `ServerReflection` 服务端，覆盖编解码、权限分级、ST 往返与回滚、MCP stdio 握手）。
* **新增 GitHub Actions CI（`.github/workflows/ci.yml`）**：在 `windows-latest`（自带真实 `pwsh` 7 和 Node.js 22）自动执行 `mcp/test/run-tests.mjs`、PowerShell UTF-8 AST 解析、JSON 解析、`ifa.ps1 selftest -SkipWrites -SkipLive`、Markdown 相对断链校验及厂商版权词/禁止文件守卫。
* **iFA Evolution `V1R5C3B5.R.2`（V1.5.3.5）实测发现与 bug 修复**：
  * 实测确认 View 服务由 64 个增至 **80 个 RPC**，新开放的 HMI 元素级 CRUD（`GetAvailableGraphElement`、`CreateScreenElement`、`GetScreenElements`、`GetScreenElementProperty`、`UpdateScreenElementProperty`、`DeleteScreenElements`）全部验证通过（已封装进 MCP 工具）；
  * 实测确认 `ExportSTSourceFile` / `ImportSTSourceFile`（字节级 1:1 往返）与 `GetPlcNodeItemsToXml`（`tc6_0201`）可用；
  * 实测确认 `GetAllControllerDeviceTypeInfos` 无工程打开也可查询，且 `GetMd5CodeByDeviceName` 返回值自带多余双引号（MCP 已自动剥离）；`GL20-1600END` 在 `deviceType=1/4/5` 有返回；
  * 实测确认旧版 `AddInputOutputModule` / `AddNetworkSlaveModule` / `AddServoSystem` / `AddInputOutputModuleOfCoupler` 四个 RPC 已从 V1R5C3B5.R.2 协议 DLL 中移除；
  * **修 bug**：`IfaOpenApi.psm1` 中 `Invoke-IfaSubDevice -Action add` 原误传 `portId`，已修正为 proto 实际字段名 `parentId` 并补上 `subDeviceOrder`；记录实测 `AddSubDevice` 对 `Inovance_Bus` + `GL20-1600END` 超时 30 s 且可能弹模态框的风险；
  * `assets/error-codes.tsv` 新增实测业务码 `10038`、`10045`、`20015`。
* **消除文档前后矛盾**：在 `references/10-known-limitations.md` 顶部增加“当前生效状态总表”，消除旧版 §10.3 与 §10.3.2/§11.14 冲突；统一 `ChangeHMINetWorkToDefault` 为高风险慎用（`references/04-hmi-view.md`、`assets/blueprints/alarm-engineering.json` 默认 `networkDefault: false`）。
* **弹窗风险防护**：MCP 的 `ifa_compile`、`ifa_project_close`（默认 `save: true`）、`ifa_rpc_call` 显式标注 WPF 提权弹窗风险与 `watch-popups` 提醒。

## 0.16.4 - 2026-12-26 (开源合规清理版)

* **移除受版权限制的厂商资料与派生全文**：不再随包分发官方 PDF 手册缓存（`references/help/ifa.tsv.gz`、`it9000.tsv.gz`、`ifa-outline.tsv.gz`）、手册逐字摘录（`12-ifa-help-index.md`、`14-hmi-run-and-simulation.md`、`15-hmi-system-functions.md`、`16-hmi-events-and-animation.md` 以及 `13-hmi-control-catalogue.md` 中的手册正文）、故障码全文表（`assets/fault-codes.tsv.gz`），以及由厂商协议程序集导出的目录文件（`07-method-index.md`、`08-message-catalog.md`、`ifa_grpc_methods.csv`）。
* `references/13-hmi-control-catalogue.md` 保留实测采集的 51 个控件 `EleType` 映射表。
* **本地生成与优雅降级**：`dump-descriptors.ps1` 支持 `IFA_OPENAPI_API_DIR` 环境变量并在本地生成 `07/08/CSV`；`ifa.ps1` 的 `selftest`、`explain`、`docs` 在缺少可选厂商派生文件时改为跳过或给出清晰提示（不崩溃）。
* **补齐开源基础设施**：新增 `LICENSE`（MIT）、`THIRD_PARTY_NOTICES.md`（非官方声明与除外资产说明）、`.gitignore`（防止误提交本地生成的厂商派生文件）。
* **修复分发细节**：补齐英文 `install.cmd`（与 `安装.cmd` 并存，修复 README 提及的文件名）；将 marketplace 名从 `ifa-local` 改为 `ifa-openapi-plugin`（同步更新 `marketplace.json`、`install.ps1`、`popup-watch.ps1`、中英文说明）。
* *注：本打包环境未检测到 PowerShell 7（`pwsh`），本版本仅完成 PowerShell 5.1 AST 语法解析、JSON 校验及包内容检查，尚未重跑需要 `pwsh` 7+ 的 `selftest` 与实机 `doctor`。*

## 0.16.3 - 2026-09-19 (修 0.16.1 引入的方案库目录回退 bug)

* **修**：0.16.1 的"方案库目录回退"把 `.fasln` 的**父目录**当成了方案库根目录，而工程其实住在
  `<方案库>\<工程名>\<工程名>.fasln` 里——方案库根目录要再往上一层。后果：当计划没有写目录、又没有
  `IFA_SOLUTIONS_ROOT`、而当时有工程打开时，新工程会被建到**上一个工程自己的文件夹里**
  （`...\Solutions\_ifa_p5check\_ifa_p5check\_ifa_p5check.fasln`），随后那批蓝图步骤因为"新工程是空的、
  没有 PLC"而失败。**是测试套件在打包前跑的那一遍逮到的**（fulltest 145/149），已改成两级父目录 +
  目录存在性校验，复现同样的回放场景确认 8 步 0 失败；随后 4 套全绿（26/26、40/40、149/149、自愈）。
* 顺带：`references/09` 里示例 `doctor` 输出不再出现作者机器的真实状态目录路径（改成
  `%LOCALAPPDATA%\ifa-openapi`）；`SKILL.md` 说明 `tools/…`、`analysis/…` 属于开发工作区、不在插件包里。

## 0.16.1 - 2026-09-19 (打包给别人之前的一次可移植性检查)

把插件发给同事之前做了一轮"换台机器能不能装起来"的检查，结果与改动：

* **脚本里没有任何写死本机路径**（唯一的 `LiuYukun` 是 manifest 里的作者名）；API 目录本来就是
  自动探测 + `IFA_OPENAPI_API_DIR` 兜底。
* **示例蓝图里写死了 `D:\iFA Evolution Data\Solutions`** —— 对方 iFA 装在别的盘就会在第一次蓝图
  时报路径错。现在新工程目录按顺序解析：计划里的目录（当它的盘符/UNC 根存在）→ `$env:IFA_SOLUTIONS_ROOT`
  → 当前（或最近）打开的工程所在目录 → 内置默认；用了回退会打印一行警告。实测：计划写
  `Z:\NoSuchDrive\Solutions` + `IFA_SOLUTIONS_ROOT` 指向临时目录 → 工程确实建在临时目录里。
* 中文 `安装说明.md` 与英文 `README.md` 都补上这两个环境变量（`IFA_OPENAPI_API_DIR`、
  `IFA_SOLUTIONS_ROOT`）的用法；`references/09` 写明目录解析顺序。

## 0.16.0 - 2026-09-17 (性能：先量再改)

先量（`tools/prof.ps1` / `tools/bench.ps1`），再按数据改三处，最后重跑 4 套确认没改坏：

* **把 C# 窗口探测改成惰性编译**：`Add-Type`（读 iFA 窗口标题用，只有楔住自愈和 `restart-ifa` 需要）
  原先放在模块顶层，于是**每条命令都编一次 C#**——模块导入实测 **343 ms**。现在首次使用时才编译
  （`Initialize-IfaWindowProbe`），模块导入降到 **38 ms**；`hmi nodes` 1042 → **772 ms**、
  `discover` 865 → **615 ms**、`doctor` 949 → 886 ms。不读窗口标题的命令一分钱都不付，冷路径首次
  仍付 ~340 ms、之后 4 ms。
* **监视器启停不再起进程**：原先 CLI 为了启停监视器各 spawn 一次 pwsh（实测 533/675 ms），改成直接
  调用模块里的任务逻辑（`schtasks /run` 与 `/end` 各 **16 ms**），`compile` 与 `blueprint` 每次约省
  **1.1 s**；`popup-watch.ps1 -Start/-Stop/-Status` 委托同一份实现，避免两份逻辑漂移。
* **状态目录按进程缓存**：`Get-IfaStateRoot` 每次都要建目录、写探针再删（约 9 ms 真实 I/O），一个命令
  会调多次；运行期间答案不会变，现在只解析一次。

`selftest -SkipWrites` 1798 → 1645 ms；整套 4 套测试的总耗时从 ~300-325 s 降到 **283 s**。
**测过但故意不做**的四项（按数据判断不划算或有害）写在 `references/18-performance.md`：只加载需要的
程序集、常驻进程、缓存反射类型、缓存 PLC/HMI 列表（会破坏"写后回读"的可信度）。

## 0.15.0 - 2026-09-17 (P10：模块添加族带清理受控尝试 + 链路族明确拒绝)

* **`devices module-add -Force [-Kind module|coupler|slave|servo]`**：把历史上最会留垃圾的一族做成
  **受控尝试**——默认拒绝并说明原因；`-Force` 后先快照、**只调用一次**（绝不循环）、再把设备清单与
  调用前逐条对比，**把失败新增的节点删掉**，最后打印业务码与可执行 hint。实测：尝试 → `10004
  创建本地IO失败` → `devices tree` 与 `logic tree` 的硬件节点都**没有留下任何孤儿节点**（清理逻辑作为
  兜底保留）；同一次运行里快照 id 也正常打印。
* **`devices link-create` 明确拒绝**：`CreateLinker` 曾把 `iFA.exe` 打崩、`CreateLink` 事后无法校验，
  所以这条命令不发起调用，只说明原因并给出安全替代 `hmi link-plc`（内部是已验证的 `ConnectHMIToPLC`）。
* 文档同步：`references/21`（模块族判定从 `no` 升级为 `guarded` 并写明实测）、`references/20` 命令清单
  补上 scan/online/offline/download/license/module-add/link-create。
* 对**已安装副本**跑完整 4 套：26/26、40/40、**147/147**、自愈套件全绿（本轮唯一未变的仍是
  `AddInputOutputModule` 家族本身不可用——这是 iFA 侧的事实，不是插件缺陷）。

## 0.14.0 - 2026-09-17 (P10：危险族带护栏 + 会话卫生验收)

* **四条带护栏的命令**（默认只读或直接拒绝，必须 `-Force` 才动真机，且自动挂弹窗监视器）：
  * `devices scan [-Ip <addr>] [-Seconds n] -Force` → `ScanAllDevice` / `ScanDeviceByIP`，超时自动
    `CancelScanDevice`；实测 5 秒返回"0 台设备"（无硬件时的正常结果）、退出码 0、iFA 健康如初。
  * `devices download -Force [-NoSnapshot]` → 先强制零错误编译 → 自动快照 → `BeforeDownloadData` →
    `DownloadData` → `AfterDownloadData`；无在线设备时停在 Before 并给出 `code=2` 与可执行 hint。
  * `devices online|offline -Force`：实测在模拟工程上也会返回成功（iFA 接受"上线"而不检查硬件），
    已在文档里写明——真正的判据是设备是否响应（扫描/授权）。
  * `devices license -Value <device_code> [-Name <sn>]`：只读的指纹与授权申请；实测未知设备码不是
    报错而是"成功但空数据"，现在明确输出"(no data …)"并以退出码 5 结束。
* **会话卫生验收**（fulltest 新增步骤）：改一处 → `project finish` → 重开 → 断言改动还在，再删除。
  同时新增四条拒绝路径断言（`devices scan/download/online` 无 `-Force` 时退出码 5 并说明原因，
  `devices license` 无数据时退出码 5）。
* **修监视器漏掉的非模态弹窗**（用户实际看到"设备扫描"窗没被处理）：原来的判据只有"外壳窗口被禁用"
  =模态，而 iFA 的**设备扫描窗是非模态的**（外壳仍 enabled），于是被跳过并留在屏幕上。现在第二条判据是
  **owner 等于外壳窗口**——这正是"IDE 自己的对话框"的精确特征，且主窗口依旧绝不被触碰。实测：加上后
  监视器 3 秒内用 SC_CLOSE 关掉了那个残留的扫描窗。
* 修蓝图的 `-Project` 比较：`Resolve-Path` 落在尚不存在的 `.fasln` 上会抛终止性错误（`-ErrorAction
  SilentlyContinue` 压不住），只要当时有别的工程打开就会让 solution 步骤失败——改用 `GetFullPath` 比较，
  并复现原场景确认修复。

## 0.13.0 - 2026-09-17 (P9 收尾：英文文档)

* **`references/00-quick-start.en.md`**：英文版十分钟上手，与中文版逐节对应（先决条件 → doctor →
  一键蓝图 → 命令速查 → 交付物 → 常见问题 → 两条必须知道的限制），两版互相指引。
* **包内 `README.md`**：英文安装说明（双击 `install.cmd` 或手工三步、`doctor`/`selftest` 校验、
  首批命令、可选的一次性 UAC 注册、能力边界、卸载与残留位置）。中文 `安装说明.md` 顶部指向它。
* `SKILL.md` 顶部同时给出中英文入口；索引补上英文快速上手。

## 0.12.0 - 2026-09-17 (P11：跨工程批处理 + 危险接口总表)

* **跨工程批处理**：`blueprint -File plan.json -Batch batch.json -Out <目录>`，一份计划跑 N 个工程。
  `batch.json` 里每个工程可带 `set` 覆盖 `{{占位符}}`（在解析前对计划**文本**替换，未替换的占位符
  直接报错）。每个工程：存在就打开、不存在就新建；交付物落在 `<目录>\<工程名>`，汇总报告
  `<目录>\batch-report.md` + `.json`（哪个工程通过、失败在哪个步骤、交付物在哪）。一个工程失败不会
  中断整批（这正是想要的：知道 N 个里哪些成了），`-StopOnError` 可选。**实测**：2 个工程从零跑完，
  各 15 步 0 失败、PLC 编译 0 错误、验收 6/6；fulltest 新增"2 工程批处理"步骤。
* **危险接口总表** `references/21-dangerous-interfaces.md`：把会动真机、弹窗或毁数据的接口逐条给出
  判定——**safe / guarded / half（需要人在现场）/ no**——并写清"卡在哪、怎么用"。覆盖设备删除与替换、
  快照回滚、`ImportObjectByText`、模块/链路/端口/轴与库绑定、扫描与下载/上传/烧录、授权与指纹、
  以及 `KillApp` 这类未注册服务。
* 修三处"空值被当成一项"的同族缺陷（都实测复现过）：蓝图缺 `hmi`/`logic` 段时 `$Plan['x']['y']`
  索引 $null 直接崩（现在缺失段归一化成空表）；`@($null).Count` 是 **1** 而不是 0，导致"缺 HMI 的
  PLC-only 计划"被判成需要 HMI；`$null | ForEach-Object` 会**执行一次**，于是没有 `variables` 的
  程序单元被写进一条空声明（`: ;`）而编译失败——就是 0.4.0 那个 GVL 占位行 bug 的同族版本。
* 修"冷启动第一个设备"：批处理的第一个工程在刚启动的 iFA 上，`CreateDevice` 连试 3 次都是
  `10003 设备创建失败`（第二个工程就正常）；`New-IfaPlc` 改为 4 次尝试、退避 1.5/3/6 秒。
* 新建工程后增加 3 秒静置再建设备（同上，iFA 还在热身）。

## 0.11.0 - 2026-09-16 (P11：分发与生态，第一批)

* **`tools/package-plugin.ps1`**：把发版的五步手工动作固化成一条命令——同步 `dist`、**校验副本与
  工作区逐文件一致**（多一个少一个都拒绝打包）、带上安装器、打包并**读回压缩包校验里面的版本号**、
  复制到桌面。默认 `-SkipDesktop` 可只留 dist。
* **`tools/install-plugin.ps1` + `安装.cmd`**：随包发布，收件人双击即可装（检查 pwsh / codex、
  注册本地 marketplace、安装插件、若 iFA 在线顺手跑一次 `doctor`、打印下一步）。
* **本 CHANGELOG**：随插件发布，按轮次记录改了什么、修了什么。

## 0.10.0 - 2026-09-16 (P9：文档收尾)

* **能力矩阵刷新**：`references/17` 新增 "Rounds 5-9"，把 P7-P9 改变的每一行写成"之前 → 现在"，
  并给出当前套件口径（40 + 26 + 135 步 + 两个专项工具）。
* **`SKILL.md` 瘦身 704 → 517 行**：性能实测抽到 `references/18-performance.md`，完整子命令清单抽到
  `references/20-command-reference.md`，模块地图从 135 行压成 11 行表；SKILL 只留路由、红线与
  12 行常用命令速查。
* 搬运用 `tools/slim-skill.ps1` / `tools/replace-lines.ps1`：带锚点校验、默认干跑、打印前后行数。

## 0.9.0 - 2026-09-16 (P9：画面出图 + 中文上手)

* **画面出图**：`hmi page-shot -Name <画面> -Out <png> [-Scale n]`、`hmi page-shots -Out <目录>`，
  `export` 默认附带 `pages\*.png`（`-NoPageImages` 关）。`Get-IfaPageModel` 解码页面文件（按名字查
  `k` 属性表，绝不按下标），`Export-IfaPageImage` 用 `System.Drawing` 重绘背景/图元框/文本/填充色/
  类型名 + 50px 网格，页脚注明"重绘非截图"。不需要任何图像库。
* **中文快速上手** `references/00-quick-start.md`，`SKILL.md` 顶部与索引指向它。
* 修：页面节点 `309/311` 其实是容器（导出报 `30003 节点不存在`），只有 `306` 是页面；
  `-OutDir` 未转绝对路径导致 `30008 文件目录不存在`；`New-Object System.Drawing.RectangleF(...)`
  误算参数个数 → 全面改用 `::new()`；`"$name:"` 被当成作用域分隔符导致模块加载失败。

## 0.8.0 - 2026-09-16 (P9：验收报告 + 错误码)

* **验收报告**：`accept` 写出 `acceptance-report.docx` + `.md`，`-ReportPdf` 再加 PDF（有 Word 时经
  COM 转换）。DOCX 由插件自己写（`New-IfaDocx`，5 个 OOXML 部件，不需要 Office/Python），
  `Test-IfaDocx` 写后回读。
* **错误码 hint**：业务码字典补到 33 条（10019/10022/10032/10049/20002/20007/20013/20016/20032/
  20036/20044/20055/20056/30013 …），并加 `error-code-hints` 自检守卫：文档里出现的业务码没有 hint
  就判 CHANGED。
* 修：`$pdf` 局部变量覆盖 `-Pdf` 开关参数；Word 按自己的目录解析相对路径（转绝对路径）；
  一次补丁误落到同签名的另一函数（被冒烟检查逮住）；fulltest 断言只看前 4 段文本。

## 0.7.0 - 2026-09-16 (P9：Excel / CSV 交付物)

* **表格交付**：`tables -Out <file.xlsx|目录> [-Format xlsx|csv]`，`export` 默认附带 `tables.xlsx` +
  `tables\*.csv`。工作簿 8 张表（设备 / PLC任务 / PLC全局变量 / PLC对象 / HMI变量 / HMI报警 /
  HMI记录 / HMI文本列表）；`New-IfaXlsx` 直接写最小 OOXML（不需要 Excel/Python），`Test-IfaXlsx`
  写后回读；CSV 为 UTF-8 带 BOM，空表也保留表头。
* 修：`New-Object System.Collections.Generic.List[object]` 建出的列表用 `@($list)` 会抛
  `Argument types do not match`（本机 PowerShell 7.6），插件与工具 44 处统一改成 `::new()`；
  `$x = if (...) { @() }` 会把空数组塌成 `$null` 导致 Mandatory 参数绑定失败。

## 0.6.0 - 2026-09-16 (P8：重试与脏状态自愈)

* **传输层重试**：连接未送达 / gRPC 14 UNAVAILABLE 自动重建连接重试（≤3 次、带退避）；
  **超时绝不重试**（请求可能仍在 iFA 内执行），业务错误码不重试。开关 `-NoRetry`。
* **10014 楔住自愈**：判定 = 代码 10013/10014 **且** IDE 外壳窗口仍挂着工程（空工程时 10014 是正常
  回答）；命中后自动重启 iFA → 等就绪 → 重开记忆中的工程 → 重发原调用。每进程一次 + 10 分钟冷却，
  开关 `-NoSelfHeal`。验收工具 `tools/test-selfheal.ps1`。
* 修：自愈把"工程文件夹"当 `.fasln` 喂给 `Project.Open`（每次都 10014 并弹"项目文件未找到或不存在"）
  → 加 `Resolve-IfaSolutionFilePath` 归一化；弹窗监视器改用 `SendMessageTimeout` 读标题（原来 UI 线程
  忙时会把监视器整个卡死）、按标题识别外壳窗口（`MainWindowTitle` 会被进度遮罩骗到）、跟随 iFA 重启。

## 0.5.0 - 2026-09-16 (P8：弹窗监视器)

* **弹窗监视器**：`scripts/popup-watch.ps1` 重写为唯一实现，`ifa.ps1 watch-popups
  <register|start|stop|status>` 驱动；`compile` / `hmi compile` / `blueprint` 在任务已注册时自动伴随起停
  （`-NoWatchPopups` 关）。安全判据三重：不是主窗口、标题不以 `iFA Evolution` 开头、**且主窗口处于
  禁用状态**（模态弹窗的实测特征），再加停留时间过滤 0.6 秒就消失的编译进度窗。
* **静默重启**：`scripts/restart-ifa.ps1` + 一次性计划任务（`/RL HIGHEST /IT`），之后重启 iFA
  不再弹 UAC。实测：故意用错误路径触发 iFA 的 `注意` 弹窗 → 监视器 `mainDisabled=True → VK_RETURN
  → closed by VK_RETURN`，被阻塞的 RPC 立刻返回，随后 `project open` 一次成功。
* 记录两条环境坑：`schtasks /create /tr` 会把引号存进可执行文件路径（改用 `Schedule.Service`）；
  本会话写进 `%LOCALAPPDATA%`/`%APPDATA%` 的文件对计划任务进程不可见（监视器文件因此放在
  `%USERPROFILE%\ifa-openapi`）。

## 0.4.0 - 2026-09-16 (P7：一键蓝图)

* **`blueprint -File plan.json`**：一份 JSON 描述工程/设备/PLC 程序/HMI 画面/编译/交付，一条命令产出
  成品并自验收（复用 P1-P6 全部能力）。步骤化输出、幂等、`-DryRun`、`-Project` 回放、`-Plc`/`-Hmi`
  覆盖设备名、失败退出码 7。三份示例（点灯 / 报警 / 参数设定）各自从零建工程实测：14 步 0 失败、
  PLC 编译 0 错误、验收 6/6。
* 护栏：回放既有工程前自动快照（`-NoSnapshot` 关、`-RollbackOnFailure` 自动回滚）；模型未加载/
  没有 PLC 时 `models` 步骤直接失败而不是"假装成功"。
* 修：全新工程的 `默认变量表` 带一条无名无类型占位行，读改写会把它写回并让下次编译报
  `变量声明区 发现非预期的记号':'`；**相对路径被 iFA 按它自己的工作目录解析**（`-Out .\x` 写到
  `D:\iFA Evolution\Bin\x`，接着 `hmi page-import` 报 `30009`）→ CLI 入口统一转绝对路径；
  蓝图验收传 `-Plc` 时取错字段。

## 0.3.0 - 2026-09-16 (P0-P6：基座、缺口与模板)

* 覆盖补齐：工程/设备树编辑族、逻辑类型与 POU 变体（DUT/枚举/结构体/别名/方法/动作）、HMI 删除族、
  画面管理、快照回滚、交付导出与验收门禁。
* **画面配方 4 → 14 个**，`hmi page-build/page-new/page-import` 走画面文件通道；新增空白画面资产与
  控件模板库。
* 自测体系：`selftest`、`tools/selftest-hmi-objects.ps1`、`tools/fulltest.ps1`。
* 修（部分）：`logic` 系列只认 GUID 不认名称；`hmi page-import` 误要求 `-Out`；`snapshot restore`
  用 `isSave=false` 关工程会卡死；**`snapshot restore` 复制失败仍报成功**（robocopy 退出码 0）；
  `hmi var-add` 数值变量量程为空导致 HMI 编译失败；`logic doc-set/import` 只要完整 ST 文档且无提示；
  `logic attach` 只认 EtherCAT 任务；只能建不能删（新增 `logic delete`、`hmi delete -Kind`）。

## 0.2.x - 0.1.x - 2026-09-15 (起步)

* 从安装目录的 `Bin\Api\*.dll` 里提取 protobuf 描述符，确认 gRPC OpenAPI 在 `127.0.0.1:9000`
  （h2c、无鉴权、224 个一元 RPC、7 个已注册服务）。
* 动态客户端（`ifa-grpc.ps1`）：不生成代码，升级 iFA 后重新提取即可；`ifa.ps1` 逐步长成统一 CLI。
* 反向解析 HMI 画面文件格式（列式索引、104 属性表、图元编码、按钮事件、指示灯颜色动画）。

## 已知边界（不随版本变化）

起始画面仍需在 IDE 点一次；生成画面里按钮的事件动作会被校验器清空，需要 IDE 补一次；安全 PLC、
运动控制/CAM、驱动器参数、在线监视与强制、工程保护与用户管理、固件/工程升级在协议里根本没有。
详见 `skills/ifa-openapi/references/10-known-limitations.md` 与 `17-documented-vs-api-coverage.md`。
