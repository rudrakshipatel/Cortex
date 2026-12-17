import Foundation

// Pure client side of the cross-device profile sync protocol, v2
// (docs/production-readiness/PROFILE_SYNC.md §4–§6). A port of
// Tests/ProfileMerge/sync_reference.ts (Device.sync / Device.bootstrap).
// Foundation only — exercised by the standalone harness in Tests/Harness
// against a fake server that models the real one (CAS on version, history of
// recent versions, sync metadata kept when an old build drops it).
//
// The app drives one sync cycle like this (AppState.runProfileSync):
//
//     engine.beginCycle()
//     loop {
//         switch engine.next(local: export(), today: day) {
//         case .load:                 merged = engine.handleLoad(await loadRow(), local: export())
//         case .send(let req, let stamped):
//             applyMeta(stamped)      // local = the stamped (pruned) state
//             merged = engine.handleSave(await send(req), local: export())
//         case .done(let outcome):    return outcome
//         }
//         if let merged { apply(merged) }
//         persist(engine.record)
//     }

typealias ProfileJSON = [String: Any]

/// A save whose reply never arrived (it may or may not have landed).
struct UnackedSave {
    var id: String
    var state: ProfileJSON
}

/// What this device persists per account (`cx.profileSync.<uid>`).
struct ProfileSyncRecord {
    /// Last server version this device has seen (nil = legacy server / unknown).
    var version: Int64?
    /// The server state at that version (the last agreed state). nil = none yet
    /// (an empty account being created).
    var base: ProfileJSON?
    /// The last local state for this account that the server hasn't confirmed —
    /// merged in on the next sign-in when the live state is no longer this account's.
    var pending: ProfileJSON?
    /// Saves sent with `version` whose reply was lost (oldest first). At most one
    /// can have landed; resolved by save id before anything new is sent (§4.3).
    var unacked: [UnackedSave] = []
    /// The profile at sign-in on this build, before the first successful load
    /// (§5 "merged_from_start"). Cleared once the device has bootstrapped.
    var start: ProfileJSON?
    /// This device has done its first sync for the account (§5).
    var bootstrapped = false
    /// This device's save sequence number for this account (`_sync.saves.<device>.n`).
    var n: Int64 = 0

    /// Unresolved lost-reply saves kept before a device stops sending (none is dropped).
    static let maxUnacked = 20

    init(version: Int64? = nil, base: ProfileJSON? = nil, pending: ProfileJSON? = nil,
         unacked: [UnackedSave] = [], start: ProfileJSON? = nil, bootstrapped: Bool = false, n: Int64 = 0) {
        self.version = version; self.base = base; self.pending = pending; self.unacked = unacked
        self.start = start; self.bootstrapped = bootstrapped; self.n = n
    }

    /// `cx.profileSync.<uid>` — production key name; never change it.
    static func key(_ uid: String) -> String { "cx.profileSync.\(uid)" }

    func encoded() -> Data? {
        var o: [String: Any] = [:]
        o["v"] = 2
        o["version"] = version.map { NSNumber(value: $0) } ?? NSNull()
        o["base"] = base ?? NSNull()
        o["pending"] = pending ?? NSNull()
        o["unacked"] = unacked.map { ["id": $0.id, "state": $0.state] as [String: Any] }
        o["start"] = start ?? NSNull()
        o["bootstrapped"] = bootstrapped
        o["n"] = NSNumber(value: n)
        return try? JSONSerialization.data(withJSONObject: o)
    }

    init?(data: Data?) {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        version = ProfileSyncRecord.int64(o["version"])
        base = o["base"] as? ProfileJSON
        pending = o["pending"] as? ProfileJSON
        // v1 records kept bare states (no ids): those can't be resolved by id → dropped.
        unacked = (o["unacked"] as? [Any])?.compactMap { e -> UnackedSave? in
            guard let d = e as? [String: Any], let id = d["id"] as? String, let s = d["state"] as? ProfileJSON else { return nil }
            return UnackedSave(id: id, state: s)
        } ?? []
        start = o["start"] as? ProfileJSON
        // A v1 record that holds a base / pending / version has synced this account before.
        bootstrapped = (o["bootstrapped"] as? Bool) ?? (base != nil || pending != nil || version != nil)
        n = ProfileSyncRecord.int64(o["n"]) ?? 0
    }

