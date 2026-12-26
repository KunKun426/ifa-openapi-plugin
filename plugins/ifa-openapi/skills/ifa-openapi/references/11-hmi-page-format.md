# Module 11 — HMI page file format (reverse engineered)

This is the format behind `ExportGraphPage` / `ImportGraphPage`. It was decoded from a real page
(`双屏测试` → `HMI_1` → `画面_1`, five elements) on 2026-09-15.

**Fully verified on 2026-09-15**: export → decode → generate → import → export again keeps every
element, variable binding, text, button event and lamp animation intact. Details in §11.9.

## 11.1 The page is a folder

`ExportGraphPage {deviceId, name, folderPath}` writes `<folderPath>\<pageName>\` containing:

| File | Content |
| --- | --- |
| `page` | page attributes **and** the element list |
| `events` | element event bindings (what a button does when clicked) |
| `common` | `{"k":[],"v":{"ds":"1920,1080"}}` — device screen size |
| `textResource` | text-resource bookkeeping: `{"k":[],"v":{"rs":"{...}"}}` |
| `resources` | `[]` |
| `type` | `0` |

## 11.2 The columnar encoding

Every file is `{"k":[<property names>], "v":{...}}`. Property values are stored **by index**:

```
k[i]  ==  v.a["<i+1>"]
```

`page` has one `k` array with **104 names**, and the same array is used for the page's own
attributes (`v.a`), the elements (`v.d`), the layers (`v.l`) and (`v.t`). An element is an object
whose keys are those same indices, e.g. `"12"` = `k[11]` = `Position`.

Page-level keys of `v`:

| Key | Meaning |
| --- | --- |
| `a` | page attributes (index-keyed) |
| `d` | element list (each element is index-keyed) |
| `l` | 16 layers (`层_0` … `层_15`), also index-keyed |
| `t` | extra list, empty in the sample |

## 11.3 The property table

```
 1 BackGroundColor         27 ActDescription          53 HorizontalFillStyle     79 ReadVariableTagId
 2 BorderStyle             28 Authority               54 HorizontallyFlipped     80 ReadWriteSame
 3 CloseBoxVisible         29 BackgroundColor         55 HotKey                  81 RelativeCenter
 4 Desc                    30 BackgroundTransparency  56 InOutMode               82 Rotate
 5 FrameStyle              31 Bold                    57 InflectionPoint         83 ShowMode
 6 GraphicsEventIDList     32 BorderColor             58 IntegerDigits           84 Stretching
 7 GridVisible             33 BorderWidth             59 IsAccssByScript         85 Strikeout
 8 Id                      34 Brush                   60 IsCipherTextShow        86 TabIndex
 9 Name                    35 BrushFillPercentage     61 IsEnable                87 TipText
