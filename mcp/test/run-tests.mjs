// Comprehensive offline tests for the zero-dependency Node.js gRPC + MCP server.
// Runs with NO iFA Evolution installation, NO network, and NO external npm packages.

import assert from 'node:assert/strict';
import http2 from 'node:http2';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  FIELD_TYPE,
  WireWriter,
  SchemaRegistry,
  decodeReflectionResponse,
} from '../lib/proto-codec.mjs';
import { IfaGrpcClient, frameGrpcMessage, unframeGrpcMessages } from '../lib/grpc-client.mjs';
import { exportStWorkspace, applyStWorkspace } from '../lib/st-workspace.mjs';
import {
  classifyRpc,
  checkPopupWatcherState,
  validateAlarmLevelsPayload,
  preflightRpc,
} from '../lib/risk-policy.mjs';
import { searchRpcs, summarizeRegistryCapabilities, runCompatProbe } from '../lib/rpc-catalog.mjs';
import { planHmiLayout } from '../lib/hmi-layout.mjs';
import { buildPlcOpenXml, inspectPlcOpenXml, diffPlcOpenXml } from '../lib/plcopenxml.mjs';
import { listLocalExImportSchemas, inspectExImportSchema, buildCsvFromRows } from '../lib/eximport.mjs';
import { probeLocalSimulators, validateSimTestPlan, evaluateSimAssertions } from '../lib/sim-plan.mjs';
import { ModbusTcpClient, parseModbusAddress, runModbusSimPlan } from '../lib/modbus-tcp.mjs';
import { buildXlsxBuffer } from '../lib/xlsx-writer.mjs';
import { buildAcceptanceSummary, writeAcceptanceBundle } from '../lib/report.mjs';
import net from 'node:net';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
let passed = 0;

