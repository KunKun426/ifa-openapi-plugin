// Runtime-only inspector for iFA Evolution's local Config\ExImport JSON schemas.
// Does NOT bundle any vendor schema files; reads them directly from the user's local install.

import fs from 'node:fs';
import path from 'node:path';

export function findLocalIfaBin(explicitDir) {
  const candidates = [];
  if (explicitDir) candidates.push(explicitDir);
  if (process.env.IFA_BIN_DIR) candidates.push(process.env.IFA_BIN_DIR);
  if (process.env.IFA_OPENAPI_API_DIR) candidates.push(path.dirname(process.env.IFA_OPENAPI_API_DIR));
  candidates.push(
    'D:\\iFA Evolution\\Bin',
    'C:\\Program Files\\iFA Evolution\\Bin',
    'C:\\Program Files (x86)\\iFA Evolution\\Bin',
  );
  for (const dir of candidates) {
    if (dir && fs.existsSync(path.join(dir, 'Config', 'ExImport'))) return dir;
  }
  return null;
}

function listJsonRecursive(dir, baseDir) {
  const out = [];
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...listJsonRecursive(full, baseDir));
    else if (entry.name.toLowerCase().endsWith('.json')) {
      out.push(path.relative(baseDir, full).replace(/\\/g, '/'));
    }
  }
  return out.sort();
}

export function listLocalExImportSchemas(binDir) {
  const resolved = findLocalIfaBin(binDir);
  if (!resolved) return { found: false, reason: 'Could not locate local iFA Evolution Bin directory.' };
  const exDir = path.join(resolved, 'Config', 'ExImport');
  const all = listJsonRecursive(exDir, exDir);
  const topLevel = all.filter((f) => !f.includes('/'));
  const graphImport = all.filter((f) => f.startsWith('GraphImport/'));
  const i2f = all.filter((f) => f.startsWith('I2F/'));
  const locales = all.filter((f) => f.startsWith('zh-CN/') || f.startsWith('en-US/'));
  return {
    found: true,
    exImportDir: exDir,
    totalCount: all.length,
    topLevelCount: topLevel.length,
    graphImportCount: graphImport.length,
    i2fCount: i2f.length,
    localeCount: locales.length,
    topLevel,
    graphImport,
    plcOpenXsdPresent: fs.existsSync(path.join(resolved, 'Api', 'Schema', 'XML', 'tc6_xml_v201.xsd')),
  };
}

function extractColumns(colArray) {
  if (!Array.isArray(colArray)) return [];
  return colArray
    .map((c, idx) => {
      if (c && typeof c === 'object') {
        return {
          name: c.Header ?? c.Name ?? c.Title ?? c.Key ?? c.DBName ?? '',
          dbName: c.Key ?? c.DBName ?? c.Path ?? c.Name ?? '',
          path: c.Path ?? '',
          dataType: c.DataType ?? c.Type ?? '',
          required: Boolean(c.Required ?? c.IsRequired ?? false),
          defaultValue: c.DefaultValue ?? c.Default ?? '',
          columnIndex: c.ColumnIndex ?? idx,
          ...(c.IsConvert && c.Convert ? { convert: c.Convert } : {}),
        };
      }
      return { name: String(c), dbName: String(c), path: '', dataType: '', required: false, defaultValue: '', columnIndex: idx };
    })
    .sort((a, b) => Number(a.columnIndex) - Number(b.columnIndex));
}

export function inspectExImportSchema(nameOrRelPath, binDir) {
  const resolved = findLocalIfaBin(binDir);
  if (!resolved) throw new Error('Could not locate local iFA Evolution Bin directory (set IFA_BIN_DIR).');
  const exDir = path.join(resolved, 'Config', 'ExImport');
  let target = nameOrRelPath;
  if (!target.toLowerCase().endsWith('.json')) target = `${target}.json`;
  const abs = path.resolve(exDir, target);
  if (!abs.startsWith(path.resolve(exDir))) {
    throw new Error('Schema path must stay inside Config\\ExImport.');
  }
  if (!fs.existsSync(abs)) {
    throw new Error(`ExImport schema not found: ${target}`);
  }
  const raw = JSON.parse(fs.readFileSync(abs, 'utf8'));
  const tables = [];
  if (raw.Content && typeof raw.Content === 'object' && !Array.isArray(raw.Content)) {
    for (const [tableName, defs] of Object.entries(raw.Content)) {
      for (const d of Array.isArray(defs) ? defs : [defs]) {
        tables.push({
          table: tableName,
          title: d?.Title ?? '',
          sheetIndex: d?.SheetIndex ?? null,
          dbName: d?.DBName ?? '',
          columns: extractColumns(d?.Column),
        });
      }
    }
  }
  return {
    file: path.relative(exDir, abs).replace(/\\/g, '/'),
    type: raw.Type || '',
    format: raw.Format || null,
    tables,
  };
}

function csvCell(val) {
  const s = String(val ?? '');
  if (/[",\r\n]/.test(s)) return `"${s.replace(/"/g, '""')}"`;
  return s;
}

export function buildCsvFromRows(columns, rows, { strict = true } = {}) {
  if (!Array.isArray(columns) || columns.length === 0) {
    throw new Error('columns must be a non-empty array.');
  }
  if (!Array.isArray(rows)) throw new Error('rows must be an array.');

  const colKeys = columns.map((c) => (typeof c === 'string' ? c : c.dbName || c.name));
  const headers = columns.map((c) => (typeof c === 'string' ? c : c.name || c.dbName));
  const keySet = new Set([...colKeys, ...headers]);
  const missingRequired = [];
  const unknownKeys = new Set();

  for (let i = 0; i < rows.length; i++) {
    const r = rows[i] || {};
    for (const k of Object.keys(r)) {
      if (!keySet.has(k)) unknownKeys.add(k);
    }
    for (const c of columns) {
      if (typeof c === 'object' && c.required) {
        const val = r[c.dbName] ?? r[c.name];
        if (val === undefined || val === null || val === '') {
          missingRequired.push(`row ${i}: ${c.name || c.dbName}`);
        }
      }
    }
  }

  if (strict && (missingRequired.length > 0 || unknownKeys.size > 0)) {
    const parts = [];
    if (missingRequired.length) parts.push(`missing required [${missingRequired.join(', ')}]`);
    if (unknownKeys.size) parts.push(`unknown keys [${[...unknownKeys].join(', ')}]`);
    throw new Error(`Row validation failed: ${parts.join('; ')}`);
  }

  const lines = [headers.map(csvCell).join(',')];
  for (const r of rows) {
    lines.push(
      columns
        .map((c) => {
          const key = typeof c === 'string' ? c : c.dbName || c.name;
          const alt = typeof c === 'string' ? c : c.name || c.dbName;
          const val = r?.[key] ?? r?.[alt] ?? (typeof c === 'object' ? c.defaultValue : '');
          return csvCell(val);
        })
        .join(',')
    );
  }
  return {
    csv: '\uFEFF' + lines.join('\r\n') + '\r\n',
    rowCount: rows.length,
    columnCount: columns.length,
    unknownKeys: [...unknownKeys],
    missingRequired,
  };
}
