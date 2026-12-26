#!/usr/bin/env node
// Zero-dependency MCP (Model Context Protocol) server over stdio for Inovance iFA Evolution.
// Connects to iFA's loopback gRPC OpenAPI via ServerReflection — no vendor DLLs, no PowerShell 7.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { IfaGrpcClient } from './lib/grpc-client.mjs';
import { exportStWorkspace, applyStWorkspace } from './lib/st-workspace.mjs';
import { MODE_RANK, normalizeMode, preflightRpc } from './lib/risk-policy.mjs';
import { buildExtraTools } from './lib/extra-tools.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ENDPOINT = process.env.IFA_ENDPOINT || 'http://127.0.0.1:9000';
const MODE = normalizeMode(process.env.IFA_MODE || 'readonly');
const TIMEOUT_MS = Number(process.env.IFA_TIMEOUT_MS || 30000);
const PROTOCOL_VERSION = '2024-11-05';
const SERVER_INFO = { name: 'ifa-openapi-mcp', version: '0.18.0' };

function loadErrorHints() {
  const hints = new Map();
  const candidates = [
    path.join(__dirname, '..', 'plugins', 'ifa-openapi', 'skills', 'ifa-openapi', 'assets', 'error-codes.tsv'),
    path.join(__dirname, 'error-codes.tsv'),
  ];
  for (const p of candidates) {
    if (!fs.existsSync(p)) continue;
    const lines = fs.readFileSync(p, 'utf8').split(/\r?\n/);
    for (const line of lines) {
      if (!line.trim() || line.startsWith('#')) continue;
      const parts = line.split('\t');
      if (parts.length >= 3 && parts[0].trim()) {
        hints.set(parts[0].trim(), { message: parts[1].trim(), hint: parts[2].trim() });
      }
    }
    break;
  }
  return hints;
}

const ERROR_HINTS = loadErrorHints();
const client = new IfaGrpcClient({ endpoint: ENDPOINT, defaultTimeoutMs: TIMEOUT_MS });

function stripQuotes(s) {
  return String(s ?? '').replace(/^"+|"+$/g, '');
}

function attachHint(result) {
  if (!result || typeof result !== 'object') return result;
  if (typeof result.code === 'number' && result.code !== 0) {
    const info = ERROR_HINTS.get(String(result.code));
    if (info) return { ...result, hint: info.hint };
  }
  return result;
}

function flattenNodes(nodes, out = []) {
  for (const n of nodes || []) {
    out.push(n);
    if (Array.isArray(n.children) && n.children.length > 0) flattenNodes(n.children, out);
  }
  return out;
}

async function resolvePlcId(plcIdOrName) {
  const plcs = await client.call('Project.v1.IProjectService/GetPlcs', {});
  const list = Array.isArray(plcs?.data) ? plcs.data : [];
  if (!plcIdOrName) {
    if (list.length === 1) return { id: list[0].sDeviceId, name: list[0].sName };
    throw new Error(`Please specify plcId or plcName (found ${list.length} PLC(s))`);
  }
  const hit = list.find((p) => p.sDeviceId === plcIdOrName || p.sName === plcIdOrName);
  if (!hit) throw new Error(`PLC '${plcIdOrName}' not found`);
  return { id: hit.sDeviceId, name: hit.sName };
}

async function resolveHmi(hmiIdOrName) {
  const hmis = await client.call('Project.v1.IProjectService/GetHmis', {});
  const list = Array.isArray(hmis?.data) ? hmis.data : [];
  if (!hmiIdOrName) {
    if (list.length === 1) return { id: list[0].sDeviceId, name: list[0].sName };
    throw new Error(`Please specify hmiName or hmiId (found ${list.length} HMI(s))`);
  }
  const hit = list.find((h) => h.sDeviceId === hmiIdOrName || h.sName === hmiIdOrName);
  if (!hit) throw new Error(`HMI '${hmiIdOrName}' not found`);
  return { id: hit.sDeviceId, name: hit.sName };
}

