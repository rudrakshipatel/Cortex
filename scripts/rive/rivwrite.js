// Minimal, spec-faithful .riv (Rive runtime format 7.x) serializer.
//
// Format (confirmed against rive-app/rive-runtime @ main):
//   "RIVE" | varuint major | varuint minor | varuint fileId
//   ToC: varuint propertyKey ... 0   then ceil(n/4) x uint32-LE bitfields,
//        2 bits per key, ONLY 4 keys per uint32 (runtime_header.hpp resets at bit 8).
//   Objects: varuint typeKey | (varuint propKey | value)* | 0
// Field ids: uint=0 string=1 double=2 color=3 bool=4 (stored &3 -> aliases uint)
const { byName } = require('./registry');

const FIELD_ID = {
  uint: 0, Id: 0, uint64: 0, String: 1, string: 1, Bytes: 1, bytes: 1,
  double: 2, Color: 3, color: 3, bool: 4,
};

class Buf {
  constructor() { this.chunks = []; }
  byte(b) { this.chunks.push(Buffer.from([b & 0xff])); return this; }
  raw(b) { this.chunks.push(Buffer.from(b)); return this; }
  varuint(v) {
    let n = Number(v);
    if (n < 0) n = n >>> 0;              // -1 -> 0xFFFFFFFF
    const out = [];
    do { let b = n & 0x7f; n = Math.floor(n / 128); if (n > 0) b |= 0x80; out.push(b); } while (n > 0);
    this.chunks.push(Buffer.from(out));
    return this;
  }
  f32(v) { const b = Buffer.allocUnsafe(4); b.writeFloatLE(v, 0); this.chunks.push(b); return this; }
  u32(v) { const b = Buffer.allocUnsafe(4); b.writeUInt32LE(v >>> 0, 0); this.chunks.push(b); return this; }
  str(s) { const b = Buffer.from(s, 'utf8'); this.varuint(b.length); this.chunks.push(b); return this; }
  bytes(b) { const buf = Buffer.from(b); this.varuint(buf.length); this.chunks.push(buf); return this; }
  done() { return Buffer.concat(this.chunks); }
}

// varuint-encoded index blob (Mesh.triangleIndexBytes is read with readVarUintAs<uint16_t>)
function varuintArray(nums) {
  const b = new Buf();
  for (const n of nums) b.varuint(n);
  return b.done();
}

class RivFile {
  constructor({ major = 7, minor = 2, fileId = 0 } = {}) {
    this.major = major; this.minor = minor; this.fileId = fileId;
    this.objects = [];        // { def, props:[{key,fieldId,type,value}] }
    this.nextArtboardIndex = null;  // set when the artboard is added
  }

  // Objects that the ArtboardImporter collects into artboard->m_Objects,
  // i.e. anything resolvable by index: all Components, plus KeyFrameInterpolators
  // (KeyFrameInterpolator::import calls addComponent explicitly).
  static _isArtboardObject(def) {
    return def.chain.includes('Component') || def.chain.includes('KeyFrameInterpolator');
  }

  add(typeName, props = {}, opts = {}) {
    const def = byName.get(typeName);
    if (!def) throw new Error(`unknown Rive type: ${typeName}`);

    const encoded = [];
    for (const [name, value] of Object.entries(props)) {
      if (value === undefined || value === null) continue;
      const p = def.props.get(name);
      if (!p) {
        throw new Error(`${typeName} has no runtime property "${name}" ` +
          `(available: ${[...def.props.keys()].join(', ')})`);
      }
      const fieldId = FIELD_ID[p.type] !== undefined ? FIELD_ID[p.type] : 0;
      encoded.push({ key: p.key, fieldId, type: p.type, value, name });
    }

    const obj = { def, typeName, props: encoded, abIndex: null, label: opts.label || props.name };
    if (RivFile._isArtboardObject(def)) {
      if (typeName === 'Artboard') {
        if (this.nextArtboardIndex !== null) throw new Error('only one artboard supported');
        obj.abIndex = 0; this.nextArtboardIndex = 1;
      } else if (this.nextArtboardIndex !== null) {
        obj.abIndex = this.nextArtboardIndex++;
      }
    }
    this.objects.push(obj);
    return obj;
  }

  serialize() {
    // --- collect ToC: every property key written, with its field id
    const keyToField = new Map();
    for (const o of this.objects) {
      for (const p of o.props) {
        const prev = keyToField.get(p.key);
        if (prev !== undefined && prev !== p.fieldId) {
          throw new Error(`property key ${p.key} used with two field types`);
        }
        keyToField.set(p.key, p.fieldId);
      }
    }
    const keys = [...keyToField.keys()].sort((a, b) => a - b);

    const b = new Buf();
    b.raw(Buffer.from('RIVE', 'ascii'));
    b.varuint(this.major).varuint(this.minor).varuint(this.fileId);
    for (const k of keys) b.varuint(k);
    b.varuint(0);
    // 2 bits per key, 4 keys per uint32 (bits 0..7); remaining 24 bits unused.
    for (let i = 0; i < keys.length; i += 4) {
      let word = 0;
      for (let j = 0; j < 4 && i + j < keys.length; j++) {
        word |= (keyToField.get(keys[i + j]) & 3) << (j * 2);
      }
      b.u32(word);
    }

    for (const o of this.objects) {
      b.varuint(o.def.typeKey);
      for (const p of o.props) {
        b.varuint(p.key);
        switch (p.type) {
          case 'double': b.f32(p.value); break;
          case 'Color': case 'color': b.u32(p.value); break;
          case 'String': case 'string': b.str(p.value); break;
          case 'Bytes': case 'bytes': b.bytes(p.value); break;
          case 'bool': b.byte(p.value ? 1 : 0); break;
          default: b.varuint(p.value); break;   // uint / Id / enums
        }
      }
      b.varuint(0);
    }
    return b.done();
  }

  // Human-readable dump of the artboard object table, for debugging index refs.
  dumpIndices() {
    return this.objects.filter(o => o.abIndex !== null)
      .map(o => `${String(o.abIndex).padStart(4)}  ${o.typeName}${o.label ? ' "' + o.label + '"' : ''}`)
      .join('\n');
  }
}

module.exports = { RivFile, Buf, varuintArray, FIELD_ID };
