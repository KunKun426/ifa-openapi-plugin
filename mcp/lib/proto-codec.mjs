// Zero-dependency dynamic Protobuf wire + FileDescriptorProto codec (Node.js >= 18)
// Decodes descriptor bytes fetched from gRPC ServerReflection (or any FileDescriptorProto)
// and encodes/decodes arbitrary messages to/from plain JS objects at runtime.

const WIRE_VARINT = 0;
const WIRE_64BIT = 1;
const WIRE_LEN = 2;
const WIRE_32BIT = 5;

// FieldDescriptorProto.Type enum values
export const FIELD_TYPE = {
  DOUBLE: 1,
  FLOAT: 2,
  INT64: 3,
  UINT64: 4,
  INT32: 5,
  FIXED64: 6,
  FIXED32: 7,
  BOOL: 8,
  STRING: 9,
  GROUP: 10,
  MESSAGE: 11,
  BYTES: 12,
  UINT32: 13,
  ENUM: 14,
  SFIXED32: 15,
  SFIXED64: 16,
  SINT32: 17,
  SINT64: 18,
};

const TYPE_NAME = Object.fromEntries(
  Object.entries(FIELD_TYPE).map(([k, v]) => [v, k.toLowerCase()])
);

const PACKABLE_TYPES = new Set([
  FIELD_TYPE.DOUBLE, FIELD_TYPE.FLOAT, FIELD_TYPE.INT64, FIELD_TYPE.UINT64,
  FIELD_TYPE.INT32, FIELD_TYPE.FIXED64, FIELD_TYPE.FIXED32, FIELD_TYPE.BOOL,
  FIELD_TYPE.UINT32, FIELD_TYPE.ENUM, FIELD_TYPE.SFIXED32, FIELD_TYPE.SFIXED64,
  FIELD_TYPE.SINT32, FIELD_TYPE.SINT64,
]);

// ---------- Low-level Wire Reader ----------
export class WireReader {
  constructor(buf) {
    this.buf = buf;
    this.pos = 0;
    this.end = buf.length;
  }

  hasMore() {
    return this.pos < this.end;
  }

  readVarintBigInt() {
    let result = 0n;
    let shift = 0n;
    while (this.pos < this.end) {
      const b = this.buf[this.pos++];
      result |= BigInt(b & 0x7f) << shift;
      if ((b & 0x80) === 0) return result;
      shift += 7n;
      if (shift > 70n) throw new Error('Protobuf varint overflow');
    }
    throw new Error('Unexpected EOF reading protobuf varint');
  }

  readVarintNum() {
    return Number(BigInt.asIntN(64, this.readVarintBigInt()));
  }

  readUint32() {
    return Number(this.readVarintBigInt() & 0xffffffffn);
  }

  readInt32() {
    return Number(BigInt.asIntN(32, this.readVarintBigInt()));
  }

  readTag() {
    const raw = this.readUint32();
    return { fieldNumber: raw >>> 3, wireType: raw & 0x07 };
  }

  readBytes() {
    const len = Number(this.readVarintBigInt());
    if (len < 0 || this.pos + len > this.end) {
      throw new Error(`Unexpected EOF reading ${len} bytes at offset ${this.pos}`);
    }
    const slice = this.buf.subarray(this.pos, this.pos + len);
    this.pos += len;
    return slice;
  }

  readString() {
    return this.readBytes().toString('utf8');
  }

  readFixed32() {
    const v = this.buf.readUInt32LE(this.pos);
    this.pos += 4;
    return v;
  }

  readSFixed32() {
    const v = this.buf.readInt32LE(this.pos);
    this.pos += 4;
    return v;
  }

  readFloat() {
    const v = this.buf.readFloatLE(this.pos);
    this.pos += 4;
    return v;
  }

  readFixed64() {
    const v = this.buf.readBigUInt64LE(this.pos);
    this.pos += 8;
    return v;
  }

