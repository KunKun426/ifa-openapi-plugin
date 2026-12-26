// Unified RPC risk policy, safety preflight guards, and popup-watcher heartbeat reader.
// Covers all 221+ live iFA Evolution RPCs across 7 services with conservative defaults for
// unknown future RPCs discovered dynamically via gRPC ServerReflection.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

export const MODE_RANK = { readonly: 0, edit: 1, full: 2 };

export function normalizeMode(val) {
  const m = String(val || 'readonly').trim().toLowerCase();
  return Object.prototype.hasOwnProperty.call(MODE_RANK, m) ? m : 'readonly';
}

// Known behavioral annotations measured on live iFA Evolution V1R5C2B5.R.2 / V1R5C3B5.R.2.
const SPECIAL_RULES = new Map([
  // Modal / UIPI blockers
  ['DeviceSystem.v1.IDeviceSystemService/AddSubDevice', {
    minMode: 'full',
    modalRisk: true,
    modalMessage: 'Known to block on elevated WPF modal dialog (e.g. "失败: 当前设备不支持DI_1组态") on unsupported bus/model combos.',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/Compile', {
    minMode: 'edit',
    modalRisk: true,
    modalMessage: 'Raises the modal "编译" dialog when build errors occur.',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/AICompile', {
    minMode: 'edit',
    modalRisk: true,
    modalMessage: 'May raise the modal "编译" dialog when build errors occur.',
  }],
  ['Project.v1.IProjectService/CloseProject', {
    minMode: 'full',
    modalRisk: false, // Conditional: modalRisk triggers when isSave === "false"
    note: 'Pass isSave="true" to avoid blocking on the unsaved-changes modal ("注意: 项目已修改 / 是否保存对当前项目所做的更改?").',
  }],
  ['Project.v1.IProjectService/Open', {
    minMode: 'full',
    modalRisk: true,
    modalMessage: 'May raise "项目未找到或不存在" or unsaved-changes prompts if a project is already open.',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/OpenConfigurationView', {
    minMode: 'full',
    interactive: true,
    modalRisk: true,
    modalMessage: 'Opens interactive IDE configuration UI.',
  }],

  // Crash-prone / broken / risky RPCs
  ['OpenApiView.v1.IViewDeviceProtoService/CreateLinker', {
    minMode: 'full',
    crashRisk: true,
    brokenNote: 'Hand-built linker payloads can crash iFA; prefer DeviceSystem.v1.IDeviceSystemService/ConnectHMIToPLC.',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/CreateLink', {
    minMode: 'full',
    crashRisk: true,
    brokenNote: 'Observed crashing iFA once; prefer ConnectHMIToPLC for HMI-PLC linking.',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/ChangeHMINetWorkToDefault', {
    minMode: 'full',
    crashRisk: true,
    brokenNote: 'Can wipe HMIEntity in devicedata.ldb on subsequent page saves; configure LAN IP/subnet in the IDE instead.',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/CreateAlarmLevels', {
    minMode: 'edit',
    requiredNested: ['activeColor', 'recoverColor', 'confirmColor'],
    note: 'Every AlarmLevel must include activeColor, recoverColor, and confirmColor objects (missing nulls can terminate iFA).',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/CreateDiscreteAlarms', {
    minMode: 'edit',
    note: 'Verified persisting on V1.5.3.5 after save+read (dropped on V1R5C2B5.R.2). Supply valid alarmSort enum to avoid warning; description converts to a text-resource GUID.',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/CreateAnalogAlarms', {
    minMode: 'edit',
    note: 'Always re-read with GetAnalogAlarms after save; supply valid alarmSort and limitValue fields.',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/DeleteTextLists', {
    minMode: 'full',
    note: 'Fixed in V1.5.3.5 (returned code=0 and removed the list). On older V1R5C2B5.R.2 it returned 30013.',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/DeleteTextListItems', {
    minMode: 'full',
    brokenNote: 'Known to return 30013 even on existing items on V1R5C2B5.R.2 (re-verify on V1.5.3.5).',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/ExportFormula', {
    minMode: 'readonly',
    brokenNote: 'Returned NotImplementedException on V1R5C2B5.R.2; on V1.5.3.5 runs ExImportStrategy::exportAPI (requires valid formulaId).',
  }],
  ['OpenApiLogic.v1.ILogicDeviceService/SetDeviceIPInProject', {
    minMode: 'edit',
    note: 'On V1.5.3.5 with EVO523-0808TN(TP), returns code=0 when given LAN1 Logic_Port_EtherNet node identity, but GetDeviceIPInProject still read back 192.168.1.88 even after save+close+reopen.',
  }],
  ['OpenApiLogic.v1.ILogicDeviceService/UploadPLCNodeItemsXmlInfo', {
    minMode: 'edit',
    note: 'On V1.5.3.5, ST and LD POUs import cleanly and compile with 0 errors; FBD and SFC POUs returned code=0 but were silently skipped.',
  }],
  ['OpenApiLogic.v1.ILogicDeviceService/GetOpenXmlExportNodeItems', {
    minMode: 'readonly',
    note: 'Always pass a valid non-empty deviceId; empty deviceId hung and triggered an iFA restart on V1.5.3.5.',
  }],
  ['Project.v1.IProjectService/GetDeviceDataSet', { minMode: 'readonly', brokenNote: 'gRPC status 12 UNIMPLEMENTED on V1.5.3.5.' }],
  ['Project.v1.IProjectService/GetDeviceLogicalLinks', { minMode: 'readonly', brokenNote: 'gRPC status 12 UNIMPLEMENTED on V1.5.3.5.' }],
  ['Project.v1.IProjectService/GetDevicePorts', { minMode: 'readonly', brokenNote: 'gRPC status 12 UNIMPLEMENTED on V1.5.3.5.' }],
  ['Project.v1.IProjectService/GetProtocols', { minMode: 'readonly', brokenNote: 'gRPC status 12 UNIMPLEMENTED on V1.5.3.5.' }],
  ['Project.v1.IProjectService/GetRootDevices', { minMode: 'readonly', brokenNote: 'gRPC status 12 UNIMPLEMENTED on V1.5.3.5.' }],
  ['Project.v1.IProjectService/GetResourceSummaryreturns', { minMode: 'readonly', brokenNote: 'gRPC status 12 UNIMPLEMENTED on V1.5.3.5.' }],
  ['OpenApiView.v1.IViewDeviceProtoService/ImportFormula', {
    minMode: 'edit',
    brokenNote: 'Returned NotImplementedException on V1R5C2B5.R.2.',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/GetPLCopenXmlPath', {
    minMode: 'readonly',
    brokenNote: 'Returned gRPC UNIMPLEMENTED on V1R5C2B5.R.2.',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/CreateGraphSymbol', {
    minMode: 'edit',
    brokenNote: 'Returned 30012 on V1R5C2B5.R.2; V1.5.3.5 exposes GraphSymbol element APIs separately.',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/BindVariableToPixel', {
    minMode: 'edit',
    brokenNote: 'Returned 30005 on V1R5C2B5.R.2.',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/CreateVariable', {
    minMode: 'edit',
    note: 'Provide valid numeric upper/lower bounds for numeric variables to avoid HMI compile errors.',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/GetMd5CodeByDeviceName', {
    minMode: 'readonly',
    note: 'iFA wraps returned MD5 strings in extra double quotes; strip them before passing to device creation.',
  }],
  ['Project.v1.IProjectService/Save', {
    minMode: 'edit',
    note: 'Guard against saving when GetDeviceItems is empty to avoid wiping View/ data.',
  }],
  ['OpenApiLogic.v1.ILogicDeviceService/UninstallUserLibrary', {
    minMode: 'full',
  }],
  ['OpenApiLogic.v1.ILogicDeviceService/InstallUserLibrary', {
    minMode: 'full',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/CancleCompile', {
    minMode: 'edit',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/CancelScanDevice', {
    minMode: 'edit',
  }],
  ['OpenApiView.v1.IViewDeviceProtoService/ConnectHMIToPLC', {
    minMode: 'edit',
  }],
  ['DeviceSystem.v1.IDeviceSystemService/ConnectHMIToPLC', {
    minMode: 'edit',
  }],
]);

