import Foundation

// Cross-device profile merge, v2 (docs/production-readiness/PROFILE_SYNC.md §5, §7).
// A faithful port of Tests/ProfileMerge/merge_reference.ts; both apps are tested
// against the SAME Tests/ProfileMerge/vectors.json + bootstrap_vectors.json.
// Foundation only — exercised by the standalone harness in Tests/Harness.
//
// Values are JSONSerialization values: [String: Any], [Any], NSNumber, String,
// NSNull. A Swift `nil` means the key is ABSENT (JS `undefined`), which is
// different from NSNull (JS `null`). JSONSerialization booleans are NSNumbers
// too, so a CFBoolean check comes before any number check; numbers compare by
// value (5 == 5.0).

/// A server version that could be the common ancestor (`profile_merge_candidates`).
struct ProfileCandidate {
    var version: Int64
    var state: [String: Any]
}

enum ProfileMerge {
    private static let setPaths: Set<String> = ["activeDays", "solvedDailyDays", "solvedCaseIDs", "sim.solvedSimCaseIDs"]
    private static let counterPaths: Set<String> = [
        "lifetimeXP", "coins", "casesSolved", "casesFinished", "gold", "silver", "bronze",
        "topThreeFinishes", "streakFreezes", "specialtySolved.*", "competencies.sums.*", "competencies.counts.*",
        "competencies.cases", "competencies.criteria.*.sum", "competencies.criteria.*.count", "mcq.answered", "avgCount"]
    /// Counters that never go down in the apps (streakFreezes can). Used only by `dominates`.
    private static let nonMonotoneCounterPaths: Set<String> = ["streakFreezes"]
    private static let maxPaths: Set<String> = [
        "highestStreak", "lastActiveEpochDay", "lastLifeDay", "lastEnergyTS", "lastLeagueWeek",
        "lastLeagueResultWeek", "sim.lastSimWeek", "caseTrophies.*", "caseCompletedAt.*", "caseXP.*", "mcq.reviewDue.*"]
    private static let orPaths: Set<String> = ["sim.freeSimCaseUsed"]

    enum TieRule { case max, counter }
    /// Object path → field → (scope sibling, rule when the scopes are equal).
    private static let scoped: [String: [String: (scope: String, tie: TieRule)]] = [
        "": ["streak": ("lastActiveEpochDay", .max), "weeklyXP": ("lastLeagueWeek", .counter),
             "leagueCasesThisWeek": ("lastLeagueWeek", .counter), "life": ("lastEnergyTS", .max),
             "leagueTier": ("lastLeagueResultWeek", .max)],
        "sim": ["simCasesThisWeek": ("lastSimWeek", .counter)],
    ]

    /// Sync metadata kept inside the profile document (never shown to the player).
    /// `_awards`: once-only rewards, key → `{d: epochDay, v: amounts (doc-shaped)}`.
    static let awardsKey = "_awards"
    /// `_sync`: `{saves: {deviceId: {id: saveId, n: deviceSeq}}}`.
    static let syncKey = "_sync"
    /// Reward entries older than this are dropped by every client right before it uploads.
    static let awardRetentionDays = 120

    // MARK: JSON value helpers

