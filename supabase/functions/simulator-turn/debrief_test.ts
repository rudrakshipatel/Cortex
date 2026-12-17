// Debrief idempotency / background generation (Phase 2 · items 5 + 8).
// The fake DB mirrors sim_debrief_claim / sim_debrief_finish (whose SQL is tested
// in supabase/tests/sql/migrations_test.sql).
//   deno test --no-check simulator-turn/debrief_test.ts
// deno-lint-ignore-file no-explicit-any
import { runDebrief, debriefStatus, debriefWait, type DebriefCtx } from "./debrief.ts";
import { FakeSupabase } from "../_shared/testing/fake_supabase.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }
debriefWait.totalMs = 3000; debriefWait.pollMs = 20;

function fakeDb(withMigration = true) {
  const row: any = { id: "e1", status: "active", debrief_status: null, debrief_started_at: 0, debrief_report: null };
  const handlers: Record<string, any> = withMigration ? {
    sim_debrief_claim: (a: any) => {
      if (row.debrief_status === "processing" && Date.now() - row.debrief_started_at < 150_000) return { data: { claimed: false, status: "processing" } };
      if (row.debrief_status === "complete" || (row.debrief_status === "partial" && a.p_mode !== "complete")) {
        return { data: { claimed: false, status: row.debrief_status, report: row.debrief_report } };
      }
      const previous = row.debrief_status;
      row.debrief_status = "processing"; row.debrief_started_at = Date.now();
      return { data: { claimed: true, status: "processing", previous, report: row.debrief_report } };
    },
    sim_debrief_finish: (a: any) => { row.debrief_status = a.p_status; if (a.p_report) row.debrief_report = a.p_report; return { data: null }; },
    credits_charge_once: () => ({ data: { total: 10 } }),
  } : { credits_charge: () => ({ data: { total: 10 } }) };
  const db = new FakeSupabase(handlers);
  // service.from("simulator_encounters") reads the live row
  db.tables.set("simulator_encounters", [row]);
  return { db, row };
}

function fakeOrch(opts: { pending?: string[]; delayMs?: number; failEnd?: number; failComplete?: boolean } = {}) {
  const o: any = {
    ended: false, endCalls: 0, completeCalls: 0, pending: opts.pending ?? [],
    snapshot: () => ({ status: o.ended ? "ended" : "history" }),
    async end() {
      o.endCalls++;
      await new Promise((r) => setTimeout(r, opts.delayMs ?? 0));
      if (opts.failEnd && o.endCalls <= opts.failEnd) throw new Error("model exploded");
      o.ended = true;
      return { evaluation: { overall: 70 }, pending: [...o.pending] };
    },
    async completeDebrief() {
      o.completeCalls++;
      await Promise.resolve();
      if (opts.failComplete) throw new Error("still down");
      if (!o.pending.length) return null;
      o.pending = [];
      return { evaluation: { overall: 72 }, pending: [] };
    },
  };
  return o;
}

const ctx = (db: any, orch: any, over: Partial<DebriefCtx> = {}): DebriefCtx => ({
  service: db, orch, modelCalls: [{ role: "evaluation", spec: { provider: "gemini", model: "gemini-2.5-flash" }, ok: true, latencyMs: 1, usage: { inputTokens: 100, outputTokens: 10 } } as any],
  userId: "u1", encounterId: "e1", gate: { charge: true }, logCtx: {}, mode: "end", background: false, ...over,
});
const resp = async (r: Response) => (await r.json()).response;
const charges = (db: FakeSupabase) => db.rpcCalls.filter((c) => c.name.startsWith("credits_charge")).length;

Deno.test("end (sync): generated once, stored, charged once; a repeat returns the stored report", async () => {
  const { db, row } = fakeDb(); const orch = fakeOrch();
  const a = await resp(await runDebrief(ctx(db, orch)));
  assert(a.debrief_status === "complete" && a.report.evaluation.overall === 70, JSON.stringify(a));
  assert(row.debrief_status === "complete" && row.debrief_report, "stored");
  const b = await resp(await runDebrief(ctx(db, orch)));
  assert(orch.endCalls === 1 && b.report.evaluation.overall === 70, `end calls ${orch.endCalls}`);
  assert(charges(db) === 1, `charges ${charges(db)}`);
  assert(db.rpcCalls.find((c) => c.name === "credits_charge_once")!.args.p_ref.startsWith("e1:debrief-end-"), "debrief charge tied to the encounter");
});

