// Dynamic gRPC RPC catalog search and read-only compatibility probe.
// Exposes all 221+ live iFA Evolution RPCs through searchable reflection metadata
// instead of bloating every MCP prompt with 200+ static tool definitions.

import { classifyRpc, checkPopupWatcherState } from './risk-policy.mjs';
import { findLocalIfaBin, listLocalExImportSchemas } from './eximport.mjs';
import { probeLocalSimulators } from './sim-plan.mjs';

export function searchRpcs(registry, { query = '', service = '', minMode = '', category = '', includeFields = true, limit = 50 } = {}) {
  const q = String(query || '').trim().toLowerCase();
  const svcFilter = String(service || '').trim().toLowerCase();
  const modeFilter = String(minMode || '').trim().toLowerCase();
  const catFilter = String(category || '').trim().toLowerCase();
  const maxItems = Math.min(250, Math.max(1, Number(limit) || 50));

  const results = [];
  for (const svc of registry.listServices()) {
    if (svcFilter && !svc.fullName.toLowerCase().includes(svcFilter)) continue;
    for (const m of svc.methods) {
      const policy = classifyRpc(m.fullName);
      if (modeFilter && policy.minMode !== modeFilter) continue;
      if (catFilter && policy.category !== catFilter) continue;
      const haystack = `${m.fullName} ${m.inputType} ${m.outputType} ${policy.note} ${policy.brokenNote} ${policy.modalMessage}`.toLowerCase();
      if (q && !haystack.includes(q)) continue;

      const entry = {
        method: m.fullName,
        service: svc.fullName,
        name: m.name,
        minMode: policy.minMode,
        category: policy.category,
        modalRisk: policy.modalRisk,
        crashRisk: policy.crashRisk,
        inputType: m.inputType,
        outputType: m.outputType,
      };
      if (policy.brokenNote) entry.brokenNote = policy.brokenNote;
      if (policy.note) entry.note = policy.note;
      if (policy.modalMessage) entry.modalMessage = policy.modalMessage;

      if (includeFields) {
        const req = registry.messages.get(m.inputType);
        const res = registry.messages.get(m.outputType);
        entry.requestFields = req ? req.fields.map((f) => `${f.name}:${f.typeName || f.type}${f.isRepeated ? '[]' : ''}`) : [];
        entry.responseFields = res ? res.fields.map((f) => `${f.name}:${f.typeName || f.type}${f.isRepeated ? '[]' : ''}`) : [];
      }
      results.push(entry);
    }
  }

  return {
    totalMatched: results.length,
    returned: Math.min(results.length, maxItems),
    items: results.slice(0, maxItems),
  };
}

export function summarizeRegistryCapabilities(registry) {
  const has = (suffix) => [...registry.methods.keys()].some((k) => k.endsWith(`/${suffix}`));
  const services = registry.listServices().map((s) => ({ service: s.fullName, methodCount: s.methods.length }));

  const byMode = { readonly: 0, edit: 0, full: 0 };
  const byCategory = { read: 0, write: 0, destructive: 0, interactive: 0, other: 0 };
  for (const fullName of registry.methods.keys()) {
    const p = classifyRpc(fullName);
    byMode[p.minMode] = (byMode[p.minMode] || 0) + 1;
    byCategory[p.category] = (byCategory[p.category] || 0) + 1;
  }

  const features = {
    nativeHmiElementCrud: has('CreateScreenElement') && has('GetScreenElements') && has('UpdateScreenElementProperty') && has('DeleteScreenElements'),
    hmiAvailableControlDiscovery: has('GetAvailableGraphElement'),
    hmiScreenPropertyApi: has('GetScreenProperty') && has('UpdateScreenProperty'),
    graphSymbolApi: has('GetAvailableGraphSymbolElement') && has('GetGraphSymbolScreenElements') && has('CreateGraphSymbolInstance'),
    stRoundTrip: has('ExportSTSourceFile') && has('ImportSTSourceFile'),
    stExportWithRelated: has('ExportSTSourceFileWithRelated'),
    plcOpenXmlExport: has('GetPlcNodeItemsToXml'),
    plcOpenXmlImport: has('UploadPLCNodeItemsXmlInfo'),
    dutTypedCrud: has('CreateStructType') && has('CreateEnumType') && has('CreateAliasType') && has('CreateUnionType'),
    stMethodActionReadUpdate: has('GetSTMethod') && has('UpdateSTMethod') && has('GetSTAction') && has('UpdateSTAction'),
    deviceIpApi: has('GetDeviceIPInProject') && has('SetDeviceIPInProject'),
    controllerCatalogNoProject: has('GetAllControllerDeviceTypeInfos') && has('GetMd5CodeByDeviceName'),
    legacyIoModuleRpcs: has('AddInputOutputModule') || has('AddNetworkSlaveModule') || has('AddServoSystem') || has('AddInputOutputModuleOfCoupler'),
    subDeviceRackRpcs: has('AddSubDevice') && has('DeleteSubDevice') && has('MoveSubDevice'),
    connectHmiToPlc: has('ConnectHMIToPLC'),
  };

  return {
    serviceCount: services.length,
    methodCount: registry.methods.size,
    messageCount: registry.messages.size,
    enumCount: registry.enums.size,
    services,
    byMode,
    byCategory,
    features,
  };
}