  readSFixed64() {
    const v = this.buf.readBigInt64LE(this.pos);
    this.pos += 8;
    return v;
  }

  readDouble() {
    const v = this.buf.readDoubleLE(this.pos);
    this.pos += 8;
    return v;
  }

  skip(wireType) {
    switch (wireType) {
      case WIRE_VARINT:
        this.readVarintBigInt();
        return;
      case WIRE_64BIT:
        this.pos += 8;
        return;
      case WIRE_LEN: {
        const len = Number(this.readVarintBigInt());
        this.pos += len;
        return;
      }
      case WIRE_32BIT:
        this.pos += 4;
        return;
      default:
        throw new Error(`Unsupported protobuf wire type: ${wireType}`);
    }
  }
}

// ---------- Low-level Wire Writer ----------
export class WireWriter {
  constructor() {
    this.chunks = [];
  }

  writeVarintBigInt(val) {
    let v = BigInt.asUintN(64, BigInt(val));
    const bytes = [];
    while (v >= 0x80n) {
      bytes.push(Number((v & 0x7fn) | 0x80n));
      v >>= 7n;
    }
    bytes.push(Number(v));
    this.chunks.push(Buffer.from(bytes));
  }

  writeTag(fieldNumber, wireType) {
    this.writeVarintBigInt((fieldNumber << 3) | wireType);
  }

  writeBytes(buf) {
    this.writeVarintBigInt(buf.length);
    if (buf.length > 0) this.chunks.push(buf);
  }

  writeString(str) {
    this.writeBytes(Buffer.from(String(str), 'utf8'));
  }

  writeFloat(val) {
    const b = Buffer.allocUnsafe(4);
    b.writeFloatLE(Number(val), 0);
    this.chunks.push(b);
  }

  writeFixed32(val) {
    const b = Buffer.allocUnsafe(4);
    b.writeUInt32LE(Number(val) >>> 0, 0);
    this.chunks.push(b);
  }

  writeSFixed32(val) {
    const b = Buffer.allocUnsafe(4);
    b.writeInt32LE(Number(val) | 0, 0);
    this.chunks.push(b);
  }

  writeDouble(val) {
    const b = Buffer.allocUnsafe(8);
    b.writeDoubleLE(Number(val), 0);
    this.chunks.push(b);
  }

  writeFixed64(val) {
    const b = Buffer.allocUnsafe(8);
    b.writeBigUInt64LE(BigInt.asUintN(64, BigInt(val)), 0);
    this.chunks.push(b);
  }

  writeSFixed64(val) {
    const b = Buffer.allocUnsafe(8);
    b.writeBigInt64LE(BigInt.asIntN(64, BigInt(val)), 0);
    this.chunks.push(b);
  }

  toBuffer() {
    return this.chunks.length === 1 ? this.chunks[0] : Buffer.concat(this.chunks);
  }
}

function zigzagEncode64(n) {
  const v = BigInt.asIntN(64, BigInt(n));
  return BigInt.asUintN(64, (v << 1n) ^ (v >> 63n));
}

function zigzagDecode64(n) {
  const v = BigInt.asUintN(64, BigInt(n));
  return (v >> 1n) ^ -(v & 1n);
}

function zigzagEncode32(n) {
  const v = Number(n) | 0;
  return BigInt(((v << 1) ^ (v >> 31)) >>> 0);
}

function zigzagDecode32(n) {
  const v = Number(BigInt.asUintN(32, BigInt(n)));
  return (v >>> 1) ^ -(v & 1);
}

function snakeToCamel(name) {
  return name.replace(/_([a-zA-Z0-9])/g, (_, ch) => ch.toUpperCase());
}

function normTypeName(name) {
  return name && name.startsWith('.') ? name.slice(1) : (name || '');
}