    static func int64(_ v: Any?) -> Int64? { ProfileMerge.number(v)?.int64Value }
}

/// One request the sync wants sent.
enum ProfileSaveRequest {
    /// `save_profile(p_state, p_expected_version)`.
    case rpc(state: ProfileJSON, expectedVersion: Int64)
    /// The legacy `profiles` upsert (old server, migration not applied).
    case legacy(state: ProfileJSON)

    var state: ProfileJSON {
        switch self { case .rpc(let s, _), .legacy(let s): return s }
    }
}

/// The outcome of one request.
enum ProfileSaveResponse {
    /// `{ok:true, version}`; `adjustedState` = the stored state when the
    /// server's no-regression backstop changed something.
    case ok(version: Int64, adjustedState: ProfileJSON?)
    /// `{ok:false, conflict:true, version, state}` (state nil = no row).
    case conflict(version: Int64, state: ProfileJSON?)
    /// 404 PGRST202: the RPC doesn't exist (old server) → legacy upsert.
    case rpcMissing
    /// The legacy upsert succeeded.
    case legacySaved
    /// Network error / timeout / 5xx / anything else: keep everything, retry later.
    case failed(reason: String)

    /// Parse a `save_profile` HTTP reply. `status` 0 = no response at all.
    static func parse(status: Int, body: Data?) -> ProfileSaveResponse {
        let text = body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        guard (200...299).contains(status) else {
            if status == 404, text.contains("PGRST202") { return .rpcMissing }
            return .failed(reason: status == 0 ? "network" : "http_\(status)")
        }
        guard let body, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let version = ProfileSyncRecord.int64(o["version"]) else { return .failed(reason: "decode") }
        if (o["ok"] as? Bool) == true {
            let adjusted = (o["adjusted"] as? Bool) == true
            return .ok(version: version, adjustedState: adjusted ? (o["state"] as? ProfileJSON ?? [:]) : nil)
        }
        if (o["conflict"] as? Bool) == true {
            return .conflict(version: version, state: o["state"] as? ProfileJSON)
        }
        return .failed(reason: "decode")
    }
}

/// A read of the account's profile row during a sync cycle.
enum ProfileRowRead {
    /// `state` nil = no profile yet; `version` nil = old server (no column).
    case found(state: ProfileJSON?, version: Int64?)
    case failed
}

/// What the RPCs of migration 8 returned (`profile_merge_candidates`).
enum ProfileHistoryResponse {
    case candidates([ProfileCandidate])
    /// 404 / PGRST202 / 42P01: migration 8 is not applied → no history.
    case unavailable
    /// Network or other error.
    case failed

    /// Parse `profile_merge_candidates(p_limit)` (jsonb array `[{version, state}]`, newest first).
    static func parse(status: Int, body: Data?) -> ProfileHistoryResponse {
        let text = body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        guard (200...299).contains(status) else {
            if status == 404 || text.contains("PGRST202") || text.contains("42P01") || text.contains("42883") {
                return .unavailable
            }
            return .failed
        }
        guard let body, let arr = (try? JSONSerialization.jsonObject(with: body)) as? [Any] else { return .failed }
        return .candidates(arr.compactMap { e in
            guard let o = e as? [String: Any], let v = ProfileSyncRecord.int64(o["version"]),
                  let s = o["state"] as? ProfileJSON else { return nil }
            return ProfileCandidate(version: v, state: s)
        })
    }
}

/// Whose progress the device's local profile is (§4.4).
enum ProfileLocalOwnership {
    /// Made while signed in as this account, or an old build's profile whose stored
    /// session uid is this account (adoption rule).
    case owned
    /// Made while signed out.
    case guest
    /// Belongs to a different account.
    case otherAccount
}

