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

  console.log(`\nALL ${passed} TESTS PASSED`);
} finally {
  server.close();
}
