// The whole Make Your Own Cases chain (request → prepare → write → review → saved and
// charged) against stand-ins for Supabase, Gemini and the Studio library. No network.
//   deno test --no-check -A user-case/flow_test.ts
// deno-lint-ignore-file no-explicit-any
import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";

const UID = "11111111-2222-3333-4444-555555555555";
const BASE = "http://db.test", LIB = "http://library.test";
for (const [k, v] of Object.entries({ SUPABASE_URL: BASE, SUPABASE_ANON_KEY: "anon", SUPABASE_SERVICE_ROLE_KEY: "service",
  GEMINI_API_KEY: "g", DOC_PROCESSOR_URL: LIB, DOC_PROCESSOR_TOKEN: "t" })) Deno.env.set(k, v);

const caseJson = {
  title: "Pain After Dinner",
  intro: { patient: { name: "Sam", age: "52", sex: "M" }, chief_complaint: "Pain in my upper belly since last night.",
           specialty: "surgery", personality: { anxiety: "high" },
           menus: { exam: ["Abdominal"], investigations: ["FBC", "Lipase"], diagnosis: ["Cholecystitis", "Gastritis"],
                    treatment: ["IV fluids", "Discharge with antacids"] } },
  truth: { diagnosis: "Acute pancreatitis", vital_signs: { HR: "104" }, physical_exam: { Abdominal: "Epigastric tenderness" },
           investigations: { FBC: "WCC 15", Lipase: "1200" } },
  rubric: { treatment: { appropriate: ["IV fluids"], harmful: ["Discharge with antacids"] } },
};
const evidence = {
  topic: "t", model: "m", passages: Array.from({ length: 8 }, (_, i) => ({ id: `P${i}`, text: "x" })), sources: [],
  domains: ["clinical_presentation", "investigations", "management", "complications"].map((key) => ({ key, coverage: "textbook_only", passage_ids: [] })),
  usage: { input_tokens: 100, output_tokens: 10 },
};

let handler: (r: Request) => Promise<Response>;
let db: any, calls: string[], broken: Record<string, number>, gate: any, dead: string | null;
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json" } });
function reset() {
  db = { user_cases: [], simulator_cases: [], charges: [], devices: [], ai_price_list: [{ key: "default:in", usd: 3e-7 }, { key: "default:out", usd: 2.5e-6 }] };
  calls = []; broken = {}; dead = null; gate = { allowed: true, charge: true, is_pro: true };
}
const breaks = (n: string) => { if ((broken[n] ?? 0) > 0) { broken[n]--; return true; } return dead === n; };

globalThis.fetch = (async (input: any, init: any = {}) => {
  const req = new Request(input, init); const u = new URL(req.url); const body = req.method === "GET" ? null : await req.json().catch(() => null);
  if (u.host === "generativelanguage.googleapis.com") {
    const system = body.systemInstruction.parts[0].text as string, text = JSON.stringify(body.contents);
    const kind = system.startsWith("You are a senior clinician-educator. Return only JSON") ? "choose" : text.includes("They typed:") ? "check" : "write";
    calls.push(kind); if (breaks(kind)) return j({ error: "busy" }, 503);
    const answer = kind === "check" ? { verdict: "ok", kind: "presentation", label: "Epigastric pain", specialty: "Surgery" }
      : kind === "choose" ? { diagnoses: ["Acute pancreatitis"] } : caseJson;
    return j({ usageMetadata: { promptTokenCount: 1000, candidatesTokenCount: 500 }, candidates: [{ content: { parts: [{ text: JSON.stringify(answer) }] } }] });
  }
  if (u.origin === LIB) {
    const kind = u.pathname.endsWith("retrieve") ? "search" : "review"; calls.push(kind);
    if (breaks(kind)) return j({ detail: { code: "x", message: "down" } }, 502);
    return j(kind === "search" ? evidence : { verdict: "ready_for_human_review", has_critical_safety_error: false, critical_errors: [], corrections: [] });
  }
  if (u.pathname === "/functions/v1/user-case") return handler(new Request(req.url, { method: "POST", headers: req.headers, body: JSON.stringify(body) }));
  if (u.pathname === "/auth/v1/user") return j({ id: UID, aud: "authenticated" });
  if (u.pathname.startsWith("/rest/v1/rpc/")) {
    const fn = u.pathname.split("/").pop();
    if (fn === "user_case_gate") return j(gate);
    if (fn === "user_case_library") return j({ store_name: "stores/x", harrison_ids: [UID] });
    if (fn === "credits_charge") { db.charges.push(body); return j({ total: 100 }); }
    return j({ code: "PGRST202", message: "Could not find the function" }, 404);     // as in production today
  }
  if (u.pathname.startsWith("/storage/")) return j([]);
  const rows = db[u.pathname.split("/").pop()!] as any[]; assert(rows, `unexpected call ${req.url}`);
  const hit = rows.filter((r) => [...u.searchParams].every(([k, v]) => !v.startsWith("eq.") || String(r[k]) === v.slice(3)));
  let out = hit;
  if (req.method === "POST") { out = [{ id: crypto.randomUUID(), created_at: new Date().toISOString(), ...body }]; rows.push(...out); }
  if (req.method === "PATCH") hit.forEach((r) => Object.assign(r, structuredClone(body)));
  return j(req.headers.get("accept")?.includes("vnd.pgrst.object") ? out[0] : structuredClone(out));
}) as typeof fetch;

