// The case-video function against stand-ins for Supabase and the video storage. No network.
//   deno test --no-check -A case-video/flow_test.ts
// deno-lint-ignore-file no-explicit-any
import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";

const BASE = "http://db.test", S3 = "https://acct.storage.test";
const CASE = "aaaaaaaa-0000-0000-0000-000000000001", OTHER = "aaaaaaaa-0000-0000-0000-000000000002", OWNED = "aaaaaaaa-0000-0000-0000-000000000003";
const ADMIN = "11111111-0000-0000-0000-000000000001", PLAYER = "11111111-0000-0000-0000-000000000002";
const S3_ENV = { VIDEO_S3_ENDPOINT: S3 + "/", VIDEO_S3_BUCKET: "lectures", VIDEO_S3_KEY_ID: "id", VIDEO_S3_SECRET: "topsecret" };
for (const [k, v] of Object.entries({ SUPABASE_URL: BASE, SUPABASE_ANON_KEY: "anon", SUPABASE_SERVICE_ROLE_KEY: "service", ...S3_ENV })) Deno.env.set(k, v);

let handler: (r: Request) => Promise<Response>;
let db: any, stored: Map<string, number>, deleteFails: boolean;
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json" } });
function reset() {
  db = { admins: [{ id: ADMIN }], simulator_cases: [{ id: CASE, owner_id: null }, { id: OTHER, owner_id: null }, { id: OWNED, owner_id: PLAYER }],
         simulator_case_videos: [], simulator_encounters: [] };
  stored = new Map(); deleteFails = false;
}
globalThis.fetch = (async (input: any, init: any = {}) => {
  const req = new Request(input, init), u = new URL(req.url);
  if (u.origin === S3) {
    const key = u.pathname.replace("/lectures/", "");
    assert(req.headers.get("authorization")?.includes("AWS4-HMAC-SHA256"), "storage calls are signed");
    if (req.method === "HEAD") return stored.has(key) ? new Response(null, { headers: { "content-length": String(stored.get(key)) } }) : new Response(null, { status: 404 });
    if (req.method === "DELETE") { if (deleteFails) return new Response(null, { status: 500 }); stored.delete(key); return new Response(null, { status: 204 }); }
  }
  if (u.pathname === "/auth/v1/user") {
    const id = (req.headers.get("authorization") ?? "").replace("Bearer ", "");
    return [ADMIN, PLAYER].includes(id) ? j({ id, aud: "authenticated" }) : j({ message: "bad" }, 401);
  }
  const table = u.pathname.replace("/rest/v1/", ""), rows = db[table] as any[];
  const match = (r: any) => [...u.searchParams].every(([k, v]) => v.startsWith("eq.") ? String(r[k]) === v.slice(3) : v === "is.null" ? r[k] == null : true);
  if (req.method === "GET") {
    const found = rows.filter(match);
    return req.headers.get("accept")?.includes("vnd.pgrst.object") ? (found.length ? j(found[0]) : j({ code: "PGRST116", details: "0 rows" }, 406)) : j(found);
  }
  if (req.method === "DELETE") { db[table] = rows.filter((r) => !match(r)); return new Response(null, { status: 204 }); }
  if (req.method === "POST") { const b = await req.json(); db[table] = [...rows.filter((r) => r.case_id !== b.case_id), b]; return new Response(null, { status: 201 }); }
  throw new Error("unexpected " + req.method + " " + req.url);
}) as any;
(Deno as any).serve = (h: any) => { handler = h; };
await import("./index.ts");

const call = async (who: string | null, body: any) => {
  const r = await handler(new Request(BASE + "/functions/v1/case-video", { method: "POST", headers: who ? { Authorization: `Bearer ${who}` } : {}, body: JSON.stringify(body) }));
  return { status: r.status, body: await r.json() };
};
const finish = (case_id = CASE, status = "completed") => db.simulator_encounters.push({ id: "e", user_id: PLAYER, case_id, status });
/** Uploads and saves a video as the admin app does. */
async function addVideo(id = CASE) {
  const up = await call(ADMIN, { action: "upload", case_id: id, bytes: 1000 });
  stored.set(up.body.key, 1000);
  assertEquals((await call(ADMIN, { action: "save", case_id: id, key: up.body.key, duration_seconds: 61.4 })).body, { ok: true });
  return up.body.key as string;
}
const test = (name: string, fn: () => Promise<void>) => Deno.test({ name, sanitizeOps: false, sanitizeResources: false, fn: async () => { reset(); await fn(); } });

test("strangers are refused", async () => assertEquals((await call(null, { action: "play", case_id: CASE })).status, 401));