function formatInt64(big) {
  const minSafe = BigInt(Number.MIN_SAFE_INTEGER);
  const maxSafe = BigInt(Number.MAX_SAFE_INTEGER);
  if (big >= minSafe && big <= maxSafe) return Number(big);
  return big.toString();
}

// ---------- google.protobuf.FileDescriptorProto Decoder ----------
function decodeEnumValueDescriptor(buf) {
  const r = new WireReader(buf);
  const out = { name: '', number: 0 };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    if (fieldNumber === 1) out.name = r.readString();
    else if (fieldNumber === 2) out.number = r.readInt32();
    else r.skip(wireType);
  }
  return out;
}

function decodeEnumDescriptor(buf) {
  const r = new WireReader(buf);
  const out = { name: '', values: [] };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    if (fieldNumber === 1) out.name = r.readString();
    else if (fieldNumber === 2) out.values.push(decodeEnumValueDescriptor(r.readBytes()));
    else r.skip(wireType);
  }
  return out;
}

function decodeFieldDescriptor(buf) {
  const r = new WireReader(buf);
  const out = {
    name: '',
    number: 0,
    label: 1, // 1=optional, 2=required, 3=repeated
    type: 0,
    typeName: '',
    jsonName: '',
    oneofIndex: null,
    proto3Optional: false,
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.name = r.readString(); break;
      case 3: out.number = r.readInt32(); break;
      case 4: out.label = r.readInt32(); break;
      case 5: out.type = r.readInt32(); break;
      case 6: out.typeName = normTypeName(r.readString()); break;
      case 9: out.oneofIndex = r.readInt32(); break;
      case 10: out.jsonName = r.readString(); break;
      case 17: out.proto3Optional = r.readVarintBigInt() !== 0n; break;
      default: r.skip(wireType);
    }
  }
  if (!out.jsonName) out.jsonName = snakeToCamel(out.name);
  return out;
}

function decodeMessageOptions(buf) {
  const r = new WireReader(buf);
  const out = { mapEntry: false };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    if (fieldNumber === 7) out.mapEntry = r.readVarintBigInt() !== 0n;
    else r.skip(wireType);
  }
  return out;
}

function decodeDescriptorProto(buf) {
  const r = new WireReader(buf);
  const out = {
    name: '',
    fields: [],
    nestedTypes: [],
    enumTypes: [],
    oneofDecls: [],
    mapEntry: false,
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.name = r.readString(); break;
      case 2: out.fields.push(decodeFieldDescriptor(r.readBytes())); break;
      case 3: out.nestedTypes.push(decodeDescriptorProto(r.readBytes())); break;
      case 4: out.enumTypes.push(decodeEnumDescriptor(r.readBytes())); break;
      case 7: out.mapEntry = decodeMessageOptions(r.readBytes()).mapEntry; break;
      case 8: {
        const or = new WireReader(r.readBytes());
        let oName = '';
        while (or.hasMore()) {
          const t = or.readTag();
          if (t.fieldNumber === 1) oName = or.readString();
          else or.skip(t.wireType);
        }
        out.oneofDecls.push(oName);
        break;
      }
      default: r.skip(wireType);
    }
  }
  return out;
}

function decodeMethodDescriptor(buf) {
  const r = new WireReader(buf);
  const out = {
    name: '',
    inputType: '',
    outputType: '',
    clientStreaming: false,
    serverStreaming: false,
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.name = r.readString(); break;
      case 2: out.inputType = normTypeName(r.readString()); break;
      case 3: out.outputType = normTypeName(r.readString()); break;
      case 5: out.clientStreaming = r.readVarintBigInt() !== 0n; break;
      case 6: out.serverStreaming = r.readVarintBigInt() !== 0n; break;
      default: r.skip(wireType);
    }
  }
  return out;
}

function decodeServiceDescriptor(buf) {
  const r = new WireReader(buf);
  const out = { name: '', methods: [] };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    if (fieldNumber === 1) out.name = r.readString();
    else if (fieldNumber === 2) out.methods.push(decodeMethodDescriptor(r.readBytes()));
    else r.skip(wireType);
  }
  return out;
}

