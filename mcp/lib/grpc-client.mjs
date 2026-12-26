// Zero-dependency HTTP/2 gRPC client with ServerReflection for Inovance iFA Evolution.
// Uses only Node.js built-ins (http2) — no vendor DLLs, no PowerShell 7, no npm install.

import http2 from 'node:http2';
import {
  SchemaRegistry,
  encodeReflectionListServices,
  encodeReflectionFileContainingSymbol,
  encodeReflectionFileByFilename,
  decodeReflectionResponse,
} from './proto-codec.mjs';

const REFLECTION_PATH = '/grpc.reflection.v1alpha.ServerReflection/ServerReflectionInfo';

export function frameGrpcMessage(payload) {
  const buf = Buffer.allocUnsafe(5 + payload.length);
  buf[0] = 0; // uncompressed
  buf.writeUInt32BE(payload.length, 1);
  if (payload.length > 0) payload.copy(buf, 5);
  return buf;
}

export function unframeGrpcMessages(raw) {
  const messages = [];
  let offset = 0;
  while (offset + 5 <= raw.length) {
    const compressed = raw[offset];
    if (compressed !== 0) {
      throw new Error(`Compressed gRPC frames are not supported (flag=${compressed})`);
    }
    const len = raw.readUInt32BE(offset + 1);
    if (offset + 5 + len > raw.length) {
      throw new Error(`Truncated gRPC frame: need ${len} bytes at offset ${offset}`);
    }
    messages.push(raw.subarray(offset + 5, offset + 5 + len));
    offset += 5 + len;
  }
  return messages;
}

export class GrpcError extends Error {
  constructor(status, message, path) {
    super(`gRPC error ${status} on ${path}: ${message}`);
    this.name = 'GrpcError';
    this.grpcStatus = Number(status);
    this.grpcMessage = message;
    this.rpcPath = path;
  }
}

export class IfaGrpcClient {
  constructor({ endpoint = 'http://127.0.0.1:9000', defaultTimeoutMs = 30000 } = {}) {
    this.endpoint = endpoint;
    this.defaultTimeoutMs = defaultTimeoutMs;
    this.session = null;
    this.registry = null;
    this.liveServices = [];
    this.reflectionLoadedAt = 0;
  }

  _getSession() {
    if (this.session && !this.session.closed && !this.session.destroyed) {
      return this.session;
    }
    const sess = http2.connect(this.endpoint);
    sess.on('error', () => {
      if (this.session === sess) this.session = null;
    });
    sess.on('close', () => {
      if (this.session === sess) this.session = null;
    });
    this.session = sess;
    return sess;
  }

  close() {
    if (this.session && !this.session.destroyed) {
      this.session.close();
    }
    this.session = null;
  }

  async _rawCall(path, payload, timeoutMs = this.defaultTimeoutMs, { isStream = false, allowRetry = true } = {}) {
    try {
      return await this._rawCallOnce(path, payload, timeoutMs);
    } catch (err) {
      const transient = err && !err.isTimeout && !(err instanceof GrpcError) &&
        (err.code === 'ECONNRESET' || err.code === 'ERR_HTTP2_INVALID_SESSION' || err.code === 'ERR_HTTP2_SESSION_ERROR' || err.code === 'EPIPE');
      if (allowRetry && transient && !isStream) {
        this.close();
        return this._rawCallOnce(path, payload, timeoutMs);
      }
      throw err;
    }
  }