async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  PASS  ${name}`);
}

// Helper to synthesize a minimal FileDescriptorProto wire payload for unit/mock tests
function encodeStringField(w, num, str) { w.writeTag(num, 2); w.writeString(str); }
function encodeVarintField(w, num, val) { w.writeTag(num, 0); w.writeVarintBigInt(val); }
function encodeMsgField(w, num, fn) {
  const sub = new WireWriter();
  fn(sub);
  w.writeTag(num, 2);
  w.writeBytes(sub.toBuffer());
}

function buildField(name, number, type, { label = 1, typeName = '' } = {}) {
  const w = new WireWriter();
  encodeStringField(w, 1, name);
  encodeVarintField(w, 3, number);
  encodeVarintField(w, 4, label);
  encodeVarintField(w, 5, type);
  if (typeName) encodeStringField(w, 6, typeName);
  return w.toBuffer();
}

function buildMessage(name, fields, { mapEntry = false, nested = [], enums = [] } = {}) {
  const w = new WireWriter();
  encodeStringField(w, 1, name);
  for (const f of fields) { w.writeTag(2, 2); w.writeBytes(f); }
  for (const n of nested) { w.writeTag(3, 2); w.writeBytes(n); }
  for (const e of enums) { w.writeTag(4, 2); w.writeBytes(e); }
  if (mapEntry) {
    encodeMsgField(w, 7, (opt) => encodeVarintField(opt, 7, 1));
  }
  return w.toBuffer();
}

function buildEnum(name, values) {
  const w = new WireWriter();
  encodeStringField(w, 1, name);
  for (const [vn, num] of values) {
    encodeMsgField(w, 2, (ev) => {
      encodeStringField(ev, 1, vn);
      encodeVarintField(ev, 2, num);
    });
  }
  return w.toBuffer();
}

function buildService(name, methods) {
  const w = new WireWriter();
  encodeStringField(w, 1, name);
  for (const [mn, inp, out] of methods) {
    encodeMsgField(w, 2, (mw) => {
      encodeStringField(mw, 1, mn);
      encodeStringField(mw, 2, inp);
      encodeStringField(mw, 3, out);
    });
  }
  return w.toBuffer();
}

function buildMockFileDescriptor() {
  const w = new WireWriter();
  encodeStringField(w, 1, 'mock.proto');
  encodeStringField(w, 2, 'mock.v1');
  encodeStringField(w, 12, 'proto3');

  const colorEnum = buildEnum('Color', [['UNKNOWN', 0], ['RED', 1], ['GREEN', 2]]);
  const kvEntry = buildMessage('TagsEntry', [
    buildField('key', 1, FIELD_TYPE.STRING),
    buildField('value', 2, FIELD_TYPE.STRING),
  ], { mapEntry: true });

  const sampleMsg = buildMessage('Sample', [
    buildField('id', 1, FIELD_TYPE.INT32),
    buildField('big', 2, FIELD_TYPE.SINT64),
    buildField('ok', 3, FIELD_TYPE.BOOL),
    buildField('name', 4, FIELD_TYPE.STRING),
    buildField('ratio', 5, FIELD_TYPE.DOUBLE),
    buildField('color', 6, FIELD_TYPE.ENUM, { typeName: '.mock.v1.Color' }),
    buildField('nums', 7, FIELD_TYPE.INT32, { label: 3 }),
    buildField('tags', 8, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.mock.v1.Sample.TagsEntry' }),
  ], { nested: [kvEntry] });

  const emptyMsg = buildMessage('Empty', []);
  const strResp = buildMessage('StrResp', [
    buildField('code', 1, FIELD_TYPE.INT32),
    buildField('message', 2, FIELD_TYPE.STRING),
    buildField('data', 3, FIELD_TYPE.STRING),
  ]);
  const md5Req = buildMessage('Md5Req', [
    buildField('deviceModel', 1, FIELD_TYPE.STRING),
    buildField('deviceType', 2, FIELD_TYPE.INT32),
  ]);
  const plcsResp = buildMessage('PlcsResp', [
    buildField('code', 1, FIELD_TYPE.INT32),
    buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.mock.v1.PlcInfo' }),
  ]);
  const plcInfo = buildMessage('PlcInfo', [
    buildField('sDeviceId', 1, FIELD_TYPE.STRING),
    buildField('sName', 2, FIELD_TYPE.STRING),
  ]);
  const nodesResp = buildMessage('NodesResp', [
    buildField('code', 1, FIELD_TYPE.INT32),
    buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.mock.v1.NodeItem' }),
  ]);
  const nodeItem = buildMessage('NodeItem', [
    buildField('identity', 1, FIELD_TYPE.STRING),
    buildField('name', 2, FIELD_TYPE.STRING),
    buildField('type', 3, FIELD_TYPE.STRING),
  ]);
  const stReq = buildMessage('StReq', [
    buildField('deviceId', 1, FIELD_TYPE.STRING),
    buildField('nodeId', 2, FIELD_TYPE.STRING),
    buildField('stString', 3, FIELD_TYPE.STRING),
  ]);
  const boolResp = buildMessage('BoolResp', [
    buildField('code', 1, FIELD_TYPE.INT32),
    buildField('message', 2, FIELD_TYPE.STRING),
    buildField('data', 3, FIELD_TYPE.BOOL),
  ]);
  const devItemsResp = buildMessage('DevItemsResp', [
    buildField('code', 1, FIELD_TYPE.INT32),
    buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.mock.v1.PlcInfo' }),
  ]);
  const compReq = buildMessage('CompReq', [
    buildField('deviceId', 1, FIELD_TYPE.STRING),
  ]);
  const compInfoReq = buildMessage('CompInfoReq', [
    buildField('compileType', 1, FIELD_TYPE.INT32),
  ]);
  const compInfoResp = buildMessage('CompInfoResp', [
    buildField('code', 1, FIELD_TYPE.INT32),
    buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.mock.v1.CompRow' }),
  ]);
  const compRow = buildMessage('CompRow', [
    buildField('type', 1, FIELD_TYPE.STRING),
    buildField('info', 2, FIELD_TYPE.STRING),
  ]);
  const screenElReq = buildMessage('ScreenElReq', [
    buildField('deviceName', 1, FIELD_TYPE.STRING),
    buildField('screenName', 2, FIELD_TYPE.STRING),
    buildField('elementIds', 3, FIELD_TYPE.INT32, { label: 3 }),
  ]);

  for (const m of [sampleMsg, emptyMsg, strResp, md5Req, plcsResp, plcInfo, nodesResp, nodeItem, stReq, boolResp, devItemsResp, compReq, compInfoReq, compInfoResp, compRow, screenElReq]) {
    w.writeTag(4, 2); w.writeBytes(m);
  }
  w.writeTag(5, 2); w.writeBytes(colorEnum);

  const projSvc = buildService('IProjectService', [
    ['HasActiveProject', '.mock.v1.Empty', '.mock.v1.BoolResp'],
    ['GetPlcs', '.mock.v1.Empty', '.mock.v1.PlcsResp'],
    ['GetHmis', '.mock.v1.Empty', '.mock.v1.PlcsResp'],
  ]);
  const devSvc = buildService('IDeviceSystemService', [
    ['GetMd5CodeByDeviceName', '.mock.v1.Md5Req', '.mock.v1.StrResp'],
    ['GetDeviceItems', '.mock.v1.Empty', '.mock.v1.DevItemsResp'],
    ['Compile', '.mock.v1.CompReq', '.mock.v1.BoolResp'],
    ['GetCompileInfo', '.mock.v1.CompInfoReq', '.mock.v1.CompInfoResp'],
  ]);
  const logicSvc = buildService('ILogicDeviceService', [
    ['GetProgramNodes', '.mock.v1.CompReq', '.mock.v1.NodesResp'],
    ['ExportSTSourceFile', '.mock.v1.StReq', '.mock.v1.StrResp'],
    ['ImportSTSourceFile', '.mock.v1.StReq', '.mock.v1.BoolResp'],
  ]);
  const viewSvc = buildService('IViewDeviceProtoService', [
    ['GetScreenElements', '.mock.v1.ScreenElReq', '.mock.v1.StrResp'],
  ]);
  for (const s of [projSvc, devSvc, logicSvc, viewSvc]) { w.writeTag(6, 2); w.writeBytes(s); }
  return w.toBuffer();
}

function buildMockReflectionServer() {
  const fdBytes = buildMockFileDescriptor();
  const reg = new SchemaRegistry();
  reg.addFileDescriptorBytes(fdBytes);
  reg.finalize();

  // Mutable state for ST round-trip and compile tests
  const state = {
    st: { 'node-main': 'PROGRAM Main\nVAR\nEND_VAR\nBody\nEndBody\nEND_PROGRAM' },
    compileShouldFail: false,
    deviceCount: 1,
    importCount: 0,
  };

  // Remap service full names to match real iFA paths used by MCP server
  const serviceList = [
    'Project.v1.IProjectService',
    'DeviceSystem.v1.IDeviceSystemService',
    'OpenApiLogic.v1.ILogicDeviceService',
    'OpenApiView.v1.IViewDeviceProtoService',
    'grpc.reflection.v1alpha.ServerReflection',
  ];

  // Build FileDescriptors with exact real package names for reflection
  function buildRealPkgFd(pkg, svcName, methods, extraMessages = []) {
    const w = new WireWriter();
    encodeStringField(w, 1, `${pkg}.${svcName}.proto`);
    encodeStringField(w, 2, pkg);
    encodeStringField(w, 12, 'proto3');
    for (const m of extraMessages) { w.writeTag(4, 2); w.writeBytes(m); }
    const sv = buildService(svcName, methods);
    w.writeTag(6, 2); w.writeBytes(sv);
    return w.toBuffer();
  }

  const fdsBySvc = {
    'Project.v1.IProjectService': buildRealPkgFd('Project.v1', 'IProjectService', [
      ['HasActiveProject', '.Project.v1.Empty', '.Project.v1.BoolResp'],
      ['GetPlcs', '.Project.v1.Empty', '.Project.v1.PlcsResp'],
      ['GetHmis', '.Project.v1.Empty', '.Project.v1.PlcsResp'],
    ], [
      buildMessage('Empty', []),
      buildMessage('BoolResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('message', 2, FIELD_TYPE.STRING), buildField('data', 3, FIELD_TYPE.BOOL)]),
      buildMessage('PlcInfo', [buildField('sDeviceId', 1, FIELD_TYPE.STRING), buildField('sName', 2, FIELD_TYPE.STRING)]),
      buildMessage('PlcsResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.Project.v1.PlcInfo' })]),
    ]),
    'DeviceSystem.v1.IDeviceSystemService': buildRealPkgFd('DeviceSystem.v1', 'IDeviceSystemService', [
      ['GetMd5CodeByDeviceName', '.DeviceSystem.v1.Md5Req', '.DeviceSystem.v1.StrResp'],
      ['GetDeviceItems', '.DeviceSystem.v1.Empty', '.DeviceSystem.v1.DevItemsResp'],
      ['Compile', '.DeviceSystem.v1.CompReq', '.DeviceSystem.v1.BoolResp'],
      ['GetCompileInfo', '.DeviceSystem.v1.CompInfoReq', '.DeviceSystem.v1.CompInfoResp'],
    ], [
      buildMessage('Empty', []),
      buildMessage('Md5Req', [buildField('deviceModel', 1, FIELD_TYPE.STRING), buildField('deviceType', 2, FIELD_TYPE.INT32)]),
      buildMessage('StrResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('message', 2, FIELD_TYPE.STRING), buildField('data', 3, FIELD_TYPE.STRING)]),
      buildMessage('BoolResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('message', 2, FIELD_TYPE.STRING), buildField('data', 3, FIELD_TYPE.BOOL)]),
      buildMessage('DevItem', [buildField('identity', 1, FIELD_TYPE.STRING), buildField('name', 2, FIELD_TYPE.STRING)]),
      buildMessage('DevItemsResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.DeviceSystem.v1.DevItem' })]),
      buildMessage('CompReq', [buildField('deviceId', 1, FIELD_TYPE.STRING)]),
      buildMessage('CompInfoReq', [buildField('compileType', 1, FIELD_TYPE.INT32)]),
      buildMessage('CompRow', [buildField('type', 1, FIELD_TYPE.STRING), buildField('info', 2, FIELD_TYPE.STRING)]),
      buildMessage('CompInfoResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.DeviceSystem.v1.CompRow' })]),
    ]),
    'OpenApiLogic.v1.ILogicDeviceService': buildRealPkgFd('OpenApiLogic.v1', 'ILogicDeviceService', [
      ['GetProgramNodes', '.OpenApiLogic.v1.IdReq', '.OpenApiLogic.v1.NodesResp'],
      ['ExportSTSourceFile', '.OpenApiLogic.v1.StReq', '.OpenApiLogic.v1.StrResp'],
      ['ImportSTSourceFile', '.OpenApiLogic.v1.StReq', '.OpenApiLogic.v1.BoolResp'],
    ], [
      buildMessage('IdReq', [buildField('deviceId', 1, FIELD_TYPE.STRING)]),
      buildMessage('NodeItem', [buildField('identity', 1, FIELD_TYPE.STRING), buildField('name', 2, FIELD_TYPE.STRING), buildField('type', 3, FIELD_TYPE.STRING)]),
      buildMessage('NodesResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('data', 2, FIELD_TYPE.MESSAGE, { label: 3, typeName: '.OpenApiLogic.v1.NodeItem' })]),
      buildMessage('StReq', [buildField('deviceId', 1, FIELD_TYPE.STRING), buildField('nodeId', 2, FIELD_TYPE.STRING), buildField('stString', 3, FIELD_TYPE.STRING)]),
      buildMessage('StrResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('message', 2, FIELD_TYPE.STRING), buildField('data', 3, FIELD_TYPE.STRING)]),
      buildMessage('BoolResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('message', 2, FIELD_TYPE.STRING), buildField('data', 3, FIELD_TYPE.BOOL)]),
    ]),
    'OpenApiView.v1.IViewDeviceProtoService': buildRealPkgFd('OpenApiView.v1', 'IViewDeviceProtoService', [
      ['GetScreenElements', '.OpenApiView.v1.ElReq', '.OpenApiView.v1.StrResp'],
      ['DeleteScreenElements', '.OpenApiView.v1.ElDelReq', '.OpenApiView.v1.BoolResp'],
    ], [
      buildMessage('ElReq', [buildField('deviceName', 1, FIELD_TYPE.STRING), buildField('screenName', 2, FIELD_TYPE.STRING), buildField('elementType', 3, FIELD_TYPE.STRING)]),
      buildMessage('ElDelReq', [buildField('deviceName', 1, FIELD_TYPE.STRING), buildField('screenName', 2, FIELD_TYPE.STRING), buildField('elementIds', 3, FIELD_TYPE.INT32, { label: 3 })]),
      buildMessage('StrResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('message', 2, FIELD_TYPE.STRING), buildField('data', 3, FIELD_TYPE.STRING)]),
      buildMessage('BoolResp', [buildField('code', 1, FIELD_TYPE.INT32), buildField('message', 2, FIELD_TYPE.STRING), buildField('data', 3, FIELD_TYPE.BOOL)]),
    ]),
  };

  const serverReg = new SchemaRegistry();
  for (const bytes of Object.values(fdsBySvc)) serverReg.addFileDescriptorBytes(bytes);
  serverReg.finalize();

  const server = http2.createServer();
  server.on('stream', (stream, headers) => {
    const rpcPath = headers[':path'];
    const chunks = [];
    stream.on('data', (c) => chunks.push(c));
    stream.on('end', () => {
      const msgs = unframeGrpcMessages(Buffer.concat(chunks));
      const reqBuf = msgs[0] || Buffer.alloc(0);

      const reply = (payloadBuf, status = 0) => {
        stream.respond({ ':status': 200, 'content-type': 'application/grpc' }, { waitForTrailers: true });
        stream.on('wantTrailers', () => {
          stream.sendTrailers({ 'grpc-status': String(status) });
        });
        if (payloadBuf) stream.write(frameGrpcMessage(payloadBuf));
        stream.end();
      };

      if (rpcPath === '/grpc.reflection.v1alpha.ServerReflection/ServerReflectionInfo') {
        // Parse request tag: field 7 = list_services, field 4 = file_containing_symbol
        const resp = new WireWriter();
        if (reqBuf[0] === 0x3a) {
          encodeMsgField(resp, 6, (lr) => {
            for (const s of serviceList) {
              encodeMsgField(lr, 1, (sr) => encodeStringField(sr, 1, s));
            }
          });
          reply(resp.toBuffer());
          return;
        }
        if (reqBuf[0] === 0x22) {
          const sym = reqBuf.subarray(2, 2 + reqBuf[1]).toString('utf8');
          const fd = fdsBySvc[sym];
          if (fd) {
            encodeMsgField(resp, 4, (fr) => { fr.writeTag(1, 2); fr.writeBytes(fd); });
          } else {
            encodeMsgField(resp, 7, (er) => { encodeVarintField(er, 1, 5); encodeStringField(er, 2, 'Not found'); });
          }
          reply(resp.toBuffer());
          return;
        }
        reply(resp.toBuffer());
        return;
      }

      if (rpcPath === '/Project.v1.IProjectService/HasActiveProject') {
        return reply(serverReg.encodeMessage('Project.v1.BoolResp', { code: 0, message: '成功', data: true }));
      }
      if (rpcPath === '/Project.v1.IProjectService/GetPlcs') {
        return reply(serverReg.encodeMessage('Project.v1.PlcsResp', { code: 0, data: [{ sDeviceId: 'plc-1', sName: 'PLC_1' }] }));
      }
      if (rpcPath === '/Project.v1.IProjectService/GetHmis') {
        return reply(serverReg.encodeMessage('Project.v1.PlcsResp', { code: 0, data: [{ sDeviceId: 'hmi-1', sName: 'HMI_1' }] }));
      }
      if (rpcPath === '/DeviceSystem.v1.IDeviceSystemService/GetDeviceItems') {
        const items = state.deviceCount > 0 ? [{ identity: 'plc-1', name: 'PLC_1' }] : [];
        return reply(serverReg.encodeMessage('DeviceSystem.v1.DevItemsResp', { code: 0, data: items }));
      }
      if (rpcPath === '/DeviceSystem.v1.IDeviceSystemService/GetMd5CodeByDeviceName') {
        const req = serverReg.decodeMessage('DeviceSystem.v1.Md5Req', reqBuf);
        if (req.deviceModel === 'UNKNOWN') {
          return reply(serverReg.encodeMessage('DeviceSystem.v1.StrResp', { code: 10038, message: '获取Md5码失败', data: '' }));
        }
        return reply(serverReg.encodeMessage('DeviceSystem.v1.StrResp', { code: 0, message: '成功', data: '"abcdef0123456789"' }));
      }
      if (rpcPath === '/DeviceSystem.v1.IDeviceSystemService/Compile') {
        return reply(serverReg.encodeMessage('DeviceSystem.v1.BoolResp', { code: state.compileShouldFail ? 10045 : 0, message: 'ok', data: !state.compileShouldFail }));
      }
      if (rpcPath === '/DeviceSystem.v1.IDeviceSystemService/GetCompileInfo') {
        const rows = state.compileShouldFail
          ? [{ type: 'ERROR', info: 'Syntax error in Main' }]
          : [{ type: 'INFO', info: '0 errors' }];
        return reply(serverReg.encodeMessage('DeviceSystem.v1.CompInfoResp', { code: 0, data: rows }));
      }
      if (rpcPath === '/OpenApiLogic.v1.ILogicDeviceService/GetProgramNodes') {
        return reply(serverReg.encodeMessage('OpenApiLogic.v1.NodesResp', {
          code: 0,
          data: [
            { identity: 'node-sys', name: 'SYS_VAR', type: 'Logic_GV' },
            { identity: 'node-main', name: 'Main', type: 'Logic_PRG' },
          ],
        }));
      }
      if (rpcPath === '/OpenApiLogic.v1.ILogicDeviceService/ExportSTSourceFile') {
        const req = serverReg.decodeMessage('OpenApiLogic.v1.StReq', reqBuf);
        return reply(serverReg.encodeMessage('OpenApiLogic.v1.StrResp', { code: 0, message: 'ok', data: state.st[req.nodeId] || '' }));
      }
      if (rpcPath === '/OpenApiLogic.v1.ILogicDeviceService/ImportSTSourceFile') {
        const req = serverReg.decodeMessage('OpenApiLogic.v1.StReq', reqBuf);
        state.importCount++;
        state.st[req.nodeId] = req.stString;
        return reply(serverReg.encodeMessage('OpenApiLogic.v1.BoolResp', { code: 0, message: 'ok', data: true }));
      }
      if (rpcPath === '/OpenApiView.v1.IViewDeviceProtoService/DeleteScreenElements') {
        return reply(serverReg.encodeMessage('OpenApiView.v1.BoolResp', { code: 0, message: 'ok', data: true }));
      }
      reply(Buffer.alloc(0), 12); // UNIMPLEMENTED
    });
  });

  return { server, state, mockFd: fdBytes };
}

function mcpCallSequence(env, messages) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [path.join(__dirname, '..', 'server.mjs')], {
      env: { ...process.env, ...env },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    const responses = new Map();
    let outBuf = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => {
      outBuf += chunk;
      let idx;
      while ((idx = outBuf.indexOf('\n')) >= 0) {
        const line = outBuf.slice(0, idx).trim();
        outBuf = outBuf.slice(idx + 1);
        if (!line) continue;
        const msg = JSON.parse(line);
        if (msg.id !== undefined) responses.set(msg.id, msg);
      }
      if (responses.size >= messages.filter((m) => m.id !== undefined).length) {
        child.stdin.end();
      }
    });
    let stderr = '';
    child.stderr.on('data', (d) => { stderr += d.toString(); });
    child.on('error', reject);
    child.on('close', () => resolve({ responses, stderr }));

    for (const m of messages) child.stdin.write(`${JSON.stringify(m)}\n`);
  });
}

console.log('=== Running ifa-openapi-mcp offline test suite ===');

const { server, state, mockFd } = buildMockReflectionServer();
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const { port } = server.address();
const endpoint = `http://127.0.0.1:${port}`;

