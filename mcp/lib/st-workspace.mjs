// Native ST workspace round-trip engine for Inovance iFA Evolution.
// Exports a PLC's ST objects to local .st files with SHA-256 baseline tracking,
// detects drift before writing back, compiles to verify 0 errors, and rolls back on failure.

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const MANIFEST_REL = path.join('.ifa-st', 'manifest.json');
const BASELINE_DIR = path.join('.ifa-st', 'baseline');

const SUPPORTED_NODE_TYPES = new Set([
  'Logic_PRG',
  'Logic_FB',
  'Logic_FUN',
  'Logic_FC',
  'Logic_GV',
  'Logic_DUT',
  'Logic_Struct',
  'Logic_Enum',
  'Logic_Union',
  'Logic_Alias',
]);

function sha256(text) {
  return crypto.createHash('sha256').update(String(text), 'utf8').digest('hex');
}

function safeName(name) {
  return String(name || 'unnamed').replace(/[<>:"/\\|?*\x00-\x1f]/g, '_');
}

function flattenNodes(nodes, out = [], parentPath = []) {
  for (const n of nodes || []) {
    const type = String(n.type || '');
    const name = String(n.name || '');
    const id = n.identity || n.nodeId || '';
    if (name && id && name !== 'SYS_VAR' && SUPPORTED_NODE_TYPES.has(type)) {
      out.push({ id, name, type, relFolder: parentPath.join('/') });
    }
    if (Array.isArray(n.children) && n.children.length > 0) {
      const nextParent = (name && type !== 'Logic_PRG' && type !== 'Logic_FB')
        ? [...parentPath, safeName(name)]
        : parentPath;
      flattenNodes(n.children, out, nextParent);
    }
  }
  return out;
}

export async function exportStWorkspace(client, { plcId, plcName, outDir }) {
  if (!outDir) throw new Error('outDir is required');
  fs.mkdirSync(path.join(outDir, BASELINE_DIR), { recursive: true });

  const treeResp = await client.call('OpenApiLogic.v1.ILogicDeviceService/GetProgramNodes', { deviceId: plcId });
  if (treeResp.code !== 0) {
    throw new Error(`GetProgramNodes failed: code=${treeResp.code} ${treeResp.message || ''}`);
  }

  const candidates = flattenNodes(treeResp.data || []);
  const entries = [];
  const skipped = [];

  for (const item of candidates) {
    const exp = await client.call('OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFile', {
      deviceId: plcId,
      nodeId: item.id,
    });
    if (exp.code !== 0 || !exp.data) {
      skipped.push({ name: item.name, type: item.type, code: exp.code, message: exp.message || '' });
      continue;
    }
    const relPath = item.relFolder
      ? path.join(item.relFolder, `${safeName(item.name)}.st`)
      : `${safeName(item.name)}.st`;
    const absPath = path.join(outDir, relPath);
    fs.mkdirSync(path.dirname(absPath), { recursive: true });
    fs.writeFileSync(absPath, exp.data, 'utf8');

    const baseFile = path.join(outDir, BASELINE_DIR, `${item.id}.st`);
    fs.writeFileSync(baseFile, exp.data, 'utf8');

    entries.push({
      id: item.id,
      name: item.name,
      type: item.type,
      file: relPath.replace(/\\/g, '/'),
      baselineHash: sha256(exp.data),
    });
  }

  const manifest = {
    version: 1,
    plcId,
    plcName: plcName || plcId,
    exportedAt: new Date().toISOString(),
    entries,
    skipped,
  };
  fs.writeFileSync(path.join(outDir, MANIFEST_REL), JSON.stringify(manifest, null, 2), 'utf8');
  return { outDir, exported: entries.length, skipped: skipped.length, manifestPath: path.join(outDir, MANIFEST_REL) };
}

export async function applyStWorkspace(client, { outDir, compile = true, force = false }) {
  const manifestPath = path.join(outDir, MANIFEST_REL);
  if (!fs.existsSync(manifestPath)) {
    throw new Error(`No ST workspace manifest found at ${manifestPath}`);
  }
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  const plcId = manifest.plcId;

  // Detect locally modified files
  const changed = [];
  for (const entry of manifest.entries) {
    const absPath = path.join(outDir, entry.file);
    if (!fs.existsSync(absPath)) continue;
    const localText = fs.readFileSync(absPath, 'utf8');
    const localHash = sha256(localText);
    if (localHash !== entry.baselineHash) {
      changed.push({ entry, localText, localHash });
    }
  }

  if (changed.length === 0) {
    return { ok: true, changed: 0, applied: [], rolledBack: false, compileErrors: [] };
  }

  // Drift check against live PLC before mutating anything
  const drifted = [];
  for (const ch of changed) {
    const live = await client.call('OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFile', {
      deviceId: plcId,
      nodeId: ch.entry.id,
    });
    if (live.code !== 0) {
      throw new Error(`Cannot read live ST for '${ch.entry.name}': code=${live.code} ${live.message || ''}`);
    }
    const liveHash = sha256(live.data || '');
    if (liveHash !== ch.entry.baselineHash && !force) {
      drifted.push(ch.entry.name);
    }
    ch.previousLiveText = live.data || '';
  }
  if (drifted.length > 0) {
    throw new Error(`Remote drift detected on: ${drifted.join(', ')}. Re-export first or pass force=true.`);
  }

  const applied = [];
  const rollback = async () => {
    const errors = [];
    for (const ch of applied.slice().reverse()) {
      try {
        const rb = await client.call('OpenApiLogic.v1.ILogicDeviceService/ImportSTSourceFile', {
          deviceId: plcId,
          nodeId: ch.entry.id,
          stString: ch.previousLiveText,
        });
        if (rb.code !== 0) errors.push(`${ch.entry.name}: code=${rb.code} ${rb.message || ''}`);
      } catch (e) {
        errors.push(`${ch.entry.name}: ${e.message}`);
      }
    }
    return errors;
  };

  // Apply each modified file
  for (const ch of changed) {
    const imp = await client.call('OpenApiLogic.v1.ILogicDeviceService/ImportSTSourceFile', {
      deviceId: plcId,
      nodeId: ch.entry.id,
      stString: ch.localText,
    });
    if (imp.code !== 0) {
      const rbErrors = await rollback();
      return {
        ok: false,
        stage: 'import',
        failedObject: ch.entry.name,
        error: `code=${imp.code} ${imp.message || ''}`,
        applied: applied.map((a) => a.entry.name),
        rolledBack: true,
        rollbackErrors: rbErrors,
        compileErrors: [],
      };
    }
    applied.push(ch);
  }

  // Optional compile gate with automatic rollback on errors
  let compileErrors = [];
  if (compile) {
    const comp = await client.call('DeviceSystem.v1.IDeviceSystemService/Compile', { deviceId: plcId }, { timeoutMs: 120000 });
    const info = await client.call('DeviceSystem.v1.IDeviceSystemService/GetCompileInfo', { compileType: 0 });
    const rows = Array.isArray(info?.data) ? info.data : [];
    compileErrors = rows.filter((r) => String(r.type || '').toUpperCase().includes('ERR'));
    if (comp.code !== 0 || compileErrors.length > 0) {
      const rbErrors = await rollback();
      return {
        ok: false,
        stage: 'compile',
        compileCode: comp.code,
        applied: applied.map((a) => a.entry.name),
        rolledBack: true,
        rollbackErrors: rbErrors,
        compileErrors,
      };
    }
  }

  // Advance manifest baseline hashes after verified success
  for (const ch of applied) {
    ch.entry.baselineHash = ch.localHash;
    fs.writeFileSync(path.join(outDir, BASELINE_DIR, `${ch.entry.id}.st`), ch.localText, 'utf8');
  }
  manifest.lastAppliedAt = new Date().toISOString();
  fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2), 'utf8');

  return {
    ok: true,
    changed: changed.length,
    applied: applied.map((a) => a.entry.name),
    rolledBack: false,
    compileErrors: [],
  };
}
