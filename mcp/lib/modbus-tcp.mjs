// Zero-dependency Modbus TCP client (pure Node.js node:net) for PLCSim / PLC runtime assertions.
// Supports FC01-FC06, FC15, FC16 with transaction ID tracking and strict length validation.

import net from 'node:net';

function crcOrCheckUnit(unitId) {
  const u = Number(unitId ?? 1);
  if (!Number.isInteger(u) || u < 0 || u > 255) throw new Error(`Invalid Modbus unitId: ${unitId}`);
  return u;
}

function checkRange(addr, qty, maxQty) {
  const a = Number(addr);
  const q = Number(qty);
  if (!Number.isInteger(a) || a < 0 || a > 65535) throw new Error(`Invalid Modbus address: ${addr}`);
  if (!Number.isInteger(q) || q < 1 || q > maxQty) throw new Error(`Invalid Modbus quantity: ${qty} (1..${maxQty})`);
  return [a, q];
}

export class ModbusTcpClient {
  constructor({ host = '127.0.0.1', port = 502, unitId = 1, timeoutMs = 3000 } = {}) {
    this.host = host;
    this.port = Number(port);
    this.unitId = crcOrCheckUnit(unitId);
    this.timeoutMs = Number(timeoutMs);
    this.txId = 0;
    this.socket = null;
    this.rxBuf = Buffer.alloc(0);
    this.pending = new Map();
  }

  async connect() {
    if (this.socket && !this.socket.destroyed) return;
    await new Promise((resolve, reject) => {
      const sock = net.createConnection({ host: this.host, port: this.port });
      const timer = setTimeout(() => {
        sock.destroy();
        reject(new Error(`Modbus TCP connect timed out after ${this.timeoutMs} ms (${this.host}:${this.port})`));
      }, this.timeoutMs);

      sock.once('connect', () => {
        clearTimeout(timer);
        this.socket = sock;
        sock.on('data', (chunk) => this._onData(chunk));
        sock.on('error', (err) => this._failAll(err));
        sock.on('close', () => {
          this.socket = null;
          this._failAll(new Error('Modbus TCP connection closed'));
        });
        resolve();
      });
      sock.once('error', (err) => {
        clearTimeout(timer);
        reject(err);
      });
    });
  }

  close() {
    if (this.socket && !this.socket.destroyed) this.socket.destroy();
    this.socket = null;
    this.rxBuf = Buffer.alloc(0);
    this._failAll(new Error('Modbus TCP client closed'));
  }

