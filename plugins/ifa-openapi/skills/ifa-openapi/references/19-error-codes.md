# 19 - Code dictionary and diagnostics

One dictionary ships with the open-source plugin, and an optional local fault-code table can be
supplied from your own licensed manual:

| Asset | Contents | Source |
| --- | --- | --- |
| `assets/error-codes.tsv` | the OpenAPI **business codes** we have actually seen (code, message, what to do) | live iFA, 2026-09-15 probe runs (bundled) |
| `assets/fault-codes.tsv.gz` *(optional, not bundled)* | runtime fault codes with level / meaning / cause / fix | extract locally from your own licensed iFA manual if desired (ignored by git) |

The business dictionary is guarded: `selftest` has an `error-code-hints` check that harvests every
`[123]0\d{3}` code mentioned in modules 10, 17 and 19 and fails if one of them has no hint. Add a row
whenever a new code shows up in the field, or the guard says which one is bare.

## `explain`

```powershell
pwsh -File scripts/ifa.ps1 explain 30014          # business code -> meaning + fix
pwsh -File scripts/ifa.ps1 explain 0xA0331006     # runtime fault -> level + cause + fix
pwsh -File scripts/ifa.ps1 explain 换算            # anything else -> full-text search in the manuals
```

Real answers:

```
iFA business code 30014  -  新增的项已存在
  what to do : Duplicate name - or an alarm level number that is already taken (1-3 are built in,
               and every later number is single-use; see references/10-known-limitations.md 10.9.1).

fault code 0xA0331006   level: 严重
  IO模块掉线 IO模块掉线 1.检查相应槽位的模块是否掉电或被拔出；2.检查扩展模块通讯接口接触情况或重启机架；
```

## Hints are automatic

`Assert-IfaOk` looks the code up and appends the dictionary line to every business failure, so this
is what a caller now sees instead of a bare number:

```
Create alarm level 'X' failed: code=30014 message=新增的项已存在。
  hint: Duplicate name - or an alarm level number that is already taken ...
```

## The business codes worth memorising

| Code | Message | What it usually means |
| --- | --- | --- |
| 1 / 2 | 未知错误 / 系统异常 | request rejected: wrong field, missing nested object (`highRange`/`lowRange`/`linear`), a bad enum value, or an unimplemented RPC |
| 10003 | 设备创建失败 | project not fully loaded yet, or wrong model/md5 - never retry in a loop (module 10.9) |
| 10004-10006 | 添加输入输出模块 / 网络从站 / 伺服系统失败 | the whole module-addition family is unusable, and leaves orphan racks behind |
| 10013 / 10014 | 关闭失败 / 获取资源失败 | the "empty project" wedge: a modal dialog or a half-open solution - close it or restart iFA |
| 20001 | 获取PLC设备失败 | no PLC in the solution, or the logic model is not loaded |
| 20012 | 父节点必须是编程节点或者文件夹 | pass `Get-IfaProgramManagerNode`, not the PLC root |
| 20038 / 20045 | 找不到伺服 / 找不到模块 | axis and IO binding need real devices in the tree |
| 30001 / 30003 | 设备/节点不存在 | stale id - iFA regenerates node ids, so re-read the tree right before the call |
| 30005 | 系统内部错误 | generic internal failure (BindVariableToPixel, Export/ImportScript) |
| 30009 | 导入文件不可用 | `ImportGraphPage` refused the folder; use the node-data channel instead |
| 30012 | 创建失败 | `CreateGraphSymbol` |
| 30014 | 新增的项已存在 | duplicate name, or a single-use alarm level number |
| 30015 | 不能导出该节点 | the node type has no export route (e.g. 运行配置) |

## Keeping them current

* business codes: append a row to `assets/error-codes.tsv` - the file is plain TSV, one code per line,
  `#` comments allowed;
* runtime fault codes: not bundled in the open-source distribution to respect vendor copyright.
  If you extract your own `<code\tlevel\tdetail>` table to `assets/fault-codes.tsv.gz` (or `.tsv`),
  `explain` will read it automatically.