export function decodeFileDescriptorProto(buf) {
  const r = new WireReader(buf);
  const out = {
    name: '',
    package: '',
    dependencies: [],
    messageTypes: [],
    enumTypes: [],
    services: [],
    syntax: 'proto2',
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.name = r.readString(); break;
      case 2: out.package = r.readString(); break;
      case 3: out.dependencies.push(r.readString()); break;
      case 4: out.messageTypes.push(decodeDescriptorProto(r.readBytes())); break;
      case 5: out.enumTypes.push(decodeEnumDescriptor(r.readBytes())); break;
      case 6: out.services.push(decodeServiceDescriptor(r.readBytes())); break;
      case 12: out.syntax = r.readString() || 'proto2'; break;
      default: r.skip(wireType);
    }
  }
  return out;
}

// ---------- Schema Registry ----------
export class SchemaRegistry {
  constructor() {
    this.files = new Map();       // fileName -> FileDescriptorProto
    this.messages = new Map();    // fullName -> message descriptor
    this.enums = new Map();       // fullName -> enum descriptor (with byName, byNumber)
    this.services = new Map();    // fullName -> service descriptor
    this.methods = new Map();     // "ServiceFullName/MethodName" -> method descriptor
  }

  addFileDescriptorBytes(buf) {
    const fd = decodeFileDescriptorProto(buf);
    if (this.files.has(fd.name)) return fd;
    this.files.set(fd.name, fd);
    const pkg = fd.package ? `${fd.package}.` : '';
    const isProto3 = fd.syntax === 'proto3';

    for (const e of fd.enumTypes) this._registerEnum(pkg + e.name, e);
    for (const m of fd.messageTypes) this._registerMessage(pkg + m.name, m, isProto3);
    for (const s of fd.services) {
      const fullName = pkg + s.name;
      const methods = s.methods.map((mt) => ({ ...mt, service: fullName, fullName: `${fullName}/${mt.name}` }));
      const svc = { name: s.name, fullName, file: fd.name, methods };
      this.services.set(fullName, svc);
      for (const mt of methods) this.methods.set(mt.fullName, mt);
    }
    return fd;
  }

  _registerEnum(fullName, e) {
    const byName = new Map();
    const byNumber = new Map();
    for (const v of e.values) {
      byName.set(v.name, v.number);
      if (!byNumber.has(v.number)) byNumber.set(v.number, v.name);
    }
    this.enums.set(fullName, { name: e.name, fullName, values: e.values, byName, byNumber });
  }

  _registerMessage(fullName, m, isProto3) {
    const byNumber = new Map();
    const byName = new Map();
    const fields = m.fields.map((f) => {
      const fd = { ...f, isRepeated: f.label === 3, isMap: false };
      byNumber.set(fd.number, fd);
      byName.set(fd.name, fd);
      byName.set(fd.jsonName, fd);
      return fd;
    });
    const desc = {
      name: m.name,
      fullName,
      isProto3,
      mapEntry: m.mapEntry,
      fields,
      byNumber,
      byName,
    };
    this.messages.set(fullName, desc);
    for (const e of m.enumTypes) this._registerEnum(`${fullName}.${e.name}`, e);
    for (const n of m.nestedTypes) this._registerMessage(`${fullName}.${n.name}`, n, isProto3);
  }

  finalize() {
    for (const msg of this.messages.values()) {
      for (const f of msg.fields) {
        if (f.isRepeated && f.type === FIELD_TYPE.MESSAGE) {
          const target = this.messages.get(f.typeName);
          f.isMap = Boolean(target && target.mapEntry);
        }
      }
    }
  }

  listServices() {
    return [...this.services.values()].sort((a, b) => a.fullName.localeCompare(b.fullName));
  }

  listMethods(serviceName) {
    const svc = this.services.get(serviceName);
    if (!svc) return null;
    return svc.methods;
  }