(Deno as any).serve = (h: any) => { handler = h; };
await import("./index.ts");

const ask = (extra = {}) => handler(new Request(`${BASE}/functions/v1/user-case`, { method: "POST", headers: { authorization: "Bearer player" },
  body: JSON.stringify({ mode: "auto", topic: "52-year-old man with sudden severe epigastric pain going to the back, with vomiting", difficulty: "intern", language: "english", minutes: 15, ...extra }) }));
async function settle() { for (let i = 0; i < 400 && db.user_cases[0]?.status === "generating"; i++) await new Promise((r) => setTimeout(r, 10)); return db.user_cases[0]; }
const t = (name: string, fn: () => Promise<void>) => Deno.test({ name, sanitizeOps: false, sanitizeResources: false, fn: async () => { reset(); await fn(); } });

t("a described patient becomes a saved, private case, charged once", async () => {
  const r = await ask(); assertEquals(r.status, 202); assert((await r.json()).job_id);
  const job = await settle();
  assertEquals([job.status, job.stage, job.error_code], ["ready", "done", undefined]);
  assertEquals(calls, ["check", "choose", "search", "write", "review"]);
  const c = db.simulator_cases[0];
  assertEquals([c.owner_id, c.is_published, c.countdown_minutes, db.simulator_cases.length], [UID, false, 15, 1]);
  assertEquals(db.charges.length, 1); assert(db.charges[0].p_usd > 0); assertEquals(db.charges[0].p_feature, "user_case");
});
for (const step of ["search", "write", "review"]) {
  t(`${step} failing once is tried again and the case still arrives`, async () => {
    broken[step] = step === "write" ? 2 : 1;                       // write: both models fail once
    await ask(); assertEquals((await settle()).status, "ready"); assertEquals(db.charges.length, 1);
  });
}
t("library down: clear message, nothing saved or charged", async () => {
  dead = "search"; await ask(); const job = await settle();
  assertEquals([job.status, job.error_code], ["failed", "library_unavailable"]);
  assertEquals([db.simulator_cases.length, db.charges.length, calls.filter((c) => c === "search").length], [0, 0, 2]);
});
t("writer down: fails without charge", async () => {
  dead = "write"; await ask(); assertEquals((await settle()).error_code, "generation_failed"); assertEquals(db.charges.length, 0);
});
t("free player and empty balance are refused before any AI use", async () => {
  gate = { allowed: false, pro_required: true }; assertEquals((await ask()).status, 403);
  gate = { allowed: false, charge: true, is_pro: true }; assertEquals((await ask()).status, 402);
  assertEquals([calls.length, db.user_cases.length], [0, 0]);
});
t("library not connected: 503 with our own message", async () => {
  Deno.env.delete("DOC_PROCESSOR_URL");
  try { const r = await ask(); assertEquals(r.status, 503); assertEquals((await r.json()).error, "library_unavailable"); }
  finally { Deno.env.set("DOC_PROCESSOR_URL", LIB); }
});
t("a step call without the service key is refused", async () => {
  assertEquals((await ask({ action: "continue", job_id: "x", step: "write" })).status, 403);
});