test("a player can't upload, save, preview or remove", async () => {
  for (const action of ["upload", "save", "preview", "remove"]) assertEquals((await call(PLAYER, { action, case_id: CASE, bytes: 5 })).status, 403);
});

test("upload link: PUT, expires, never shows the secret", async () => {
  const r = await call(ADMIN, { action: "upload", case_id: CASE, bytes: 1000 });
  const u = new URL(r.body.url);
  assertEquals(u.origin + u.pathname, `${S3}/lectures/${r.body.key}`);
  assertEquals(u.searchParams.get("X-Amz-Expires"), "7200");
  assert(u.searchParams.get("X-Amz-Signature") && !r.body.url.includes("topsecret"));
});

test("finished case with a video → a link that expires", async () => {
  const key = await addVideo(); finish();
  const v = (await call(PLAYER, { action: "play", case_id: CASE })).body.video;
  assertEquals(v.duration_seconds, 61);
  assertEquals(new URL(v.url).pathname, `/lectures/${key}`);
  assertEquals(new URL(v.url).searchParams.get("X-Amz-Expires"), "21600");
});

test("finished case without a video → nothing", async () => {
  finish(); assertEquals((await call(PLAYER, { action: "play", case_id: CASE })).body, { video: null });
});

test("unfinished case, or only another one finished → nothing (it gives the diagnosis away)", async () => {
  await addVideo(); finish(CASE, "active"); finish(OTHER);
  assertEquals((await call(PLAYER, { action: "play", case_id: CASE })).body, { video: null });
});

test("the still picture's moment: saved with the video, forgotten when the video is replaced", async () => {
  finish();
  const save = async (poster_seconds: unknown) => {
    const up = await call(ADMIN, { action: "upload", case_id: CASE, bytes: 1000 });
    stored.set(up.body.key, 1000);
    await call(ADMIN, { action: "save", case_id: CASE, key: up.body.key, duration_seconds: 61, poster_seconds });
    return (await call(PLAYER, { action: "play", case_id: CASE })).body.video.poster_seconds;
  };
  assertEquals(await save(15.64), 15.6);
  assertEquals(await save(undefined), null);
  for (const bad of [-1, "12", 1e9, null]) assertEquals(await save(bad), null);
});

test("a video that never arrived isn't saved", async () => {
  const up = await call(ADMIN, { action: "upload", case_id: CASE, bytes: 1000 });
  assertEquals((await call(ADMIN, { action: "save", case_id: CASE, key: up.body.key })).status, 409);
  assertEquals(db.simulator_case_videos, []);
});

test("replacing keeps one row and deletes the old file, even if that delete fails first", async () => {
  const first = await addVideo(), second = await addVideo();
  assert(!stored.has(first) && stored.has(second)); assertEquals(db.simulator_case_videos.length, 1);
  deleteFails = true; const third = await addVideo();
  assertEquals(db.simulator_case_videos[0].object_key, third);
});

test("remove takes the row and the file", async () => {
  const key = await addVideo(); finish();
  assertEquals((await call(ADMIN, { action: "remove", case_id: CASE })).body, { ok: true });
  assert(!stored.has(key)); assertEquals((await call(PLAYER, { action: "play", case_id: CASE })).body, { video: null });
});

test("refuses: another case's file, too large, empty, a player's own case, a bad id", async () => {
  const key = await addVideo(OTHER);
  assertEquals((await call(ADMIN, { action: "save", case_id: CASE, key })).status, 400);
  assertEquals((await call(ADMIN, { action: "save", case_id: CASE, key: `cases/${CASE}/../../x.mp4` })).status, 400);
  assertEquals((await call(ADMIN, { action: "upload", case_id: CASE, bytes: 3e9 })).status, 400);
  assertEquals((await call(ADMIN, { action: "upload", case_id: CASE, bytes: 0 })).status, 400);
  assertEquals((await call(ADMIN, { action: "upload", case_id: OWNED, bytes: 5 })).status, 404);
  assertEquals((await call(ADMIN, { action: "upload", case_id: "x", bytes: 5 })).status, 400);
});

test("storage not set up yet: the player sees nothing, the admin is told", async () => {
  await addVideo(); finish(); Deno.env.delete("VIDEO_S3_SECRET");
  try {
    assertEquals((await call(PLAYER, { action: "play", case_id: CASE })).body, { video: null });
    assertEquals((await call(ADMIN, { action: "upload", case_id: CASE, bytes: 5 })).status, 503);
  } finally { Deno.env.set("VIDEO_S3_SECRET", S3_ENV.VIDEO_S3_SECRET); }
});