  resolveMethod(spec) {
    if (this.methods.has(spec)) return this.methods.get(spec);
    // Allow short suffix matching like "IProjectService/Open"
    const matches = [...this.methods.values()].filter((m) => m.fullName.endsWith(`.${spec}`) || m.fullName === spec);
    if (matches.length === 1) return matches[0];
    if (matches.length > 1) {
      throw new Error(`Ambiguous RPC '${spec}': matches ${matches.map((m) => m.fullName).join(', ')}`);
    }
    throw new Error(`Unknown RPC '${spec}'. Check live services/methods first.`);
  }

  describeMessage(typeName, depth = 0, seen = new Set()) {
    const norm = normTypeName(typeName);
    const e = this.enums.get(norm);
    if (e) {
      return {
        kind: 'enum',
        name: e.fullName,
        values: e.values.map((v) => `${v.name}=${v.number}`),
      };
    }
    const m = this.messages.get(norm);
    if (!m) return { kind: 'unknown', name: norm };
    const fields = m.fields.map((f) => {
      const info = {
        number: f.number,
        name: f.jsonName || f.name,
        protoName: f.name,
        type: f.type === FIELD_TYPE.MESSAGE || f.type === FIELD_TYPE.ENUM
          ? f.typeName
          : (TYPE_NAME[f.type] || String(f.type)),
        repeated: f.isRepeated,
        map: f.isMap,
      };
      if (f.isMap) {
        const entry = this.messages.get(f.typeName);
        if (entry) {
          const kf = entry.byNumber.get(1);
          const vf = entry.byNumber.get(2);
          info.mapKey = kf ? (kf.typeName || TYPE_NAME[kf.type]) : 'unknown';
          info.mapValue = vf ? (vf.typeName || TYPE_NAME[vf.type]) : 'unknown';
        }
      } else if (depth < 2 && !seen.has(f.typeName) && (f.type === FIELD_TYPE.MESSAGE || f.type === FIELD_TYPE.ENUM)) {
        const nextSeen = new Set(seen);
        nextSeen.add(norm);
        info.detail = this.describeMessage(f.typeName, depth + 1, nextSeen);
      }
      return info;
    });
    return { kind: 'message', name: m.fullName, fields };
  }

  // ---------- Dynamic Encode ----------
  encodeMessage(typeName, obj) {
    const norm = normTypeName(typeName);
    const desc = this.messages.get(norm);
    if (!desc) throw new Error(`Unknown message type: ${norm}`);
    if (obj === null || obj === undefined) return Buffer.alloc(0);
    if (typeof obj !== 'object') throw new Error(`Expected object for message ${norm}`);

    const w = new WireWriter();
    for (const [key, value] of Object.entries(obj)) {
      if (value === undefined || value === null) continue;
      const field = desc.byName.get(key) || desc.fields.find((f) => f.name.toLowerCase() === key.toLowerCase() || f.jsonName.toLowerCase() === key.toLowerCase());
      if (!field) {
        throw new Error(`Unknown field '${key}' on message '${norm}'. Valid fields: ${desc.fields.map((f) => f.jsonName || f.name).join(', ')}`);
      }
      if (field.isMap) {
        if (typeof value !== 'object') throw new Error(`Map field '${key}' expects an object`);
        const entryDesc = this.messages.get(field.typeName);
        for (const [mk, mv] of Object.entries(value)) {
          const entryBuf = this.encodeMessage(entryDesc.fullName, { key: this._coerceMapKey(entryDesc.byNumber.get(1), mk), value: mv });
          w.writeTag(field.number, WIRE_LEN);
          w.writeBytes(entryBuf);
        }
      } else if (field.isRepeated) {
        if (!Array.isArray(value)) throw new Error(`Repeated field '${key}' expects an array`);
        for (const item of value) {
          this._encodeFieldValue(w, field, item, false);
        }
      } else {
        this._encodeFieldValue(w, field, value, desc.isProto3 && field.oneofIndex === null && !field.proto3Optional);
      }
    }
    return w.toBuffer();
  }