export async function runCompatProbe(client, { ifaBinDir } = {}) {
  const health = await client.health();
  const caps = summarizeRegistryCapabilities(client.registry);

  let projectActive = false;
  let projectInfo = null;
  try {
    const hap = await client.call('Project.v1.IProjectService/HasActiveProject', {});
    projectActive = Boolean(hap?.data);
    projectInfo = projectActive
      ? await client.call('Project.v1.IProjectService/GetSolutionSummary', {})
      : { code: hap?.code, message: hap?.message };
  } catch (err) {
    projectInfo = { error: err.message };
  }

  let controllerCount = null;
  let md5QuoteQuirk = null;
  try {
    const ct = await client.call('DeviceSystem.v1.IDeviceSystemService/GetAllControllerDeviceTypeInfos', {});
    if (ct?.code === 0 && Array.isArray(ct.data)) {
      controllerCount = ct.data.length;
      const sample = ct.data[0]?.name;
      if (sample) {
        const md5 = await client.call('DeviceSystem.v1.IDeviceSystemService/GetMd5CodeByDeviceName', {
          deviceModel: sample,
          deviceType: 0,
        });
        if (md5?.code === 0 && typeof md5.data === 'string') {
          md5QuoteQuirk = /^".*"$/.test(md5.data);
        }
      }
    }
  } catch {
    // Non-fatal in read-only compat probe
  }

  const resolvedBin = findLocalIfaBin(ifaBinDir);
  const exImport = resolvedBin ? listLocalExImportSchemas(resolvedBin) : { found: false, reason: 'iFA Bin directory not located' };
  const simulators = resolvedBin ? probeLocalSimulators(resolvedBin) : { found: false, reason: 'iFA Bin directory not located' };

  return {
    endpoint: health.endpoint,
    reflectionMs: health.reflectionMs,
    capabilities: caps,
    project: { active: projectActive, info: projectInfo },
    controllerCatalog: { count: controllerCount, md5ExtraQuotes: md5QuoteQuirk },
    popupWatcher: checkPopupWatcherState(),
    localInstallation: {
      binDir: resolvedBin || null,
      exImport,
      simulators,
    },
    automationPlanes: {
      plane1_openApi: `${caps.methodCount} live RPCs across ${caps.serviceCount} services (all searchable/callable via ifa_search_rpcs + ifa_call_catalog_rpc)`,
      plane2_fileExchange: exImport.found ? `${exImport.topLevelCount} ExImport table schemas + ${exImport.graphImportCount} GraphImport schemas + PLCopenXML tc6_0201` : 'Local iFA Bin not detected',
      plane3_simulation: simulators.found ? `PLCSim (${simulators.plcSimExe ? 'present' : 'absent'}) + OPC UA config (${simulators.opcUa?.productName || 'absent'}) + VariableSimulator (${simulators.variableSimulatorExe ? 'present' : 'absent'})` : 'Local iFA Bin not detected',
      plane4_uiaAndPopup: 'popup-watch.ps1 (PS 5.1/7 AST-clean, requires elevated task for UIPI); IDE-only actions (start page, click events, IO/servo config) remain manual unless authorized UIA helper is added',
    },
  };
}
