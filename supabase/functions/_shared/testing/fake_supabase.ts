// Minimal in-memory stand-in for the supabase-js client, for unit tests only.
// Supports: rpc(name, args) via handlers; from(table).select/insert/upsert/update/
// delete/eq/maybeSingle/order/range chains, recording every call.
// deno-lint-ignore-file no-explicit-any

export type RpcHandler = (args: any, call: number) => { data?: any; error?: any } | Promise<{ data?: any; error?: any }>;

// deno-lint-ignore no-this-alias
export class FakeSupabase {
  rpcCalls: { name: string; args: any }[] = [];
  tableCalls: { table: string; op: string; payload?: any; opts?: any; filters: [string, unknown][] }[] = [];
  tables = new Map<string, any[]>();
  tableErrors = new Map<string, { op: string; error: any }[]>();
  private rpcCount = new Map<string, number>();
  constructor(public rpcHandlers: Record<string, RpcHandler> = {}) {}

  async rpc(name: string, args: any) {
    this.rpcCalls.push({ name, args });
    const n = (this.rpcCount.get(name) ?? 0) + 1;
    this.rpcCount.set(name, n);
    const h = this.rpcHandlers[name];
    if (!h) return { data: null, error: { code: "PGRST202", message: `Could not find the function public.${name}` } };
    const r = await h(args, n);
    return { data: r.data ?? null, error: r.error ?? null };
  }

  /** Make the next `op` on `table` fail with `error` (FIFO). */
  failNext(table: string, op: string, error: any) {
    const list = this.tableErrors.get(table) ?? [];
    list.push({ op, error });
    this.tableErrors.set(table, list);
  }

  from(table: string) {
    const self = this;
    const q: any = { op: "select", payload: undefined, opts: undefined, filters: [] as [string, unknown][] };
    const exec = () => {
      self.tableCalls.push({ table, op: q.op, payload: q.payload, opts: q.opts, filters: q.filters });
      const errs = self.tableErrors.get(table) ?? [];
      const i = errs.findIndex((e) => e.op === q.op);
      if (i >= 0) { const [e] = errs.splice(i, 1); return { data: null, error: e.error }; }
      const rows = self.tables.get(table) ?? [];
      if (q.op === "insert" || q.op === "upsert") {
        for (const r of Array.isArray(q.payload) ? q.payload : [q.payload]) rows.push(r);
        self.tables.set(table, rows);
        return { data: null, error: null };
      }
      const match = rows.filter((r) => q.filters.every(([k, v]: [string, unknown]) => r[k] === v));
      return { data: match, error: null };
    };
    const chain: any = {
      select() { return chain; },
      insert(p: any) { q.op = "insert"; q.payload = p; return chain; },
      upsert(p: any, o?: any) { q.op = "upsert"; q.payload = p; q.opts = o; return chain; },
      update(p: any) { q.op = "update"; q.payload = p; return chain; },
      delete() { q.op = "delete"; return chain; },
      eq(k: string, v: unknown) { q.filters.push([k, v]); return chain; },
      in() { return chain; }, order() { return chain; }, limit() { return chain; },
      range() { return Promise.resolve(exec()); },
      maybeSingle() { const r = exec(); return Promise.resolve({ data: r.data?.[0] ?? null, error: r.error }); },
      single() { const r = exec(); return Promise.resolve({ data: r.data?.[0] ?? null, error: r.error }); },
      then(res: any, rej: any) { return Promise.resolve(exec()).then(res, rej); },
    };
    return chain;
  }
}