  _failAll(err) {
    for (const [, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(err);
    }
    this.pending.clear();
  }

  _onData(chunk) {
    this.rxBuf = Buffer.concat([this.rxBuf, chunk]);
    while (this.rxBuf.length >= 7) {
      const proto = this.rxBuf.readUInt16BE(2);
      if (proto !== 0) {
        this._failAll(new Error(`Invalid Modbus MBAP protocol id: ${proto}`));
        this.close();
        return;
      }
      const pduLenWithUnit = this.rxBuf.readUInt16BE(4);
      const frameLen = 6 + pduLenWithUnit;
      if (this.rxBuf.length < frameLen) return;
      const frame = this.rxBuf.subarray(0, frameLen);
      this.rxBuf = this.rxBuf.subarray(frameLen);

      const txId = frame.readUInt16BE(0);
      const unitId = frame[6];
      const pdu = frame.subarray(7);
      const entry = this.pending.get(txId);
      if (!entry) continue;
      this.pending.delete(txId);
      clearTimeout(entry.timer);
      if (pdu.length === 0) {
        entry.reject(new Error('Empty Modbus PDU response'));
        continue;
      }
      const fc = pdu[0];
      if (fc & 0x80) {
        const exc = pdu[1] ?? 0;
        entry.reject(new Error(`Modbus exception 0x${exc.toString(16).padStart(2, '0')} on FC0x${(fc & 0x7f).toString(16).padStart(2, '0')}`));
        continue;
      }
      entry.resolve({ txId, unitId, pdu });
    }
  }

  async _transact(pdu, unitId = this.unitId) {
    await this.connect();
    const u = crcOrCheckUnit(unitId);
    this.txId = (this.txId + 1) & 0xffff;
    const txId = this.txId;
    const header = Buffer.allocUnsafe(7);
    header.writeUInt16BE(txId, 0);
    header.writeUInt16BE(0, 2); // protocol ID = 0
    header.writeUInt16BE(1 + pdu.length, 4);
    header[6] = u;
    const frame = Buffer.concat([header, pdu]);

    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(txId);
        reject(new Error(`Modbus TCP transaction ${txId} timed out after ${this.timeoutMs} ms`));
      }, this.timeoutMs);
      this.pending.set(txId, { resolve, reject, timer });
      this.socket.write(frame, (err) => {
        if (err) {
          clearTimeout(timer);
          this.pending.delete(txId);
          reject(err);
        }
      });
    });
  }

  async readBits(fc, address, quantity, unitId) {
    const [a, q] = checkRange(address, quantity, 2000);
    const req = Buffer.allocUnsafe(5);
    req[0] = fc;
    req.writeUInt16BE(a, 1);
    req.writeUInt16BE(q, 3);
    const { pdu } = await this._transact(req, unitId);
    const byteCount = pdu[1];
    if (pdu.length < 2 + byteCount) throw new Error('Truncated Modbus bit response');
    const out = [];
    for (let i = 0; i < q; i++) {
      out.push(Boolean((pdu[2 + (i >> 3)] >> (i & 7)) & 1));
    }
    return out;
  }

  readCoils(address, quantity = 1, unitId) { return this.readBits(0x01, address, quantity, unitId); }
  readDiscreteInputs(address, quantity = 1, unitId) { return this.readBits(0x02, address, quantity, unitId); }

  async readRegisters(fc, address, quantity, unitId) {
    const [a, q] = checkRange(address, quantity, 125);
    const req = Buffer.allocUnsafe(5);
    req[0] = fc;
    req.writeUInt16BE(a, 1);
    req.writeUInt16BE(q, 3);
    const { pdu } = await this._transact(req, unitId);
    const byteCount = pdu[1];
    if (byteCount !== q * 2 || pdu.length < 2 + byteCount) {
      throw new Error(`Invalid Modbus register byteCount=${byteCount} (expected ${q * 2})`);
    }
    const out = [];
    for (let i = 0; i < q; i++) out.push(pdu.readUInt16BE(2 + i * 2));
    return out;
  }

  readHoldingRegisters(address, quantity = 1, unitId) { return this.readRegisters(0x03, address, quantity, unitId); }
  readInputRegisters(address, quantity = 1, unitId) { return this.readRegisters(0x04, address, quantity, unitId); }

  async writeSingleCoil(address, value, unitId) {
    const [a] = checkRange(address, 1, 1);
    const req = Buffer.allocUnsafe(5);
    req[0] = 0x05;
    req.writeUInt16BE(a, 1);
    req.writeUInt16BE(value ? 0xff00 : 0x0000, 3);
    await this._transact(req, unitId);
    return true;
  }

  async writeSingleRegister(address, value, unitId) {
    const [a] = checkRange(address, 1, 1);
    const req = Buffer.allocUnsafe(5);
    req[0] = 0x06;
    req.writeUInt16BE(a, 1);
    req.writeUInt16BE(Number(value) & 0xffff, 3);
    await this._transact(req, unitId);
    return true;
  }

  async writeMultipleCoils(address, values, unitId) {
    if (!Array.isArray(values) || values.length === 0) throw new Error('values must be non-empty array');
    const [a, q] = checkRange(address, values.length, 1968);
    const byteCount = Math.ceil(q / 8);
    const req = Buffer.alloc(6 + byteCount);
    req[0] = 0x0f;
    req.writeUInt16BE(a, 1);
    req.writeUInt16BE(q, 3);
    req[5] = byteCount;
    for (let i = 0; i < q; i++) {
      if (values[i]) req[6 + (i >> 3)] |= 1 << (i & 7);
    }
    await this._transact(req, unitId);
    return true;
  }

  async writeMultipleRegisters(address, values, unitId) {
    if (!Array.isArray(values) || values.length === 0) throw new Error('values must be non-empty array');
    const [a, q] = checkRange(address, values.length, 123);
    const byteCount = q * 2;
    const req = Buffer.allocUnsafe(6 + byteCount);
    req[0] = 0x10;
    req.writeUInt16BE(a, 1);
    req.writeUInt16BE(q, 3);
    req[5] = byteCount;
    for (let i = 0; i < q; i++) req.writeUInt16BE(Number(values[i]) & 0xffff, 6 + i * 2);
    await this._transact(req, unitId);
    return true;
  }
}