const INTERACTIVE_PATTERN = /^(BeforeDownloadData|DownloadData|AfterDownloadData|HMICompileDownload|HMILinkPLCAndCompileDownload|DeviceOnline|DeviceOffline|ScanAllDevice|ScanDevice|ScanDeviceByIP|FlashDevice|Upload|ConnectDeviceByIp|OpenConfigurationView)$/;
const DESTRUCTIVE_PATTERN = /^(Delete|Remove|Uninstall|Close|Reset|Replace|Exchange|UnAssign|Move|Drop|Clear)/;
const EDIT_PATTERN = /^(Create|Update|Import|Upload|Add|Set|Rename|Copy|Paste|Insert|Assign|Bind|Connect|Compile|AICompile|Cancle|Cancel|Save)/;
const READONLY_PATTERN = /^(Get|Query|Has|List|Export|Find|Describe|Check|Read|DataExport$)/;

export function classifyRpc(fullName) {
  const parts = String(fullName || '').split('/');
  const method = parts.length > 1 ? parts[parts.length - 1] : parts[0];
  const special = SPECIAL_RULES.get(fullName) || null;

  let minMode = 'full';
  let category = 'other';

  if (special?.minMode) {
    minMode = special.minMode;
  } else if (READONLY_PATTERN.test(method)) {
    minMode = 'readonly';
    category = 'read';
  } else if (INTERACTIVE_PATTERN.test(method)) {
    minMode = 'full';
    category = 'interactive';
  } else if (DESTRUCTIVE_PATTERN.test(method)) {
    minMode = 'full';
    category = 'destructive';
  } else if (EDIT_PATTERN.test(method)) {
    minMode = 'edit';
    category = 'write';
  }

  const interactive = Boolean(special?.interactive || INTERACTIVE_PATTERN.test(method));
  if (interactive) category = 'interactive';
  else if (category === 'other' && minMode === 'readonly') category = 'read';
  else if (category === 'other' && minMode === 'edit') category = 'write';
  else if (category === 'other' && minMode === 'full') category = 'destructive';

  const modalRisk = Boolean(
    special?.modalRisk ||
    (interactive && method !== 'DeviceOffline')
  );
  const modalMessage = special?.modalMessage ||
    (interactive ? 'Interactive hardware/online/download RPC may block indefinitely on "设备扫描" or confirmation dialogs.' : '');

  return {
    fullName,
    service: parts.length > 1 ? parts[0] : '',
    method,
    minMode,
    category,
    interactive,
    modalRisk,
    modalMessage,
    crashRisk: Boolean(special?.crashRisk),
    brokenNote: special?.brokenNote || '',
    note: special?.note || '',
    requiredNested: special?.requiredNested || [],
  };
}