/// §5 outcomes (telemetry `profile_bootstrap.outcome`).
enum ProfileBootstrapOutcome: String {
    case serverApplied = "server_applied"
    case localUploaded = "local_uploaded"
    case mergedFromStart = "merged_from_start"
    case mergedWithHistory = "merged_with_history"
    case mergedWithoutBase = "merged_without_base"

    /// Upgrade-path merges keep a recovery copy (§6).
    var keepsRecovery: Bool { self == .mergedWithHistory || self == .mergedWithoutBase }
}

/// The result of a first sync with a profile row.
struct ProfileBootstrapResult {
    var outcome: ProfileBootstrapOutcome
    /// The state to apply locally.
    var apply: ProfileJSON
    /// Local progress was merged in → save right away.
    var saveNow: Bool
    /// The base version chosen by `pickBase` (merged_with_history).
    var baseVersion: Int64?
    /// Pre-merge copies for the recovery record (upgrade path only).
    var recoveryLocal: ProfileJSON?
    /// Recovery reason when it differs from the outcome (e.g. "guest_start_not_merged").
    var recoveryReason: String? = nil
    var recoveryServer: ProfileJSON?
    var shortfall: [String: [String: Any]] = [:]
}

/// What a (re)bind with an existing sync record should do with the loaded row.
struct ProfileBindMerge {
    var apply: ProfileJSON
    var saveNow: Bool
}

enum ProfileSyncStep {
    /// Read the account's row (unacked resolution or pull).
    case load
    /// Send this request. `stamped` = the local state with its new save id and
    /// pruned rewards: the caller makes it the live state before sending.
    case send(ProfileSaveRequest, stamped: ProfileJSON)
    case done(ProfileSyncOutcome)
}

enum ProfileSyncOutcome: Equatable {
    /// The server confirmed our state.
    case saved
    /// Nothing to send; the server had nothing new.
    case upToDate
    /// Nothing to send; another device's progress was merged in.
    case pulled
    /// Network / server error: everything kept, retry later.
    case failed
    /// Conflicts in every round: everything kept, retry later.
    case gaveUp
    /// Too many unresolved lost replies: wait (progress stays local).
    case blocked
}

struct ProfileSyncEngine {
    private(set) var record: ProfileSyncRecord
    /// Stable id of this install (`_sync.saves.<deviceId>`).
    let deviceId: String
    /// Save id generator (deterministic in tests).
    var newSaveId: () -> String = { UUID().uuidString.lowercased() }

    /// Up to 4 sends per cycle (each conflict merges and resends).
    static let maxRounds = 4

    private enum Phase { case idle, resolving, pulling, sending(ProfileJSON) }
    private var phase = Phase.idle
    private(set) var rounds = 0
    private var resolved = false
    private var pulled = false
    private var pullMerged = false
    private var finished: ProfileSyncOutcome?

    init(record: ProfileSyncRecord = ProfileSyncRecord(), deviceId: String) {
        self.record = record; self.deviceId = deviceId
    }

    // MARK: Sign-in / first sync (§5)

    /// Remember the profile at sign-in (before the first successful load), once.
    @discardableResult
    mutating func noteSignIn(local: ProfileJSON) -> Bool {
        guard !record.bootstrapped, record.start == nil else { return false }
        record.start = local
        return true
    }

    /// Whether the first sync against `server` will need `profile_merge_candidates`.
    func bootstrapNeedsHistory(server: ProfileJSON, ownership: ProfileLocalOwnership) -> Bool {
        if ownership == .otherAccount { return false }
        if let start = record.start, ProfileMerge.dominates(server, start) { return false }
        return ownership == .owned
    }