// Parse compact Modbus tag addresses like "coil:0", "di:2", "hr:100", "ir:10", "hr32f:20", "hr32i:22".
export function parseModbusAddress(tag) {
  const m = /^(coil|di|hr|ir|hr16s|hr32i|hr32f):(\d+)$/i.exec(String(tag || '').trim());
  if (!m) throw new Error(`Invalid Modbus tag '${tag}' (expected coil|di|hr|ir|hr16s|hr32i|hr32f:<addr>)`);
  return { area: m[1].toLowerCase(), address: Number(m[2]) };
}

export async function runModbusSimPlan(plan, { clientFactory = (cfg) => new ModbusTcpClient(cfg) } = {}) {
  const m = /^modbus:\/\/([^:/]+)(?::(\d+))?(?:\/(\d+))?$/i.exec(String(plan.endpoint || ''));
  if (!m) throw new Error(`Invalid Modbus endpoint '${plan.endpoint}' (expected modbus://host:port[/unitId])`);
  const client = clientFactory({
    host: m[1],
    port: m[2] ? Number(m[2]) : 502,
    unitId: m[3] ? Number(m[3]) : Number(plan.unitId ?? 1),
    timeoutMs: Number(plan.timeoutMs ?? 3000),
  });
  const results = [];
  try {
    for (const c of plan.cases || []) {
      for (const [tag, val] of Object.entries(c.inputs || {})) {
        const { area, address } = parseModbusAddress(tag);
        if (area === 'coil') await client.writeSingleCoil(address, Boolean(val));
        else if (area === 'hr' || area === 'hr16s') await client.writeSingleRegister(address, Number(val) & 0xffff);
        else if (area === 'hr32i') {
          const buf = Buffer.allocUnsafe(4); buf.writeInt32BE(Number(val), 0);
          await client.writeMultipleRegisters(address, [buf.readUInt16BE(0), buf.readUInt16BE(2)]);
        } else if (area === 'hr32f') {
          const buf = Buffer.allocUnsafe(4); buf.writeFloatBE(Number(val), 0);
          await client.writeMultipleRegisters(address, [buf.readUInt16BE(0), buf.readUInt16BE(2)]);
        } else {
          throw new Error(`Area '${area}' is read-only for Modbus writes (${tag})`);
        }
      }
      if (Number(c.waitMs) > 0) await new Promise((r) => setTimeout(r, Number(c.waitMs)));
      const actuals = {};
      for (const a of c.assertions || []) {
        const { area, address } = parseModbusAddress(a.tag);
        if (area === 'coil') actuals[a.tag] = (await client.readCoils(address, 1))[0];
        else if (area === 'di') actuals[a.tag] = (await client.readDiscreteInputs(address, 1))[0];
        else if (area === 'hr') actuals[a.tag] = (await client.readHoldingRegisters(address, 1))[0];
        else if (area === 'hr16s') {
          const v = (await client.readHoldingRegisters(address, 1))[0];
          actuals[a.tag] = v >= 0x8000 ? v - 0x10000 : v;
        } else if (area === 'ir') actuals[a.tag] = (await client.readInputRegisters(address, 1))[0];
        else if (area === 'hr32i') {
          const r = await client.readHoldingRegisters(address, 2);
          const buf = Buffer.allocUnsafe(4); buf.writeUInt16BE(r[0], 0); buf.writeUInt16BE(r[1], 2);
          actuals[a.tag] = buf.readInt32BE(0);
        } else if (area === 'hr32f') {
          const r = await client.readHoldingRegisters(address, 2);
          const buf = Buffer.allocUnsafe(4); buf.writeUInt16BE(r[0], 0); buf.writeUInt16BE(r[1], 2);
          actuals[a.tag] = buf.readFloatBE(0);
        }
      }
      results.push({ name: c.name, actuals });
    }
  } finally {
    client.close();
  }
  return results;
}