// ---------- Tool Definitions ----------
const TOOLS = [
  // === READONLY ===
  {
    name: 'ifa_health',
    minMode: 'readonly',
    description: 'Check connectivity to iFA Evolution gRPC OpenAPI and refresh live ServerReflection schema.',
    inputSchema: { type: 'object', properties: {} },
    async handler() {
      const h = await client.health();
      return { ...h, mode: MODE };
    },
  },
  {
    name: 'ifa_list_services',
    minMode: 'readonly',
    description: 'List all live gRPC services advertised by the running iFA Evolution instance.',
    inputSchema: { type: 'object', properties: {} },
    async handler() {
      const reg = await client.loadSchema();
      return reg.listServices().map((s) => ({ service: s.fullName, methodCount: s.methods.length }));
    },
  },
  {
    name: 'ifa_list_methods',
    minMode: 'readonly',
    description: 'List RPC methods exposed by a live gRPC service (e.g. OpenApiView.v1.IViewDeviceProtoService).',
    inputSchema: {
      type: 'object',
      properties: { service: { type: 'string', description: 'Full service name' } },
      required: ['service'],
    },
    async handler({ service }) {
      const reg = await client.loadSchema();
      const methods = reg.listMethods(service);
      if (!methods) throw new Error(`Unknown service '${service}'`);
      return methods.map((m) => ({ method: m.name, inputType: m.inputType, outputType: m.outputType }));
    },
  },
  {
    name: 'ifa_describe_message',
    minMode: 'readonly',
    description: 'Describe fields of a protobuf message or enum from the live iFA reflection schema.',
    inputSchema: {
      type: 'object',
      properties: {
        typeName: { type: 'string', description: 'Full protobuf message or enum name' },
        depth: { type: 'integer', description: 'Nested expansion depth (default 1, max 3)' },
      },
      required: ['typeName'],
    },
    async handler({ typeName, depth = 1 }) {
      const reg = await client.loadSchema();
      const maxDepth = Math.min(3, Math.max(0, Number(depth) || 1));
      return reg.describeMessage(typeName, 2 - maxDepth);
    },
  },
  {
    name: 'ifa_project_status',
    minMode: 'readonly',
    description: 'Check whether a solution is open and return its summary (version, name, path).',
    inputSchema: { type: 'object', properties: {} },
    async handler() {
      const hap = await client.call('Project.v1.IProjectService/HasActiveProject', {});
      if (!hap.data) return { active: false, status: attachHint(hap) };
      const sum = await client.call('Project.v1.IProjectService/GetSolutionSummary', {});
      return { active: true, summary: attachHint(sum) };
    },
  },
  {
    name: 'ifa_list_devices',
    minMode: 'readonly',
    description: 'List all devices, PLCs, HMIs, and logic devices in the open solution.',
    inputSchema: { type: 'object', properties: {} },
    async handler() {
      const [items, plcs, hmis, logic] = await Promise.all([
        client.call('DeviceSystem.v1.IDeviceSystemService/GetDeviceItems', {}),
        client.call('Project.v1.IProjectService/GetPlcs', {}),
        client.call('Project.v1.IProjectService/GetHmis', {}),
        client.call('OpenApiLogic.v1.ILogicDeviceService/GetAllLogicDevices', {}),
      ]);
      return {
        devices: attachHint(items),
        plcs: attachHint(plcs),
        hmis: attachHint(hmis),
        logicDevices: attachHint(logic),
      };
    },
  },
  {
    name: 'ifa_controller_types',
    minMode: 'readonly',
    description: 'List supported controller device models and versions (works even with no solution open).',
    inputSchema: {
      type: 'object',
      properties: { keyword: { type: 'string', description: 'Optional substring filter' } },
    },
    async handler({ keyword = '' }) {
      const res = await client.call('DeviceSystem.v1.IDeviceSystemService/GetAllControllerDeviceTypeInfos', {});
      if (res.code !== 0 || !Array.isArray(res.data)) return attachHint(res);
      const q = String(keyword || '').toLowerCase();
      const filtered = q ? res.data.filter((d) => String(d.name || '').toLowerCase().includes(q)) : res.data;
      return { code: 0, count: filtered.length, data: filtered };
    },
  },
  {
    name: 'ifa_get_md5',
    minMode: 'readonly',
    description: 'Look up a device model MD5 code via GetMd5CodeByDeviceName (automatically strips surrounding quotes).',
    inputSchema: {
      type: 'object',
      properties: {
        deviceModel: { type: 'string', description: 'Exact model name, e.g. EVO523-0808TN(TP), IT9156E, GL20-1600END' },
        deviceType: { type: 'integer', description: '0=PLC, 1=HMI/module, 4/5=extended IO module variants' },
      },
      required: ['deviceModel'],
    },
    async handler({ deviceModel, deviceType = 0 }) {
      const res = await client.call('DeviceSystem.v1.IDeviceSystemService/GetMd5CodeByDeviceName', {
        deviceModel,
        deviceType: Number(deviceType) || 0,
      });
      if (res.code !== 0) return attachHint(res);
      return { code: 0, message: res.message, md5: stripQuotes(res.data), raw: res.data };
    },
  },
  {
    name: 'ifa_get_program_nodes',
    minMode: 'readonly',
    description: 'List PLC program tree nodes (PRG/FB/FC/DUT/GVL).',
    inputSchema: {
      type: 'object',
      properties: { plc: { type: 'string', description: 'PLC name or GUID (optional if only one PLC exists)' } },
    },
    async handler({ plc }) {
      const target = await resolvePlcId(plc);
      return attachHint(await client.call('OpenApiLogic.v1.ILogicDeviceService/GetProgramNodes', { deviceId: target.id }));
    },
  },
  {
    name: 'ifa_get_hardware_nodes',
    minMode: 'readonly',
    description: 'List PLC hardware bus/port/module nodes.',
    inputSchema: {
      type: 'object',
      properties: { plc: { type: 'string', description: 'PLC name or GUID (optional if only one PLC exists)' } },
    },
    async handler({ plc }) {
      const target = await resolvePlcId(plc);
      return attachHint(await client.call('OpenApiLogic.v1.ILogicDeviceService/GetHardwareNodes', { deviceId: target.id }));
    },
  },
  {
    name: 'ifa_export_st',
    minMode: 'readonly',
    description: 'Export native ST source text for one PLC program node.',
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
      return attachHint(await client.call('OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFile', { deviceId: target.id, nodeId }));
    },
  },
  {
    name: 'ifa_export_plc_xml',
    minMode: 'readonly',
    description: 'Export the PLC program tree as PLCopen XML (tc6_0201).',
    inputSchema: {
      type: 'object',
      properties: { plc: { type: 'string', description: 'PLC name or GUID' } },
    },
    async handler({ plc }) {
      const target = await resolvePlcId(plc);
      return attachHint(await client.call('OpenApiLogic.v1.ILogicDeviceService/GetPlcNodeItemsToXml', { deviceId: target.id }));
    },
  },
  {
    name: 'ifa_get_compile_info',
    minMode: 'readonly',
    description: 'Read structured diagnostics from the most recent compile.',
    inputSchema: {
      type: 'object',
      properties: { compileType: { type: 'integer', description: 'Compile type filter (default 0)' } },
    },
    async handler({ compileType = 0 }) {
      return attachHint(await client.call('DeviceSystem.v1.IDeviceSystemService/GetCompileInfo', { compileType: Number(compileType) || 0 }));
    },
  },
  {
    name: 'ifa_hmi_list_graphs',
    minMode: 'readonly',
    description: 'List all screen/graph nodes in an HMI device.',
    inputSchema: {
      type: 'object',
      properties: { hmi: { type: 'string', description: 'HMI name or GUID (optional if only one HMI exists)' } },
    },
    async handler({ hmi }) {
      const target = await resolveHmi(hmi);
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/GetAllGraphNodes', { deviceId: target.id }));
    },
  },
  {
    name: 'ifa_hmi_available_elements',
    minMode: 'readonly',
    description: 'List available HMI screen control types and typeIds from the live iFA instance (V1.5.3.5+).',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        graphType: { type: 'string', description: 'Optional graph type filter (default empty)' },
      },
    },
    async handler({ hmi, graphType = '' }) {
      const target = await resolveHmi(hmi);
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/GetAvailableGraphElement', {
        deviceName: target.name,
        graphType,
      }));
    },
  },
  {
    name: 'ifa_hmi_get_elements',
    minMode: 'readonly',
    description: 'List all elements on an HMI screen (ElmId, Name, EleType, TypeName).',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        screenName: { type: 'string', description: 'Screen name' },
        elementType: { type: 'string', description: 'Optional element type filter' },
      },
      required: ['screenName'],
    },
    async handler({ hmi, screenName, elementType = '' }) {
      const target = await resolveHmi(hmi);
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/GetScreenElements', {
        deviceName: target.name,
        screenName,
        elementType,
      }));
    },
  },
  {
    name: 'ifa_hmi_get_element_property',
    minMode: 'readonly',
    description: 'Read full JSON properties for one or more elements on an HMI screen by ElmId.',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        screenName: { type: 'string', description: 'Screen name' },
        elementIds: { type: 'array', items: { type: 'integer' }, description: 'Array of ElmId values' },
      },
      required: ['screenName', 'elementIds'],
    },
    async handler({ hmi, screenName, elementIds }) {
      const target = await resolveHmi(hmi);
      const res = await client.call('OpenApiView.v1.IViewDeviceProtoService/GetScreenElementProperty', {
        deviceName: target.name,
        screenName,
        elementIds: elementIds.map(Number),
      });
      if (res.code !== 0 || !Array.isArray(res.propertyList)) return attachHint(res);
      return {
        code: 0,
        propertyList: res.propertyList.map((p) => {
          let parsed = p.data;
          try { parsed = JSON.parse(p.data); } catch {}
          return { elementId: p.elementId, properties: parsed };
        }),
      };
    },
  },
  {
    name: 'ifa_hmi_query_variables',
    minMode: 'readonly',
    description: 'Query variables inside an HMI variable table node.',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        nodeId: { type: 'string', description: 'Variable table node GUID' },
      },
      required: ['nodeId'],
    },
    async handler({ hmi, nodeId }) {
      const target = await resolveHmi(hmi);
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/QueryVariables', {
        deviceId: target.id,
        nodeId,
      }));
    },
  },

  // === EDIT ===
  {
    name: 'ifa_compile',
    minMode: 'edit',
    description: 'Compile a PLC or HMI device and return structured diagnostics. Note: a failed compile raises a modal WPF dialog in elevated iFA unless popup-watch is running.',
    inputSchema: {
      type: 'object',
      properties: {
        deviceId: { type: 'string', description: 'Target PLC or HMI device GUID (optional: defaults to sole PLC)' },
        compileType: { type: 'integer', description: 'CompileInfo filter type (default 0)' },
      },
    },
    async handler({ deviceId, compileType = 0 }) {
      const targetId = deviceId || (await resolvePlcId()).id;
      const comp = await client.call('DeviceSystem.v1.IDeviceSystemService/Compile', { deviceId: targetId }, { timeoutMs: 120000 });
      const info = await client.call('DeviceSystem.v1.IDeviceSystemService/GetCompileInfo', { compileType: Number(compileType) || 0 });
      const rows = Array.isArray(info?.data) ? info.data : [];
      const errors = rows.filter((r) => String(r.type || '').toUpperCase().includes('ERR'));
      const warnings = rows.filter((r) => String(r.type || '').toUpperCase().includes('WARN'));
      return {
        compile: attachHint(comp),
        errorCount: errors.length,
        warningCount: warnings.length,
        errors,
        warnings,
        infoCount: rows.length,
      };
    },
  },
  {
    name: 'ifa_import_st',
    minMode: 'edit',
    description: 'Import native ST source text into one PLC node and read it back to verify.',
    inputSchema: {
      type: 'object',
      properties: {
        plc: { type: 'string', description: 'PLC name or GUID' },
        nodeId: { type: 'string', description: 'Target program node GUID' },
        stString: { type: 'string', description: 'Complete native ST source text' },
      },
      required: ['nodeId', 'stString'],
    },
    async handler({ plc, nodeId, stString }) {
      const target = await resolvePlcId(plc);
      const imp = await client.call('OpenApiLogic.v1.ILogicDeviceService/ImportSTSourceFile', {
        deviceId: target.id,
        nodeId,
        stString,
      });
      if (imp.code !== 0) return attachHint(imp);
      const readback = await client.call('OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFile', {
        deviceId: target.id,
        nodeId,
      });
      return { imported: true, readbackOk: readback.code === 0, result: imp, length: (readback.data || '').length };
    },
  },
  {
    name: 'ifa_st_workspace_export',
    minMode: 'edit',
    description: 'Export a PLC native ST workspace to local .st files with SHA-256 baseline manifest for safe editing.',
    inputSchema: {
      type: 'object',
      properties: {
        plc: { type: 'string', description: 'PLC name or GUID' },
        outDir: { type: 'string', description: 'Output directory for .st files and .ifa-st manifest' },
      },
      required: ['outDir'],
    },
    async handler({ plc, outDir }) {
      const target = await resolvePlcId(plc);
      return exportStWorkspace(client, { plcId: target.id, plcName: target.name, outDir });
    },
  },
  {
    name: 'ifa_st_workspace_apply',
    minMode: 'edit',
    description: 'Apply locally edited .st files back to the PLC with drift check, compile gate, and automatic rollback on failure.',
    inputSchema: {
      type: 'object',
      properties: {
        outDir: { type: 'string', description: 'Workspace directory created by ifa_st_workspace_export' },
        compile: { type: 'boolean', description: 'Compile and roll back on errors (default true)' },
        force: { type: 'boolean', description: 'Ignore remote baseline drift (default false)' },
      },
      required: ['outDir'],
    },
    async handler({ outDir, compile = true, force = false }) {
      return applyStWorkspace(client, { outDir, compile, force });
    },
  },
  {
    name: 'ifa_hmi_create_graph',
    minMode: 'edit',
    description: 'Create a new HMI screen under the 画面 group node.',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        name: { type: 'string', description: 'New screen name' },
        parentId: { type: 'string', description: 'Optional parent node GUID (defaults to 画面 node type 304)' },
      },
      required: ['name'],
    },
    async handler({ hmi, name, parentId }) {
      const target = await resolveHmi(hmi);
      let pid = parentId;
      if (!pid) {
        const tree = await client.call('OpenApiView.v1.IViewDeviceProtoService/GetExportNodeItems', { deviceId: target.id });
        const grp = flattenNodes(tree.data || []).find((n) => n.name === '画面' && n.type === 304);
        if (!grp) throw new Error('Could not locate 画面 group node (type 304)');
        pid = grp.identity;
      }
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/CreateGraphByName', {
        deviceName: target.name,
        parentId: pid,
        name,
      }));
    },
  },
  {
    name: 'ifa_hmi_create_element',
    minMode: 'edit',
    description: 'Create a native control element directly on an HMI screen (iFA V1.5.3.5+).',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        screenName: { type: 'string', description: 'Screen name' },
        elementName: { type: 'string', description: 'Control type name from ifa_hmi_available_elements (e.g. 按钮, 圆形, 矩形)' },
        xPosition: { type: 'integer', description: 'X coordinate in pixels' },
        yPosition: { type: 'integer', description: 'Y coordinate in pixels' },
      },
      required: ['screenName', 'elementName', 'xPosition', 'yPosition'],
    },
    async handler({ hmi, screenName, elementName, xPosition, yPosition }) {
      const target = await resolveHmi(hmi);
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/CreateScreenElement', {
        deviceName: target.name,
        screenName,
        elementName,
        xPosition: Number(xPosition),
        yPosition: Number(yPosition),
      }));
    },
  },
  {
    name: 'ifa_hmi_update_element_property',
    minMode: 'edit',
    description: 'Update properties on one or more HMI screen elements (pass plain object; serialized to JSON automatically).',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        screenName: { type: 'string', description: 'Screen name' },
        elementIds: { type: 'array', items: { type: 'integer' }, description: 'Target ElmId values' },
        properties: { type: 'object', description: 'Property key-value overrides, e.g. { TextContent: "Start", Size: "160,60" }' },
      },
      required: ['screenName', 'elementIds', 'properties'],
    },
    async handler({ hmi, screenName, elementIds, properties }) {
      const target = await resolveHmi(hmi);
      const dataStr = typeof properties === 'string' ? properties : JSON.stringify(properties);
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/UpdateScreenElementProperty', {
        deviceName: target.name,
        screenName,
        elementIds: elementIds.map(Number),
        data: dataStr,
      }));
    },
  },
  {
    name: 'ifa_project_save',
    minMode: 'edit',
    description: 'Save the open solution to its current path (refuses if device model looks empty unless force=true).',
    inputSchema: {
      type: 'object',
      properties: { force: { type: 'boolean', description: 'Allow saving even if GetDeviceItems is empty' } },
    },
    async handler({ force = false }) {
      const devs = await client.call('DeviceSystem.v1.IDeviceSystemService/GetDeviceItems', {});
      const count = Array.isArray(devs?.data) ? devs.data.length : 0;
      if (count === 0 && !force) {
        throw new Error('Refusing to save: device model is empty (guard against wiping View/ on unloaded projects). Pass force=true if genuinely empty.');
      }
      const sum = await client.call('Project.v1.IProjectService/GetSolutionSummary', {});
      const savePath = sum?.data?.HeadField?.SlnPath;
      if (!savePath) throw new Error('Could not resolve current solution path');
      return attachHint(await client.call('Project.v1.IProjectService/Save', { savePath }));
    },
  },

  // === FULL (explicit opt-in + confirm guard) ===
  {
    name: 'ifa_hmi_delete_elements',
    minMode: 'full',
    description: 'Delete one or more elements from an HMI screen (requires confirm=true).',
    inputSchema: {
      type: 'object',
      properties: {
        hmi: { type: 'string', description: 'HMI name or GUID' },
        screenName: { type: 'string', description: 'Screen name' },
        elementIds: { type: 'array', items: { type: 'integer' }, description: 'ElmId values to delete' },
        confirm: { type: 'boolean', description: 'Must be true to execute deletion' },
      },
      required: ['screenName', 'elementIds', 'confirm'],
    },
    async handler({ hmi, screenName, elementIds, confirm }) {
      if (confirm !== true) throw new Error('Deletion refused: pass confirm=true explicitly.');
      const target = await resolveHmi(hmi);
      return attachHint(await client.call('OpenApiView.v1.IViewDeviceProtoService/DeleteScreenElements', {
        deviceName: target.name,
        screenName,
        elementIds: elementIds.map(Number),
      }));
    },
  },
  {
    name: 'ifa_project_create',
    minMode: 'full',
    description: 'Create a new standard iFA Evolution solution (requires confirm=true).',
    inputSchema: {
      type: 'object',
      properties: {
        slnFolder: { type: 'string', description: 'Parent solutions directory' },
        slnName: { type: 'string', description: 'New solution name' },
        author: { type: 'string', description: 'Author metadata' },
        description: { type: 'string', description: 'Project description' },
        confirm: { type: 'boolean', description: 'Must be true' },
      },
      required: ['slnFolder', 'slnName', 'confirm'],
    },
    async handler({ slnFolder, slnName, author = '', description = '', confirm }) {
      if (confirm !== true) throw new Error('Project creation refused: pass confirm=true explicitly.');
      return attachHint(await client.call('Project.v1.IProjectService/CreateStandardProject', {
        slnFolder,
        slnName,
        author,
        description,
      }));
    },
  },
  {
    name: 'ifa_project_close',
    minMode: 'full',
    description: 'Close the active solution (requires confirm=true; defaults to save=true to avoid blocking on the unsaved-changes modal prompt; save=false without popup-watch requires allowModalRisk=true).',
    inputSchema: {
      type: 'object',
      properties: {
        save: { type: 'boolean', description: 'Save before closing (default true to avoid modal prompts)' },
        confirm: { type: 'boolean', description: 'Must be true' },
        allowModalRisk: { type: 'boolean', description: 'Explicit opt-in if save=false while popup-watch is inactive' },
      },
      required: ['confirm'],
    },
    async handler({ save = true, confirm, allowModalRisk = false }) {
      const body = { isSave: save ? 'true' : 'false' };
      const check = preflightRpc('Project.v1.IProjectService/CloseProject', body, {
        currentMode: MODE,
        confirm,
        allowModalRisk,
      });
      const res = attachHint(await client.call('Project.v1.IProjectService/CloseProject', body));
      return check.warnings.length ? { ...res, safetyWarnings: check.warnings } : res;
    },
  },
  {
    name: 'ifa_rpc_call',
    minMode: 'full',
    description: 'Invoke any live gRPC method discovered by ServerReflection (requires confirm=true). Runs risk-policy preflight guards against unattended modal-risk and crash-risk RPCs.',
    inputSchema: {
      type: 'object',
      properties: {
        method: { type: 'string', description: 'Service/Method, e.g. Project.v1.IProjectService/GetPlcs' },
        body: { type: 'object', description: 'Request JSON object' },
        timeoutMs: { type: 'integer', description: 'Timeout in ms (default 30000)' },
        confirm: { type: 'boolean', description: 'Must be true' },
        allowModalRisk: { type: 'boolean', description: 'Explicit opt-in for modal-risk RPCs when popup-watch is inactive' },
        allowCrashRisk: { type: 'boolean', description: 'Explicit opt-in for known crash/data-loss RPCs' },
      },
      required: ['method', 'confirm'],
    },
    async handler({ method, body = {}, timeoutMs, confirm, allowModalRisk = false, allowCrashRisk = false }) {
      const reg = await client.loadSchema();
      const resolved = reg.resolveMethod(method);
      const check = preflightRpc(resolved.fullName, body, {
        currentMode: MODE,
        confirm,
        allowModalRisk,
        allowCrashRisk,
        registry: reg,
      });
      const res = attachHint(await client.call(resolved.fullName, body, { timeoutMs: timeoutMs || TIMEOUT_MS }));
      return check.warnings.length ? { ...res, safetyWarnings: check.warnings } : res;
    },
  },
];