    /// First sync for this account on this device, with a profile row (§5).
    /// `history` = the recent server versions (nil = unavailable / not fetched).
    mutating func bootstrap(server: ProfileJSON, version: Int64?, local: ProfileJSON,
                            ownership: ProfileLocalOwnership, history: [ProfileCandidate]?) -> ProfileBootstrapResult {
        var result: ProfileBootstrapResult
        if ownership == .otherAccount {
            result = ProfileBootstrapResult(outcome: .serverApplied, apply: server, saveNow: false)
        } else if let start = record.start, ProfileMerge.dominates(server, start) {
            // Certain: this device began tracking the account from `start`, so everything in
            // local beyond `start` is this device's own play.
            let merged = (ProfileMerge.merge3(base: start, local: local, server: server) as? ProfileJSON) ?? server
            result = ProfileBootstrapResult(outcome: .mergedFromStart, apply: merged, saveNow: false)
        } else if ownership == .owned {
            // Upgraded from an old build: the newest server version the local profile has
            // fully absorbed (can only undercount, never inflate); recovery copy always kept.
            let cands = [ProfileCandidate(version: version ?? 0, state: server)] + (history ?? [])
            let base = ProfileMerge.pickBase(local: local, candidates: cands)
            let merged: ProfileJSON
            if let base {
                merged = (ProfileMerge.merge3(base: base.state, local: local, server: server) as? ProfileJSON) ?? server
            } else {
                merged = (ProfileMerge.mergeNoBase(local: local, server: server) as? ProfileJSON) ?? server
            }
            result = ProfileBootstrapResult(
                outcome: base != nil ? .mergedWithHistory : .mergedWithoutBase, apply: merged, saveNow: false,
                baseVersion: base?.version, recoveryLocal: local, recoveryServer: server,
                shortfall: base != nil ? [:] : ProfileMerge.possibleShortfall(local: local, server: server))
        } else {
            // A guest profile is never merged into a non-empty account. If the device played
            // since sign-in (local moved past `start`), that play can't be separated from the
            // guest progress safely — keep it as a recovery copy instead of discarding it.
            result = ProfileBootstrapResult(outcome: .serverApplied, apply: server, saveNow: false)
            if let start = record.start, !ProfileMerge.deepEqual(local, start) {
                result.recoveryLocal = local
                result.recoveryReason = "guest_start_not_merged"
                result.recoveryServer = server
                result.shortfall = ProfileMerge.possibleShortfall(local: local, server: server)
            }
        }
        result.saveNow = !ProfileMerge.deepEqual(result.apply, server)
        record.version = version
        record.base = server
        record.unacked = []
        record.start = nil
        record.bootstrapped = true
        record.pending = result.saveNow ? result.apply : nil
        return result
    }

    /// The account has no profile yet: local becomes the profile (created through
    /// `save_profile` with the row's version or 0, or the legacy upsert when the
    /// row exists without a `version` column).
    mutating func serverEmpty(rowVersion: Int64?, legacyServer: Bool) {
        record.version = legacyServer ? nil : (rowVersion ?? 0)
        record.base = nil
        record.unacked = []
        record.start = nil
        record.bootstrapped = true
    }

    // MARK: Bind with an existing record

    /// A profile row was loaded for an account this device has synced before.
    /// `localForAccount` = the live state IF it belongs to this account; else the
    /// persisted `pending` is used. Same rules as the sync cycle: resolve lost
    /// replies by save id, merge from the landed save or `base` when the server
    /// moved, otherwise keep local (the next save sends it).
    mutating func serverLoaded(state server: ProfileJSON, version: Int64?,
                               localForAccount: ProfileJSON?) -> ProfileBindMerge {
        guard let candidate = localForAccount ?? record.pending else {
            record.version = version; record.base = server; record.pending = nil; record.unacked = []
            return ProfileBindMerge(apply: server, saveNow: false)
        }
        let landed = landedSave(in: server)
        let moved = version != record.version || (version == nil && !ProfileMerge.deepEqual(server, record.base))
        var merged = candidate
        if landed != nil || moved || record.base == nil {
            merged = (ProfileMerge.merge3(base: landed?.state ?? record.base, local: candidate, server: server) as? ProfileJSON) ?? server
            record.base = server; record.version = version; record.unacked = []
        }
        let changed = !ProfileMerge.deepEqual(merged, record.base)
        record.pending = changed ? merged : nil
        return ProfileBindMerge(apply: merged, saveNow: changed)
    }

