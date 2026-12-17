import { merge3, deepEqual, pickBase, mergeNoBase, possibleShortfall } from "./merge_reference.ts";
const vectors = JSON.parse(await Deno.readTextFile(new URL("./vectors.json", import.meta.url)));
const boot = JSON.parse(await Deno.readTextFile(new URL("./bootstrap_vectors.json", import.meta.url)));
for (const v of vectors) {
  Deno.test(`merge: ${v.name}`, () => {
    const got = merge3(v.base ?? undefined, v.local, v.server);
    if (!deepEqual(got, v.expected)) throw new Error(`got ${JSON.stringify(got)}\nexpected ${JSON.stringify(v.expected)}`);
  });
}
Deno.test("merge is idempotent once agreed", () => {
  for (const v of vectors) {
    const m = merge3(v.base ?? undefined, v.local, v.server);
    if (!deepEqual(merge3(v.server, m, v.server), m)) throw new Error(v.name);
  }
});
/** First sync: base = newest candidate the local profile has absorbed; else no-base merge. */
export function bootstrap(local: unknown, candidates: { version: number; state: unknown }[]) {
  const server = [...candidates].sort((a, b) => b.version - a.version)[0].state;
  const base = pickBase(local, candidates);
  return base
    ? { baseVersion: base.version, merged: merge3(base.state, local, server), shortfall: {} }
    : { baseVersion: null, merged: mergeNoBase(local, server), shortfall: possibleShortfall(local, server) };
}
for (const v of boot) {
  Deno.test(`first sync: ${v.name}`, () => {
    const r = bootstrap(v.local, v.candidates);
    if (r.baseVersion !== v.expectedBaseVersion) throw new Error(`base ${r.baseVersion} expected ${v.expectedBaseVersion}`);
    if (!deepEqual(r.merged, v.expected)) throw new Error(`got ${JSON.stringify(r.merged)}\nexpected ${JSON.stringify(v.expected)}`);
    if (v.expectedShortfall && !deepEqual(r.shortfall, v.expectedShortfall)) throw new Error(`shortfall ${JSON.stringify(r.shortfall)}`);
  });
}
