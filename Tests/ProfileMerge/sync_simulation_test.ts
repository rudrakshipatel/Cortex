// Multi-device sync simulations against the reference protocol: every scenario ends by
// comparing the server profile with the exact ground truth of what was played.
//   deno test --no-check --allow-read Tests/ProfileMerge
// deno-lint-ignore-file no-explicit-any
import { Device, FakeServer, Net } from "./sync_reference.ts";
import { deepEqual } from "./merge_reference.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }

/** Ground truth: XP and cases count every play; a specialty counts distinct solved
 *  cases; the daily reward counts once per distinct day played on any device. */
class Truth {
  xp = 0; finished = 0; cases = new Map<string, string>(); days = new Set<number>(); base = { xp: 0, finished: 0, coins: 0 };
  play(d: Device, c: string, xp: number, sp: string, day: number, t: number) {
    d.play(c, xp, sp, day, t);
    this.xp += xp; this.finished += 1; this.cases.set(c, sp); this.days.add(day);
  }
  check(state: any, label: string) {
    const spec: Record<string, number> = {};
    for (const sp of this.cases.values()) spec[sp] = (spec[sp] ?? 0) + 1;
    const want = {
      lifetimeXP: this.base.xp + this.xp, casesFinished: this.base.finished + this.finished,
      coins: this.base.coins + 100 * this.days.size, specialtySolved: spec,
      solved: [...this.cases.keys()].sort(),
    };
    const got = {
      lifetimeXP: state?.lifetimeXP ?? 0, casesFinished: state?.casesFinished ?? 0, coins: state?.coins ?? 0,
      specialtySolved: state?.specialtySolved ?? {}, solved: [...(state?.solvedCaseIDs ?? [])].sort(),
    };
    assert(deepEqual(got, want), `${label}\n got  ${JSON.stringify(got)}\n want ${JSON.stringify(want)}`);
  }
}

function settle(server: FakeServer, devices: Device[]) {
  for (let i = 0; i < 3; i++) for (const d of devices) assert(d.sync(server) === "ok", "clean sync");
  for (const d of devices) assert(deepEqual(d.local, server.state), `${d.id} converged`);
}

Deno.test("two devices complete DIFFERENT cases offline → every play and every case counted", () => {
  const server = new FakeServer(), A = new Device("A"), B = new Device("B"), T = new Truth();
  settle(server, [A, B]);
  T.play(A, "c1", 40, "cardio", 1, 10); T.play(A, "c2", 35, "neuro", 1, 11);
  T.play(B, "c3", 50, "cardio", 1, 12);
  settle(server, [A, B]);
  T.check(server.state, "different cases");
});

Deno.test("two devices earn IDENTICAL XP from different cases (v1 counted it once) → both counted", () => {
  const server = new FakeServer(), A = new Device("A"), B = new Device("B"), T = new Truth();
  T.play(A, "c0", 10, "x", 1, 1); settle(server, [A, B]);
  T.play(A, "c1", 30, "cardio", 2, 10);
  T.play(B, "c2", 30, "cardio", 2, 11);
  settle(server, [A, B]);
  T.check(server.state, "identical XP");
});

Deno.test("the same case replayed on both devices counts as two plays; the specialty and daily reward once", () => {
  const server = new FakeServer(), A = new Device("A"), B = new Device("B"), T = new Truth();
  settle(server, [A, B]);
  T.play(A, "c1", 30, "cardio", 3, 10);
  T.play(B, "c1", 45, "cardio", 3, 11);
  settle(server, [A, B]);
  T.check(server.state, "same case");
});

Deno.test("repeated synchronisation with no new progress changes nothing and writes nothing", () => {
  const server = new FakeServer(), A = new Device("A"), B = new Device("B"), T = new Truth();
  T.play(A, "c1", 30, "cardio", 1, 10); T.play(B, "c2", 20, "neuro", 1, 11);
  settle(server, [A, B]);
  const writes = server.writes, snap = JSON.stringify(server.state);
  for (let i = 0; i < 20; i++) { A.sync(server); B.sync(server); }
  assert(server.writes === writes && JSON.stringify(server.state) === snap, "no churn");
  T.check(server.state, "repeated sync");
});