try {
  await test('proto-codec: round-trip scalars, sint64, enum, repeated, and map', () => {
    const reg = new SchemaRegistry();
    reg.addFileDescriptorBytes(mockFd);
    reg.finalize();
    const input = {
      id: -42,
      big: (-9007199254740993n).toString(),
      ok: true,
      name: '汇川 iFA',
      ratio: 3.14159,
      color: 'GREEN',
      nums: [1, 2, -3],
      tags: { env: 'prod', lang: 'st' },
    };
    const encoded = reg.encodeMessage('mock.v1.Sample', input);
    const decoded = reg.decodeMessage('mock.v1.Sample', encoded);
    assert.equal(decoded.id, -42);
    assert.equal(decoded.big, '-9007199254740993');
    assert.equal(decoded.ok, true);
    assert.equal(decoded.name, '汇川 iFA');
    assert.ok(Math.abs(decoded.ratio - 3.14159) < 1e-9);
    assert.equal(decoded.color, 'GREEN');
    assert.deepEqual(decoded.nums, [1, 2, -3]);
    assert.deepEqual(decoded.tags, { env: 'prod', lang: 'st' });
  });

  await test('proto-codec: rejects unknown field loudly', () => {
    const reg = new SchemaRegistry();
    reg.addFileDescriptorBytes(mockFd);
    reg.finalize();
    assert.throws(() => reg.encodeMessage('mock.v1.Sample', { bogus: 1 }), /Unknown field 'bogus'/);
  });

  await test('grpc-client: reflection discovery & RPC call', async () => {
    const c = new IfaGrpcClient({ endpoint });
    try {
      const h = await c.health();
      assert.equal(h.ok, true);
      assert.ok(h.liveServices.includes('Project.v1.IProjectService'));
      assert.ok(h.methodCount >= 10);
      const hap = await c.call('Project.v1.IProjectService/HasActiveProject', {});
      assert.equal(hap.code, 0);
      assert.equal(hap.data, true);
    } finally {
      c.close();
    }
  });

  await test('st-workspace: export skips SYS_VAR, apply updates, compile error rolls back', async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'ifa-st-test-'));
    const c = new IfaGrpcClient({ endpoint });
    try {
      const exp = await exportStWorkspace(c, { plcId: 'plc-1', plcName: 'PLC_1', outDir: tmpDir });
      assert.equal(exp.exported, 1);
      assert.ok(fs.existsSync(path.join(tmpDir, 'Main.st')));
      assert.ok(!fs.existsSync(path.join(tmpDir, 'SYS_VAR.st')));

      // Modify Main.st and simulate compile error -> must roll back!
      const original = state.st['node-main'];
      fs.writeFileSync(path.join(tmpDir, 'Main.st'), original.replace('EndBody', 'BAD := ;\nEndBody'), 'utf8');
      state.compileShouldFail = true;
      const failed = await applyStWorkspace(c, { outDir: tmpDir, compile: true });
      assert.equal(failed.ok, false);
      assert.equal(failed.stage, 'compile');
      assert.equal(failed.rolledBack, true);
      assert.equal(state.st['node-main'], original);

      // Fix Main.st and apply cleanly -> succeeds and updates baseline!
      const fixedText = original.replace('EndBody', 'bOk := TRUE;\nEndBody');
      fs.writeFileSync(path.join(tmpDir, 'Main.st'), fixedText, 'utf8');
      state.compileShouldFail = false;
      const ok = await applyStWorkspace(c, { outDir: tmpDir, compile: true });
      assert.equal(ok.ok, true);
      assert.deepEqual(ok.applied, ['Main']);
      assert.equal(state.st['node-main'], fixedText);

      // Drift detection: mutate remote directly -> apply must refuse!
      state.st['node-main'] = 'REMOTE_MODIFIED';
      fs.writeFileSync(path.join(tmpDir, 'Main.st'), 'LOCAL_MODIFIED', 'utf8');
      await assert.rejects(() => applyStWorkspace(c, { outDir: tmpDir, compile: false }), /Remote drift detected/);
    } finally {
      c.close();
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  await test('mcp server (readonly): exposes safe tools, strips MD5 quotes, denies edit tool', async () => {
    const { responses } = await mcpCallSequence({ IFA_ENDPOINT: endpoint, IFA_MODE: 'readonly' }, [
      { jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2024-11-05' } },
      { jsonrpc: '2.0', id: 2, method: 'tools/list' },
      { jsonrpc: '2.0', id: 3, method: 'tools/call', params: { name: 'ifa_get_md5', arguments: { deviceModel: 'EVO523', deviceType: 0 } } },
      { jsonrpc: '2.0', id: 4, method: 'tools/call', params: { name: 'ifa_get_md5', arguments: { deviceModel: 'UNKNOWN', deviceType: 0 } } },
      { jsonrpc: '2.0', id: 5, method: 'tools/call', params: { name: 'ifa_compile', arguments: {} } },
    ]);
    assert.equal(responses.get(1).result.serverInfo.name, 'ifa-openapi-mcp');
    const names = responses.get(2).result.tools.map((t) => t.name);
    assert.ok(names.includes('ifa_health'));
    assert.ok(!names.includes('ifa_compile'));
    assert.ok(!names.includes('ifa_rpc_call'));

    const md5Ok = JSON.parse(responses.get(3).result.content[0].text);
    assert.equal(md5Ok.md5, 'abcdef0123456789');

    const md5Fail = JSON.parse(responses.get(4).result.content[0].text);
    assert.equal(md5Fail.code, 10038);

    assert.equal(responses.get(5).result.isError, true);
    assert.match(responses.get(5).result.content[0].text, /requires IFA_MODE=edit/);
  });

  await test('mcp server (full): destructive tools require confirm=true', async () => {
    const { responses } = await mcpCallSequence({ IFA_ENDPOINT: endpoint, IFA_MODE: 'full' }, [
      { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'ifa_hmi_delete_elements', arguments: { screenName: 'S1', elementIds: [1], confirm: false } } },
      { jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: 'ifa_hmi_delete_elements', arguments: { screenName: 'S1', elementIds: [1], confirm: true } } },
    ]);
    assert.equal(responses.get(1).result.isError, true);
    assert.match(responses.get(1).result.content[0].text, /confirm=true/);
    assert.equal(responses.get(2).result.isError, undefined);
    const delRes = JSON.parse(responses.get(2).result.content[0].text);
    assert.equal(delRes.code, 0);
  });

  await test('risk-policy: classifies modes, guards modals/crashes/colors, checks popup state', async () => {
    assert.equal(classifyRpc('Project.v1.IProjectService/GetPlcs').minMode, 'readonly');
    assert.equal(classifyRpc('OpenApiLogic.v1.ILogicDeviceService/CreateStructType').minMode, 'edit');
    assert.equal(classifyRpc('DeviceSystem.v1.IDeviceSystemService/DeleteDevice').minMode, 'full');
    assert.equal(classifyRpc('DeviceSystem.v1.IDeviceSystemService/DeviceOnline').interactive, true);
    assert.equal(classifyRpc('OpenApiView.v1.IViewDeviceProtoService/CreateLinker').crashRisk, true);

    const deadWatcher = { active: false, reason: 'state-file-missing' };
    assert.throws(
      () => preflightRpc('Project.v1.IProjectService/CloseProject', { isSave: 'false' }, {
        currentMode: 'full', confirm: true, watcherState: deadWatcher,
      }),
      /popup watcher/i
    );
    assert.throws(
      () => preflightRpc('DeviceSystem.v1.IDeviceSystemService/AddSubDevice', {}, {
        currentMode: 'full', confirm: true, watcherState: deadWatcher,
      }),
      /当前设备不支持/
    );
    assert.throws(
      () => preflightRpc('OpenApiView.v1.IViewDeviceProtoService/CreateLinker', {}, {
        currentMode: 'full', confirm: true, watcherState: deadWatcher,
      }),
      /allowCrashRisk=true/
    );
    assert.throws(() => validateAlarmLevelsPayload([{ name: 'High' }]), /activeColor/);
    validateAlarmLevelsPayload([{
      name: 'High',
      activeColor: { backgroundColor: '#f00', fontColor: '#fff', isFlashing: false },
      recoverColor: { backgroundColor: '#0f0', fontColor: '#000', isFlashing: false },
      confirmColor: { backgroundColor: '#ff0', fontColor: '#000', isFlashing: false },
    }]);

    // Unknown field caught against live reflection registry
    const c = new IfaGrpcClient({ endpoint });
    try {
      const reg = await c.loadSchema();
      assert.throws(
        () => preflightRpc('Project.v1.IProjectService/HasActiveProject', { bogus: 1 }, {
          currentMode: 'readonly', registry: reg,
        }),
        /Unknown request field/
      );
    } finally {
      c.close();
    }

    const tmpState = fs.mkdtempSync(path.join(os.tmpdir(), 'ifa-watch-'));
    try {
      const stateFile = path.join(tmpState, 'popup-watch.state.json');
      fs.writeFileSync(stateFile, JSON.stringify({ pid: process.pid, started: '2026-12-26', elevation: true }));
      assert.equal(checkPopupWatcherState({ statePath: stateFile, pidAliveFn: () => true }).active, true);
      assert.equal(checkPopupWatcherState({ statePath: stateFile, pidAliveFn: () => false }).active, false);
    } finally {
      fs.rmSync(tmpState, { recursive: true, force: true });
    }
  });

  await test('rpc-catalog: search filters, capability summary, and read-only compat probe', async () => {
    const c = new IfaGrpcClient({ endpoint });
    try {
      const reg = await c.loadSchema();
      const found = searchRpcs(reg, { query: 'GetMd5', minMode: 'readonly' });
      assert.ok(found.totalMatched >= 1);
      assert.ok(found.items.some((i) => i.name === 'GetMd5CodeByDeviceName'));

      const caps = summarizeRegistryCapabilities(reg);
      assert.ok(caps.methodCount >= 10);
      assert.equal(typeof caps.features.stRoundTrip, 'boolean');

      const probe = await runCompatProbe(c, { ifaBinDir: path.join(os.tmpdir(), 'no-such-ifa-bin') });
      assert.equal(probe.project.active, true);
      assert.equal(probe.controllerCatalog.md5ExtraQuotes, null);
      assert.ok(probe.automationPlanes.plane1_openApi.includes('live RPCs'));
    } finally {
      c.close();
    }
  });

  await test('hmi-layout: grid solver, bounds check, and overlap detection', () => {
    const okPlan = planHmiLayout({
      canvas: { width: 800, height: 480 },
      grid: { x: 20, y: 20, width: 760, cols: 2, gapX: 20, gapY: 20 },
      widgets: [
        { kind: 'button', name: 'btnStart', text: 'Start', height: 48 },
        { kind: 'button', name: 'btnStop', text: 'Stop', height: 48 },
        { kind: 'indicator', name: 'ledRun', width: 48, height: 48 },
      ],
    });
    assert.equal(okPlan.ok, true);
    assert.equal(okPlan.widgets.length, 3);
    assert.equal(okPlan.widgets[0].elementName, '按钮');
    assert.equal(okPlan.widgets[1].x, 410);
    assert.equal(okPlan.widgets[2].y, 88);

    const badBounds = planHmiLayout({
      canvas: { width: 200, height: 100 },
      widgets: [{ kind: 'button', x: 150, y: 20, width: 100, height: 40 }],
    });
    assert.equal(badBounds.ok, false);
    assert.match(badBounds.errors[0], /exceeds canvas/);

    const badOverlap = planHmiLayout({
      canvas: { width: 400, height: 200 },
      widgets: [
        { kind: 'rect', name: 'A', x: 10, y: 10, width: 100, height: 50 },
        { kind: 'rect', name: 'B', x: 50, y: 30, width: 100, height: 50 },
      ],
    });
    assert.equal(badOverlap.ok, false);
    assert.match(badOverlap.errors[0], /Overlap/);
  });

  await test('plcopenxml: build, escape, inspect, and diff tc6_0201 XML', () => {
    const xml1 = buildPlcOpenXml({
      projectName: 'Demo',
      dataTypes: [{ name: 'E_Mode', kind: 'enum', values: [{ name: 'IDLE', value: 0 }, { name: 'RUN', value: 1 }] }],
      pous: [{
        name: 'Main',
        pouType: 'program',
        localVars: [{ name: 'bFlag', type: 'BOOL', initialValue: 'FALSE' }],
        stBody: 'IF a < b & c > d THEN bFlag := TRUE; END_IF;',
      }],
      globalVars: [{ name: 'GVL_Main', vars: [{ name: 'gCount', type: 'INT' }] }],
    });
    const info1 = inspectPlcOpenXml(xml1);
    assert.equal(info1.isPlcOpenXml, true);
    assert.equal(info1.isTc60201, true);
    assert.deepEqual(info1.dataTypes, ['E_Mode']);
    assert.deepEqual(info1.pous.map((p) => p.name), ['Main']);
    assert.deepEqual(info1.pous[0].languages, ['ST']);
    assert.ok(xml1.includes('a &lt; b &amp; c &gt; d'));

    const xml2 = buildPlcOpenXml({
      projectName: 'Demo',
      dataTypes: [{ name: 'E_Mode', kind: 'enum', values: [{ name: 'IDLE', value: 0 }] }],
      pous: [
        { name: 'Main', pouType: 'program', stBody: '' },
        { name: 'FB_Valve', pouType: 'functionBlock', stBody: '' },
      ],
      globalVars: [{ name: 'GVL_Main', vars: [] }],
    });
    const diff = diffPlcOpenXml(xml1, xml2);
    assert.deepEqual(diff.pous.added, ['FB_Valve']);
    assert.deepEqual(diff.pous.removed, []);
  });

  await test('eximport: local schema inspection, strict CSV, and path traversal block', () => {
    const tmpBin = fs.mkdtempSync(path.join(os.tmpdir(), 'ifa-bin-'));
    try {
      const exDir = path.join(tmpBin, 'Config', 'ExImport');
      fs.mkdirSync(path.join(exDir, 'GraphImport'), { recursive: true });
      fs.mkdirSync(path.join(tmpBin, 'Api', 'Schema', 'XML'), { recursive: true });
      fs.writeFileSync(path.join(tmpBin, 'Api', 'Schema', 'XML', 'tc6_xml_v201.xsd'), '<xs:schema/>');
      fs.writeFileSync(path.join(exDir, 'GraphImport', 'PushButtonImport.json'), JSON.stringify({ Type: '' }));
      fs.writeFileSync(path.join(exDir, 'VariableExImport.json'), JSON.stringify({
        Type: 'Variable',
        Format: { Length: 2 },
        Content: {
          Variable: [{
            Title: 'Variables',
            SheetIndex: 0,
            DBName: 'Var',
            Column: [
              { Name: 'Name', DBName: 'name', Required: true },
              { Name: 'DataType', DBName: 'dataType', Required: true },
            ],
          }],
        },
      }));

      const list = listLocalExImportSchemas(tmpBin);
      assert.equal(list.found, true);
      assert.equal(list.topLevelCount, 1);
      assert.equal(list.graphImportCount, 1);
      assert.equal(list.plcOpenXsdPresent, true);

      const schema = inspectExImportSchema('VariableExImport', tmpBin);
      assert.equal(schema.tables[0].columns.length, 2);

      const built = buildCsvFromRows(schema.tables[0].columns, [{ name: 'bStart,1', dataType: 'BOOL' }]);
      assert.ok(built.csv.startsWith('\uFEFFName,DataType\r\n'));
      assert.ok(built.csv.includes('"bStart,1",BOOL'));

      assert.throws(() => buildCsvFromRows(schema.tables[0].columns, [{ name: 'x' }]), /missing required/);
      assert.throws(() => buildCsvFromRows(schema.tables[0].columns, [{ name: 'x', dataType: 'BOOL', extra: 1 }]), /unknown keys/);
      assert.throws(() => inspectExImportSchema('../../etc/passwd', tmpBin), /inside Config/);
    } finally {
      fs.rmSync(tmpBin, { recursive: true, force: true });
    }
  });

  await test('sim-plan: local simulator probe, plan validation, and assertion evaluation', () => {
    const tmpBin = fs.mkdtempSync(path.join(os.tmpdir(), 'ifa-sim-'));
    try {
      fs.mkdirSync(path.join(tmpBin, 'Config', 'ExImport'), { recursive: true });
      fs.mkdirSync(path.join(tmpBin, 'PLCSim'), { recursive: true });
      fs.writeFileSync(path.join(tmpBin, 'PLCSim', 'PLCSimulate.exe'), '');
      fs.writeFileSync(path.join(tmpBin, 'PLCSim', 'index.html'), '<html/>');
      fs.writeFileSync(path.join(tmpBin, 'PLCSim', 'ServerConfig.ini'), 'ProductName=MockOpcUa\nSoftwareVersion=1.0\nMaxSessionCount=10\n');
      fs.writeFileSync(path.join(tmpBin, 'PLCSim', 'PLCSIMStart.cfg'), 'PLCTYPE=0\n');
      fs.writeFileSync(path.join(tmpBin, 'FA.VariableSimulator.exe'), '');

      const sim = probeLocalSimulators(tmpBin);
      assert.equal(sim.found, true);
      assert.equal(sim.plcSimExe, true);
      assert.equal(sim.variableSimulatorExe, true);
      assert.equal(sim.opcUa.productName, 'MockOpcUa');

      const plan = {
        protocol: 'opcua',
        endpoint: 'opc.tcp://127.0.0.1:4840',
        cases: [{
          name: 'motor_start',
          waitMs: 100,
          assertions: [
            { tag: 'bRunning', op: 'eq', expected: true },
            { tag: 'rSpeed', op: 'approx', expected: 1500, tolerance: 5 },
          ],
        }],
      };
      assert.equal(validateSimTestPlan(plan).valid, true);
      const passRes = evaluateSimAssertions(plan.cases[0], { bRunning: true, rSpeed: 1498 });
      assert.equal(passRes.passed, true);
      const failRes = evaluateSimAssertions(plan.cases[0], { bRunning: true });
      assert.equal(failRes.passed, false);
      assert.equal(failRes.details[1].missing, true);
    } finally {
      fs.rmSync(tmpBin, { recursive: true, force: true });
    }
  });

  await test('mcp server (v0.18.0 readonly): catalog search/call, compat probe, XML & layout dryRun', async () => {
    const { responses } = await mcpCallSequence({ IFA_ENDPOINT: endpoint, IFA_MODE: 'readonly' }, [
      { jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2024-11-05' } },
      { jsonrpc: '2.0', id: 2, method: 'tools/list' },
      { jsonrpc: '2.0', id: 3, method: 'tools/call', params: { name: 'ifa_search_rpcs', arguments: { query: 'HasActiveProject' } } },
      { jsonrpc: '2.0', id: 4, method: 'tools/call', params: { name: 'ifa_call_catalog_rpc', arguments: { method: 'Project.v1.IProjectService/HasActiveProject', body: {} } } },
      { jsonrpc: '2.0', id: 5, method: 'tools/call', params: { name: 'ifa_call_catalog_rpc', arguments: { method: 'OpenApiLogic.v1.ILogicDeviceService/ImportSTSourceFile', body: {} } } },
      { jsonrpc: '2.0', id: 6, method: 'tools/call', params: { name: 'ifa_compat_probe', arguments: {} } },
      { jsonrpc: '2.0', id: 7, method: 'tools/call', params: { name: 'ifa_plcopenxml_build', arguments: { projectName: 'T', pous: [{ name: 'P1', pouType: 'program', stBody: '' }] } } },
    ]);
    assert.equal(responses.get(1).result.serverInfo.version, '0.19.0');
    const names = responses.get(2).result.tools.map((t) => t.name);
    for (const expected of ['ifa_search_rpcs', 'ifa_call_catalog_rpc', 'ifa_compat_probe', 'ifa_popup_watch_status', 'ifa_plcopenxml_build', 'ifa_sim_probe_local']) {
      assert.ok(names.includes(expected), `missing ${expected}`);
    }
    const found = JSON.parse(responses.get(3).result.content[0].text);
    assert.equal(found.totalMatched, 1);
    const roCall = JSON.parse(responses.get(4).result.content[0].text);
    assert.equal(roCall.data, true);
    assert.equal(responses.get(5).result.isError, true);
    assert.match(responses.get(5).result.content[0].text, /requires IFA_MODE=edit/);
    const probe = JSON.parse(responses.get(6).result.content[0].text);
    assert.ok(probe.capabilities.methodCount >= 10);
    const xmlOut = JSON.parse(responses.get(7).result.content[0].text);
    assert.equal(xmlOut.summary.isTc60201, true);
  });

  await test('plcopenxml: builds LD ladder rungs and detects LD language', () => {
    const xml = buildPlcOpenXml({
      projectName: 'LdDemo',
      pous: [{
        name: 'PRG_Ld',
        pouType: 'program',
        localVars: [{ name: 'bIn', type: 'BOOL' }, { name: 'bOut', type: 'BOOL' }],
        ldRungs: [{ contacts: [{ variable: 'bIn', negated: false }], coil: { variable: 'bOut', negated: false } }],
      }],
    });
    assert.ok(xml.includes('<LD>'));
    assert.ok(xml.includes('<leftPowerRail'));
    assert.ok(xml.includes('<contact'));
    assert.ok(xml.includes('<coil'));
    assert.ok(xml.includes('<rightPowerRail'));
    const info = inspectPlcOpenXml(xml);
    assert.deepEqual(info.pous[0].languages, ['LD']);
  });

  await test('risk-policy: refuses empty deviceId on ILogicDeviceService', async () => {
    const c = new IfaGrpcClient({ endpoint });
    try {
      const reg = await c.loadSchema();
      assert.throws(
        () => preflightRpc('OpenApiLogic.v1.ILogicDeviceService/GetProgramNodes', {}, {
          currentMode: 'readonly', registry: reg,
        }),
        /non-empty deviceId/
      );
    } finally {
      c.close();
    }
  });

  await test('xlsx-writer & report: generates valid OpenXML .xlsx and acceptance bundle', () => {
    const buf = buildXlsxBuffer([{ name: 'Summary', rows: [['K', 'V'], ['Score', 100], ['Pass', true]] }]);
    // ZIP local file header signature PK\x03\x04
    assert.equal(buf.readUInt32LE(0), 0x04034b50);
    assert.ok(buf.includes(Buffer.from('[Content_Types].xml')));
    assert.ok(buf.includes(Buffer.from('xl/workbook.xml')));
    assert.ok(buf.includes(Buffer.from('xl/worksheets/sheet1.xml')));

    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'ifa-rpt-'));
    try {
      const summary = buildAcceptanceSummary({
        projectName: 'Line1',
        checks: [{ name: 'PLC Compile', passed: true, detail: '0 errors' }],
        compile: { errorCount: 0, warningCount: 1 },
        simResults: [{ caseName: 'start', total: 1, failedCount: 0, details: [{ tag: 'coil:0', op: 'eq', expected: true, actual: true, passed: true }] }],
      });
      const out = writeAcceptanceBundle(tmpDir, summary);
      assert.equal(out.overallPass, true);
      assert.ok(fs.existsSync(out.files.mdPath));
      assert.ok(fs.existsSync(out.files.jsonPath));
      assert.ok(fs.existsSync(out.files.xlsxPath));
      assert.ok(fs.readFileSync(out.files.mdPath, 'utf8').includes('Line1'));
    } finally {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  await test('modbus-tcp: mock server covers coils, registers, float32, exceptions, and plan runner', async () => {
    const coils = new Array(16).fill(false);
    const hr = new Array(32).fill(0);
    const srv = net.createServer((sock) => {
      sock.on('data', (chunk) => {
        const txId = chunk.readUInt16BE(0);
        const unit = chunk[6];
        const fc = chunk[7];
        let pdu;
        if (fc === 0x01) {
          const addr = chunk.readUInt16BE(8);
          const qty = chunk.readUInt16BE(10);
          const bc = Math.ceil(qty / 8);
          pdu = Buffer.alloc(2 + bc); pdu[0] = fc; pdu[1] = bc;
          for (let i = 0; i < qty; i++) if (coils[addr + i]) pdu[2 + (i >> 3)] |= 1 << (i & 7);
        } else if (fc === 0x05) {
          const addr = chunk.readUInt16BE(8);
          coils[addr] = chunk.readUInt16BE(10) === 0xff00;
          pdu = chunk.subarray(7, 12);
        } else if (fc === 0x03) {
          const addr = chunk.readUInt16BE(8);
          const qty = chunk.readUInt16BE(10);
          if (addr + qty > hr.length) {
            pdu = Buffer.from([fc | 0x80, 0x02]);
          } else {
            pdu = Buffer.alloc(2 + qty * 2); pdu[0] = fc; pdu[1] = qty * 2;
            for (let i = 0; i < qty; i++) pdu.writeUInt16BE(hr[addr + i], 2 + i * 2);
          }
        } else if (fc === 0x06) {
          const addr = chunk.readUInt16BE(8);
          hr[addr] = chunk.readUInt16BE(10);
          pdu = chunk.subarray(7, 12);
        } else if (fc === 0x10) {
          const addr = chunk.readUInt16BE(8);
          const qty = chunk.readUInt16BE(10);
          for (let i = 0; i < qty; i++) hr[addr + i] = chunk.readUInt16BE(13 + i * 2);
          pdu = Buffer.alloc(5); pdu[0] = fc; pdu.writeUInt16BE(addr, 1); pdu.writeUInt16BE(qty, 3);
        } else {
          pdu = Buffer.from([fc | 0x80, 0x01]);
        }
        const hdr = Buffer.alloc(7);
        hdr.writeUInt16BE(txId, 0); hdr.writeUInt16BE(0, 2); hdr.writeUInt16BE(1 + pdu.length, 4); hdr[6] = unit;
        sock.write(Buffer.concat([hdr, pdu]));
      });
    });
    await new Promise((resolve) => srv.listen(0, '127.0.0.1', resolve));
    const { port: mPort } = srv.address();
    try {
      assert.deepEqual(parseModbusAddress('hr32f:10'), { area: 'hr32f', address: 10 });
      const mc = new ModbusTcpClient({ host: '127.0.0.1', port: mPort, unitId: 1, timeoutMs: 2000 });
      try {
        await mc.writeSingleCoil(2, true);
        assert.deepEqual(await mc.readCoils(2, 1), [true]);
        await mc.writeSingleRegister(0, 1234);
        assert.deepEqual(await mc.readHoldingRegisters(0, 1), [1234]);
        await assert.rejects(() => mc.readHoldingRegisters(30, 5), /Modbus exception 0x02/);
      } finally {
        mc.close();
      }
      const readings = await runModbusSimPlan({
        endpoint: `modbus://127.0.0.1:${mPort}/1`,
        cases: [{
          name: 'setpoint',
          inputs: { 'coil:1': true, 'hr32f:4': 12.5, 'hr32i:8': -100000 },
          waitMs: 0,
          assertions: [
            { tag: 'coil:1', op: 'eq', expected: true },
            { tag: 'hr32f:4', op: 'approx', expected: 12.5, tolerance: 0.01 },
            { tag: 'hr32i:8', op: 'eq', expected: -100000 },
          ],
        }],
      });
      assert.equal(readings[0].actuals['coil:1'], true);
      assert.equal(readings[0].actuals['hr32f:4'], 12.5);
      assert.equal(readings[0].actuals['hr32i:8'], -100000);
    } finally {
      srv.close();
    }
  });

  console.log(`\nALL ${passed} TESTS PASSED`);
} finally {
  server.close();
}