  _rawCallOnce(path, payload, timeoutMs) {
    return new Promise((resolve, reject) => {
      const sess = this._getSession();
      let settled = false;
      const done = (fn, val) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        fn(val);
      };

      const req = sess.request({
        ':method': 'POST',
        ':path': path,
        'content-type': 'application/grpc',
        'te': 'trailers',
        'grpc-timeout': `${Math.max(1000, Math.ceil(timeoutMs))}m`,
      });

      const timer = setTimeout(() => {
        req.close(http2.constants.NGHTTP2_CANCEL);
        const e = new Error(`gRPC call timed out after ${timeoutMs} ms on ${path}`);
        e.isTimeout = true;
        done(reject, e);
      }, timeoutMs);

      let headers = {};
      let trailers = {};
      const chunks = [];

      req.on('response', (h) => { headers = h; });
      req.on('data', (c) => { chunks.push(c); });
      req.on('trailers', (t) => { trailers = t; });
      req.on('error', (err) => done(reject, err));
      req.on('end', () => {
        const statusStr = trailers['grpc-status'] ?? headers['grpc-status'] ?? '0';
        const status = Number(statusStr);
        const rawMsg = trailers['grpc-message'] ?? headers['grpc-message'] ?? '';
        const msg = rawMsg ? decodeURIComponent(String(rawMsg)) : '';
        if (status !== 0) {
          done(reject, new GrpcError(status, msg, path));
          return;
        }
        try {
          const msgs = unframeGrpcMessages(Buffer.concat(chunks));
          done(resolve, msgs);
        } catch (err) {
          done(reject, err);
        }
      });

      req.end(frameGrpcMessage(payload));
    });
  }

  async _reflect(payload, timeoutMs = 10000) {
    const msgs = await this._rawCall(REFLECTION_PATH, payload, timeoutMs, { isStream: true });
    if (!msgs.length) throw new Error('Empty ServerReflection response');
    const resp = decodeReflectionResponse(msgs[0]);
    if (resp.error) {
      throw new Error(`ServerReflection error ${resp.error.code}: ${resp.error.message}`);
    }
    return resp;
  }

  async loadSchema({ force = false } = {}) {
    if (this.registry && !force) return this.registry;
    const reg = new SchemaRegistry();
    const listResp = await this._reflect(encodeReflectionListServices());
    this.liveServices = listResp.services.slice().sort();

    const loadedFiles = new Set();
    const queue = [];

    for (const svc of this.liveServices) {
      if (svc.startsWith('grpc.reflection.')) continue;
      const resp = await this._reflect(encodeReflectionFileContainingSymbol(svc));
      for (const fdb of resp.fileDescriptors) {
        const fd = reg.addFileDescriptorBytes(fdb);
        loadedFiles.add(fd.name);
        for (const dep of fd.dependencies) queue.push(dep);
      }
    }

    // Recursively resolve any transitive proto dependencies not already included
    while (queue.length > 0) {
      const dep = queue.shift();
      if (loadedFiles.has(dep)) continue;
      loadedFiles.add(dep);
      try {
        const resp = await this._reflect(encodeReflectionFileByFilename(dep));
        for (const fdb of resp.fileDescriptors) {
          const fd = reg.addFileDescriptorBytes(fdb);
          loadedFiles.add(fd.name);
          for (const sub of fd.dependencies) {
            if (!loadedFiles.has(sub)) queue.push(sub);
          }
        }
      } catch {
        // Well-known types (e.g. google/protobuf/timestamp.proto) may not be served individually
      }
    }

    reg.finalize();
    this.registry = reg;
    this.reflectionLoadedAt = Date.now();
    return reg;
  }

  async health() {
    const t0 = Date.now();
    await this.loadSchema({ force: true });
    return {
      ok: true,
      endpoint: this.endpoint,
      liveServices: this.liveServices,
      methodCount: this.registry.methods.size,
      messageCount: this.registry.messages.size,
      enumCount: this.registry.enums.size,
      reflectionMs: Date.now() - t0,
    };
  }

  async call(methodSpec, body = {}, { timeoutMs = this.defaultTimeoutMs, allowRetry = false } = {}) {
    const reg = await this.loadSchema();
    const method = reg.resolveMethod(methodSpec);
    const reqBytes = reg.encodeMessage(method.inputType, body);
    const path = `/${method.service}/${method.name}`;
    const msgs = await this._rawCall(path, reqBytes, timeoutMs, { allowRetry });
    const respBytes = msgs[0] ?? Buffer.alloc(0);
    return reg.decodeMessage(method.outputType, respBytes, true);
  }
}