10 PageGroupId             36 Decimals                62 IsEnableTip             88 Transparency
11 PageNum                 37 Delete                  63 IsLock                  89 UT
12 Position                38 DisplayLCD              64 IsLockWidth             90 Underline
13 RulerVisible            39 DrawOptions             65 IsRecord                91 VerticalFillPercentage
14 Size                    40 EleType                 66 IsRunVisible            92 VerticalFillStyle
15 TitleVisible            41 EleTypeString           67 IsSymbol                93 VerticallyFlipped
16 Type                    42 ElmId                   68 IsVisible               94 WriteVariableTagId
17 WindowStyle             43 FillStyle               69 Italic                  95 ZOrder
18 _order                  44 Font                    70 LayerId                 96 (empty)
19 deleteFlag              45 FontFamily              71 Layout                  97 BackGroundTransparency
20 id                      46 FontSize                72 LeadingZero             98 TextAdaptation
21 IsCurrent               47 ForegroundColor         73 LineColor               99 TextAnchorMode
22 Number                  48 ForegroundTransparency  74 LineType               100 TextContent
23 OfflineVisible          49 GraphSymbolId           75 LineWidth              101 TextOrientation
24 OnlineVisible           50 GroupId                 76 PercentageFillMode     102 CircleCenter
25 PicId                   51 HorizontalAlignment     77 Priority               103 InterfaceEvents
26 AbsoluteCenter          52 HorizontalFillPercentage 78 RadiusSize           104 PropertyAnimation_Brush
```

Watch the two similarly named pairs: `29 BackgroundColor` vs `1 BackGroundColor`, and
`30 BackgroundTransparency` vs `97 BackGroundTransparency`. Both exist and mean different things.

## 11.4 Element types seen

| `EleType` | `EleTypeString` | Sample |
| --- | --- | --- |
| `103` | 圆 | 110×110 circle, used as the lamp |
| `109` | 文本域 | text label |
| `701` | 数值IO域 | numeric I/O field, both read and write |

**All 51 element codes are now harvested** - see the table in
[13-hmi-control-catalogue.md](13-hmi-control-catalogue.md) (source: `references/help/element-types.tsv`).
Only the documented `多媒体` control is missing, because the toolbox does not offer it on an
IT9156E screen in V1.5.2.5.

`Type` (16) is a coarser class: `0` for the circle and the text fields, `2` for the numeric I/O
field.

## 11.5 Variable references

Variables appear as strings in the form:

```
d:<deviceIndex>,i:<variableId>,n:<variableName>
```

Example from the sample: `d:0,i:53,n:写灯1`. They are used by `ReadVariableTagId` (79) and
`WriteVariableTagId` (94) on an element.

## 11.6 A button: the event file

`events` uses its own key list:

```
k = ["GUID","enable","functions","id","trigger","value","varId"]
```

and `v.e` is the event list, `v.i` the index list. A real entry:

```json
{"1":"8d6bcaa9-0312-4dd4-98fe-d3ea58822fde","2":"1",
 "3":"[{\"displayName\":\"\",\"func\":\"invertBit\",\"funcType\":1,\"id\":\"2e3453bd-...\",
        \"parameters\":[{\"isVariable\":true,\"name\":\"Variable\",\"type\":\"Boolean\",
                         \"value\":\"d:0,i:53,n:写灯1\"}, ...],\"relationInfo\":\"0\",\"scriptId\":-1}]",
 "4":"1","5":"MouseLeftBtnRelease","6":"","7":"-1"}
```

* `id` (4) is the event id; the element references it through `GraphicsEventIDList` (6).
* `trigger` (5) is `MouseLeftBtnRelease` — i.e. "on click".
* `functions` (3) is a **JSON string** holding an array of actions. Here one action:
  `func: "invertBit"` (toggle a bit) on parameter `Variable` = `d:0,i:53,n:写灯1`.

So "a button that toggles a lamp" = an element whose `GraphicsEventIDList` contains an event, plus
an entry in `events` with trigger `MouseLeftBtnRelease` and function `invertBit` bound to the
variable.

## 11.7 A lamp: variable-driven colour

The sample's circle carries `PropertyAnimation_Brush` (104):

```json
{"IsConfig":true,"AnimationInfo":{
   "ActiveState":true,"DataType":1,"ElmId":6,
   "Expression":"读灯1","ExpressionType":1,
   "Variable":"d:0,i:54,n:读灯1",
   "VariableExpression":[{"Desc":"DefaultData","Expression":"读灯1","Variable":"d:0,i:54,n:读灯1"}],
   "FillList":[
     {"Order":1,"ValueNumber":"0","MoveNumber":{"BrushColor":"FF0000", ... }},
     {"Order":2,"ValueNumber":"1","MoveNumber":{"BrushColor":"008000", ... }}
   ],"TriggerType":0}}
```

`FillList` maps a variable value to a whole `Brush` object: value `0` → red `FF0000`,
value `1` → green `008000`. That is exactly a lamp indicator, and it needs no graphics symbol —
just a circle plus this property.

## 11.8 Practical notes

* Round-trip fidelity is confirmed: `ConvertFrom-Json` → `ConvertTo-Json -Depth 100 -Compress`
  reproduces every file exactly, so a generator can be written directly in PowerShell.
* A reference page lives in the workspace at `selftest/hmi-sample/画面_1/` (exported from
  `双屏测试`), together with the decoded schema above.
* **`ImportGraphPage` has not been exercised yet.** Until it is, treat page generation as
  unproven — and remember that the other HMI writers (`CreateVarTable`, `CreateVariable`,
  `CreateLinker`, `CreateGraphSymbol`, `BindVariableToPixel`) are broken or crash the IDE
  (§10.3.1), so the file channel is the only promising route.
  **Update: it is exercised and works — see §11.9.**
* Never save a project whose model is empty (§10.2.1) — that is how the HMI device of
  `主显示屏demo` was wiped.

## 11.9 Generating and importing a page — verified

The whole loop was run against `双屏测试` (HMI_1) on 2026-09-15.

```powershell
# 1. export a real page to see the format
pwsh -File scripts/ifa.ps1 call OpenApiView.v1.IViewDeviceProtoService/ExportGraphPage `
  --json '{"deviceId":"<hmi-guid>","name":"画面_1","folderPath":"C:\\work\\sample"}'

# 2. copy the folder, edit `page` (e.g. change v.a["Name"]), keep the rest byte-identical

# 3. import it into the 画面 group node
pwsh -File scripts/ifa.ps1 call OpenApiView.v1.IViewDeviceProtoService/ImportGraphPage `
  --json '{"deviceId":"<hmi-guid>","parentId":"<画面 group node>","filePath":"C:\\work\\gen\\MyPage"}'