    /// A local change while the account is not bound (no save sent): remember it as
    /// `pending` so it is merged in even after a sign-out. Only once this device has
    /// bootstrapped the account (before that, `start` covers it).
    @discardableResult
    mutating func notePending(local: ProfileJSON) -> Bool {
        guard record.bootstrapped else { return false }
        if record.pending == nil, let base = record.base, ProfileMerge.deepEqual(local, base) { return false }
        record.pending = local
        return true
    }

    // MARK: Sync cycle (§4)

    mutating func beginCycle() {
        phase = .idle; rounds = 0; resolved = false; pulled = false; pullMerged = false; finished = nil
    }

    /// The next step for the live local state.
    mutating func next(local: ProfileJSON, today: Int) -> ProfileSyncStep {
        if let f = finished { return .done(f) }
        // Saves whose reply was lost: resolve them with a read before sending anything new.
        if !resolved, !record.unacked.isEmpty, record.version != nil {
            phase = .resolving
            return .load
        }
        resolved = true
        if rounds >= Self.maxRounds { finished = .gaveUp; return .done(.gaveUp) }
        if let base = record.base, ProfileMerge.deepEqual(local, base) {
            record.pending = nil
            // Nothing to send: pull (once per cycle; old servers have no versions to compare).
            if record.version != nil, !pulled { phase = .pulling; return .load }
            finished = pullMerged ? .pulled : .upToDate
            return .done(finished!)
        }
        let stamped = stamp(local, today: today)
        record.pending = stamped.state
        phase = .sending(stamped.state)
        if let v = record.version {
            record.unacked.append(UnackedSave(id: stamped.id, state: stamped.state))
            return .send(.rpc(state: stamped.state, expectedVersion: v), stamped: stamped.state)
        }
        return .send(.legacy(state: stamped.state), stamped: stamped.state)
    }

    /// The row read for `.load`. Returns the merged state to apply, if any.
    mutating func handleLoad(_ read: ProfileRowRead, local: ProfileJSON) -> ProfileJSON? {
        let current = phase
        phase = .idle
        guard case .found(let state, let version) = read else { finished = .failed; return nil }
        switch current {
        case .resolving:
            resolved = true
            let landed = landedSave(in: state)
            if landed != nil || version != record.version {
                guard let state else {
                    // The row is gone or reset: start over from the server's version.
                    record.version = version; record.base = nil; record.unacked = []
                    return nil
                }
                let merged = (ProfileMerge.merge3(base: landed?.state ?? record.base, local: local, server: state) as? ProfileJSON) ?? state
                record.base = state; record.version = version; record.unacked = []
                return merged
            }
            // Nothing moved: keep sending (never drop a save blindly) — up to the limit.
            if record.unacked.count >= ProfileSyncRecord.maxUnacked { finished = .blocked }
            return nil
        case .pulling:
            pulled = true
            guard version != record.version, let state else { return nil }
            let merged = (ProfileMerge.merge3(base: record.base, local: local, server: state) as? ProfileJSON) ?? state
            record.base = state; record.version = version
            pullMerged = true
            return merged
        default:
            return nil
        }
    }

