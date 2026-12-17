// Reference implementation of the cross-device profile merge (spec:
// docs/production-readiness/PROFILE_SYNC.md, v2). iOS (Shared/Logic/ProfileMerge.swift)
// and Android (lib/models/profile_merge.dart) implement the same functions and are
// tested against the SAME vectors.json / bootstrap_vectors.json.
// Run:  deno test --no-check --allow-read Tests/ProfileMerge
// deno-lint-ignore-file no-explicit-any

export type J = any; // JSON value; `undefined` = key absent

const SET = new Set(["activeDays", "solvedDailyDays", "solvedCaseIDs", "sim.solvedSimCaseIDs"]);
const COUNTER = new Set(["lifetimeXP", "coins", "casesSolved", "casesFinished", "gold", "silver", "bronze",
  "topThreeFinishes", "streakFreezes", "specialtySolved.*", "competencies.sums.*", "competencies.counts.*",
  "competencies.cases", "competencies.criteria.*.sum", "competencies.criteria.*.count", "mcq.answered", "avgCount"]);
/** Counters that never go down in the apps (streakFreezes can). Used only by `dominates`. */
const NON_MONOTONE_COUNTER = new Set(["streakFreezes"]);
const MAX = new Set(["highestStreak", "lastActiveEpochDay", "lastLifeDay", "lastEnergyTS", "lastLeagueWeek",
  "lastLeagueResultWeek", "sim.lastSimWeek", "caseTrophies.*", "caseCompletedAt.*", "caseXP.*", "mcq.reviewDue.*"]);
const OR = new Set(["sim.freeSimCaseUsed"]);
/** object path → field → [scope sibling, rule when the scope is equal] */
const SCOPED: Record<string, Record<string, [string, "max" | "counter"]>> = {
  "": { streak: ["lastActiveEpochDay", "max"], weeklyXP: ["lastLeagueWeek", "counter"],
        leagueCasesThisWeek: ["lastLeagueWeek", "counter"], life: ["lastEnergyTS", "max"],
        leagueTier: ["lastLeagueResultWeek", "max"] },
  "sim": { simCasesThisWeek: ["lastSimWeek", "counter"] },
};
/** Sync metadata kept inside the profile document (never shown to the player). */
export const AWARDS = "_awards"; // once-only rewards: key → { d: epochDay, v: amounts (doc-shaped) }
export const SYNC = "_sync";     // { saves: { deviceId: { id: saveId, n: deviceSeq } } }
/** Sync metadata is never deleted by a merge (a missing key means "not seen yet").
 *  Reward entries older than this are dropped by every client right before it uploads. */
export const AWARD_RETENTION_DAYS = 120;
export function pruneAwards(doc: J, today: number): J {
  if (!isObj(doc) || !isObj(doc[AWARDS])) return doc;
  const kept: Record<string, J> = {};
  for (const [k, e] of Object.entries(doc[AWARDS] as Record<string, J>)) if (!(isNum(e?.d) && e.d < today - AWARD_RETENTION_DAYS)) kept[k] = e;
  return { ...doc, [AWARDS]: kept };
}

function matches(set: Set<string>, path: string): boolean {
  if (set.has(path)) return true;
  const segs = path.split(".");
  for (const p of set) {
    const ps = p.split(".");
    if (ps.length === segs.length && ps.every((s, i) => s === "*" || s === segs[i])) return true;
  }
  return false;
}

export const isObj = (v: J) => v !== null && typeof v === "object" && !Array.isArray(v);
const isNum = (v: J) => typeof v === "number";

export function deepEqual(a: J, b: J): boolean {
  if (a === b) return true;
  if (isNum(a) && isNum(b)) return a === b;
  if (Array.isArray(a) && Array.isArray(b)) return a.length === b.length && a.every((x, i) => deepEqual(x, b[i]));
  if (isObj(a) && isObj(b)) {
    const ka = Object.keys(a).filter((k) => a[k] !== undefined), kb = Object.keys(b).filter((k) => b[k] !== undefined);
    return ka.length === kb.length && ka.every((k) => deepEqual(a[k], b[k]));
  }
  return false;
}

const counter = (b: J, l: J, s: J) =>
  isNum(l) && isNum(s) ? Math.max(0, s + (l - (isNum(b) ? b : 0))) : (isNum(l) ? l : isNum(s) ? s : l);
const max = (l: J, s: J) => isNum(l) && isNum(s) ? Math.max(l, s) : (isNum(l) ? l : isNum(s) ? s : l);

function mergeList(b: J, l: J[], s: J[]): J[] {
  const base: J[] = Array.isArray(b) ? b : [];
  const prefix = (x: J[]) => x.length >= base.length && base.every((v, i) => deepEqual(v, x[i]));
  const suffix = (x: J[]) => x.length >= base.length && base.every((v, i) => deepEqual(v, x[x.length - base.length + i]));
  if (prefix(l) && prefix(s)) return [...base, ...s.slice(base.length), ...l.slice(base.length)];
  if (suffix(l) && suffix(s)) return [...l.slice(0, l.length - base.length), ...s.slice(0, s.length - base.length), ...base];
  return l.length > s.length ? l : (s.length > l.length ? s : l);
}