Deno.test("double tap: two concurrent ends → AI runs once, both get the same report", async () => {
  const { db } = fakeDb(); const orch = fakeOrch({ delayMs: 80 });
  const [r1, r2] = await Promise.all([runDebrief(ctx(db, orch)), runDebrief(ctx(db, orch))]);
  const [a, b] = [await resp(r1), await resp(r2)];
  assert(orch.endCalls === 1, `end ran ${orch.endCalls}×`);
  assert(a.report.evaluation.overall === 70 && b.report.evaluation.overall === 70, "same report");
  assert(charges(db) === 1, `charges ${charges(db)}`);
});

Deno.test("async: returns 'processing' at once; debrief_status then serves the report", async () => {
  const { db, row } = fakeDb(); const orch = fakeOrch({ delayMs: 50 });
  const a = await resp(await runDebrief(ctx(db, orch, { background: true })));
  assert(a.debrief_status === "processing" && a.report === null, JSON.stringify(a));
  const mid = await resp(await debriefStatus(db as any, "e1", row));
  assert(mid.debrief_status === "processing", mid.debrief_status);
  await new Promise((r) => setTimeout(r, 120));
  const done = await resp(await debriefStatus(db as any, "e1", row));
  assert(done.debrief_status === "complete" && done.report.evaluation.overall === 70, JSON.stringify(done));
  const again = await resp(await runDebrief(ctx(db, orch, { background: true })));
  assert(again.debrief_status === "complete" && orch.endCalls === 1, "no re-run");
});

Deno.test("partial → complete_debrief finishes it once; end afterwards returns the completed report", async () => {
  const { db } = fakeDb(); const orch = fakeOrch({ pending: ["clinical_reasoning"] });
  const p = await resp(await runDebrief(ctx(db, orch)));
  assert(p.debrief_status === "partial", p.debrief_status);
  const again = await resp(await runDebrief(ctx(db, orch)));                 // end again → stored partial, no rerun
  assert(again.debrief_status === "partial" && orch.endCalls === 1, "end not re-run");
  const c = await resp(await runDebrief(ctx(db, orch, { mode: "complete" })));
  assert(c.debrief_status === "complete" && c.report.evaluation.overall === 72 && orch.completeCalls === 1, JSON.stringify(c));
  const c2 = await resp(await runDebrief(ctx(db, orch, { mode: "complete" })));
  assert(c2.debrief_status === "complete" && orch.completeCalls === 1, "complete not re-run");
});

Deno.test("failure → 502 + status 'failed'; a retry regenerates it", async () => {
  const { db, row } = fakeDb(); const orch = fakeOrch({ failEnd: 1 });
  const r = await runDebrief(ctx(db, orch));
  assert(r.status === 502 && row.debrief_status === "failed", `${r.status} ${row.debrief_status}`);
  const ok = await resp(await runDebrief(ctx(db, orch)));
  assert(ok.debrief_status === "complete" && orch.endCalls === 2, JSON.stringify(ok));
});

Deno.test("a failed attempt to finish a partial debrief keeps the partial report", async () => {
  const { db, row } = fakeDb(); const orch = fakeOrch({ pending: ["clinical_reasoning"], failComplete: true });
  await runDebrief(ctx(db, orch));
  const r = await runDebrief(ctx(db, orch, { mode: "complete" }));
  assert(r.status === 502 && row.debrief_status === "partial" && row.debrief_report, `${r.status} ${row.debrief_status}`);
});

Deno.test("free case (gate.charge=false) → no charge", async () => {
  const { db } = fakeDb();
  await runDebrief(ctx(db, fakeOrch(), { gate: { charge: false } }));
  assert(charges(db) === 0, "no charge");
});

Deno.test("before the migration: runs inline exactly as before (no claim RPCs)", async () => {
  const { db } = fakeDb(false); const orch = fakeOrch();
  const a = await resp(await runDebrief(ctx(db, orch, { background: true })));   // async ignored without the migration
  assert(a.debrief_status === "complete" && a.report && orch.endCalls === 1, JSON.stringify(a));
});