    static func isBool(_ v: Any?) -> Bool {
        guard let v, !(v is NSNull), !(v is String), let n = v as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    /// JS `x === true`.
    private static func isTrue(_ v: Any?) -> Bool { isBool(v) && (v as! NSNumber).boolValue }

    /// The value as a number, or nil (booleans are NOT numbers).
    static func number(_ v: Any?) -> NSNumber? {
        guard let v, !(v is NSNull), !(v is String), !(v is [Any]), !(v is [String: Any]),
              let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n
    }

    private static func isInteger(_ n: NSNumber) -> Bool {
        !CFNumberIsFloatType(n) || n.doubleValue.rounded() == n.doubleValue
    }

    private static func isObject(_ v: Any?) -> Bool { v is [String: Any] }
    private static func isArray(_ v: Any?) -> Bool { v is [Any] && !(v is [String: Any]) }

    /// Structural JSON equality. nil (absent) equals only nil; numbers by value.
    static func deepEqual(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (nil, _), (_, nil): return false
        default: break
        }
        if a is NSNull || b is NSNull { return a is NSNull && b is NSNull }
        if isBool(a) || isBool(b) {
            guard isBool(a), isBool(b) else { return false }
            return (a as! NSNumber).boolValue == (b as! NSNumber).boolValue
        }
        if let x = number(a), let y = number(b) { return x.doubleValue == y.doubleValue }
        if let x = a as? String, let y = b as? String { return x == y }
        if let x = a as? [String: Any], let y = b as? [String: Any] {
            guard x.count == y.count else { return false }
            for (k, v) in x { guard let w = y[k], deepEqual(v, w) else { return false } }
            return true
        }
        if let x = a as? [Any], let y = b as? [Any] {
            guard x.count == y.count else { return false }
            for i in x.indices where !deepEqual(x[i], y[i]) { return false }
            return true
        }
        return false
    }

    private static func matches(_ set: Set<String>, _ path: String) -> Bool {
        if set.contains(path) { return true }
        let segs = path.split(separator: ".", omittingEmptySubsequences: false)
        for p in set {
            let ps = p.split(separator: ".", omittingEmptySubsequences: false)
            guard ps.count == segs.count else { continue }
            if zip(ps, segs).allSatisfy({ $0 == "*" || $0 == $1 }) { return true }
        }
        return false
    }

    private static func segments(_ path: String) -> Int {
        path.split(separator: ".", omittingEmptySubsequences: false).count
    }

    /// `_sync.saves.<device>` (exactly three segments).
    private static func isSavePath(_ path: String) -> Bool {
        path.hasPrefix("\(syncKey).saves.") && segments(path) == 3
    }

    /// `_awards.<key>` (exactly two segments).
    private static func isAwardEntryPath(_ path: String) -> Bool {
        path.hasPrefix("\(awardsKey).") && segments(path) == 2
    }

    // MARK: Leaf rules

    /// max(0, server + local − base), base absent = 0. Integers stay integers.
    private static func counter(_ b: Any?, _ l: Any?, _ s: Any?) -> Any? {
        if let ln = number(l), let sn = number(s) {
            let bn = number(b)
            if isInteger(ln), isInteger(sn), bn.map(isInteger) ?? true {
                let v = sn.int64Value + (ln.int64Value - (bn?.int64Value ?? 0))
                return NSNumber(value: Swift.max(0, v))
            }
            let v = sn.doubleValue + (ln.doubleValue - (bn?.doubleValue ?? 0))
            return NSNumber(value: Swift.max(0, v))
        }
        if number(l) != nil { return l }
        if number(s) != nil { return s }
        return l
    }

    private static func maxValue(_ l: Any?, _ s: Any?) -> Any? {
        if let ln = number(l), let sn = number(s) { return ln.doubleValue >= sn.doubleValue ? l : s }
        if number(l) != nil { return l }
        if number(s) != nil { return s }
        return l
    }

    private static func mergeList(_ b: Any?, _ l: [Any], _ s: [Any]) -> [Any] {
        let base = (b as? [Any]) ?? []
        func prefix(_ x: [Any]) -> Bool {
            x.count >= base.count && base.indices.allSatisfy { deepEqual(base[$0], x[$0]) }
        }
        func suffix(_ x: [Any]) -> Bool {
            x.count >= base.count && base.indices.allSatisfy { deepEqual(base[$0], x[x.count - base.count + $0]) }
        }
        if prefix(l), prefix(s) { return base + s.dropFirst(base.count) + l.dropFirst(base.count) }
        if suffix(l), suffix(s) { return Array(l.dropLast(base.count)) + Array(s.dropLast(base.count)) + base }
        return l.count > s.count ? l : (s.count > l.count ? s : l)
    }

