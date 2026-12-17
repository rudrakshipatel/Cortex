// Reference client sync protocol (PROFILE_SYNC.md v2) + a fake server with the same
// rules as migrations 7 and 8 (compare-and-set version, history of recent versions,
// sync metadata kept when an old build drops it). Used by sync_simulation_test.ts to
// prove totals stay exact across devices, retries and network failures. The apps'
// sync engines (ProfileSync.swift / profile_sync.dart) implement the same steps.
// deno-lint-ignore-file no-explicit-any
import { AWARDS, deepEqual, dominates, isObj, J, merge3, mergeNoBase, pickBase, possibleShortfall, pruneAwards, SYNC } from "./merge_reference.ts";

const clone = (x: J) => x === undefined ? undefined : JSON.parse(JSON.stringify(x));

export class FakeServer {
  version = 0;
  state: J = undefined;                 // undefined = no profile row yet
  history: { version: number; state: J }[] = [];
  historyEnabled = true;                // false = migration 8 not applied
  writes = 0;
  load() { return { version: this.version, state: clone(this.state) }; }
  candidates() {
    if (!this.historyEnabled) throw new Error("PGRST202");
    return this.history.slice(-10).map(clone);
  }
  private write(next: J) {
    const old = this.state;
    if (old !== undefined) {
      this.history.push({ version: this.version, state: clone(old) });
      // migration 8: an old build drops `_sync` / `_awards` → keep the stored ones
      for (const k of [SYNC, AWARDS]) if (isObj(old) && isObj(next) && next[k] === undefined && old[k] !== undefined) next[k] = old[k];
    }
    this.state = clone(next);
    this.version += 1;
    this.writes += 1;
  }
  /** save_profile(p_state, p_expected_version) */
  save(state: J, expected: number): { ok: true; version: number } | { ok: false; conflict: true; version: number; state: J } {
    if (expected !== this.version) return { ok: false, conflict: true, version: this.version, state: clone(this.state) };
    this.write(clone(state));
    return { ok: true, version: this.version };
  }
  /** What an old store build does: plain upsert of its own view, without sync metadata. */
  legacyUpsert(state: J) {
    const s = clone(state);
    delete s[SYNC]; delete s[AWARDS];
    this.write(s);
  }
}

export type Net = "ok" | "lost_request" | "lost_reply";
export interface Rec { version: number; base: J; unacked: { id: string; state: J }[] }

/** Unresolved lost-reply saves kept before a device stops sending (all are kept; none dropped). */
export const MAX_UNACKED = 20;
let seq = 0;
const newId = () => `s${++seq}`;

export class Device {
  local: J;
  rec: Rec | null = null;
  n = 0;
  recovery: { local: J; server: J; shortfall: J }[] = [];
  /** The profile this device started tracking the account from, when known: a fresh
   *  sign-in starts from the reset/default profile, which is an ancestor of every
   *  server copy. Unknown (undefined) for a profile inherited from an old build. */
  start: J;
  constructor(public id: string, local?: J, public owner: string | null = "acct", start?: J) {
    this.local = clone(local ?? {});
    this.start = local === undefined ? {} : clone(start);
  }

  // ---- app-level progress (mirrors the apps' rules) ----
  /** Play a case. XP/medal counters count every play; a first solve also counts toward
   *  the specialty (once-only, keyed `solve:<case>`); the first play of a day grants the
   *  daily reward (once-only, keyed `daily:<day>`). */
  play(caseId: string, xp: number, specialty: string, day: number, t: number) {
    this.today = Math.max(this.today, day);
    const L = this.local;
    this.registerDay(day);
    L.lifetimeXP = (L.lifetimeXP ?? 0) + xp;
    L.casesFinished = (L.casesFinished ?? 0) + 1;
    L.caseCompletedAt = { ...(L.caseCompletedAt ?? {}), [caseId]: Math.max(t, L.caseCompletedAt?.[caseId] ?? 0) };
    const solved: string[] = L.solvedCaseIDs ?? [];
    if (!solved.includes(caseId)) {
      L.solvedCaseIDs = [...solved, caseId];
      L.specialtySolved = { ...(L.specialtySolved ?? {}), [specialty]: (L.specialtySolved?.[specialty] ?? 0) + 1 };
      this.award(`solve:${caseId}`, day, { specialtySolved: { [specialty]: 1 } });
    }
  }
  registerDay(day: number) {
    const L = this.local;
    if (L.lastActiveEpochDay === day) return;
    L.lastActiveEpochDay = Math.max(day, L.lastActiveEpochDay ?? 0);
    L.activeDays = [...new Set([...(L.activeDays ?? []), day])];
    L.coins = (L.coins ?? 0) + 100;
    this.award(`daily:${day}`, day, { coins: 100 });
  }
  private award(key: string, day: number, amounts: J) {
    this.local[AWARDS] = { ...(this.local[AWARDS] ?? {}), [key]: { d: day, v: amounts } };
  }

