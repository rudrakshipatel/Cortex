// Builds a resolved Rive core registry from rive-runtime/dev/defs/*.json
const fs = require('fs');
const path = require('path');

const DEFS = path.join(__dirname, 'rive-runtime', 'dev', 'defs');

function walk(dir, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, out);
    else if (e.name.endsWith('.json')) out.push(p);
  }
  return out;
}

// Prefer the upstream defs when present; otherwise fall back to the snapshot
// checked in beside this file (see README for how to refresh it).
const SNAPSHOT = path.join(__dirname, 'registry.json');
const HAVE_DEFS = fs.existsSync(DEFS);

const byRel = new Map();   // 'animation/keyed_object.json' -> def
if (HAVE_DEFS) {
  for (const f of walk(DEFS)) {
    const rel = path.relative(DEFS, f).split(path.sep).join('/');
    byRel.set(rel, JSON.parse(fs.readFileSync(f, 'utf8')));
  }
}

// 'extends' values are relative-ish paths; resolve against the referrer's dir then root.
function lookup(ref, fromRel) {
  if (byRel.has(ref)) return ref;
  const dir = path.posix.dirname(fromRel);
  const cand = path.posix.normalize(path.posix.join(dir, ref));
  if (byRel.has(cand)) return cand;
  // last resort: match on basename
  const base = path.posix.basename(ref);
  for (const k of byRel.keys()) if (path.posix.basename(k) === base) return k;
  return null;
}

// Resolve full property set (own + inherited + mixins), runtime-only.
const cache = new Map();
function resolve(rel) {
  if (cache.has(rel)) return cache.get(rel);
  const def = byRel.get(rel);
  if (!def) throw new Error('no def ' + rel);
  const props = new Map();
  const chain = [];
  for (const parentRef of [...(def.mixins || []), ...(def.extends ? [def.extends] : [])]) {
    const pr = lookup(parentRef, rel);
    if (pr) {
      const p = resolve(pr);
      for (const [k, v] of p.props) props.set(k, v);
      chain.push(...p.chain);
    }
  }
  for (const [name, p] of Object.entries(def.properties || {})) {
    if (p.runtime === false) continue;               // editor-only, never serialize
    props.set(name, {
      name,
      key: p.key.int,
      type: (p.typeRuntime || p.type),
      initialValue: p.initialValueRuntime !== undefined ? p.initialValueRuntime : p.initialValue,
      encoded: p.encoded,
    });
  }
  chain.push(def.name);
  const out = { rel, name: def.name, typeKey: def.key ? def.key.int : null, props, chain };
  cache.set(rel, out);
  return out;
}

const byName = new Map();
if (HAVE_DEFS) {
  for (const rel of byRel.keys()) {
    const r = resolve(rel);
    if (r.typeKey != null) byName.set(r.name, r);
  }
} else {
  const snap = JSON.parse(fs.readFileSync(SNAPSHOT, 'utf8'));
  for (const [name, r] of Object.entries(snap)) {
    byName.set(name, { ...r, props: new Map(Object.entries(r.props)) });
  }
}

// Write the snapshot for the types actually needed to build the file.
function writeSnapshot(names, file = SNAPSHOT) {
  const out = {};
  for (const n of names) {
    const r = byName.get(n);
    if (!r) throw new Error('cannot snapshot unknown type ' + n);
    out[n] = { name: r.name, typeKey: r.typeKey, chain: r.chain,
               props: Object.fromEntries(r.props) };
  }
  fs.writeFileSync(file, JSON.stringify(out, null, 1));
  return Object.keys(out).length;
}

// Field type id used in the ToC bitfield (2 bits => bool(4) aliases to uint(0)).
const FIELD = { uint: 0, string: 1, double: 2, Color: 3, color: 3, bool: 4, Bytes: 1, bytes: 1, Id: 0, uint64: 0 };
function fieldIdOf(type) {
  if (type in FIELD) return FIELD[type];
  if (/^List</.test(type)) return 0;
  return 0; // enums / ids serialize as varuint
}

module.exports = { byName, byRel, resolve, fieldIdOf, writeSnapshot };

if (require.main === module) {
  const want = process.argv.slice(2);
  for (const w of want) {
    const r = byName.get(w);
    if (!r) { console.log(`!! ${w} NOT FOUND`); continue; }
    console.log(`\n=== ${r.name}  typeKey=${r.typeKey}  (${r.rel})`);
    console.log('    chain:', r.chain.join(' > '));
    for (const p of r.props.values()) {
      console.log(`    ${String(p.key).padStart(4)}  ${p.name.padEnd(26)} ${p.type.padEnd(12)} init=${p.initialValue}`);
    }
  }
}