    private static func union(_ l: [Any], _ s: [Any]) -> [Any] {
        var out = s
        for x in l where !out.contains(where: { deepEqual(x, $0) }) { out.append(x) }
        return out
    }

    /// `_sync.saves.<device>`: each device is the only writer of its entry → the higher `n` is newer.
    private static func newerSave(_ l: Any?, _ s: Any?) -> Any? {
        guard let lo = l as? [String: Any] else { return s }
        guard let so = s as? [String: Any] else { return l }
        let ln = number(lo["n"])?.doubleValue ?? 0, sn = number(so["n"])?.doubleValue ?? 0
        return (ln.isNaN ? 0 : ln) >= (sn.isNaN ? 0 : sn) ? l : s
    }

    // MARK: merge3

    /// Three-way merge. `base` = the last state both sides agreed on (nil = none).
    ///
    /// v2: equal values on both sides are taken once ONLY for the whole document
    /// (a retried save that landed) and for non-counter leaves. Counters always add
    /// both sides' gains. Once-only rewards (`_awards`) granted on both sides since
    /// base are counted once.
    static func merge3(base: Any?, local: Any?, server: Any?) -> Any? {
        if deepEqual(local, server) { return local }                    // whole document equal
        let out = mergeNode(base, local, server, "")
        if let o = out as? [String: Any] { return dedupeAwards(o, base, local, server) }
        return out
    }

    private static func mergeNode(_ base: Any?, _ local: Any?, _ server: Any?, _ path: String) -> Any? {
        if matches(counterPaths, path) { return counter(base, local, server) }   // never the equality shortcut
        if isSavePath(path) { return newerSave(local, server) }
        // Once-only reward entry: union (granted on both sides → keep the server's grant).
        if isAwardEntryPath(path) { return (server == nil || server is NSNull) ? local : server }
        if let l = local as? [String: Any], let s = server as? [String: Any] {
            return mergeObject(base, l, s, path)
        }
        if deepEqual(local, server) { return local }
        if deepEqual(local, base) { return server }
        if deepEqual(server, base) { return local }
        if matches(setPaths, path), let l = local as? [Any], let s = server as? [Any], isArray(l), isArray(s) {
            return union(l, s)
        }
        if matches(maxPaths, path) { return maxValue(local, server) }
        if matches(orPaths, path) { return NSNumber(value: isTrue(local) || isTrue(server)) }
        if let l = local as? [Any], let s = server as? [Any], isArray(l), isArray(s) {
            return mergeList(base, l, s)
        }
        if let ln = number(local), let sn = number(server) {
            return ln.doubleValue >= sn.doubleValue ? local : server
        }
        return local == nil ? server : local
    }

    private static func mergeObject(_ base: Any?, _ l: [String: Any], _ s: [String: Any], _ path: String) -> [String: Any] {
        let b = (base as? [String: Any]) ?? [:]
        let sc = scoped[path] ?? [:]
        var out: [String: Any] = [:]
        var keys = Array(s.keys)
        for k in l.keys where s[k] == nil { keys.append(k) }
        for k in keys {
            let child = path.isEmpty ? k : "\(path).\(k)"
            let v: Any?
            if let rule = sc[k] {
                let ls = number(l[rule.scope]), ss = number(s[rule.scope])
                if let ls, let ss, ls.doubleValue != ss.doubleValue {
                    v = ls.doubleValue > ss.doubleValue ? l[k] : s[k]
                } else if rule.tie == .counter {
                    v = counter(b[k], l[k], s[k])
                } else if deepEqual(l[k], s[k]) { v = l[k] }
                else if deepEqual(l[k], b[k]) { v = s[k] }
                else if deepEqual(s[k], b[k]) { v = l[k] }
                else { v = maxValue(l[k], s[k]) }
            } else if matches(setPaths, child) || matches(maxPaths, child) || matches(orPaths, child)
                        || matches(counterPaths, child)
                        || child.hasPrefix("\(awardsKey).") || child.hasPrefix("\(syncKey).") {
                v = mergeNode(b[k], l[k], s[k], child)
            } else if child == awardsKey || child == syncKey {
                v = l[k] == nil ? s[k] : (s[k] == nil ? l[k] : mergeNode(b[k], l[k], s[k], child))
            } else if l[k] == nil || s[k] == nil {
                // Key on one side only: keep it unless that side is unchanged from base (a removal).
                v = l[k] == nil ? (deepEqual(s[k], b[k]) ? nil : s[k])
                                : (deepEqual(l[k], b[k]) ? nil : l[k])
            } else {
                v = mergeNode(b[k], l[k], s[k], child)
            }
            if let v { out[k] = v }
        }
        return out
    }