  // ---- sync protocol ----
  today = 0;   // simulated current day (for pruning old reward entries)
  private stamp(state: J): J {
    const s = pruneAwards(clone(state), this.today);
    this.n += 1;
    const id = newId();
    s[SYNC] = { ...(s[SYNC] ?? {}), saves: { ...(s[SYNC]?.saves ?? {}), [this.id]: { id, n: this.n } } };
    return { s, id };
  }

  /** First sync of this device for the account (no sync record). */
  bootstrap(server: FakeServer, account: string) {
    const S = server.load();
    if (this.owner !== account) {                      // local progress belongs to someone else / guest
      this.local = S.state ?? {};
      this.rec = { version: S.version, base: clone(S.state ?? {}), unacked: [] };
      this.owner = account;
      return "server_applied";
    }
    if (S.state === undefined) {                       // empty account: local becomes the profile
      this.rec = { version: 0, base: undefined, unacked: [] };
      return "local_uploaded";
    }
    let outcome: string;
    if (this.start !== undefined && dominates(S.state, this.start)) {
      // Certain: this device began tracking the account from `start` (the reset profile
      // at sign-in), so everything in local beyond `start` is this device's own play.
      this.local = merge3(this.start, this.local, S.state);
      outcome = "merged_from_start";
    } else {
      // Upgraded from an old build: the true common ancestor is unknown. Use the newest
      // server version the local profile has fully absorbed (can only undercount, never
      // inflate) and always keep a recovery copy of the pre-merge local profile.
      let cands = [{ version: S.version, state: S.state }];
      try { cands = cands.concat(server.candidates()); } catch { /* old server: no history */ }
      const base = pickBase(this.local, cands);
      this.recovery.push({ local: clone(this.local), server: clone(S.state),
                           shortfall: base ? {} : possibleShortfall(this.local, S.state) });
      this.local = base ? merge3(base.state, this.local, S.state) : mergeNoBase(this.local, S.state);
      outcome = base ? "merged_with_history" : "merged_without_base";
    }
    this.rec = { version: S.version, base: clone(S.state), unacked: [] };
    return outcome;
  }

  /** One sync attempt (up to 4 conflict rounds). Returns "ok" or "network". */
  sync(server: FakeServer, account = "acct", net: () => Net = () => "ok"): "ok" | "network" {
    if (!this.rec) this.bootstrap(server, account);
    const rec = this.rec!;
    // Saves whose reply was lost: all were sent with expected version rec.version, so at
    // most one can have landed, and none can land once the version has moved. Resolve
    // them with a read before sending anything new; never drop one blindly.
    if (rec.unacked.length) {
      const S = server.load();
      const landedId = S.state?.[SYNC]?.saves?.[this.id]?.id;
      const landed = rec.unacked.find((u) => u.id === landedId);
      if (landed || S.version !== rec.version) {
        this.local = merge3(landed ? landed.state : rec.base, this.local, S.state);
        rec.base = clone(S.state); rec.version = S.version; rec.unacked = [];
      } else if (rec.unacked.length >= MAX_UNACKED) {
        return "network";                             // keep progress local until they resolve
      }
    }
    for (let round = 0; round < 4; round++) {
      if (rec.base !== undefined && deepEqual(this.local, rec.base)) {
        const S = server.load();                       // nothing to send: pull
        if (S.version !== rec.version) {
          this.local = merge3(rec.base, this.local, S.state);
          rec.base = clone(S.state); rec.version = S.version;
        }
        return "ok";
      }
      const { s: send, id } = this.stamp(this.local);
      this.local = send;
      rec.unacked = [...rec.unacked, { id, state: clone(send) }];
      const mode = net();
      if (mode === "lost_request") return "network";
      const r = server.save(send, rec.version);
      if (mode === "lost_reply") return "network";
      if (r.ok) {
        rec.version = r.version; rec.base = clone(send); rec.unacked = [];
        return "ok";
      }
      // conflict: did one of our unacknowledged saves land? (its id is in the server copy)
      const landedId = r.state?.[SYNC]?.saves?.[this.id]?.id;
      const landed = rec.unacked.find((u) => u.id === landedId) ?? rec.unacked.find((u) => deepEqual(u.state, r.state));
      const base = landed ? landed.state : rec.base;
      this.local = merge3(base, this.local, r.state);
      rec.base = clone(r.state); rec.version = r.version; rec.unacked = [];
    }
    return "network";
  }
}