export function getPopupWatchStatePath() {
  const home = process.env.IFA_POPUP_WATCH_HOME || path.join(os.homedir(), 'ifa-openapi');
  return path.join(home, 'popup-watch.state.json');
}

export function checkPopupWatcherState({ statePath = getPopupWatchStatePath(), pidAliveFn } = {}) {
  if (!fs.existsSync(statePath)) {
    return { active: false, statePath, reason: 'state-file-missing' };
  }
  let state;
  try {
    state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
  } catch (err) {
    return { active: false, statePath, reason: `state-parse-error: ${err.message}` };
  }
  const pid = Number(state?.pid);
  if (!Number.isInteger(pid) || pid <= 0) {
    return { active: false, statePath, reason: 'invalid-pid' };
  }
  let alive = false;
  if (typeof pidAliveFn === 'function') {
    alive = Boolean(pidAliveFn(pid));
  } else {
    try {
      process.kill(pid, 0);
      alive = true;
    } catch (err) {
      // EPERM means the process exists at higher elevation (exact case for elevated popup-watch).
      alive = err && err.code === 'EPERM';
    }
  }
  return {
    active: alive,
    pid,
    started: state?.started || '',
    elevation: state?.elevation ?? '',
    statePath,
    reason: alive ? 'running' : 'pid-not-alive',
  };
}