    /// Subtract `amounts` (doc-shaped) from `doc`, never below zero. Integers stay integers.
    private static func subtract(_ doc: [String: Any], _ amounts: Any?) -> [String: Any] {
        guard let amounts = amounts as? [String: Any] else { return doc }
        var out = doc
        for (k, a) in amounts {
            if let an = number(a), let dn = number(out[k]) {
                if isInteger(an), isInteger(dn) {
                    out[k] = NSNumber(value: Swift.max(0, dn.int64Value - an.int64Value))
                } else {
                    out[k] = NSNumber(value: Swift.max(0, dn.doubleValue - an.doubleValue))
                }
            } else if a is [String: Any], let sub = out[k] as? [String: Any] {
                out[k] = subtract(sub, a)
            }
        }
        return out
    }

    /// A once-only reward granted independently on both sides since base counts once:
    /// keep the server's grant (it stays in `_awards`), remove this device's duplicate.
    private static func dedupeAwards(_ out: [String: Any], _ base: Any?, _ local: Any?, _ server: Any?) -> [String: Any] {
        let b = ((base as? [String: Any])?[awardsKey] as? [String: Any]) ?? [:]
        let l = ((local as? [String: Any])?[awardsKey] as? [String: Any]) ?? [:]
        let s = ((server as? [String: Any])?[awardsKey] as? [String: Any]) ?? [:]
        var result = out
        for key in l.keys.sorted() {
            if b[key] != nil || s[key] == nil { continue }   // not granted on both sides since base
            result = subtract(result, (l[key] as? [String: Any])?["v"])
        }
        return result
    }

    // MARK: Pruning

    /// Drop reward entries older than `awardRetentionDays` (before every upload).
    static func pruneAwards(_ doc: [String: Any], today: Int) -> [String: Any] {
        guard let awards = doc[awardsKey] as? [String: Any] else { return doc }
        var kept: [String: Any] = [:]
        for (k, e) in awards {
            if let d = number((e as? [String: Any])?["d"]), d.doubleValue < Double(today - awardRetentionDays) { continue }
            kept[k] = e
        }
        var out = doc
        out[awardsKey] = kept
        return out
    }

    // MARK: First sync on a device (no shared base) — PROFILE_SYNC.md §5

