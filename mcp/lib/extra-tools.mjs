// Extended MCP tool suite (v0.18.0) covering all 4 automation planes:
//   Plane 1: Full 221+ live RPC catalog search/call, PLC Logic/DUT/GVL/Task/IP,
//            Device/Port/Protocol, HMI Data Plane + V1.5.3.5 Screen/GraphSymbol/Layout
//   Plane 2: PLCopen XML (tc6_0201) builder/inspector/diff & local ExImport schema tools
//   Plane 3: Read-only PLCSim / VariableSimulator probe & simulation test-plan validator
//   Plane 4: Popup-watcher heartbeat status & safety preflight guards

import { checkPopupWatcherState, preflightRpc, validateAlarmLevelsPayload } from './risk-policy.mjs';
import { searchRpcs, runCompatProbe } from './rpc-catalog.mjs';
import { ELEMENT_ALIASES, planHmiLayout, applyHmiLayout } from './hmi-layout.mjs';
import { buildPlcOpenXml, inspectPlcOpenXml, diffPlcOpenXml } from './plcopenxml.mjs';
import { listLocalExImportSchemas, inspectExImportSchema, buildCsvFromRows } from './eximport.mjs';
import { probeLocalSimulators, validateSimTestPlan, evaluateSimAssertions } from './sim-plan.mjs';
import { runModbusSimPlan } from './modbus-tcp.mjs';
import { buildAcceptanceSummary, writeAcceptanceBundle } from './report.mjs';

const NUMERIC_BOUNDS = {
  Int8: ['-128', '127'],
  SINT: ['-128', '127'],
  UInt8: ['0', '255'],
  USINT: ['0', '255'],
  Byte: ['0', '255'],
  BYTE: ['0', '255'],
  Int16: ['-32768', '32767'],
  INT: ['-32768', '32767'],
  UInt16: ['0', '65535'],
  UINT: ['0', '65535'],
  Word: ['0', '65535'],
  WORD: ['0', '65535'],
  Int32: ['-2147483648', '2147483647'],
  DINT: ['-2147483648', '2147483647'],
  UInt32: ['0', '4294967295'],
  UDINT: ['0', '4294967295'],
  DWord: ['0', '4294967295'],
  DWORD: ['0', '4294967295'],
  Float: ['-3.4e38', '3.4e38'],
  REAL: ['-3.4e38', '3.4e38'],
  Double: ['-1.7e308', '1.7e308'],
  LREAL: ['-1.7e308', '1.7e308'],
};

function withWarnings(res, warnings) {
  if (!warnings || warnings.length === 0) return res;
  if (res && typeof res === 'object' && !Array.isArray(res)) {
    return { ...res, safetyWarnings: warnings };
  }
  return { result: res, safetyWarnings: warnings };
}