```

What was observed:

* `ImportGraphPage` takes the **page folder path** (not the `page` file) and returns `code 0`.
  `parentId` is the `画面` group node (type 304), which `GetExportNodeItems` reveals.
* the page appears immediately in `GetAllGraphNodes` (type 306) next to the existing one.
* exporting it back and comparing showed **everything preserved**: 5 elements, the same `EleType`
  codes, names, positions, sizes, `ReadVariableTagId`/`WriteVariableTagId`, the text contents, the
  `MouseLeftBtnRelease` + `invertBit` event, and the `PropertyAnimation_Brush` lamp animation with
  `0 → FF0000` / `1 → 008000`.
* iFA normalises on import, and these differences are expected:
  * it **extends the property table** (104 → 106 names, adding `ReferGraphSymbolId` and
    `_ReferGraphSymbolGuid`), so **always resolve element properties by name, not by index**;
  * it reassigns ids (page id, `ElmId`, event id) and moves the imported elements to a **new layer**
    (layer 1 → 17).
* deleting the test page afterwards with `DeleteViewNode {deviceId, nodeId}` works, so a generated
  page can be cleaned up cleanly.

`tools/inspect-page.ps1` prints a decoded summary of a page folder (elements, variables, texts,
animations, events) and resolves everything by name, so it stays correct when the table grows.

## 11.14 The page builder: a screen from a JSON spec

`hmi page-build -Spec <spec.json> -Out <folder>` writes a complete page folder, and
`hmi page-new -Name <page> -Spec <spec.json>` creates the page and fills it in a single call.
Neither needs a reference project any more: element bodies are cloned from
`assets/element-templates/templates.json` (harvested from a page that carried all 51 toolbox
controls, via `tools/harvest-element-templates.py`), and the property table is extended
automatically for names the library has not seen.

```json
{ "name": "按钮灯",
  "elements": [
    { "type": 103, "name": "指示灯", "position": "760,270", "size": "120,120",
      "brush": { "color": "FF0000" },
      "animation": { "variable": "d:0,i:49,n:bLamp", "expression": "bLamp",
                     "states": [ {"value":"0","color":"FF0000"}, {"value":"1","color":"008000"} ] } },
    { "type": 109, "name": "按钮_切换", "position": "420,300", "size": "140,60",
      "text": "按下切换", "fontSize": 18,
      "event": { "trigger": "MouseLeftBtnRelease", "func": "invertBit",
                 "variable": "d:0,i:49,n:bLamp" } } ] }
```

Verified 2026-09-15 with create -> import -> re-export: both elements, the colour animation and the
click event survive. Two details cost real time and are easy to get wrong:

* **`GraphicsEventIDList` must be an array.** The IDE writes `[1]`; a scalar `"1"` imports without
  complaint and then silently drops the entire event (the events file can look perfect).
* the event record needs the second `OperationLog` parameter (`BoolReset` / `false`) and its id must
  also appear in the events file's index list `v.i` - copy the IDE's own record shape.

**Update, same day, after more testing: the event *record* survives but its action does not.** iFA's
verifier (`DatasVerifyPlugin`) empties the `functions` array (`"3":"[]"`) whenever a generated page
carries an event:

* generated page + generated events -> record kept, `functions` emptied;
* IDE-exported page + generated events -> record kept, `functions` emptied;
* generated page + IDE-exported events -> the whole events file comes back empty;
* IDE-exported page + IDE-exported events (the `双屏测试` sample) -> **kept**, action and all.

So `invertBit` / `setBit` / `resetBit` cannot be authored through the file channel: the *elements*,
their bindings and every animation are fully generatable (verified), the click **action** has to be
set in the IDE (or the page has to be cloned from one the IDE wrote). The templates say so in their
notes; `hmi page-new`, `page-import` and `node-import` all go through the same verifier.

The spec covers `name`, `position`, `size`, `zOrder`, `text`, `fontSize`, `textColor`, `brush`,
`animation`, `readVariable`, `writeVariable` and `event`; anything not listed keeps the template's
value, which is what a first draft wants. `references/13-hmi-control-catalogue.md` has the type
codes.

## 11.10 End-to-end recipe: a new project with a button and a lamp

Verified on 2026-09-15 by building `HMI_按钮灯` from nothing:

```powershell
$ifa = 'scripts/ifa.ps1'

