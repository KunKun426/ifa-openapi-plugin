# 20 - Command reference

Every subcommand the CLI exposes, grouped by family. This was the "Full command list" paragraph
of SKILL.md; it moved here so the skill file stays a router. The working rules for these commands
(read before write, one mutation at a time, `project finish` afterwards) are still in SKILL.md -
read them first.

Full command list: `discovery` (`health`, `services`, `methods`, `describe`, `call`, `schema`,
`env`, `doctor`) · `project` (`summary`, `list`, `open`, `save`, `finish`, `close`, `new`, `new-lib`,
`tree`, `folder-add`, `resource-groups`, `resource-group-add`, `refresh`) · `devices`
(`tree`, `inventory`, `models`, `discover`, `validate`, `profiles`, `add`, `item`, `rename`, `ports`,
`networks`, `delete`, `copy`, `paste`, `replace-type`, `create-by-type`, `sub-add`, `sub-insert`,
`sub-delete`, `sub-copy`, `sub-paste`, `sub-move`, `sub-exchange`, `port-assign`, `port-unassign`,
`protocol-add`, `protocol-remove`, `links`, `link-delete`, `data-set`, `data-remove`,
`comm-interfaces`, `selected-interface`, `selected-filter`, `comm-types`, `compile-filter`,
`ai-compile`, `scan`, `online`, `offline`, `download`, `license`, `module-add`, `link-create`)
`devices module-add -Kind module|coupler|slave|servo` is the guarded module-addition family: one
attempt, snapshot first, and it removes whatever a failed call left in the device tree.
`devices link-create` refuses on purpose (see references/21). · `snapshot` (`create`,
`list`, `restore`) · `compile` · `logic` (`tree`, `pou`, `read`, `new`, `body`, `import`, `bulk`,
`fun`, `method`, `action`, `dut`, `dut-declare`, `doc-get`, `doc-set`, `libs`, `attach`,
`task-set`, `gv-get`, `gv-set`, `group`, `delete`) · `hmi` (`nodes`, `vars`, `var-add`, `page-export`,
`type-create`, `type-get`, `type-update`, `pou-new`, `pou-replace`, `method-get`, `method-set`,
`action-get`, `action-set`, `gvl-create`, `node-doc-upload`, `device`, `device-id`, `children`,
`hardware-nodes`, `lib-install`, `lib-uninstall`, `module-info`, `module-add`, `module-delete`,
`xml-tree`, `node-xml`, `node-xml-set`, `xml-node-export`, `xml-node-import`, `plc-xml-set`,
`st-export`, `bind-io`, `axis-bind`, `mc-power-bind`) · `hmi` (`nodes`, `vars`, `var-add`, `page-export`,
`page-import`, `page-build`, `page-new`, `node-export`, `node-import`, `alarms`, `alarm-group-add`,
`alarm-level-add`, `alarm-discrete-add`, `alarm-analog-add`, `records`, `record-add`, `textlists`,
`textlist-add`, `textlist-item-add`, `plans`, `plan-add`, `cycles`, `cycle-add`, `vartable`,
`vartable-add`, `script-group-add`, `link-plc`, `templates`, `template-build`, `template-apply`,
`delete` (with `-Kind node|vartable|variable|textlist|textlist-item|record|alarm-level|alarm-group|
graph|cycle|plan|discrete-alarm|analog-alarm|linker`), `node-delete`, `var-delete`, `graph-nodes`,
`children`, `graph-group-add`, `vartable-group-add`, `device-id`, `script-export`, `script-import`,
`net-default`, `linkers`,
`formula-import`, `download` (needs `-Force`), `symbol-add`, `symbol-bind`, `symbol-publish`,
`pixel-bind`, `symbol-import`, `apply`) · `devices` also has `item`, `rename`,
`ports`, `networks` · `export` · `accept` ·
`docs` (`search`, `page`, `outline`) - offline search over user-supplied local manual caches under
`references/help/` (vendor manuals are not bundled in the open-source build).
`explain <code|phrase>` translates observed API business codes from `assets/error-codes.tsv` (and
optionally searches a user-supplied `assets/fault-codes.tsv(.gz)` or local manual cache).
Every business failure now carries a `hint:` line.
`selftest [-Out <dir>] [-SkipWrites]` is the capability regression suite described below.

`watch-popups <register|start|stop|status>` controls the modal-dialog watcher (see
`scripts/popup-watch.ps1`): `register` needs one UAC prompt and creates a manual-start scheduled
task, `status` reports whether a watcher is running and where its log is, `stop` ends it. `compile`,
`hmi compile` and `blueprint` start and stop it automatically when the task is registered;
`-NoWatchPopups` turns that off for one command.

`tables -Out <file.xlsx | folder> [-Format xlsx|csv]` writes the project's tables as something a
person can open - one workbook with a sheet per table, or one CSV per table. Sheets: 设备, PLC任务,
PLC全局变量, PLC对象, HMI变量, HMI报警, HMI记录, HMI文本列表. `export` writes both next to the sources
(`tables.xlsx`, `tables\*.csv`) unless `-Format` narrows it; `-Format none` keeps sources only.

`blueprint -File <plan.json> [-Project <name>] [-Out <dir>] [-DryRun] [-KeepOpen]
[-ContinueOnError] [-NoSnapshot] [-RollbackOnFailure]` runs a whole job - solution, devices, PLC
logic, HMI recipes, compile, deliverables and acceptance - from one JSON plan, prints what each
step did and is idempotent, so a re-run continues instead of failing on `已存在`. Three plans ship
in `assets/blueprints/`; see [09-automation-workflow.md](09-automation-workflow.md)
§9 for the schema.