  _coerceMapKey(keyField, strKey) {
    if (!keyField) return strKey;
    if (keyField.type === FIELD_TYPE.BOOL) return strKey === 'true' || strKey === true;
    if (keyField.type === FIELD_TYPE.STRING) return strKey;
    return BigInt(strKey);
  }

  _encodeEnumValue(enumName, value) {
    const e = this.enums.get(enumName);
    if (typeof value === 'number') return value | 0;
    if (typeof value === 'string') {
      if (e && e.byName.has(value)) return e.byName.get(value);
      if (/^-?\d+$/.test(value.trim())) return parseInt(value.trim(), 10);
      const valid = e ? e.values.map((v) => v.name).join(', ') : '';
      throw new Error(`Invalid enum value '${value}' for ${enumName}. Valid: ${valid}`);
    }
    throw new Error(`Invalid enum value type for ${enumName}: ${typeof value}`);
  }

  _encodeFieldValue(w, field, value, skipDefault) {
    switch (field.type) {
      case FIELD_TYPE.DOUBLE:
        if (skipDefault && Number(value) === 0) return;
        w.writeTag(field.number, WIRE_64BIT);
        w.writeDouble(value);
        return;
      case FIELD_TYPE.FLOAT:
        if (skipDefault && Number(value) === 0) return;
        w.writeTag(field.number, WIRE_32BIT);
        w.writeFloat(value);
        return;
      case FIELD_TYPE.INT64:
        if (skipDefault && BigInt(value) === 0n) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(BigInt.asIntN(64, BigInt(value)));
        return;
      case FIELD_TYPE.UINT64:
        if (skipDefault && BigInt(value) === 0n) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(BigInt.asUintN(64, BigInt(value)));
        return;
      case FIELD_TYPE.INT32:
        if (skipDefault && (Number(value) | 0) === 0) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(BigInt.asIntN(64, BigInt(Number(value) | 0)));
        return;
      case FIELD_TYPE.UINT32:
        if (skipDefault && (Number(value) >>> 0) === 0) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(BigInt(Number(value) >>> 0));
        return;
      case FIELD_TYPE.FIXED64:
        if (skipDefault && BigInt(value) === 0n) return;
        w.writeTag(field.number, WIRE_64BIT);
        w.writeFixed64(value);
        return;
      case FIELD_TYPE.SFIXED64:
        if (skipDefault && BigInt(value) === 0n) return;
        w.writeTag(field.number, WIRE_64BIT);
        w.writeSFixed64(value);
        return;
      case FIELD_TYPE.FIXED32:
        if (skipDefault && (Number(value) >>> 0) === 0) return;
        w.writeTag(field.number, WIRE_32BIT);
        w.writeFixed32(value);
        return;
      case FIELD_TYPE.SFIXED32:
        if (skipDefault && (Number(value) | 0) === 0) return;
        w.writeTag(field.number, WIRE_32BIT);
        w.writeSFixed32(value);
        return;
      case FIELD_TYPE.SINT32:
        if (skipDefault && (Number(value) | 0) === 0) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(zigzagEncode32(value));
        return;
      case FIELD_TYPE.SINT64:
        if (skipDefault && BigInt(value) === 0n) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(zigzagEncode64(value));
        return;
      case FIELD_TYPE.BOOL: {
        const bv = Boolean(value);
        if (skipDefault && !bv) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(bv ? 1n : 0n);
        return;
      }
      case FIELD_TYPE.STRING: {
        const sv = String(value);
        if (skipDefault && sv.length === 0) return;
        w.writeTag(field.number, WIRE_LEN);
        w.writeString(sv);
        return;
      }
      case FIELD_TYPE.BYTES: {
        const buf = Buffer.isBuffer(value) ? value : Buffer.from(String(value), 'base64');
        if (skipDefault && buf.length === 0) return;
        w.writeTag(field.number, WIRE_LEN);
        w.writeBytes(buf);
        return;
      }
      case FIELD_TYPE.ENUM: {
        const ev = this._encodeEnumValue(field.typeName, value);
        if (skipDefault && ev === 0) return;
        w.writeTag(field.number, WIRE_VARINT);
        w.writeVarintBigInt(BigInt.asIntN(64, BigInt(ev)));
        return;
      }
      case FIELD_TYPE.MESSAGE: {
        const sub = this.encodeMessage(field.typeName, value);
        w.writeTag(field.number, WIRE_LEN);
        w.writeBytes(sub);
        return;
      }
      default:
        throw new Error(`Unsupported protobuf field type ${field.type} on ${field.name}`);
    }
  }