Deno.test("network interruption: request lost, then reply lost, play continues, another device writes → exact", () => {
  const server = new FakeServer(), A = new Device("A"), B = new Device("B"), T = new Truth();
  settle(server, [A, B]);
  T.play(A, "c1", 30, "cardio", 1, 10);
  assert(A.sync(server, "acct", () => "lost_request") === "network", "lost request");
  T.play(A, "c2", 25, "neuro", 1, 11);
  assert(A.sync(server, "acct", () => "lost_reply") === "network", "lost reply (it landed)");
  T.play(A, "c3", 15, "neuro", 2, 12);                 // keeps playing offline
  T.play(B, "c4", 40, "cardio", 2, 13); B.sync(server); // another device writes before A retries
  settle(server, [A, B]);
  T.check(server.state, "interrupted");
});

Deno.test("the same progress uploaded repeatedly (lost replies, retries) is never inflated", () => {
  const server = new FakeServer(), A = new Device("A"), B = new Device("B"), T = new Truth();
  settle(server, [A, B]);
  T.play(A, "c1", 30, "cardio", 1, 10);
  for (let i = 0; i < 4; i++) A.sync(server, "acct", () => "lost_reply");
  T.play(B, "c2", 20, "cardio", 1, 11);
  for (let i = 0; i < 3; i++) B.sync(server, "acct", () => "lost_reply");
  settle(server, [A, B]);
  T.check(server.state, "repeated uploads");
});

Deno.test("three devices syncing the same account at the same time (interleaved conflicts) → exact", () => {
  const server = new FakeServer(), ds = ["A", "B", "C"].map((n) => new Device(n)), T = new Truth();
  settle(server, ds);
  ds.forEach((d, i) => T.play(d, `c${i}`, 10 * (i + 1), "cardio", 5, i));
  // every device sends against the same version: one wins, the others conflict and merge
  const r = ds.map((d) => d.sync(server));
  assert(r.every((x) => x === "ok"), "each eventually saved");
  settle(server, ds);
  T.check(server.state, "simultaneous");
});

Deno.test("first sync after upgrading: old build's offline progress + another device's progress → exact (history)", () => {
  const server = new FakeServer(), T = new Truth();
  // old store build on phone 1: plays, uploads (plain upsert), then plays offline
  const old = new Device("old");
  old.play("c1", 30, "cardio", 1, 10); T.xp += 30; T.finished += 1; T.cases.set("c1", "cardio"); T.days.add(1);
  server.legacyUpsert(old.local);
  old.play("c2", 20, "neuro", 2, 20); T.xp += 20; T.finished += 1; T.cases.set("c2", "neuro"); T.days.add(2);
  // phone 2 (new build) plays meanwhile
  const B = new Device("B"); B.sync(server);
  T.play(B, "c3", 50, "cardio", 2, 21); B.sync(server);
  // phone 1 upgrades: same local profile, no sync record
  const A = new Device("A", old.local);
  assert(A.bootstrap(server, "acct") === "merged_with_history", "history provides the common base");
  settle(server, [A, B]);
  T.check(server.state, "upgrade with history");
  assert(A.recovery.length === 1, "a recovery copy is always kept on an upgrade merge");
});

Deno.test("first sync without server history: no inflation, nothing identified lost, recovery copy kept", () => {
  const server = new FakeServer(); server.historyEnabled = false;
  const old = new Device("old");
  old.play("c1", 30, "cardio", 1, 10); server.legacyUpsert(old.local);
  old.play("c2", 20, "neuro", 2, 20);
  const B = new Device("B"); B.sync(server); B.play("c3", 50, "cardio", 2, 21); B.sync(server);
  const A = new Device("A", old.local);
  assert(A.bootstrap(server, "acct") === "merged_without_base", "no base");
  settle(server, [A, B]);
  const s = server.state;
  assert(s.lifetimeXP >= 80 && s.lifetimeXP <= 100, `never above the truth (100): ${s.lifetimeXP}`);
  assert(["c1", "c2", "c3"].every((c) => s.solvedCaseIDs.includes(c)), "every solved case kept");
  assert(A.recovery.length === 1 && A.recovery[0].shortfall.lifetimeXP, "recovery copy + shortfall reported");
});

Deno.test("offline play on a fresh sign-in (first load failed) is merged exactly from the reset profile", () => {
  const server = new FakeServer(), A = new Device("A"), B = new Device("B"), T = new Truth();
  T.play(A, "c1", 30, "cardio", 1, 10); A.sync(server);
  T.play(B, "c1", 20, "cardio", 2, 11); T.play(B, "c2", 25, "neuro", 2, 12);  // B: signed in, offline, played
  assert(B.bootstrap(server, "acct") === "merged_from_start", "certain base");
  settle(server, [A, B]);
  T.check(server.state, "fresh sign-in offline");
});