# 1. new project
pwsh -File $ifa project new -Name HMI_按钮灯 -Argument 'D:\iFA Evolution Data\Solutions'

# 2. add the HMI device — CreateViewDevice is unimplemented, CreateDevice is not
pwsh -File $ifa devices add -Model IT9156E -Name HMI_1 -DeviceType 1
#    -> diviceType 2, and iFA builds 画面 / 变量 / 连接 / 报警 + 默认变量表

# 3. create the variable the button will toggle
pwsh -File $ifa hmi var-add -Hmi HMI_1 -Name bLamp -DeviceType 1 -Note '灯状态' -Text 'false'

# 4. generate the page from a reference export and import it
pwsh -File tools/make-button-lamp-page.ps1 `
  -SourcePageDir selftest/hmi-sample/画面_1 -OutDir selftest/hmi-gen/按钮灯 `
  -PageName 按钮灯 -VariableRef 'd:0,i:0,n:bLamp' -VariableName bLamp
pwsh -File $ifa hmi page-import -Hmi HMI_1 -File <abs path>\selftest\hmi-gen\按钮灯
```

The resulting page contains: two `数值IO域` fields bound to `bLamp` (clicking one fires the event),
the labels `按下切换` / `指示灯`, and a `圆` whose `PropertyAnimation_Brush` maps `0 → FF0000` and
`1 → 008000`. The event is `MouseLeftBtnRelease` → `invertBit(bLamp)`.

**Variable references are resolved by name on import.** Supplying a deliberately wrong id
(`d:0,i:9999,n:bLamp`) came back from `ExportGraphPage` as `d:0,i:49,n:bLamp` — iFA looked the
variable up by name and rewrote the id. So a generator does not need to know the internal variable
id; the name just has to match.

Two property quirks worth knowing: `PropertyAnimation_Brush` is stored as a **nested JSON object**
(`Brush` too), while `Font` and `Authority` are stored as **JSON strings**. `tools/make-button-lamp-page.ps1`
handles both.

## 11.11 The HMI data check (数据核查) — and the three settings a new HMI needs

An HMI is checked with the **same pair** as a PLC build: `DeviceSystem.v1.../Compile` with the HMI's
`deviceId`, then `GetCompileInfo`. `hmi compile -Hmi HMI_1` wraps it and exits `8` on errors.

On a brand-new HMI device the check reported nine errors, in three groups:

| Error | Cause | Fixable through the API? |
| --- | --- | --- |
| `按钮灯\数值IO域_1\属性\读变量` / `写变量` — **不匹配变量数据类型** | a `数值IO域` (numeric I/O field) bound to a **BOOL** variable | yes — rebuild the page without numeric fields. Use a `文本域` as the button and the `圆` as the lamp; a click event works on any element via `GraphicsEventIDList`. |
| `设备组态\常规\网口工作模式` — LAN1/LAN2 IP 与子网掩码为空 | new device has no network config | yes — `ChangeHMINetWorkToDefault {deviceName}` fills it in (`code 0`), after which those four errors disappear. |
| `运行配置\常规\起始画面` — 起始画面为空 | new device has no start page | **no** — there is no RPC for the run configuration, and the device-model export (`ExportNodeDataToFile` on the HMI root) does not contain it. The user has to set 运行配置 → 常规 → 起始画面 in the IDE once. |

So the split for a generated HMI is: the API can build the device, the variables and the pages, and
can fill the network defaults, but the **start page is a one-time manual setting**.

### The start page: what no RPC can do, and what one RPC does do

* **It is not in the HMI project data.** Every one of the ten `View\<hmi-guid>\*.ino` files has the
  same size in a project where the start page is set (`双屏测试`) and in one where it is not
  (`HMI_按钮灯`): `device.ino` 32768 both, `privileges.ino` 32768 both, `alarm.ino` 417792 both.
  Setting a start page does not rewrite any of them — those files are a page container whose bytes
  are encrypted (`LiteDB` cannot open them even without a password; no plaintext survives, and the
  page name `画面_1` appears nowhere in the solution folder except the build output below).
* **It is not in the readable stores.** `Repository\Devices\devicedata.ldb` and
  `Repository\SolustionDatas\sln.data` are plain (unencrypted) LiteDB files and `tools/ldb.ps1`
  reads them — the device one holds only `HMIEntity` / `COMPortEntity` / `EtherNetPortEntity` /
  `ProtocolEntity`, and the HMI entity carries no run-config field. The solution one holds the
  安全设置 / 权限 collections.
* **No RPC writes it directly.** All 224 public RPCs were checked; `GetExportNodeItems` does not list the
  运行配置 node (type `view_RunConfig = 303`), and asking for it directly answers
  `30015 不能导出该节点`. `General.v1.IGeneralService/DataExport` wants a *numeric* identity
  (a guid is rejected with a JSON parse error) and returns an empty object for every id tried.
* **`CreateGraph` does write it — as a side effect.** See the recipe below.

Where it *does* show up is the **compile output**: after a successful HMI compile,
`Builds\View\<hmi-guid>\build\common\RuntimeSetting.json` contains

```json
"Page": { "InitialPageIds": "1", "InitialPage": "画面_1", "PageList": "[\"画面_1\"]" }
```

`InitialPageIds` is the page's `Id`/`PageNum` from the exported page file, `InitialPage` is its
name. This file is *generated*, never read back, so it cannot be used to set the start page either —
the check has already failed by the time it would be written. Comparing it across projects is still
the cheapest way to confirm the setting:

```powershell
Get-ChildItem "D:\iFA Evolution Data\Solutions\*\Builds\View\*\build\common\RuntimeSetting.json" |
  ForEach-Object { $j = Get-Content $_.FullName -Raw | ConvertFrom-Json; "$($_.FullName): $($j.Page.InitialPage)" }