function union(l: J[], s: J[]): J[] {
  const out = [...s];
  for (const x of l) if (!out.some((y) => deepEqual(x, y))) out.push(x);
  return out;
}

/** `_sync.saves.<device>`: each device is the only writer of its entry → the higher `n` is newer. */
function newerSave(l: J, s: J): J {
  if (!isObj(l)) return s;
  if (!isObj(s)) return l;
  return (Number(l.n) || 0) >= (Number(s.n) || 0) ? l : s;
}

/**
 * Three-way merge. base = last state both sides agreed on.
 *
 * v2 changes (2026-12-17):
 *  - Equal values on both sides are taken once ONLY for the whole document (a retried
 *    save that landed) and for non-counter leaves. Counters always add both sides' gains,
 *    so two devices that each earned +30 XP get +60 (v1 counted it once).
 *  - Once-only rewards (`_awards`) granted on both sides since base are counted once.
 */
export function merge3(base: J, local: J, server: J): J {
  if (deepEqual(local, server)) return local;                // whole document equal
  const out = mergeNode(base, local, server, "");
  if (isObj(out)) dedupeAwards(out, base, local, server);
  return out;
}

function mergeNode(base: J, local: J, server: J, path: string): J {
  if (matches(COUNTER, path)) return counter(base, local, server);   // never the equality shortcut
  if (path.startsWith(`${SYNC}.saves.`) && path.split(".").length === 3) return newerSave(local, server);
  // once-only reward entry: union (granted on both sides → keep the server's grant).
  // Clients prune entries older than AWARD_RETENTION_DAYS before every upload.
  if (path.startsWith(`${AWARDS}.`) && path.split(".").length === 2) return server ?? local;
  if (isObj(local) && isObj(server)) return mergeObject(base, local, server, path);
  if (deepEqual(local, server)) return local;
  if (deepEqual(local, base)) return server;
  if (deepEqual(server, base)) return local;
  if (matches(SET, path) && Array.isArray(local) && Array.isArray(server)) return union(local, server);
  if (matches(MAX, path)) return max(local, server);
  if (matches(OR, path)) return local === true || server === true;
  if (Array.isArray(local) && Array.isArray(server)) return mergeList(base, local, server);
  if (isNum(local) && isNum(server)) return Math.max(local, server);
  return local === undefined ? server : local;
}

function mergeObject(base: J, local: J, server: J, path: string): J {
  const b = isObj(base) ? base : {};
  const scoped = SCOPED[path] ?? {};
  const out: Record<string, J> = {};
  const keys = [...new Set([...Object.keys(server), ...Object.keys(local)])];
  for (const k of keys) {
    const child = path ? `${path}.${k}` : k;
    let v: J;
    const sc = scoped[k];
    if (sc) {
      const [scope, tie] = sc;
      const ls = local[scope], ss = server[scope];
      if (isNum(ls) && isNum(ss) && ls !== ss) v = ls > ss ? local[k] : server[k];
      else if (tie === "counter") v = counter(b[k], local[k], server[k]);
      else if (deepEqual(local[k], server[k])) v = local[k];
      else if (deepEqual(local[k], b[k])) v = server[k];
      else if (deepEqual(server[k], b[k])) v = local[k];
      else v = max(local[k], server[k]);
    } else if (matches(SET, child) || matches(MAX, child) || matches(OR, child) || matches(COUNTER, child) ||
               child.startsWith(`${AWARDS}.`) || child.startsWith(`${SYNC}.`)) {
      v = mergeNode(b[k], local[k], server[k], child);
    } else if (child === AWARDS || child === SYNC) {
      v = local[k] === undefined ? server[k] : server[k] === undefined ? local[k] : mergeNode(b[k], local[k], server[k], child);
    } else if (local[k] === undefined || server[k] === undefined) {
      // key on one side only: keep it unless that side is unchanged from base (a removal)
      v = local[k] === undefined ? (deepEqual(server[k], b[k]) ? undefined : server[k])
                                 : (deepEqual(local[k], b[k]) ? undefined : local[k]);
    } else {
      v = mergeNode(b[k], local[k], server[k], child);
    }
    if (v !== undefined) out[k] = v;
  }
  return out;
}

/** Subtract `amounts` (doc-shaped) from `doc` in place, never below zero. */
function subtract(doc: J, amounts: J) {
  if (!isObj(doc) || !isObj(amounts)) return;
  for (const [k, a] of Object.entries(amounts)) {
    if (isNum(a) && isNum(doc[k])) doc[k] = Math.max(0, doc[k] - a);
    else if (isObj(a) && isObj(doc[k])) subtract(doc[k], a);
  }
}

