# 13 - HMI control type codes (empirically mapped)

This file lists the `EleType` numeric identifiers and `EleTypeString` names observed when exporting
an iFA Evolution HMI screen.

> **Open-source notice:** Earlier internal builds appended verbatim sections from the vendor's PDF
> manual (chapter 12.3.5). Those manual excerpts are **not** included in the open-source
> distribution to respect vendor copyright. Please refer to your locally installed iFA Evolution
> help system for detailed per-control property descriptions.

## How this plugs into the page file format

A screen exported by `ExportGraphPage` stores each element as
`{ EleType: <code>, EleTypeString: '<name>', ...properties per the page property table> }`.
When you author an element, `hmi page-build` clones the property set from
`assets/element-templates/templates.json`, so you normally only need the `EleType` code and the
fields you want to override. Module [11](11-hmi-page-format.md) documents the file encoding itself.

## Element type codes (harvested)

Harvested 2026-09-15 by placing every selectable control from the toolbox onto a blank screen in a
throwaway project (`_ifa_ctrlmap`) and exporting it — 51 of the 52 documented controls. Source table:
`references/help/element-types.tsv`.

Watch the naming differences between the manual labels and the exported JSON `EleTypeString`:
圆形 is `圆`, 文本 is `文本域`, 表格 is `表格视图`, 用户登录 is `登录控件`, 位状态显示 is `位状态`,
字状态显示 is `字状态`.

| EleType | 文件里的名字 (EleTypeString) | 手册里的名字 | 手册章节 |
| --- | --- | --- | --- |
| `100` | 直线 | 直线 | 12.3.5.1.1 |
| `101` | 折线 | 折线 | 12.3.5.1.2 |
| `105` | 弧线 | 弧线 | 12.3.5.1.3 |
| `102` | 矩形 | 矩形 | 12.3.5.1.4 |
| `103` | 圆 | 圆形 | 12.3.5.1.5 |
| `104` | 椭圆 | 椭圆 | 12.3.5.1.6 |
| `107` | 扇形 | 扇形 | 12.3.5.1.7 |
| `110` | 弓形 | 弓形 | 12.3.5.1.8 |
| `106` | 多边形 | 多边形 | 12.3.5.1.9 |
| `109` | 文本域 | 文本 | 12.3.5.1.10 |
| `112` | 图片 | 图片 | 12.3.5.1.11 |
| `108` | 管道 | 管道 | 12.3.5.1.12 |
| `701` | 数值IO域 | 数值IO域 | 12.3.5.2.1 |
| `709` | 字符IO域 | 字符IO域 | 12.3.5.2.2 |
| `704` | 日期时间域 | 日期时间域 | 12.3.5.2.3 |
| `301` | 按钮 | 按钮 | 12.3.5.2.4 |
| `711` | 位按钮 | 位按钮 | 12.3.5.2.5 |
| `719` | 字按钮 | 字按钮 | 12.3.5.2.6 |
| `713` | 位状态 | 位状态显示 | 12.3.5.2.7 |
| `712` | 字状态 | 字状态显示 | 12.3.5.2.8 |
| `308` | 文本列表 | 文本列表 | 12.3.5.2.9 |
| `304` | 组合框 | 组合框 | 12.3.5.2.10 |
| `306` | 列表框 | 列表框 | 12.3.5.2.11 |
| `710` | 文本开关 | 文本开关 | 12.3.5.2.12 |
| `302` | 单选框 | 单选框 | 12.3.5.2.13 |
| `303` | 复选框 | 复选框 | 12.3.5.2.14 |
| `760` | 表格视图 | 表格 | 12.3.5.2.15 |
| `763` | 画中画视图 | 画中画视图 | 12.3.5.2.16 |
| `702` | 棒图 | 棒图 | 12.3.5.3.1 |
| `717` | 滑块 | 滑块 | 12.3.5.3.2 |
| `705` | 进度条 | 进度条 | 12.3.5.3.3 |
| `718` | 环形进度条 | 环形进度条 | 12.3.5.3.4 |
| `707` | 饼图 | 饼图 | 12.3.5.3.5 |
| `753` | F(t)趋势曲线 | F(t)趋势曲线 | 12.3.5.3.6 |
| `755` | F(x)趋势曲线 | F(x)趋势曲线 | 12.3.5.3.7 |
| `762` | 量表 | 量表 | 12.3.5.3.8 |
| `751` | 报警视图 | 报警视图 | 12.3.5.4.1 |
| `706` | 报警条 | 报警条 | 12.3.5.4.2 |
| `752` | 配方视图 | 配方视图 | 12.3.5.4.3 |
| `714` | 登录控件 | 用户登录 | 12.3.5.4.4 |
| `761` | 用户视图 | 用户视图 | 12.3.5.4.5 |
| `757` | 记录变量表 | 记录变量表 | 12.3.5.4.6 |
| `759` | 系统诊断 | 系统诊断 | 12.3.5.4.7 |
| `767` | 操作记录 | 操作记录 | 12.3.5.4.8 |
| `768` | SFC视图 | SFC视图 | 12.3.5.4.9 |
| `769` | 代码视图 | 代码视图 | 12.3.5.4.10 |
| `715` | 二维码 | 二维码 | 12.3.5.5.1 |
| `716` | 条形码 | 条形码 | 12.3.5.5.2 |
| `756` | PDF | PDF | 12.3.5.5.3 |
| `764` | 时钟 | 时钟 | 12.3.5.5.4 |
| `765` | 浏览器 | 浏览器 | 12.3.5.5.5 |

**Not in the toolbox (not selectable on IT9156E in V1.5.2.5):** `多媒体` (12.3.5.5.6, IT9000 only,
one per main screen). Its `EleType` code is unknown.

To extend the table after an iFA upgrade: place the control on a screen, export the page
(`hmi page-export`), read `EleType` next to `EleTypeString`, and add a row to
`references/help/element-types.tsv` and this table.