  // ---------- Dynamic Decode ----------
  decodeMessage(typeName, buf, includeDefaults = true) {
    const norm = normTypeName(typeName);
    const desc = this.messages.get(norm);
    if (!desc) throw new Error(`Unknown message type: ${norm}`);

    const result = {};
    if (includeDefaults) {
      for (const f of desc.fields) {
        const key = f.jsonName || f.name;
        if (f.isMap) result[key] = {};
        else if (f.isRepeated) result[key] = [];
        else if (f.oneofIndex === null && !f.proto3Optional && desc.isProto3) {
          const def = this._defaultValue(f);
          if (def !== undefined) result[key] = def;
        }
      }
    }

    const r = new WireReader(buf);
    while (r.hasMore()) {
      const { fieldNumber, wireType } = r.readTag();
      const field = desc.byNumber.get(fieldNumber);
      if (!field) {
        r.skip(wireType);
        continue;
      }
      const key = field.jsonName || field.name;

      if (field.isMap) {
        const raw = r.readBytes();
        const entry = this.decodeMessage(field.typeName, raw, true);
        if (!result[key]) result[key] = {};
        result[key][String(entry.key ?? '')] = entry.value;
        continue;
      }

      if (field.isRepeated && wireType === WIRE_LEN && PACKABLE_TYPES.has(field.type)) {
        const packed = new WireReader(r.readBytes());
        if (!result[key]) result[key] = [];
        while (packed.hasMore()) {
          result[key].push(this._decodeScalar(field, packed));
        }
        continue;
      }

      const val = field.type === FIELD_TYPE.MESSAGE
        ? this.decodeMessage(field.typeName, r.readBytes(), includeDefaults)
        : this._decodeScalar(field, r);

      if (field.isRepeated) {
        if (!result[key]) result[key] = [];
        result[key].push(val);
      } else {
        result[key] = val;
      }
    }
    return result;
  }

  _defaultValue(field) {
    switch (field.type) {
      case FIELD_TYPE.DOUBLE:
      case FIELD_TYPE.FLOAT:
      case FIELD_TYPE.INT32:
      case FIELD_TYPE.UINT32:
      case FIELD_TYPE.FIXED32:
      case FIELD_TYPE.SFIXED32:
      case FIELD_TYPE.SINT32:
        return 0;
      case FIELD_TYPE.INT64:
      case FIELD_TYPE.UINT64:
      case FIELD_TYPE.FIXED64:
      case FIELD_TYPE.SFIXED64:
      case FIELD_TYPE.SINT64:
        return 0;
      case FIELD_TYPE.BOOL:
        return false;
      case FIELD_TYPE.STRING:
      case FIELD_TYPE.BYTES:
        return '';
      case FIELD_TYPE.ENUM: {
        const e = this.enums.get(field.typeName);
        return (e && e.byNumber.get(0)) || 0;
      }
      case FIELD_TYPE.MESSAGE:
      default:
        return undefined;
    }
  }