```

The IDE sets it from 运行配置 → 常规 → 起始画面, or from the page node's right-click menu
(设为起始画面) — the official help (`屏幕显示配置`) documents both.

### 11.13 The working recipe: a page that compiles, generated end to end

Verified on 2026-09-15 with `IT9156E` HMI devices, in four throwaway projects and then applied to
the real `HMI_按钮灯` project (`hmi compile` → `OK, 0 issues`, surviving a close/reopen cycle).

1. Create the HMI device and its variables:
   `devices add -Model IT9156E -Name HMI_1 -DeviceType 1`, then `hmi var-add`.
2. **Set the network defaults first, if ever**: `ChangeHMINetWorkToDefault {deviceName}` while the
   device still has **no pages**. This call is a trap - see 11.13.1.
3. Create the page with the name you want the start page to have:
   `hmi page-new -Hmi HMI_1 -Name 按钮灯 -File <generated page folder>`.
   Internally: `CreateGraph {deviceId, parentId=<画面 group>, name}` → iFA creates the page **and**
   initialises 运行配置 → 常规 → 起始画面 to it; then `ExportNodeDataToFile` on the new page node,
   the generated content is copied into `<name>-Graph\<name>\`, and `ImportNodeDataFromFile` puts it
   back. That last step re-creates the page internally but **keeps the start-page binding**.
4. `hmi compile -Hmi HMI_1` → `0 issues`.

Notes that cost real time to find:

* Only the **first** `CreateGraph` page on a device is wired into the run configuration, and only
  while the configuration is untouched. `CreateGraph` on a device that already has a start page does
  **not** re-point it (`占位X` test), and after the start page is deleted the configuration stays
  empty forever through the API (`占位` test) - the IDE is then the only way back. So if a device
  already has a stray start page, the choice is: fill *that* page with the content, or recreate the
  HMI device and run the recipe from the top.
* `ImportGraphPage` (`hmi page-import`) creates a page but never touches the run configuration; that
  is why the first attempt at this demo failed with `运行配置\常规\起始画面 | 起始画面为空`.
* The page name inside the imported `page` file must equal the target node's name. Changing it (e.g.
  `Starting_Test` → `按钮灯`) makes iFA add a **second** page instead of filling the target one, and
  importing over an existing name fails with `30014 新增的项已存在`. `hmi page-new` rewrites that
  property for you.
* There is no rename RPC for a page: name it right at `CreateGraph` time, or rename it in the IDE.

#### 11.13.2 The page `Id` must survive the content import

The run configuration stores the start page as a **numeric id** (`RuntimeSetting.json` →
`Page.InitialPageIds`), and the runtime resolves the page by it. When it does not match, the
simulation starts and shows an **empty screen** while the IDE's data check still reports
`0 issues` - the only trace is the runtime log
`Logs\Business\VIEWER\SCADA\HMI_InoViewOnlineSim\<date>\HMI_InoViewOnlineSim.log`:

```
[Graphics][error][InoGraphProject.cpp:255] FindPageGroupByPageId: Not found group by page id: 3!
[Graphics][error][GraphOnlineOperator.cpp:639] OpenInitialPage: open initial page failed.
```

The number the runtime wants is the page's **lowercase `id`** (property 20), the one iFA allocates
itself. `ImportNodeDataFromFile` re-creates the page and hands out a **new** `id` no matter what the
imported file says - checked directly: a freshly created page (`Id=1`, `id=1`) imported with a
content file carrying exactly `Id=1`/`id=1` came back as `Id=1`, **`id=2`**. The uppercase `Id`
comes from the file and is cosmetic here. So file-level id surgery cannot keep the run
configuration valid; the 设为起始画面 click is what rewrites it.

For the same reason `hmi page-new`, which creates the page and then immediately fills it, still
leaves the run configuration stale - it prints that warning instead of pretending the page is
ready to simulate.

Two practical notes:

* edit the page JSON with `ConvertFrom-Json -AsHashtable` and numeric string keys. On a
  `PSCustomObject`, assigning `$j.v.a."8" = 3` silently leaves the old value, and PowerShell
  hashtables are case-insensitive, so `$v['Id']` and `$v['id']` collide - both mistakes cost time
  here.
* after the IDE sets the start page, later page imports break it again - finish the page content
  first, then set the start page.

#### 11.13.3 What the run configuration really holds

Reading `Builds\View\<guid>\build\common\RuntimeSetting.json` right after the fixes showed the
split clearly:

```
InitialPageIds = "3"        <- the page id at CreateGraph time, only the IDE rewrites it
InitialPage    = "起始测试"  <- the page NAME at CreateGraph time (goes stale on rename)
PageList       = ["按钮灯"]  <- refreshed from the real page list on every compile
```

So `PageList` follows the project, `InitialPage`/`InitialPageIds` do not. After the user picked the
page in the IDE (right-click → 设为起始画面) the simulation opened the page and stayed up - that is
the acceptance test for this whole area: `hmi compile` says `0 issues`, and the simulator log has
no `FindPageGroupByPageId` error.

#### 11.13.1 `ChangeHMINetWorkToDefault` is a landmine

It fills LAN1/LAN2 IP + subnet mask (`设备组态\常规\网口工作模式`), which a fresh HMI needs.
Measured on 2026-09-15:

* on a device with **no pages** it works (the check drops from five issues to one), but
* **any page work afterwards** - `CreateGraph`, page import, node-data import - leaves the device
  unresolvable: the HMI data check then reports
  `编译失败，错误信息：获取设备类型失败`, and saving in that state writes a `devicedata.ldb` with an
  **empty** `HMIEntity` collection, i.e. the device is gone from the device store;
* a project in that state can even refuse to open again (`项目打开失败 ... The process cannot access
  the file 'compile.ino' because it is being used by another process`, logged in
  `Logs\OperationLog\<date>.log`).

`HMI_按钮灯` itself has both the network settings and pages - it survived because it was saved and
reloaded repeatedly in between. Treat the call as unreliable: prefer setting the network fields
once **in the IDE** (设备组态 → 常规 → 网口工作模式), and keep the API to pages and variables.

Two more observations from that run:

* iFA rewrites the page's property table when it saves: the same page came back with 106 names first
  and 88 names later. Resolve properties by **name**, never by index.
* if two elements share one event id, iFA materialises one event per element, so a page can end up
  with two identical `MouseLeftBtnRelease / invertBit` records. Clear `GraphicsEventIDList` on the
  elements you do not want clickable.