TOOLS.push(
  ...buildExtraTools({
    client,
    mode: MODE,
    timeoutMs: TIMEOUT_MS,
    attachHint,
    resolvePlcId,
    resolveHmi,
    stripQuotes,
    flattenNodes,
  })
);

const TOOL_MAP = new Map(TOOLS.map((t) => [t.name, t]));

function availableTools() {
  const rank = MODE_RANK[MODE] ?? 0;
  return TOOLS.filter((t) => MODE_RANK[t.minMode] <= rank).map(({ name, description, inputSchema }) => ({
    name,
    description,
    inputSchema,
  }));
}

// ---------- MCP JSON-RPC 2.0 over stdio ----------
let useContentLength = false;

function sendMessage(obj) {
  const payload = JSON.stringify(obj);
  if (useContentLength) {
    const byteLen = Buffer.byteLength(payload, 'utf8');
    process.stdout.write(`Content-Length: ${byteLen}\r\n\r\n${payload}`);
  } else {
    process.stdout.write(`${payload}\n`);
  }
}

async function handleRequest(msg) {
  if (!msg || typeof msg !== 'object') return;
  const { id, method, params } = msg;
  const isNotification = id === undefined || id === null;

  try {
    if (method === 'initialize') {
      if (isNotification) return;
      sendMessage({
        jsonrpc: '2.0',
        id,
        result: {
          protocolVersion: params?.protocolVersion || PROTOCOL_VERSION,
          capabilities: { tools: {} },
          serverInfo: SERVER_INFO,
        },
      });
      return;
    }

    if (method === 'notifications/initialized' || method === 'initialized') return;

    if (method === 'ping') {
      if (!isNotification) sendMessage({ jsonrpc: '2.0', id, result: {} });
      return;
    }

    if (method === 'tools/list') {
      sendMessage({ jsonrpc: '2.0', id, result: { tools: availableTools() } });
      return;
    }

    if (method === 'tools/call') {
      const toolName = params?.name;
      const args = params?.arguments || {};
      const tool = TOOL_MAP.get(toolName);
      if (!tool) {
        sendMessage({
          jsonrpc: '2.0',
          id,
          error: { code: -32602, message: `Unknown tool: ${toolName}` },
        });
        return;
      }
      if (MODE_RANK[tool.minMode] > MODE_RANK[MODE]) {
        sendMessage({
          jsonrpc: '2.0',
          id,
          result: {
            isError: true,
            content: [{
              type: 'text',
              text: `Tool '${toolName}' requires IFA_MODE=${tool.minMode} (current: ${MODE}).`,
            }],
          },
        });
        return;
      }
      try {
        const res = await tool.handler(args);
        sendMessage({
          jsonrpc: '2.0',
          id,
          result: {
            content: [{ type: 'text', text: JSON.stringify(res, null, 2) }],
          },
        });
      } catch (err) {
        sendMessage({
          jsonrpc: '2.0',
          id,
          result: {
            isError: true,
            content: [{ type: 'text', text: `Error: ${err.message}` }],
          },
        });
      }
      return;
    }

    if (!isNotification) {
      sendMessage({
        jsonrpc: '2.0',
        id,
        error: { code: -32601, message: `Method not found: ${method}` },
      });
    }
  } catch (err) {
    if (!isNotification) {
      sendMessage({
        jsonrpc: '2.0',
        id,
        error: { code: -32603, message: err.message },
      });
    }
  }
}