export function validateAlarmLevelsPayload(list) {
  if (!Array.isArray(list) || list.length === 0) {
    throw new Error('alarmLevels must be a non-empty array.');
  }
  for (let i = 0; i < list.length; i++) {
    const item = list[i];
    if (!item || typeof item !== 'object') {
      throw new Error(`alarmLevels[${i}] must be an object.`);
    }
    for (const field of ['activeColor', 'recoverColor', 'confirmColor']) {
      if (!item[field] || typeof item[field] !== 'object') {
        throw new Error(
          `Refusing CreateAlarmLevels: alarmLevels[${i}].${field} is required (missing nested color objects can terminate iFA).`
        );
      }
    }
  }
}

export function preflightRpc(fullName, body = {}, opts = {}) {
  const {
    currentMode = 'readonly',
    confirm = false,
    allowModalRisk = false,
    allowCrashRisk = false,
    watcherState = null,
    registry = null,
  } = opts;

  const policy = classifyRpc(fullName);
  const warnings = [];

  if (MODE_RANK[policy.minMode] > MODE_RANK[normalizeMode(currentMode)]) {
    throw new Error(
      `RPC '${fullName}' requires IFA_MODE=${policy.minMode} (current: ${normalizeMode(currentMode)}).`
    );
  }

  if (policy.minMode === 'full' && confirm !== true) {
    throw new Error(`RPC '${fullName}' is classified as full/restricted and requires confirm=true.`);
  }

  if (policy.crashRisk && allowCrashRisk !== true) {
    throw new Error(
      `Refusing '${fullName}': ${policy.brokenNote || 'known crash/data-loss risk.'} Pass allowCrashRisk=true only if you explicitly accept this risk.`
    );
  }

  // Conditional modal guard for CloseProject(isSave="false")
  const isUnsavedClose =
    policy.method === 'CloseProject' &&
    String(body?.isSave ?? 'true').toLowerCase() === 'false';

  const watcher = watcherState || checkPopupWatcherState();

  if (isUnsavedClose && !watcher.active && allowModalRisk !== true) {
    throw new Error(
      'Refusing CloseProject(isSave="false") without an active popup watcher: triggers elevated modal "注意: 项目已修改 / 是否保存对当前项目所做的更改?". Pass save=true, start popup-watch, or set allowModalRisk=true.'
    );
  }

  if (policy.method === 'AddSubDevice' && !watcher.active && allowModalRisk !== true) {
    throw new Error(
      `Refusing '${fullName}' without an active popup watcher: ${policy.modalMessage} Start popup-watch or set allowModalRisk=true.`
    );
  }

  if (policy.interactive && !watcher.active && allowModalRisk !== true) {
    throw new Error(
      `Refusing interactive RPC '${fullName}' without an active popup watcher: ${policy.modalMessage} Start popup-watch or set allowModalRisk=true.`
    );
  }

  if (policy.method === 'CreateAlarmLevels') {
    const items = body?.listAlarmLevel || body?.alarmLevels || body?.data;
    if (items !== undefined) validateAlarmLevelsPayload(items);
  }

  // Guard against empty deviceId crashes measured on V1.5.3.5 (e.g. GetOpenXmlExportNodeItems)
  if (registry && body && typeof body === 'object' && !Array.isArray(body)) {
    const methodDesc = registry.methods?.get(fullName);
    if (methodDesc) {
      const msg = registry.messages?.get(methodDesc.inputType);
      if (msg) {
        const unknown = Object.keys(body).filter((k) => !msg.byName.has(k));
        if (unknown.length > 0) {
          throw new Error(
            `Unknown request field(s) for ${fullName}: ${unknown.join(', ')}. Valid fields: ${msg.fields.map((f) => f.name).join(', ')}`
          );
        }
        if (policy.service === 'OpenApiLogic.v1.ILogicDeviceService' && msg.byName.has('deviceId')) {
          const did = body.deviceId;
          if (!did || typeof did !== 'string' || !did.trim()) {
            throw new Error(
              `Refusing '${fullName}': non-empty deviceId is required (empty deviceId can hang or restart iFA).`
            );
          }
        }
      }
    }
  }

  if (policy.modalRisk && !watcher.active) {
    warnings.push(`popup-watch inactive (${watcher.reason}): ${policy.modalMessage || 'may raise elevated modal dialogs'}`);
  }
  if (policy.brokenNote) {
    warnings.push(`known issue: ${policy.brokenNote}`);
  }
  if (policy.note) {
    warnings.push(policy.note);
  }

  return { allowed: true, policy, watcher, warnings };
}