/** A once-only reward granted independently on both sides since base counts once:
 *  keep the server's grant (it stays in `_awards`), remove this device's duplicate. */
function dedupeAwards(out: J, base: J, local: J, server: J) {
  const b = isObj(base?.[AWARDS]) ? base[AWARDS] : {};
  const l = isObj(local?.[AWARDS]) ? local[AWARDS] : {};
  const s = isObj(server?.[AWARDS]) ? server[AWARDS] : {};
  for (const key of Object.keys(l)) {
    if (b[key] !== undefined || s[key] === undefined) continue;   // not granted on both sides since base
    subtract(out, l[key]?.v);
  }
}

// ---------------------------------------------------------------------------
// First sync on a device (no shared base) — PROFILE_SYNC.md §4.
// ---------------------------------------------------------------------------

/** True when `x` could be an ancestor of `l`: on every field that only ever grows,
 *  `l` has at least what `x` has (sets ⊇, counters ≥, max fields ≥, flags implied). */
export function dominates(l: J, x: J, path = ""): boolean {
  if (x === undefined || x === null) return true;
  if (path === AWARDS || path === SYNC || path.startsWith(`${AWARDS}.`) || path.startsWith(`${SYNC}.`)) return true;
  if (matches(SET, path)) {
    if (!Array.isArray(x)) return true;
    if (!Array.isArray(l)) return x.length === 0;
    return x.every((v) => l.some((w: J) => deepEqual(v, w)));
  }
  if (matches(COUNTER, path)) {
    if (matches(NON_MONOTONE_COUNTER, path) || !isNum(x)) return true;
    return (isNum(l) ? l : 0) >= x;
  }
  if (matches(MAX, path)) return !isNum(x) || (isNum(l) && l >= x);
  if (matches(OR, path)) return x !== true || l === true;
  if (isObj(x)) {
    const lo = isObj(l) ? l : {};
    return Object.keys(x).every((k) => dominates(lo[k], x[k], path ? `${path}.${k}` : k));
  }
  return true;                                // text, lists, scoped values: no ordering
}

export interface Candidate { version: number; state: J }

/** The newest candidate (server copy or a recent server version) that the local
 *  profile has fully absorbed → the base for a 3-way merge. null = none. */
export function pickBase(local: J, candidates: Candidate[]): Candidate | null {
  const sorted = [...candidates].sort((a, b) => b.version - a.version);
  for (const c of sorted) if (dominates(local, c.state)) return c;
  return null;
}

/** No common ancestor found: never inflate (counters → the larger side), never drop
 *  anything identified (sets/flags/max fields). May undercount — the caller keeps a
 *  recovery copy of the local profile and reports it. */
export function mergeNoBase(local: J, server: J, path = ""): J {
  if (local === undefined) return server;
  if (server === undefined) return local;
  if (path === `${AWARDS}` && isObj(local) && isObj(server)) return { ...local, ...server };
  if (path.startsWith(`${SYNC}.saves.`) && path.split(".").length === 3) return newerSave(local, server);
  if (matches(SET, path) && Array.isArray(local) && Array.isArray(server)) return union(local, server);
  if (matches(COUNTER, path) || matches(MAX, path)) return max(local, server);
  if (matches(OR, path)) return local === true || server === true;
  if (isObj(local) && isObj(server)) {
    const scoped = SCOPED[path] ?? {};
    const out: Record<string, J> = {};
    for (const k of new Set([...Object.keys(server), ...Object.keys(local)])) {
      const sc = scoped[k];
      let v: J;
      if (sc) {
        const ls = local[sc[0]], ss = server[sc[0]];
        v = isNum(ls) && isNum(ss) && ls !== ss ? (ls > ss ? local[k] : server[k]) : max(local[k], server[k]);
      } else v = mergeNoBase(local[k], server[k], path ? `${path}.${k}` : k);
      if (v !== undefined) out[k] = v;
    }
    return out;
  }
  if (Array.isArray(local) && Array.isArray(server)) return local.length >= server.length ? local : server;
  return local;
}

/** Counter fields where the no-base merge may have lost progress (both sides grew
 *  from an unknown point): reported with the recovery copy. */
export function possibleShortfall(local: J, server: J, path = ""): Record<string, { local: number; server: number }> {
  const out: Record<string, { local: number; server: number }> = {};
  if (matches(COUNTER, path) && isNum(local) && isNum(server) && local !== server) {
    out[path] = { local, server };
  } else if (isObj(local) && isObj(server)) {
    for (const k of Object.keys(local)) {
      if (k === AWARDS || k === SYNC) continue;
      Object.assign(out, possibleShortfall(local[k], server[k], path ? `${path}.${k}` : k));
    }
  }
  return out;
}