    /// The reply for `.send`. Returns the merged state to apply, if any.
    mutating func handleSave(_ response: ProfileSaveResponse, local: ProfileJSON) -> ProfileJSON? {
        guard case .sending(let sent) = phase else { return nil }
        phase = .idle
        switch response {
        case .ok(let version, let adjusted):
            record.version = version
            record.unacked = []
            finished = .saved
            if let stored = adjusted {
                // The backstop kept a higher server value: merge it into what we have now.
                let merged = (ProfileMerge.merge3(base: sent, local: local, server: stored) as? ProfileJSON) ?? stored
                record.base = stored
                record.pending = ProfileMerge.deepEqual(merged, stored) ? nil : merged
                return merged
            }
            record.base = sent
            record.pending = ProfileMerge.deepEqual(local, sent) ? nil : local
            return nil
        case .conflict(let version, let state):
            // Did one of our unacknowledged saves land? (its id is in the server copy)
            let landed = landedSave(in: state)
                ?? state.flatMap { s in record.unacked.first { ProfileMerge.deepEqual($0.state, s) } }
            let base = landed?.state ?? record.base
            let merged = state.map { (ProfileMerge.merge3(base: base, local: local, server: $0) as? ProfileJSON) ?? $0 } ?? local
            record.base = state; record.version = version; record.unacked = []
            record.pending = merged
            rounds += 1
            return merged
        case .rpcMissing:
            record.version = nil
            record.unacked = []
            return nil                       // next() sends the legacy upsert
        case .legacySaved:
            record.unacked = []
            record.base = sent
            record.pending = ProfileMerge.deepEqual(local, sent) ? nil : local
            finished = .saved
            return nil
        case .failed:
            finished = .failed               // keep pending / unacked / the same expected version
            return nil
        }
    }

    // MARK: Helpers

    /// The unacked save whose id the server copy carries for this device.
    private func landedSave(in state: ProfileJSON?) -> UnackedSave? {
        guard let id = Self.saveId(in: state, deviceId: deviceId) else { return nil }
        return record.unacked.first { $0.id == id }
    }

    static func saveId(in state: ProfileJSON?, deviceId: String) -> String? {
        let saves = (state?[ProfileMerge.syncKey] as? [String: Any])?["saves"] as? [String: Any]
        return (saves?[deviceId] as? [String: Any])?["id"] as? String
    }

    /// Prune old rewards, then stamp `_sync.saves[deviceId] = {id, n+1}`.
    private mutating func stamp(_ state: ProfileJSON, today: Int) -> (state: ProfileJSON, id: String) {
        var s = ProfileMerge.pruneAwards(state, today: today)
        var sync = (s[ProfileMerge.syncKey] as? [String: Any]) ?? [:]
        var saves = (sync["saves"] as? [String: Any]) ?? [:]
        let seen = ProfileSyncRecord.int64((saves[deviceId] as? [String: Any])?["n"]) ?? 0
        record.n = Swift.max(record.n, seen) + 1
        let id = newSaveId()
        saves[deviceId] = ["id": id, "n": NSNumber(value: record.n)] as [String: Any]
        sync["saves"] = saves
        s[ProfileMerge.syncKey] = sync
        return (s, id)
    }
}

// MARK: - Recovery copies (§6)

/// Pre-merge copies kept on the device (`cx.profileRecovery.<uid>`, 90 days).
enum ProfileRecoveryStore {
    static let retentionDays = 90

    /// `cx.profileRecovery.<uid>` — production key name; never change it.
    static func key(_ uid: String) -> String { "cx.profileRecovery.\(uid)" }

    /// Append an entry and drop entries older than 90 days. `now` in seconds since 1970.
    static func appending(_ data: Data?, outcome: String, local: ProfileJSON, server: ProfileJSON?,
                          shortfall: [String: [String: Any]], now: TimeInterval) -> Data? {
        var entries = decode(data)
        entries.removeAll { (ProfileMerge.number($0["at"])?.doubleValue ?? 0) < now - Double(retentionDays) * 86_400 }
        var e: [String: Any] = ["at": NSNumber(value: now), "outcome": outcome, "local": local, "shortfall": shortfall]
        if let server { e["server"] = server }
        entries.append(e)
        return try? JSONSerialization.data(withJSONObject: entries)
    }

    static func decode(_ data: Data?) -> [[String: Any]] {
        guard let data, let arr = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return arr.compactMap { $0 as? [String: Any] }
    }
}
