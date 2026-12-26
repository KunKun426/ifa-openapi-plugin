// Local PLCSim / FA.VariableSimulator capability probe (read-only) and
// declarative simulation test-plan validator & assertion evaluator.

import fs from 'node:fs';
import path from 'node:path';
import { findLocalIfaBin } from './eximport.mjs';

function parseIniKeys(filePath, wantedKeys) {
  if (!fs.existsSync(filePath)) return null;
  const text = fs.readFileSync(filePath, 'utf8');
  const out = {};
  for (const line of text.split(/\r?\n/)) {
    const t = line.trim();
    if (!t || t.startsWith('#') || t.startsWith(';') || t.startsWith('[')) continue;
    const eq = t.indexOf('=');
    if (eq <= 0) continue;
    const k = t.slice(0, eq).trim();
    const v = t.slice(eq + 1).trim();
    if (wantedKeys.includes(k)) out[k] = v;
  }
  return out;
}

export function probeLocalSimulators(binDir) {
  const resolved = findLocalIfaBin(binDir);
  if (!resolved) return { found: false, reason: 'Could not locate local iFA Evolution Bin directory.' };
  const plcSimDir = path.join(resolved, 'PLCSim');
  const hasPlcSimDir = fs.existsSync(plcSimDir);
  const serverIni = hasPlcSimDir
    ? parseIniKeys(path.join(plcSimDir, 'ServerConfig.ini'), [
        'ProductName',
        'SoftwareVersion',
        'ProductUri',
        'MaxSessionCount',
        'MinPublishingInterval',
      ])
    : null;
  const startCfg = hasPlcSimDir
    ? parseIniKeys(path.join(plcSimDir, 'PLCSIMStart.cfg'), ['PLCTYPE', 'PLCSIMETHERNETMODE'])
    : null;

  return {
    found: true,
    binDir: resolved,
    plcSimDir: hasPlcSimDir ? plcSimDir : null,
    plcSimExe: hasPlcSimDir && fs.existsSync(path.join(plcSimDir, 'PLCSimulate.exe')),
    plcSafeSimExe: hasPlcSimDir && fs.existsSync(path.join(plcSimDir, 'PLCSafeSimulate.exe')),
    plcSimControlExe: hasPlcSimDir && fs.existsSync(path.join(plcSimDir, 'PLCSimControl.exe')),
    webDiagnosticsPresent: hasPlcSimDir && fs.existsSync(path.join(plcSimDir, 'index.html')),
    diagCodeJsonPresent: hasPlcSimDir && fs.existsSync(path.join(plcSimDir, 'DiagCode.json')),
    variableSimulatorExe: fs.existsSync(path.join(resolved, 'FA.VariableSimulator.exe')),
    opcUa: serverIni ? {
      productName: serverIni.ProductName || '',
      softwareVersion: serverIni.SoftwareVersion || '',
      productUri: serverIni.ProductUri || '',
      maxSessionCount: serverIni.MaxSessionCount ? Number(serverIni.MaxSessionCount) : null,
      minPublishingIntervalMs: serverIni.MinPublishingInterval ? Number(serverIni.MinPublishingInterval) : null,
    } : null,
    startConfig: startCfg,
    note: 'Read-only installation probe. Live headless PLCSim startup and OPC UA / Modbus execution driver are pending live verification.',
  };
}

const VALID_OPS = new Set(['eq', 'ne', 'gt', 'gte', 'lt', 'lte', 'approx']);
const VALID_PROTOCOLS = new Set(['opcua', 'modbus']);

export function validateSimTestPlan(plan) {
  const errors = [];
  if (!plan || typeof plan !== 'object') {
    return { valid: false, errors: ['plan must be an object'] };
  }
  const proto = String(plan.protocol || 'opcua').toLowerCase();
  if (!VALID_PROTOCOLS.has(proto)) {
    errors.push(`Unsupported protocol '${plan.protocol}' (expected opcua or modbus)`);
  }
  if (!plan.endpoint || typeof plan.endpoint !== 'string') {
    errors.push('plan.endpoint is required');
  }
  if (!Array.isArray(plan.cases) || plan.cases.length === 0) {
    errors.push('plan.cases must be a non-empty array');
    return { valid: false, errors };
  }
  for (let i = 0; i < plan.cases.length; i++) {
    const c = plan.cases[i];
    if (!c || typeof c !== 'object') {
      errors.push(`cases[${i}] must be an object`);
      continue;
    }
    if (!c.name) errors.push(`cases[${i}].name is required`);
    if (c.waitMs !== undefined && (!Number.isFinite(Number(c.waitMs)) || Number(c.waitMs) < 0)) {
      errors.push(`cases[${i}].waitMs must be a non-negative number`);
    }
    if (!Array.isArray(c.assertions) || c.assertions.length === 0) {
      errors.push(`cases[${i}].assertions must be a non-empty array`);
      continue;
    }
    for (let j = 0; j < c.assertions.length; j++) {
      const a = c.assertions[j];
      if (!a?.tag) errors.push(`cases[${i}].assertions[${j}].tag is required`);
      const op = String(a?.op || 'eq').toLowerCase();
      if (!VALID_OPS.has(op)) {
        errors.push(`cases[${i}].assertions[${j}].op '${a?.op}' invalid (use ${[...VALID_OPS].join(', ')})`);
      }
      if (op === 'approx' && !(Number(a?.tolerance) >= 0)) {
        errors.push(`cases[${i}].assertions[${j}].tolerance must be >= 0 for op=approx`);
      }
      if (a?.expected === undefined) {
        errors.push(`cases[${i}].assertions[${j}].expected is required`);
      }
    }
  }
  return { valid: errors.length === 0, protocol: proto, caseCount: plan.cases.length, errors };
}

export function evaluateSimAssertions(caseDef, actualValues = {}) {
  const details = [];
  let failedCount = 0;

  for (const a of caseDef.assertions || []) {
    const op = String(a.op || 'eq').toLowerCase();
    const hasTag = Object.prototype.hasOwnProperty.call(actualValues, a.tag);
    const actual = actualValues[a.tag];
    const expected = a.expected;
    let passed = false;

    if (hasTag) {
      if (op === 'eq') passed = actual === expected;
      else if (op === 'ne') passed = actual !== expected;
      else if (op === 'gt') passed = Number(actual) > Number(expected);
      else if (op === 'gte') passed = Number(actual) >= Number(expected);
      else if (op === 'lt') passed = Number(actual) < Number(expected);
      else if (op === 'lte') passed = Number(actual) <= Number(expected);
      else if (op === 'approx') passed = Math.abs(Number(actual) - Number(expected)) <= Number(a.tolerance ?? 0);
    }

    if (!passed) failedCount++;
    details.push({
      tag: a.tag,
      op,
      expected,
      actual: hasTag ? actual : undefined,
      missing: !hasTag,
      passed,
    });
  }

  return {
    caseName: caseDef.name || '(unnamed)',
    passed: failedCount === 0,
    total: details.length,
    failedCount,
    details,
  };
}