let inBuf = Buffer.alloc(0);

function drainBuffer() {
  while (inBuf.length > 0) {
    // Detect Content-Length header framing (LSP-style) vs newline-delimited JSON
    const headerStart = inBuf.subarray(0, Math.min(inBuf.length, 32)).toString('ascii');
    if (headerStart.startsWith('Content-Length:')) {
      useContentLength = true;
      const sep = inBuf.indexOf('\r\n\r\n');
      if (sep < 0) return;
      const headerText = inBuf.subarray(0, sep).toString('ascii');
      const m = /Content-Length:\s*(\d+)/i.exec(headerText);
      if (!m) { inBuf = inBuf.subarray(sep + 4); continue; }
      const len = parseInt(m[1], 10);
      const total = sep + 4 + len;
      if (inBuf.length < total) return;
      const body = inBuf.subarray(sep + 4, total).toString('utf8');
      inBuf = inBuf.subarray(total);
      try { void handleRequest(JSON.parse(body)); } catch {}
      continue;
    }

    const nl = inBuf.indexOf(0x0a); // '\n'
    if (nl < 0) return;
    const line = inBuf.subarray(0, nl).toString('utf8').trim();
    inBuf = inBuf.subarray(nl + 1);
    if (!line) continue;
    try { void handleRequest(JSON.parse(line)); } catch {}
  }
}

process.stdin.on('data', (chunk) => {
  inBuf = Buffer.concat([inBuf, chunk]);
  drainBuffer();
});

process.stdin.on('end', () => {
  client.close();
});

process.on('SIGTERM', () => {
  client.close();
  process.exit(0);
});