    /// True when `x` could be an ancestor of `l`: on every field that only ever grows,
    /// `l` has at least what `x` has (sets ⊇, counters ≥, max fields ≥, flags implied).
    static func dominates(_ l: Any?, _ x: Any?, path: String = "") -> Bool {
        if x == nil || x is NSNull { return true }
        if path == awardsKey || path == syncKey || path.hasPrefix("\(awardsKey).") || path.hasPrefix("\(syncKey).") {
            return true
        }
        if matches(setPaths, path) {
            guard let xs = x as? [Any], isArray(xs) else { return true }
            guard let ls = l as? [Any], isArray(ls) else { return xs.isEmpty }
            return xs.allSatisfy { v in ls.contains { deepEqual(v, $0) } }
        }
        if matches(counterPaths, path) {
            if matches(nonMonotoneCounterPaths, path) { return true }
            guard let xn = number(x) else { return true }
            return (number(l)?.doubleValue ?? 0) >= xn.doubleValue
        }
        if matches(maxPaths, path) {
            guard let xn = number(x) else { return true }
            guard let ln = number(l) else { return false }
            return ln.doubleValue >= xn.doubleValue
        }
        if matches(orPaths, path) { return !isTrue(x) || isTrue(l) }
        if let xo = x as? [String: Any] {
            let lo = (l as? [String: Any]) ?? [:]
            return xo.allSatisfy { k, v in dominates(lo[k], v, path: path.isEmpty ? k : "\(path).\(k)") }
        }
        return true                                // text, lists, scoped values: no ordering
    }

    /// The newest candidate (server copy or a recent server version) that the local
    /// profile has fully absorbed → the base for a 3-way merge. nil = none.
    static func pickBase(local: Any?, candidates: [ProfileCandidate]) -> ProfileCandidate? {
        let sorted = candidates.enumerated()
            .sorted { $0.element.version != $1.element.version ? $0.element.version > $1.element.version : $0.offset < $1.offset }
            .map(\.element)
        return sorted.first { dominates(local, $0.state) }
    }

    /// No common ancestor found: never inflate (counters → the larger side), never drop
    /// anything identified (sets/flags/max fields). May undercount — the caller keeps a
    /// recovery copy of the local profile and reports it.
    static func mergeNoBase(local: Any?, server: Any?, path: String = "") -> Any? {
        guard let local else { return server }
        guard let server else { return local }
        if path == awardsKey, let lo = local as? [String: Any], let so = server as? [String: Any] {
            return lo.merging(so) { _, s in s }
        }
        if isSavePath(path) { return newerSave(local, server) }
        if matches(setPaths, path), let l = local as? [Any], let s = server as? [Any], isArray(l), isArray(s) {
            return union(l, s)
        }
        if matches(counterPaths, path) || matches(maxPaths, path) { return maxValue(local, server) }
        if matches(orPaths, path) { return NSNumber(value: isTrue(local) || isTrue(server)) }
        if let l = local as? [String: Any], let s = server as? [String: Any] {
            let sc = scoped[path] ?? [:]
            var out: [String: Any] = [:]
            var keys = Array(s.keys)
            for k in l.keys where s[k] == nil { keys.append(k) }
            for k in keys {
                let v: Any?
                if let rule = sc[k] {
                    let ls = number(l[rule.scope]), ss = number(s[rule.scope])
                    if let ls, let ss, ls.doubleValue != ss.doubleValue {
                        v = ls.doubleValue > ss.doubleValue ? l[k] : s[k]
                    } else {
                        v = maxValue(l[k], s[k])
                    }
                } else {
                    v = mergeNoBase(local: l[k], server: s[k], path: path.isEmpty ? k : "\(path).\(k)")
                }
                if let v { out[k] = v }
            }
            return out
        }
        if let l = local as? [Any], let s = server as? [Any], isArray(l), isArray(s) {
            return l.count >= s.count ? l : s
        }
        return local
    }

    /// Counter fields where the no-base merge may have lost progress (both sides grew
    /// from an unknown point): reported with the recovery copy. Value = `{local, server}`.
    static func possibleShortfall(local: Any?, server: Any?, path: String = "") -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        if matches(counterPaths, path), let ln = number(local), let sn = number(server),
           ln.doubleValue != sn.doubleValue {
            out[path] = ["local": ln, "server": sn]
        } else if let l = local as? [String: Any], let s = server as? [String: Any] {
            for (k, v) in l where k != awardsKey && k != syncKey {
                out.merge(possibleShortfall(local: v, server: s[k], path: path.isEmpty ? k : "\(path).\(k)")) { a, _ in a }
            }
        }
        return out
    }
}