export function buildExtraTools({ client, mode, timeoutMs, attachHint, resolvePlcId, resolveHmi, stripQuotes, flattenNodes }) {
  async function guardedCall(fullName, body = {}, opts = {}) {
    const reg = await client.loadSchema();
    const resolved = reg.resolveMethod(fullName);
    const check = preflightRpc(resolved.fullName, body, {
      currentMode: mode,
      confirm: Boolean(opts.confirm),
      allowModalRisk: Boolean(opts.allowModalRisk),
      allowCrashRisk: Boolean(opts.allowCrashRisk),
      registry: reg,
    });
    const res = await client.call(resolved.fullName, body, {
      timeoutMs: opts.timeoutMs || timeoutMs,
    });
    return withWarnings(attachHint(res), check.warnings);
  }

  return [
    // ==================== PLANE 1: DYNAMIC FULL-API CATALOG & COMPAT ====================
    {
      name: 'ifa_search_rpcs',
      minMode: 'readonly',
      description: 'Search ALL 221+ live gRPC RPCs (including future iFA versions) with risk classification, modal/crash warnings, and request/response field summaries.',
      inputSchema: {
        type: 'object',
        properties: {
          query: { type: 'string', description: 'Substring filter across service, method, message names, and notes' },
          service: { type: 'string', description: 'Filter by service name substring' },
          minMode: { type: 'string', enum: ['readonly', 'edit', 'full'], description: 'Filter by safety mode' },
          category: { type: 'string', enum: ['read', 'write', 'destructive', 'interactive', 'other'] },
          includeFields: { type: 'boolean', description: 'Include request/response field lists (default true)' },
          limit: { type: 'integer', description: 'Max items to return (default 50, max 250)' },
        },
      },
      async handler(args) {
        const reg = await client.loadSchema();
        return searchRpcs(reg, args);
      },
    },
    {
      name: 'ifa_call_catalog_rpc',
      minMode: 'readonly',
      description: 'Call any live RPC discovered by ifa_search_rpcs. Internally enforces per-RPC safety tier (readonly/edit/full), field validation, popup-watch modal guards, and crash-risk refusals.',
      inputSchema: {
        type: 'object',
        properties: {
          method: { type: 'string', description: 'Full Service/Method name (or unique short suffix like IProjectService/GetProtocols)' },
          body: { type: 'object', description: 'Request JSON object' },
          timeoutMs: { type: 'integer', description: 'Timeout in ms (default server timeout)' },
          confirm: { type: 'boolean', description: 'Required true for full/destructive/interactive RPCs' },
          allowModalRisk: { type: 'boolean', description: 'Explicit opt-in for modal-risk RPCs when popup-watch is inactive' },
          allowCrashRisk: { type: 'boolean', description: 'Explicit opt-in for known crash/data-loss RPCs' },
        },
        required: ['method'],
      },
      async handler({ method, body = {}, timeoutMs: tmo, confirm, allowModalRisk, allowCrashRisk }) {
        return guardedCall(method, body, { timeoutMs: tmo, confirm, allowModalRisk, allowCrashRisk });
      },
    },
    {
      name: 'ifa_compat_probe',
      minMode: 'readonly',
      description: 'Run a 100% read-only compatibility probe across all 4 automation planes (live RPC feature flags, MD5 quote quirk, popup-watch status, local ExImport & PLCSim/OPC UA discovery).',
      inputSchema: {
        type: 'object',
        properties: {
          ifaBinDir: { type: 'string', description: 'Optional path to iFA Evolution\\Bin' },
        },
      },
      async handler({ ifaBinDir }) {
        return runCompatProbe(client, { ifaBinDir });
      },
    },
    {
      name: 'ifa_popup_watch_status',
      minMode: 'readonly',
      description: 'Check whether the elevated popup-watch.ps1 state file indicates an active watcher protecting unattended modal-risk calls.',
      inputSchema: { type: 'object', properties: {} },
      async handler() {
        return checkPopupWatcherState();
      },
    },

    // ==================== PLANE 1: PROJECT / DEVICE / NETWORK (READ) ====================
    {
      name: 'ifa_project_tree_nodes',
      minMode: 'readonly',
      description: 'Get the project tree export node items and root device metadata.',
      inputSchema: { type: 'object', properties: {} },
      async handler() {
        const tree = await guardedCall('Project.v1.IProjectService/GetProjectTreeExportNodeItem', {});
        return tree;
      },
    },
    {
      name: 'ifa_device_ports',
      minMode: 'readonly',
      description: 'List ports and communication links for a device.',
      inputSchema: {
        type: 'object',
        properties: { deviceId: { type: 'string', description: 'Device GUID' } },
        required: ['deviceId'],
      },
      async handler({ deviceId }) {
        return guardedCall('DeviceSystem.v1.IDeviceSystemService/GetDevicePortItems', { deviceId });
      },
    },
    {
      name: 'ifa_device_protocols',
      minMode: 'readonly',
      description: 'List all available communication protocol items in iFA.',
      inputSchema: { type: 'object', properties: {} },
      async handler() {
        return guardedCall('DeviceSystem.v1.IDeviceSystemService/GetAllProtocolItems', {});
      },
    },

    // ==================== PLANE 1: PLC LOGIC / DUT / GVL / TASK / IP (READ) ====================
    {
      name: 'ifa_plc_ip_get',
      minMode: 'readonly',
      description: 'Read configured Ethernet port IP/subnet/gateway info for a PLC in the project.',
      inputSchema: {
        type: 'object',
        properties: { plc: { type: 'string', description: 'PLC name or GUID' } },
      },
      async handler({ plc }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/GetDeviceIPInProject', { deviceId: target.id });
      },
    },
    {
      name: 'ifa_plc_libraries',
      minMode: 'readonly',
      description: 'List all installed user libraries visible to the PLC logic service.',
      inputSchema: { type: 'object', properties: {} },
      async handler() {
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/GetAllUserLibraries', {});
      },
    },
    {
      name: 'ifa_plc_tasks',
      minMode: 'readonly',
      description: 'List all PLC tasks and attached POUs.',
      inputSchema: {
        type: 'object',
        properties: { plc: { type: 'string', description: 'PLC name or GUID' } },
      },
      async handler({ plc }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/GetAllTasks', { deviceId: target.id });
      },
    },
    {
      name: 'ifa_plc_export_st_related',
      minMode: 'readonly',
      description: 'Export native ST source for a PLC node together with related dependencies (ExportSTSourceFileWithRelated).',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          nodeId: { type: 'string', description: 'Program node GUID' },
        },
        required: ['nodeId'],
      },
      async handler({ plc, nodeId }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFileWithRelated', {
          deviceId: target.id,
          nodeId,
        });
      },
    },
    {
      name: 'ifa_plc_dut_get',
      minMode: 'readonly',
      description: 'Read a typed DUT node (struct, enum, alias, or union) via V1.5.3.5 native PLC DUT RPCs.',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          nodeId: { type: 'string', description: 'DUT node GUID' },
          kind: { type: 'string', enum: ['struct', 'enum', 'alias', 'union'] },
        },
        required: ['nodeId', 'kind'],
      },
      async handler({ plc, nodeId, kind }) {
        const target = await resolvePlcId(plc);
        const rpcMap = {
          struct: 'OpenApiLogic.v1.ILogicDeviceService/GetStructType',
          enum: 'OpenApiLogic.v1.ILogicDeviceService/GetEnumType',
          alias: 'OpenApiLogic.v1.ILogicDeviceService/GetAliasType',
          union: 'OpenApiLogic.v1.ILogicDeviceService/GetUnionType',
        };
        return guardedCall(rpcMap[kind], { deviceId: target.id, nodeId });
      },
    },
    {
      name: 'ifa_plc_gvl_get',
      minMode: 'readonly',
      description: 'Read a PLC global variable table node.',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          nodeId: { type: 'string', description: 'GVL node GUID' },
        },
        required: ['nodeId'],
      },
      async handler({ plc, nodeId }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/GetGlobalVarsTable', { deviceId: target.id, nodeId });
      },
    },

    // ==================== PLANE 1: HMI DATA PLANE & GRAPHSYMBOL (READ) ====================
    {
      name: 'ifa_hmi_alarms_get',
      minMode: 'readonly',
      description: 'Read HMI alarm groups, alarm levels, discrete alarms, and analog alarms in one call.',
      inputSchema: {
        type: 'object',
        properties: { hmi: { type: 'string', description: 'HMI name or GUID' } },
      },
      async handler({ hmi }) {
        const target = await resolveHmi(hmi);
        const [groups, levels, discrete, analog] = await Promise.all([
          client.call('OpenApiView.v1.IViewDeviceProtoService/GetAllAlarmGroups', { deviceId: target.id }),
          client.call('OpenApiView.v1.IViewDeviceProtoService/GetAllAlarmLevels', { deviceId: target.id }),
          client.call('OpenApiView.v1.IViewDeviceProtoService/GetDiscreteAlarms', { deviceId: target.id }),
          client.call('OpenApiView.v1.IViewDeviceProtoService/GetAnalogAlarms', { deviceId: target.id }),
        ]);
        return {
          groups: attachHint(groups),
          levels: attachHint(levels),
          discrete: attachHint(discrete),
          analog: attachHint(analog),
        };
      },
    },
    {
      name: 'ifa_hmi_records_get',
      minMode: 'readonly',
      description: 'List all data/alarm/operation record definitions on an HMI device.',
      inputSchema: {
        type: 'object',
        properties: { hmi: { type: 'string', description: 'HMI name or GUID' } },
      },
      async handler({ hmi }) {
        const target = await resolveHmi(hmi);
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetAllRecords', { deviceId: target.id });
      },
    },
    {
      name: 'ifa_hmi_textlists_get',
      minMode: 'readonly',
      description: 'List HMI text lists (and optionally items for a specific text list).',
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          listName: { type: 'string', description: 'Optional text list name to also fetch items' },
        },
      },
      async handler({ hmi, listName }) {
        const target = await resolveHmi(hmi);
        const lists = await guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetAllTextLists', { deviceId: target.id });
        if (!listName) return lists;
        const items = await guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetAllTextListItems', {
          deviceId: target.id,
          testListName: listName,
        });
        return { lists, items };
      },
    },
    {
      name: 'ifa_hmi_plans_cycles_get',
      minMode: 'readonly',
      description: 'List HMI scheduled plans and cycles (note: save the project first on older builds if newly created).',
      inputSchema: {
        type: 'object',
        properties: { hmi: { type: 'string', description: 'HMI name or GUID' } },
      },
      async handler({ hmi }) {
        const target = await resolveHmi(hmi);
        const [plans, cycles] = await Promise.all([
          client.call('OpenApiView.v1.IViewDeviceProtoService/GetAllPlans', { deviceId: target.id }),
          client.call('OpenApiView.v1.IViewDeviceProtoService/GetAllCycles', { deviceId: target.id }),
        ]);
        return { plans: attachHint(plans), cycles: attachHint(cycles) };
      },
    },
    {
      name: 'ifa_hmi_linkers_get',
      minMode: 'readonly',
      description: 'List HMI-to-PLC communication linkers.',
      inputSchema: {
        type: 'object',
        properties: { hmi: { type: 'string', description: 'HMI name or GUID' } },
      },
      async handler({ hmi }) {
        const target = await resolveHmi(hmi);
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetAllLinkers', { deviceId: target.id });
      },
    },
    {
      name: 'ifa_hmi_vartables_get',
      minMode: 'readonly',
      description: 'List all variable table nodes on an HMI device.',
      inputSchema: {
        type: 'object',
        properties: { hmi: { type: 'string', description: 'HMI name or GUID' } },
      },
      async handler({ hmi }) {
        const target = await resolveHmi(hmi);
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetAllVarTableNodes', { deviceId: target.id });
      },
    },
    {
      name: 'ifa_hmi_screen_property_get',
      minMode: 'readonly',
      description: 'Read native screen-level properties via GetScreenProperty (iFA V1.5.3.5+).',
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          screenName: { type: 'string', description: 'Screen name' },
        },
        required: ['screenName'],
      },
      async handler({ hmi, screenName }) {
        const target = await resolveHmi(hmi);
        const res = await guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetScreenProperty', {
          deviceName: target.name,
          screenName,
        });
        if (res?.code === 0 && typeof res.data === 'string') {
          try { return { ...res, parsed: JSON.parse(res.data) }; } catch {}
        }
        return res;
      },
    },
    {
      name: 'ifa_hmi_symbol_elements_get',
      minMode: 'readonly',
      description: 'List available GraphSymbol (faceplate) control types or elements inside a GraphSymbol screen (iFA V1.5.3.5+).',
      inputSchema: {
        type: 'object',
        properties: {
          screenName: { type: 'string', description: 'Optional GraphSymbol screen name; omit to list available control types' },
          elementType: { type: 'string', description: 'Optional element type filter' },
          version: { type: 'string', description: 'GraphSymbol version string' },
        },
      },
      async handler({ screenName, elementType = '', version = '' }) {
        if (!screenName) {
          return guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetAvailableGraphSymbolElement', {});
        }
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/GetGraphSymbolScreenElements', {
          screenName,
          elementType,
          version,
        });
      },
    },

    // ==================== PLANE 2: PLCOPEN XML & EXIMPORT (OFFLINE/READONLY) ====================
    {
      name: 'ifa_plcopenxml_inspect',
      minMode: 'readonly',
      description: 'Inspect (and optionally diff) IEC 61131-3 PLCopen XML (tc6_0201) exported from iFA or generated offline.',
      inputSchema: {
        type: 'object',
        properties: {
          xml: { type: 'string', description: 'PLCopen XML document string' },
          compareWithXml: { type: 'string', description: 'Optional second XML string to compute POU/dataType/GVL/task diff' },
        },
        required: ['xml'],
      },
      async handler({ xml, compareWithXml }) {
        const summary = inspectPlcOpenXml(xml);
        if (!compareWithXml) return summary;
        return { summary, diff: diffPlcOpenXml(xml, compareWithXml) };
      },
    },
    {
      name: 'ifa_plcopenxml_build',
      minMode: 'readonly',
      description: 'Generate valid IEC 61131-3 PLCopen XML (tc6_0201) offline from structured POUs (supports ST stBody and verified LD ldRungs), dataTypes, and globalVars.',
      inputSchema: {
        type: 'object',
        properties: {
          projectName: { type: 'string' },
          author: { type: 'string' },
          dataTypes: { type: 'array', items: { type: 'object' } },
          pous: { type: 'array', items: { type: 'object' }, description: 'Each POU accepts stBody (ST) or ldRungs: [{ contacts: [{ variable, negated? }], coil: { variable, negated?, storage? } }] (LD)' },
          globalVars: { type: 'array', items: { type: 'object' } },
        },
      },
      async handler(args) {
        const xml = buildPlcOpenXml(args);
        return { xml, summary: inspectPlcOpenXml(xml) };
      },
    },
    {
      name: 'ifa_eximport_list',
      minMode: 'readonly',
      description: 'List table/graph ExImport JSON schemas present in the local iFA Evolution\\Bin\\Config\\ExImport installation.',
      inputSchema: {
        type: 'object',
        properties: { ifaBinDir: { type: 'string', description: 'Optional path to iFA Evolution\\Bin' } },
      },
      async handler({ ifaBinDir }) {
        return listLocalExImportSchemas(ifaBinDir);
      },
    },
    {
      name: 'ifa_eximport_inspect',
      minMode: 'readonly',
      description: 'Inspect columns/sheets of one local Config\\ExImport JSON schema (e.g. VariableExImport, AlarmExImport, FormulaExImport, ScriptExImport).',
      inputSchema: {
        type: 'object',
        properties: {
          schema: { type: 'string', description: 'Schema name or relative path inside Config\\ExImport' },
          ifaBinDir: { type: 'string', description: 'Optional path to iFA Evolution\\Bin' },
        },
        required: ['schema'],
      },
      async handler({ schema, ifaBinDir }) {
        return inspectExImportSchema(schema, ifaBinDir);
      },
    },
    {
      name: 'ifa_eximport_build_csv',
      minMode: 'readonly',
      description: 'Build a UTF-8 BOM RFC-4180 CSV validated against a local Config\\ExImport schema table (does not write files unless caller chooses to).',
      inputSchema: {
        type: 'object',
        properties: {
          schema: { type: 'string', description: 'Local ExImport schema name' },
          table: { type: 'string', description: 'Optional table name inside Content (defaults to first table)' },
          rows: { type: 'array', items: { type: 'object' } },
          strict: { type: 'boolean', description: 'Fail on unknown keys or missing required columns (default true)' },
          ifaBinDir: { type: 'string' },
        },
        required: ['schema', 'rows'],
      },
      async handler({ schema, table, rows, strict = true, ifaBinDir }) {
        const info = inspectExImportSchema(schema, ifaBinDir);
        const picked = table ? info.tables.find((t) => t.table === table) : info.tables[0];
        if (!picked) throw new Error(`Table '${table || '(first)'}' not found in ${info.file}`);
        return { schema: info.file, table: picked.table, ...buildCsvFromRows(picked.columns, rows, { strict }) };
      },
    },

    // ==================== PLANE 3: SIMULATION PROBE & TEST PLAN (READONLY) ====================
    {
      name: 'ifa_sim_probe_local',
      minMode: 'readonly',
      description: 'Read-only probe of local PLCSim, embedded InovanceOpcUaServer config, Web Diagnostics SPA, and FA.VariableSimulator installation.',
      inputSchema: {
        type: 'object',
        properties: { ifaBinDir: { type: 'string' } },
      },
      async handler({ ifaBinDir }) {
        return probeLocalSimulators(ifaBinDir);
      },
    },
    {
      name: 'ifa_sim_validate_plan',
      minMode: 'readonly',
      description: 'Validate a declarative OPC UA / Modbus simulation test plan and optionally evaluate a sample reading map offline.',
      inputSchema: {
        type: 'object',
        properties: {
          plan: { type: 'object', description: 'Simulation plan ({ protocol, endpoint, cases })' },
          sampleReadings: { type: 'object', description: 'Optional map of caseName -> { tag: value } for offline assertion evaluation' },
        },
        required: ['plan'],
      },
      async handler({ plan, sampleReadings }) {
        const validation = validateSimTestPlan(plan);
        if (!validation.valid || !sampleReadings) return validation;
        const results = plan.cases.map((c) => evaluateSimAssertions(c, sampleReadings[c.name] || {}));
        return { ...validation, results };
      },
    },
    {
      name: 'ifa_modbus_run_plan',
      minMode: 'full',
      description: 'Execute a declarative Modbus TCP test plan (coil/di/hr/hr16s/ir/hr32i/hr32f) against PLCSim or a test PLC, evaluate assertions, and optionally write an acceptance bundle (requires confirm=true).',
      inputSchema: {
        type: 'object',
        properties: {
          plan: { type: 'object', description: '{ protocol: "modbus", endpoint: "modbus://127.0.0.1:502/1", cases: [...] }' },
          reportDir: { type: 'string', description: 'Optional directory to write acceptance-report.md, .json, and .xlsx' },
          projectName: { type: 'string' },
          confirm: { type: 'boolean', description: 'Must be true (writes coils/registers)' },
        },
        required: ['plan', 'confirm'],
      },
      async handler({ plan, reportDir, projectName = 'ModbusSimRun', confirm }) {
        if (confirm !== true) throw new Error('Modbus plan execution refused: pass confirm=true explicitly.');
        const validation = validateSimTestPlan({ ...plan, protocol: 'modbus' });
        if (!validation.valid) throw new Error(`Invalid plan: ${validation.errors.join('; ')}`);
        const readings = await runModbusSimPlan(plan);
        const simResults = plan.cases.map((c, idx) => evaluateSimAssertions(c, readings[idx]?.actuals || {}));
        const overallPass = simResults.every((r) => r.passed);
        let report = null;
        if (reportDir) {
          report = writeAcceptanceBundle(reportDir, buildAcceptanceSummary({ projectName, simResults }));
        }
        return { overallPass, simResults, report };
      },
    },
    {
      name: 'ifa_report_write',
      minMode: 'edit',
      description: 'Write a zero-dependency acceptance report bundle (acceptance-report.md, acceptance-summary.json, multi-sheet acceptance-report.xlsx).',
      inputSchema: {
        type: 'object',
        properties: {
          outDir: { type: 'string' },
          projectName: { type: 'string' },
          checks: { type: 'array', items: { type: 'object' } },
          compile: { type: 'object' },
          simResults: { type: 'array', items: { type: 'object' } },
          notes: { type: 'array', items: { type: 'string' } },
        },
        required: ['outDir'],
      },
      async handler({ outDir, projectName, checks, compile, simResults, notes }) {
        return writeAcceptanceBundle(outDir, buildAcceptanceSummary({ projectName, checks, compile, simResults, notes }));
      },
    },

    // ==================== PLANE 1: EDIT TOOLS ====================
    {
      name: 'ifa_hmi_apply_layout',
      minMode: 'edit',
      description: `Plan and apply a declarative HMI screen layout using V1.5.3.5+ native element CRUD. Supports grid auto-placement, canvas-bounds & overlap validation, dryRun=true preview, and readback verification. Built-in widget kinds: ${Object.keys(ELEMENT_ALIASES).join(', ')}.`,
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          screenName: { type: 'string', description: 'Target screen name' },
          layout: { type: 'object', description: '{ canvas: {width,height}, grid?: {...}, allowOverlap?: bool, widgets: [{ kind|elementName, name?, text?, x?, y?, width?, height?, properties? }] }' },
          dryRun: { type: 'boolean', description: 'Validate and preview coordinates without touching iFA (default false)' },
          verify: { type: 'boolean', description: 'Read back created element properties to verify (default true)' },
        },
        required: ['screenName', 'layout'],
      },
      async handler({ hmi, screenName, layout, dryRun = false, verify = true }) {
        if (dryRun) return { dryRun: true, applied: 0, plan: planHmiLayout(layout) };
        const target = await resolveHmi(hmi);
        return applyHmiLayout(client, { hmiName: target.name, screenName, layout, dryRun: false, verify });
      },
    },
    {
      name: 'ifa_hmi_screen_property_update',
      minMode: 'edit',
      description: 'Update native screen-level properties via UpdateScreenProperty (iFA V1.5.3.5+).',
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          screenName: { type: 'string', description: 'Screen name' },
          properties: { type: 'object', description: 'Property JSON object (serialized automatically)' },
        },
        required: ['screenName', 'properties'],
      },
      async handler({ hmi, screenName, properties }) {
        const target = await resolveHmi(hmi);
        const data = typeof properties === 'string' ? properties : JSON.stringify(properties);
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/UpdateScreenProperty', {
          deviceName: target.name,
          screenName,
          data,
        });
      },
    },
    {
      name: 'ifa_hmi_vartable_create',
      minMode: 'edit',
      description: 'Create an HMI variable table or variable table group.',
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          parentId: { type: 'string', description: 'Parent node GUID' },
          name: { type: 'string', description: 'New table or group name' },
          kind: { type: 'string', enum: ['table', 'group'], description: 'default table' },
        },
        required: ['parentId', 'name'],
      },
      async handler({ hmi, parentId, name, kind = 'table' }) {
        const target = await resolveHmi(hmi);
        const rpc = kind === 'group'
          ? 'OpenApiView.v1.IViewDeviceProtoService/CreateVarTableGroup'
          : 'OpenApiView.v1.IViewDeviceProtoService/CreateVarTable';
        return guardedCall(rpc, { deviceId: target.id, parentId, name });
      },
    },
    {
      name: 'ifa_hmi_variable_create',
      minMode: 'edit',
      description: 'Create an HMI variable with mandatory nested highRange/lowRange/linear defaults (prevents server NullReferenceException and empty numeric range compile errors).',
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          nodeId: { type: 'string', description: 'Variable table node GUID' },
          name: { type: 'string', description: 'Variable name' },
          dataType: { type: 'string', description: 'e.g. Bool, Int16, Int32, UInt16, Float, String' },
          description: { type: 'string' },
          linker: { type: 'string' },
          linkerID: { type: 'string' },
          plcTag: { type: 'string' },
          address: { type: 'string' },
          initialValue: { type: 'string' },
          lowRange: { type: 'string', description: 'Optional numeric lower bound override' },
          highRange: { type: 'string', description: 'Optional numeric upper bound override' },
        },
        required: ['nodeId', 'name', 'dataType'],
      },
      async handler({ hmi, nodeId, name, dataType, description = '', linker = '', linkerID = '', plcTag = '', address = '', initialValue = '', lowRange, highRange }) {
        const target = await resolveHmi(hmi);
        const defaults = NUMERIC_BOUNDS[dataType] || null;
        const setRange = Boolean(defaults || (lowRange !== undefined && highRange !== undefined));
        const lo = lowRange !== undefined ? String(lowRange) : (defaults ? defaults[0] : '');
        const hi = highRange !== undefined ? String(highRange) : (defaults ? defaults[1] : '');
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/CreateVariable', {
          deviceId: target.id,
          nodeId,
          varElement: {
            name,
            description,
            dataType,
            isStruct: false,
            alarmGroup: '',
            length: dataType.toLowerCase().includes('string') ? 32 : 0,
            linker,
            plcTag,
            address,
            addressMode: 0,
            samplingPeriod: '500ms',
            byteConversion: false,
            holdValue: false,
            highRange: { isConst: setRange, value: hi },
            lowRange: { isConst: setRange, value: lo },
            linear: { isEnable: false, sourceStart: 0, sourceEnd: 0, valueStart: 0, valueEnd: 0 },
            initialValue,
            linkerID,
            srcDataTypeVersionGuid: '',
          },
        });
      },
    },
    {
      name: 'ifa_hmi_alarm_level_create',
      minMode: 'edit',
      description: 'Create HMI alarm levels with strict validation ensuring activeColor/recoverColor/confirmColor are present (omitting them can crash iFA).',
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          alarmLevels: { type: 'array', items: { type: 'object' }, description: 'AlarmLevel objects each containing activeColor, recoverColor, confirmColor' },
        },
        required: ['alarmLevels'],
      },
      async handler({ hmi, alarmLevels }) {
        validateAlarmLevelsPayload(alarmLevels);
        const target = await resolveHmi(hmi);
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/CreateAlarmLevels', {
          deviceId: target.id,
          listAlarmLevel: alarmLevels,
        });
      },
    },
    {
      name: 'ifa_plc_create_pou',
      minMode: 'edit',
      description: 'Create a native PLC ST POU (program, fb, function, method, action) or program group.',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          parentNodeId: { type: 'string', description: 'Parent node GUID' },
          kind: { type: 'string', enum: ['program', 'fb', 'function', 'method', 'action', 'group'] },
          payload: { type: 'object', description: 'Object matching the live proto type (STProgramUnit / STFunctionBlock / STFunction / Method / Action); for group pass { groupName }' },
        },
        required: ['parentNodeId', 'kind', 'payload'],
      },
      async handler({ plc, parentNodeId, kind, payload }) {
        const target = await resolvePlcId(plc);
        if (kind === 'group') {
          return guardedCall('OpenApiLogic.v1.ILogicDeviceService/CreateProgramGroup', {
            deviceId: target.id,
            parentNodeId,
            groupName: payload.groupName || payload.name,
          });
        }
        const map = {
          program: ['CreateSTProgram', { deviceId: target.id, parentNodeId, sTFunction: payload }],
          fb: ['CreateSTFunctionBlock', { deviceId: target.id, parentNodeId, sTFunctionBlock: payload }],
          function: ['CreateSTFunction', { deviceId: target.id, parentNodeId, sTFunction: payload }],
          method: ['CreateSTMethod', { deviceId: target.id, parentId: parentNodeId, method: payload }],
          action: ['CreateSTAction', { deviceId: target.id, parentId: parentNodeId, action: payload }],
        };
        const [methodName, body] = map[kind];
        return guardedCall(`OpenApiLogic.v1.ILogicDeviceService/${methodName}`, body);
      },
    },
    {
      name: 'ifa_plc_dut_create',
      minMode: 'edit',
      description: 'Create a typed PLC DUT (struct, enum, alias, union) via native V1.5.3.5 RPCs.',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          parentNodeId: { type: 'string', description: 'Parent node GUID' },
          kind: { type: 'string', enum: ['struct', 'enum', 'alias', 'union'] },
          payload: { type: 'object', description: 'Typed DUT proto payload' },
        },
        required: ['parentNodeId', 'kind', 'payload'],
      },
      async handler({ plc, parentNodeId, kind, payload }) {
        const target = await resolvePlcId(plc);
        const map = {
          struct: ['CreateStructType', 'structType'],
          enum: ['CreateEnumType', 'enumType'],
          alias: ['CreateAliasType', 'aliasType'],
          union: ['CreateUnionType', 'unionType'],
        };
        const [methodName, field] = map[kind];
        return guardedCall(`OpenApiLogic.v1.ILogicDeviceService/${methodName}`, {
          deviceId: target.id,
          parentNodeId,
          [field]: payload,
        });
      },
    },
    {
      name: 'ifa_plc_gvl_create',
      minMode: 'edit',
      description: 'Create a PLC global variable table.',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          parentNodeId: { type: 'string', description: 'Parent node GUID' },
          globalVarsTable: { type: 'object', description: 'GlobalVarsTable payload' },
        },
        required: ['parentNodeId', 'globalVarsTable'],
      },
      async handler({ plc, parentNodeId, globalVarsTable }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/CreateGlobalVarsTable', {
          deviceId: target.id,
          parentNodeId,
          globalVarsTable,
        });
      },
    },
    {
      name: 'ifa_plc_task_create',
      minMode: 'edit',
      description: 'Create a PLC execution task.',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          parentNodeId: { type: 'string', description: 'Task container node GUID' },
          task: { type: 'object', description: 'Task payload' },
        },
        required: ['parentNodeId', 'task'],
      },
      async handler({ plc, parentNodeId, task }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/CreateTask', {
          deviceId: target.id,
          parentNodeId,
          task,
        });
      },
    },
    {
      name: 'ifa_plc_ip_set',
      minMode: 'edit',
      description: 'Update Ethernet port IP/subnet/gateway configuration for a PLC in the project (SetDeviceIPInProject).',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          ipInfo: { type: 'object', description: 'PortAndIpInfo: { identity, lanName, portAddressMode, IsUseGateway, IpAddress, SubnetMask, Gateway }' },
        },
        required: ['ipInfo'],
      },
      async handler({ plc, ipInfo }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/SetDeviceIPInProject', {
          deviceId: target.id,
          ipInfo,
        });
      },
    },
    {
      name: 'ifa_device_create',
      minMode: 'edit',
      description: 'Create a PLC or HMI device by model name (auto-strips MD5 quotes if checking model metadata).',
      inputSchema: {
        type: 'object',
        properties: {
          typeName: { type: 'string', description: 'Exact device model name, e.g. EVO523-0808TN(TP) or IT9156E' },
          deviceName: { type: 'string', description: 'Logical device name, e.g. PLC_1 or HMI_1' },
          deviceVersion: { type: 'string', description: 'Device version (auto-filled from catalog if omitted)' },
          parentNodeId: { type: 'string', description: 'Optional parent node GUID' },
          additionInfo: { type: 'object', description: 'Optional DeviceAdditionInfo object' },
        },
        required: ['typeName', 'deviceName'],
      },
      async handler({ typeName, deviceName, deviceVersion = '', parentNodeId = '', additionInfo }) {
        let ver = deviceVersion;
        if (!ver) {
          const cat = await client.call('DeviceSystem.v1.IDeviceSystemService/GetAllControllerDeviceTypeInfos', {});
          const hit = (Array.isArray(cat?.data) ? cat.data : []).find((d) => d.name === typeName);
          if (hit?.version) ver = hit.version;
          else if (Array.isArray(hit?.versions) && hit.versions.length > 0) ver = hit.versions[0];
        }
        const body = { typeName, deviceName, deviceVersion: ver, parentNodeId };
        if (additionInfo) body.additionInfo = additionInfo;
        return guardedCall('DeviceSystem.v1.IDeviceSystemService/CreateDeviceByTypeName', body);
      },
    },
    {
      name: 'ifa_device_rename',
      minMode: 'edit',
      description: 'Rename an existing device in the solution.',
      inputSchema: {
        type: 'object',
        properties: {
          deviceId: { type: 'string', description: 'Device GUID' },
          name: { type: 'string', description: 'New device name' },
        },
        required: ['deviceId', 'name'],
      },
      async handler({ deviceId, name }) {
        return guardedCall('DeviceSystem.v1.IDeviceSystemService/RenameDevice', { deviceId, name });
      },
    },
    {
      name: 'ifa_connect_hmi_to_plc',
      minMode: 'edit',
      description: 'Link an HMI device to a PLC device via the safe ConnectHMIToPLC RPC (creates EtherNet/IP linker without crashing).',
      inputSchema: {
        type: 'object',
        properties: {
          hmiName: { type: 'string', description: 'HMI logical device name' },
          plcName: { type: 'string', description: 'PLC logical device name' },
        },
        required: ['hmiName', 'plcName'],
      },
      async handler({ hmiName, plcName }) {
        return guardedCall('DeviceSystem.v1.IDeviceSystemService/ConnectHMIToPLC', { hmiName, plcName });
      },
    },

    // ==================== PLANE 1: FULL (DESTRUCTIVE) TOOLS ====================
    {
      name: 'ifa_device_delete',
      minMode: 'full',
      description: 'Delete a device from the solution (requires confirm=true).',
      inputSchema: {
        type: 'object',
        properties: {
          deviceId: { type: 'string' },
          confirm: { type: 'boolean' },
        },
        required: ['deviceId', 'confirm'],
      },
      async handler({ deviceId, confirm }) {
        return guardedCall('DeviceSystem.v1.IDeviceSystemService/DeleteDevice', { deviceId }, { confirm });
      },
    },
    {
      name: 'ifa_plc_delete_node',
      minMode: 'full',
      description: 'Delete a PLC program/DUT/GVL/group node (requires confirm=true).',
      inputSchema: {
        type: 'object',
        properties: {
          plc: { type: 'string', description: 'PLC name or GUID' },
          nodeId: { type: 'string', description: 'Node GUID to delete' },
          confirm: { type: 'boolean' },
        },
        required: ['nodeId', 'confirm'],
      },
      async handler({ plc, nodeId, confirm }) {
        const target = await resolvePlcId(plc);
        return guardedCall('OpenApiLogic.v1.ILogicDeviceService/DeleteLogicNode', { deviceId: target.id, nodeId }, { confirm });
      },
    },
    {
      name: 'ifa_hmi_variable_delete',
      minMode: 'full',
      description: 'Delete a variable from an HMI variable table (requires confirm=true).',
      inputSchema: {
        type: 'object',
        properties: {
          hmi: { type: 'string', description: 'HMI name or GUID' },
          nodeId: { type: 'string', description: 'Variable table node GUID' },
          name: { type: 'string', description: 'Variable name' },
          confirm: { type: 'boolean' },
        },
        required: ['nodeId', 'name', 'confirm'],
      },
      async handler({ hmi, nodeId, name, confirm }) {
        const target = await resolveHmi(hmi);
        return guardedCall('OpenApiView.v1.IViewDeviceProtoService/DeleteVariable', { deviceId: target.id, nodeId, name }, { confirm });
      },
    },
  ];
}