Deno.test("randomised upgrades: the first sync of an old-build profile never inflates and never drops a solved case", () => {
  let seed = 7;
  const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
  let exact = 0;
  for (let run = 0; run < 300; run++) {
    const server = new FakeServer(), T = new Truth(), old = new Device("old"), B = new Device("B");
    let t = 0, day = 1;
    const playOld = () => { const c = Math.floor(rnd() * 40); const xp = 5 + Math.floor(rnd() * 4) * 5;
      old.play(`c${c}`, xp, c % 2 ? "cardio" : "neuro", day, ++t); T.xp += xp; T.finished++; T.cases.set(`c${c}`, c % 2 ? "cardio" : "neuro"); T.days.add(day); };
    const playB = () => { const c = Math.floor(rnd() * 40); T.play(B, `c${c}`, 5 + Math.floor(rnd() * 4) * 5, c % 2 ? "cardio" : "neuro", day, ++t); };
    for (let i = 0; i < 1 + Math.floor(rnd() * 4); i++) playOld();
    server.legacyUpsert(old.local);                       // old build uploads
    for (let i = 0; i < 6; i++) { if (rnd() < 0.2) day++; if (rnd() < 0.5) playOld(); else { playB(); B.sync(server); } }
    const A = new Device("A", old.local);                 // upgrade, unsynced old-build play inside
    A.bootstrap(server, "acct");
    settle(server, [A, B]);
    const s = server.state;
    assert(s.lifetimeXP <= T.xp && s.casesFinished <= T.finished, `run ${run}: inflated ${s.lifetimeXP} > ${T.xp}`);
    assert([...T.cases.keys()].every((c) => s.solvedCaseIDs.includes(c)), `run ${run}: a solved case was dropped`);
    assert(A.recovery.length === 1, `run ${run}: recovery copy kept`);
    if (s.lifetimeXP === T.xp && s.casesFinished === T.finished) exact++;
  }
  console.log(`upgrade merges exact in ${exact}/300 random runs (the rest undercount; recovery copy kept)`);
  assert(exact >= 240, `exact in only ${exact}/300`);
});

Deno.test("account switch: progress owned by account A is never merged into account B", () => {
  const sA = new FakeServer(), sB = new FakeServer();
  const phone = new Device("P", {}, "A");
  phone.play("c1", 30, "cardio", 1, 10); phone.sync(sA, "A");
  phone.play("c2", 99, "cardio", 1, 11);                       // unsynced progress for A
  const unsyncedA = JSON.parse(JSON.stringify(phone.local));
  const other = new Device("Q", {}, "B"); other.play("x", 5, "neuro", 1, 1); other.sync(sB, "B");
  const bBefore = JSON.stringify(sB.state);
  // user signs out of A and into B on the phone: A's record is kept aside, B starts fresh
  const phoneAsB = new Device("P", unsyncedA, "A");
  phoneAsB.sync(sB, "B");
  assert(JSON.stringify(sB.state) === bBefore, "B's profile untouched by A's progress");
  assert(deepEqual(phoneAsB.local, sB.state), "phone now shows B's profile");
  phone.sync(sA, "A");                                       // back to A later: A's unsynced progress uploads
  assert(sA.state.lifetimeXP === 129, `A kept its offline progress: ${sA.state.lifetimeXP}`);
});

Deno.test("randomised: 300 runs × 3 devices, random plays/days/network failures → server equals ground truth", () => {
  let seed = 42;
  const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
  const nets: Net[] = ["ok", "ok", "ok", "lost_request", "lost_reply"];
  for (let run = 0; run < 300; run++) {
    const server = new FakeServer(), ds = ["A", "B", "C"].map((n) => new Device(n)), T = new Truth();
    let day = 1, t = 0;
    for (let step = 0; step < 40; step++) {
      const d = ds[Math.floor(rnd() * 3)];
      const r = rnd();
      if (r < 0.1) day += 1;
      else if (r < 0.6) {
        const c = Math.floor(rnd() * 12);
        T.play(d, `c${c}`, 5 + Math.floor(rnd() * 4) * 5, c % 2 ? "cardio" : "neuro", day, ++t);   // a case's specialty is fixed
      }
      else d.sync(server, "acct", () => nets[Math.floor(rnd() * nets.length)]);
    }
    settle(server, ds);
    T.check(server.state, `run ${run}`);
  }
});