  _decodeScalar(field, r) {
    switch (field.type) {
      case FIELD_TYPE.DOUBLE: return r.readDouble();
      case FIELD_TYPE.FLOAT: return r.readFloat();
      case FIELD_TYPE.INT64: return formatInt64(BigInt.asIntN(64, r.readVarintBigInt()));
      case FIELD_TYPE.UINT64: return formatInt64(BigInt.asUintN(64, r.readVarintBigInt()));
      case FIELD_TYPE.INT32: return r.readInt32();
      case FIELD_TYPE.UINT32: return r.readUint32();
      case FIELD_TYPE.FIXED64: return formatInt64(r.readFixed64());
      case FIELD_TYPE.SFIXED64: return formatInt64(r.readSFixed64());
      case FIELD_TYPE.FIXED32: return r.readFixed32();
      case FIELD_TYPE.SFIXED32: return r.readSFixed32();
      case FIELD_TYPE.SINT32: return zigzagDecode32(r.readVarintBigInt());
      case FIELD_TYPE.SINT64: return formatInt64(zigzagDecode64(r.readVarintBigInt()));
      case FIELD_TYPE.BOOL: return r.readVarintBigInt() !== 0n;
      case FIELD_TYPE.STRING: return r.readString();
      case FIELD_TYPE.BYTES: return r.readBytes().toString('base64');
      case FIELD_TYPE.ENUM: {
        const num = r.readInt32();
        const e = this.enums.get(field.typeName);
        return (e && e.byNumber.get(num)) ?? num;
      }
      default:
        throw new Error(`Unsupported protobuf scalar type ${field.type}`);
    }
  }
}

// ---------- Helpers for ServerReflection ----------
export function encodeReflectionListServices() {
  const w = new WireWriter();
  w.writeTag(7, WIRE_LEN); // list_services
  w.writeString('*');
  return w.toBuffer();
}

export function encodeReflectionFileContainingSymbol(symbol) {
  const w = new WireWriter();
  w.writeTag(4, WIRE_LEN); // file_containing_symbol
  w.writeString(symbol);
  return w.toBuffer();
}

export function encodeReflectionFileByFilename(filename) {
  const w = new WireWriter();
  w.writeTag(3, WIRE_LEN); // file_by_filename
  w.writeString(filename);
  return w.toBuffer();
}

export function decodeReflectionResponse(buf) {
  const r = new WireReader(buf);
  const out = { services: [], fileDescriptors: [], error: null };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    if (fieldNumber === 4) {
      // FileDescriptorResponse: repeated bytes file_descriptor_proto = 1
      const fr = new WireReader(r.readBytes());
      while (fr.hasMore()) {
        const ft = fr.readTag();
        if (ft.fieldNumber === 1) out.fileDescriptors.push(fr.readBytes());
        else fr.skip(ft.wireType);
      }
    } else if (fieldNumber === 6) {
      // ListServiceResponse: repeated ServiceResponse service = 1 (string name = 1)
      const lr = new WireReader(r.readBytes());
      while (lr.hasMore()) {
        const lt = lr.readTag();
        if (lt.fieldNumber === 1) {
          const sr = new WireReader(lr.readBytes());
          while (sr.hasMore()) {
            const st = sr.readTag();
            if (st.fieldNumber === 1) out.services.push(sr.readString());
            else sr.skip(st.wireType);
          }
        } else {
          lr.skip(lt.wireType);
        }
      }
    } else if (fieldNumber === 7) {
      // ErrorResponse: int32 error_code = 1; string error_message = 2;
      const er = new WireReader(r.readBytes());
      const err = { code: 0, message: '' };
      while (er.hasMore()) {
        const et = er.readTag();
        if (et.fieldNumber === 1) err.code = er.readInt32();
        else if (et.fieldNumber === 2) err.message = er.readString();
        else er.skip(et.wireType);
      }
      out.error = err;
    } else {
      r.skip(wireType);
    }
  }
  return out;
}
