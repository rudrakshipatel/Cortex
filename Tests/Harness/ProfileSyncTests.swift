import Foundation

// Cross-device profile sync v2 (docs/production-readiness/PROFILE_SYNC.md):
// the shared merge + first-sync vectors, engine unit checks, and a Swift port of
// Tests/ProfileMerge/sync_simulation_test.ts against an in-memory fake server
// with the same rules as migrations 7 and 8 (compare-and-set version, history of
// recent versions, sync metadata kept when an old build drops it).

private func json(_ s: String) -> ProfileJSON {
    try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! ProfileJSON
}
private func str(_ v: Any?) -> String {
    guard let v else { return "<absent>" }
    guard let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed]) else { return "\(v)" }
    return String(data: d, encoding: .utf8) ?? "?"
}
private func int(_ v: Any?) -> Int { ProfileMerge.number(v)?.intValue ?? -1 }
private func ids(_ v: Any?) -> Set<String> { Set((v as? [Any] ?? []).compactMap { $0 as? String }) }
/// Deep copy through JSON (the reference's `clone`).
private func clone(_ v: ProfileJSON?) -> ProfileJSON? {
    guard let v, let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? ProfileJSON
}
private func harnessDir() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
}

// MARK: - Fake server (sync_reference.ts FakeServer + the backstop / legacy knobs)

final class FakeProfileServer {
    var version: Int64 = 0
    var state: ProfileJSON?                       // nil = no profile row yet
    var history: [ProfileCandidate] = []
    var historyEnabled = true                     // false = migration 8 not applied
    /// Old server: migration 7 not applied (no RPC, no version).
    var legacy = false
    /// The no-regression backstop of migration 7 (lifetime XP never goes down).
    var backstop = false
    /// Runs before every RPC is handled (another device writing meanwhile).
    var beforeRPC: (() -> Void)?
    private(set) var writes = 0
    private(set) var rpcCalls = 0
    private(set) var legacyCalls = 0

    func load() -> ProfileRowRead { .found(state: clone(state), version: legacy ? nil : version) }

    func candidates() -> ProfileHistoryResponse {
        guard historyEnabled else { return .unavailable }
        return .candidates(history.suffix(10).reversed().map { ProfileCandidate(version: $0.version, state: clone($0.state)!) })
    }

    @discardableResult
    private func write(_ incoming: ProfileJSON) -> (stored: ProfileJSON, adjusted: Bool) {
        var next = incoming
        if let old = state {
            history.append(ProfileCandidate(version: version, state: clone(old)!))
            // Migration 8: an old build drops `_sync` / `_awards` → keep the stored ones.
            for k in [ProfileMerge.syncKey, ProfileMerge.awardsKey] where next[k] == nil && old[k] != nil { next[k] = old[k] }
            if backstop, let o = ProfileMerge.number(old["lifetimeXP"]),
               (ProfileMerge.number(next["lifetimeXP"])?.doubleValue ?? 0) < o.doubleValue {
                next["lifetimeXP"] = o
            }
        }
        state = clone(next)
        version += 1
        writes += 1
        return (clone(next)!, !ProfileMerge.deepEqual(next, incoming))
    }

    /// `save_profile(p_state, p_expected_version)` and the legacy upsert.
    func handle(_ req: ProfileSaveRequest) -> ProfileSaveResponse {
        switch req {
        case .rpc(let s, let expected):
            rpcCalls += 1
            if legacy { return .rpcMissing }
            beforeRPC?()
            if expected != version { return .conflict(version: version, state: clone(state)) }
            let (stored, adjusted) = write(clone(s)!)
            return .ok(version: version, adjustedState: adjusted ? stored : nil)
        case .legacy(let s):
            legacyCalls += 1
            write(clone(s)!)
            return .legacySaved
        }
    }

    /// What an old store build does: plain upsert of its own view, without sync metadata.
    func legacyUpsert(_ s: ProfileJSON) {
        var c = clone(s)!
        c[ProfileMerge.syncKey] = nil; c[ProfileMerge.awardsKey] = nil
        write(c)
    }
}

enum SimNet { case ok, lostRequest, lostReply }

private var simSeq = 0

// MARK: - Device (sync_reference.ts Device, driving the real ProfileSyncEngine)

final class SimSyncDevice {
    let id: String
    var local: ProfileJSON
    var owner: String?
    var today = 0
    /// The persisted `cx.profileSync.<uid>` (round-tripped through JSON every sync).
    private(set) var persisted: Data?
    private(set) var recovery: [(local: ProfileJSON, server: ProfileJSON, shortfall: [String: [String: Any]])] = []

    /// `local` nil = a fresh sign-in on this build (start = the reset profile);
    /// a given `local` = a profile inherited from an old build (no start) unless `start` is given.
    init(_ id: String, local: ProfileJSON? = nil, owner: String? = "acct", start: ProfileJSON? = nil) {
        self.id = id
        self.local = clone(local ?? [:])!
        self.owner = owner
        let s = local == nil ? [:] : clone(start)
        persisted = ProfileSyncRecord(start: s).encoded()
    }

    var record: ProfileSyncRecord { ProfileSyncRecord(data: persisted)! }

    private func engine() -> ProfileSyncEngine {
        var e = ProfileSyncEngine(record: record, deviceId: id)
        e.newSaveId = { simSeq += 1; return "s\(simSeq)" }
        return e
    }

    // ---- app-level progress (mirrors the apps' rules) ----
    func play(_ caseId: String, _ xp: Int, _ specialty: String, _ day: Int, _ t: Int) {
        today = Swift.max(today, day)
        registerDay(day)
        local["lifetimeXP"] = Swift.max(0, int(local["lifetimeXP"])) + xp
        local["casesFinished"] = Swift.max(0, int(local["casesFinished"])) + 1
        var at = (local["caseCompletedAt"] as? [String: Any]) ?? [:]
        at[caseId] = Swift.max(t, Swift.max(0, int(at[caseId])))
        local["caseCompletedAt"] = at
        var solved = (local["solvedCaseIDs"] as? [Any]) ?? []
        if !solved.contains(where: { ($0 as? String) == caseId }) {
            solved.append(caseId)
            local["solvedCaseIDs"] = solved
            var sp = (local["specialtySolved"] as? [String: Any]) ?? [:]
            sp[specialty] = Swift.max(0, int(sp[specialty])) + 1
            local["specialtySolved"] = sp
            award("solve:\(caseId)", day, ["specialtySolved": [specialty: 1]])
        }
    }

    func registerDay(_ day: Int) {
        if int(local["lastActiveEpochDay"]) == day { return }
        local["lastActiveEpochDay"] = Swift.max(day, Swift.max(0, int(local["lastActiveEpochDay"])))
        var days = (local["activeDays"] as? [Any]) ?? []
        if !days.contains(where: { int($0) == day }) { days.append(day) }
        local["activeDays"] = days
        local["coins"] = Swift.max(0, int(local["coins"])) + 100
        award("daily:\(day)", day, ["coins": 100])
    }

    private func award(_ key: String, _ day: Int, _ amounts: ProfileJSON) {
        var a = (local[ProfileMerge.awardsKey] as? [String: Any]) ?? [:]
        a[key] = ["d": day, "v": amounts] as [String: Any]
        local[ProfileMerge.awardsKey] = a
    }

    // ---- sync protocol ----

    /// First sync of this device for the account (no sync record).
    @discardableResult
    func bootstrap(_ server: FakeProfileServer, _ account: String) -> String {
        var e = engine()
        guard case .found(let state, let version) = server.load() else { return "failed" }
        let ownership: ProfileLocalOwnership = owner == account ? .owned : .otherAccount
        let outcome: String
        if let state {
            var history: [ProfileCandidate]?
            if e.bootstrapNeedsHistory(server: state, ownership: ownership),
               case .candidates(let c) = server.candidates() { history = c }
            let r = e.bootstrap(server: state, version: version, local: local, ownership: ownership, history: history)
            if r.recoveryLocal != nil {
                recovery.append((r.recoveryLocal ?? [:], r.recoveryServer ?? [:], r.shortfall))
            }
            local = r.apply
            outcome = r.outcome.rawValue
        } else if ownership == .otherAccount {
            let r = e.bootstrap(server: [:], version: version, local: local, ownership: ownership, history: nil)
            local = r.apply
            outcome = r.outcome.rawValue
        } else {
            e.serverEmpty(rowVersion: version, legacyServer: version == nil)
            outcome = ProfileBootstrapOutcome.localUploaded.rawValue
        }
        owner = account
        persisted = e.record.encoded()
        return outcome
    }

    /// One sync attempt (up to 4 conflict rounds). "ok" or "network".
    @discardableResult
    func sync(_ server: FakeProfileServer, _ account: String = "acct", net: () -> SimNet = { .ok }) -> String {
        if !record.bootstrapped { bootstrap(server, account) }
        var e = engine()
        defer { persisted = e.record.encoded() }
        e.beginCycle()
        while true {
            switch e.next(local: local, today: today) {
            case .load:
                if let m = e.handleLoad(server.load(), local: local) { local = m }
            case .send(let req, let stamped):
                local = stamped
                let mode = net()
                if mode == .lostRequest { _ = e.handleSave(.failed(reason: "network"), local: local); return "network" }
                let resp = server.handle(req)
                if mode == .lostReply { _ = e.handleSave(.failed(reason: "timeout"), local: local); return "network" }
                if let m = e.handleSave(resp, local: local) { local = m }
            case .done(let o):
                switch o {
                case .saved, .upToDate, .pulled: return "ok"
                case .failed, .gaveUp, .blocked: return "network"
                }
            }
        }
    }
}

/// Ground truth: XP and cases count every play; a specialty counts distinct solved
/// cases; the daily reward counts once per distinct day played on any device.
final class SimTruth {
    var xp = 0, finished = 0
    var cases: [String: String] = [:]
    var days = Set<Int>()

    func play(_ d: SimSyncDevice, _ c: String, _ xp: Int, _ sp: String, _ day: Int, _ t: Int) {
        d.play(c, xp, sp, day, t)
        self.xp += xp; finished += 1; cases[c] = sp; days.insert(day)
    }
    func playOld(_ d: SimSyncDevice, _ c: String, _ xp: Int, _ sp: String, _ day: Int, _ t: Int) { play(d, c, xp, sp, day, t) }

    @discardableResult
    func check(_ state: ProfileJSON?, _ label: String) -> Bool {
        var spec: [String: Int] = [:]
        for sp in cases.values { spec[sp, default: 0] += 1 }
        let gotSpec = ((state?["specialtySolved"] as? [String: Any]) ?? [:]).mapValues { int($0) }
        let ok = Swift.max(0, int(state?["lifetimeXP"])) == xp
            && Swift.max(0, int(state?["casesFinished"])) == finished
            && Swift.max(0, int(state?["coins"])) == 100 * days.count
            && gotSpec == spec
            && ids(state?["solvedCaseIDs"]) == Set(cases.keys)
        harnessChecks += 1
        if !ok {
            harnessFailures += 1
            print("  ✗ [\(harnessSuite)] \(label): got xp \(int(state?["lifetimeXP"])) finished \(int(state?["casesFinished"])) coins \(int(state?["coins"])) spec \(gotSpec) solved \(ids(state?["solvedCaseIDs"]).sorted()) — want xp \(xp) finished \(finished) coins \(100 * days.count) spec \(spec) solved \(cases.keys.sorted())")
        }
        return ok
    }
}

private func settle(_ server: FakeProfileServer, _ devices: [SimSyncDevice], _ label: String = "") {
    var clean = true
    for _ in 0..<3 { for d in devices where d.sync(server) != "ok" { clean = false } }
    check(clean, "\(label) clean sync")
    for d in devices { check(ProfileMerge.deepEqual(d.local, server.state), "\(label) \(d.id) converged") }
}

/// The reference's LCG, in doubles exactly like JavaScript (so runs match deno's).
private struct JSRandom {
    var seed: Double
    mutating func next() -> Double {
        seed = (seed * 1103515245 + 12345).truncatingRemainder(dividingBy: 2147483648)
        return seed / 2147483648
    }
}

// MARK: - Tests

func runProfileSyncTests() {
    suite("ProfileMerge: shared vectors (Tests/ProfileMerge/vectors.json)") {
        let url = harnessDir().appendingPathComponent("ProfileMerge/vectors.json")
        guard let data = try? Data(contentsOf: url),
              let vectors = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            check(false, "vectors.json readable at \(url.path)"); return
        }
        checkEqual(vectors.count, 38, "38 vectors")
        for v in vectors {
            let name = v["name"] as? String ?? "?"
            let base: Any? = (v["base"] is NSNull) ? nil : v["base"]
            let got = ProfileMerge.merge3(base: base, local: v["local"], server: v["server"])
            check(ProfileMerge.deepEqual(got, v["expected"]),
                  "vector \"\(name)\": got \(str(got)) expected \(str(v["expected"]))")
            // Idempotent once agreed (merge_reference_test.ts).
            let again = ProfileMerge.merge3(base: v["server"], local: got, server: v["server"])
            check(ProfileMerge.deepEqual(again, got), "idempotent: \(name)")
        }
    }

    suite("ProfileMerge: first-sync vectors (Tests/ProfileMerge/bootstrap_vectors.json)") {
        let url = harnessDir().appendingPathComponent("ProfileMerge/bootstrap_vectors.json")
        guard let data = try? Data(contentsOf: url),
              let vectors = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            check(false, "bootstrap_vectors.json readable at \(url.path)"); return
        }
        checkEqual(vectors.count, 6, "6 bootstrap vectors")
        for v in vectors {
            let name = v["name"] as? String ?? "?"
            let cands = (v["candidates"] as? [[String: Any]] ?? []).compactMap { c -> ProfileCandidate? in
                guard let ver = ProfileSyncRecord.int64(c["version"]), let s = c["state"] as? ProfileJSON else { return nil }
                return ProfileCandidate(version: ver, state: s)
            }
            // merge_reference_test.ts `bootstrap`: server = the newest candidate.
            let server = cands.enumerated().max { a, b in
                a.element.version != b.element.version ? a.element.version < b.element.version : a.offset > b.offset
            }!.element.state
            let base = ProfileMerge.pickBase(local: v["local"], candidates: cands)
            let merged = base.map { ProfileMerge.merge3(base: $0.state, local: v["local"], server: server) }
                ?? ProfileMerge.mergeNoBase(local: v["local"], server: server)
            let shortfall: [String: [String: Any]] = base == nil ? ProfileMerge.possibleShortfall(local: v["local"], server: server) : [:]
            let wantBase = ProfileSyncRecord.int64(v["expectedBaseVersion"])
            checkEqual(base?.version, wantBase, "base version: \(name)")
            check(ProfileMerge.deepEqual(merged, v["expected"]), "first sync \"\(name)\": got \(str(merged)) expected \(str(v["expected"]))")
            if let want = v["expectedShortfall"] {
                check(ProfileMerge.deepEqual(shortfall, want), "shortfall \"\(name)\": got \(str(shortfall)) expected \(str(want))")
            }
            // The engine's bootstrap gives the same answer for an owned (upgraded) profile.
            let newest = cands.max { $0.version < $1.version }!
            var e = ProfileSyncEngine(deviceId: "dev")
            let r = e.bootstrap(server: newest.state, version: newest.version, local: v["local"] as! ProfileJSON,
                                ownership: .owned, history: cands.filter { $0.version != newest.version })
            check(ProfileMerge.deepEqual(r.apply, v["expected"]), "engine bootstrap: \(name)")
            checkEqual(r.outcome, base == nil ? .mergedWithoutBase : .mergedWithHistory, "engine outcome: \(name)")
            check(r.recoveryLocal != nil, "recovery copy kept: \(name)")
        }
    }

    suite("ProfileMerge: JSON value semantics") {
        let t = json(#"{"a":true,"n":1,"f":1.0,"z":null}"#)
        check(ProfileMerge.isBool(t["a"]), "JSON true is a bool")
        check(!ProfileMerge.isBool(t["n"]), "JSON 1 is not a bool")
        check(ProfileMerge.number(t["a"]) == nil, "bool is not a number")
        check(!ProfileMerge.deepEqual(t["a"], t["n"]), "true != 1")
        check(ProfileMerge.deepEqual(t["n"], t["f"]), "1 == 1.0")
        check(!ProfileMerge.deepEqual(t["z"], nil), "null != absent")
        check(ProfileMerge.deepEqual(t["z"], NSNull()), "null == null")
        check(ProfileMerge.deepEqual(true, t["a"]), "Swift Bool == JSON true")
        check(ProfileMerge.deepEqual(5, 5.0), "Swift Int 5 == Double 5.0")
        let m = ProfileMerge.merge3(base: json(#"{"x":null}"#), local: json(#"{"x":null}"#), server: json(#"{}"#)) as? ProfileJSON
        check(m != nil && m!["x"] == nil, "server removed a key the local side didn't touch → removed")
        let c = ProfileMerge.merge3(base: json(#"{"coins":10}"#), local: json(#"{"coins":12}"#), server: json(#"{"coins":13}"#)) as? ProfileJSON
        check(ProfileMerge.number(c?["coins"]).map { !CFNumberIsFloatType($0) } ?? false, "integer counters stay integers")
        checkEqual(int(c?["coins"]), 15, "counter result")
        let or = ProfileMerge.merge3(base: json(#"{"sim":{"freeSimCaseUsed":false,"x":1}}"#),
                                     local: json(#"{"sim":{"freeSimCaseUsed":true,"x":2}}"#),
                                     server: json(#"{"sim":{"freeSimCaseUsed":false,"x":3}}"#)) as? ProfileJSON
        check(ProfileMerge.isBool((or?["sim"] as? ProfileJSON)?["freeSimCaseUsed"]), "or result is a JSON bool")
        // Award subtraction keeps integers and never goes below zero.
        let d = ProfileMerge.merge3(base: json(#"{"coins":0,"_awards":{}}"#),
                                    local: json(#"{"coins":100,"_awards":{"daily:1":{"d":1,"v":{"coins":100,"streakFreezes":-1}}},"streakFreezes":0}"#),
                                    server: json(#"{"coins":100,"_awards":{"daily:1":{"d":1,"v":{"coins":100,"streakFreezes":-1}}},"streakFreezes":0}"#)) as? ProfileJSON
        checkEqual(int(d?["coins"]), 100, "identical docs: equality shortcut (no subtraction)")
        let d2 = ProfileMerge.merge3(base: json(#"{"coins":0,"streakFreezes":2,"_awards":{}}"#),
                                     local: json(#"{"coins":100,"streakFreezes":1,"x":1,"_awards":{"daily:1":{"d":1,"v":{"coins":100,"streakFreezes":-1}}}}"#),
                                     server: json(#"{"coins":100,"streakFreezes":1,"_awards":{"daily:1":{"d":1,"v":{"coins":100,"streakFreezes":-1}}}}"#)) as? ProfileJSON
        checkEqual(int(d2?["coins"]), 100, "daily reward on both sides → once")
        checkEqual(int(d2?["streakFreezes"]), 1, "a freeze used for the same day on both devices is used once")
        check(ProfileMerge.number(d2?["coins"]).map { !CFNumberIsFloatType($0) } ?? false, "subtraction keeps integers")
        // pruneAwards
        let p = ProfileMerge.pruneAwards(json(#"{"_awards":{"old":{"d":10,"v":{}},"new":{"d":200,"v":{}},"x":{"v":{}}}}"#), today: 200)
        checkEqual(Set(((p["_awards"] as? [String: Any]) ?? [:]).keys), ["new", "x"], "entries older than 120 days pruned")
        check(ProfileMerge.deepEqual(ProfileMerge.pruneAwards(json(#"{"a":1}"#), today: 500), json(#"{"a":1}"#)), "no _awards → unchanged")
    }

    suite("ProfileSync: reply parsing and record round-trip") {
        func parse(_ status: Int, _ body: String) -> ProfileSaveResponse {
            ProfileSaveResponse.parse(status: status, body: Data(body.utf8))
        }
        if case .ok(let v, nil) = parse(200, #"{"ok":true,"version":7}"#) { checkEqual(v, 7, "ok version") } else { check(false, "ok") }
        if case .ok(8, let s?) = parse(200, #"{"ok":true,"version":8,"adjusted":true,"state":{"coins":1}}"#) {
            checkEqual(int(s["coins"]), 1, "adjusted state")
        } else { check(false, "adjusted") }
        if case .conflict(9, let s?) = parse(200, #"{"ok":false,"conflict":true,"version":9,"state":{"coins":2}}"#) {
            checkEqual(int(s["coins"]), 2, "conflict state")
        } else { check(false, "conflict") }
        if case .rpcMissing = parse(404, #"{"code":"PGRST202","message":"Could not find the function"}"#) {} else { check(false, "PGRST202 → legacy") }
        if case .failed("http_404") = parse(404, "not found") {} else { check(false, "plain 404 is a failure, not legacy") }
        if case .failed("http_503") = parse(503, "") {} else { check(false, "5xx keeps pending") }
        if case .failed("network") = ProfileSaveResponse.parse(status: 0, body: nil) {} else { check(false, "no response") }
        if case .failed("decode") = parse(200, "[]") {} else { check(false, "garbage 200") }
        // profile_merge_candidates
        func hist(_ status: Int, _ body: String) -> ProfileHistoryResponse { .parse(status: status, body: Data(body.utf8)) }
        if case .candidates(let c) = hist(200, #"[{"version":5,"state":{"a":1}},{"version":4,"state":{"a":0}}]"#) {
            checkEqual(c.map(\.version), [5, 4], "candidates parsed newest first")
        } else { check(false, "candidates") }
        if case .unavailable = hist(404, #"{"code":"PGRST202"}"#) {} else { check(false, "PGRST202 → no history") }
        if case .unavailable = hist(404, "") {} else { check(false, "404 → no history") }
        if case .unavailable = hist(400, #"{"code":"42P01","message":"relation does not exist"}"#) {} else { check(false, "42P01 → no history") }
        if case .failed = hist(500, "") {} else { check(false, "500 → failed") }
        // Record round-trip (UserDefaults).
        let r = ProfileSyncRecord(version: 4, base: json(#"{"coins":1}"#), pending: nil,
                                  unacked: [UnackedSave(id: "x1", state: json(#"{"coins":2}"#))],
                                  start: json(#"{"coins":0}"#), bootstrapped: true, n: 7)
        let back = ProfileSyncRecord(data: r.encoded())
        checkEqual(back?.version, 4, "record version")
        checkEqual(int(back?.base?["coins"]), 1, "record base")
        check(back?.pending == nil, "record pending nil")
        checkEqual(back?.unacked.map(\.id), ["x1"], "unacked ids kept")
        checkEqual(int(back?.start?["coins"]), 0, "start kept")
        checkEqual(back?.bootstrapped, true, "bootstrapped kept")
        checkEqual(back?.n, 7, "save sequence kept")
        check(ProfileSyncRecord(data: ProfileSyncRecord().encoded())?.version == nil, "legacy (nil) version survives")
        // A v1 record (bare unacked states, no flag) → bootstrapped, bare unacked dropped.
        let v1 = try! JSONSerialization.data(withJSONObject: ["version": 3, "base": ["coins": 1], "pending": NSNull(),
                                                              "unacked": [["coins": 2]]] as [String: Any])
        let r1 = ProfileSyncRecord(data: v1)
        check(r1?.bootstrapped == true && r1?.unacked.isEmpty == true && r1?.version == 3, "v1 record decodes")
        checkEqual(ProfileSyncRecord.key("u1"), "cx.profileSync.u1", "production record key unchanged")
        checkEqual(ProfileRecoveryStore.key("u1"), "cx.profileRecovery.u1", "recovery key")
    }

    suite("ProfileSync: recovery copies kept 90 days") {
        let day: TimeInterval = 86_400
        var d = ProfileRecoveryStore.appending(nil, outcome: "merged_without_base", local: json(#"{"a":1}"#),
                                               server: json(#"{"a":2}"#), shortfall: ["a": ["local": 1, "server": 2]], now: 0)
        d = ProfileRecoveryStore.appending(d, outcome: "merged_with_history", local: json(#"{"a":3}"#),
                                           server: nil, shortfall: [:], now: 50 * day)
        checkEqual(ProfileRecoveryStore.decode(d).count, 2, "two copies")
        d = ProfileRecoveryStore.appending(d, outcome: "merged_with_history", local: json(#"{"a":4}"#),
                                           server: nil, shortfall: [:], now: 100 * day)
        let e = ProfileRecoveryStore.decode(d)
        checkEqual(e.count, 2, "the 100-day-old copy was dropped")
        checkEqual(e.first?["outcome"] as? String, "merged_with_history", "newer kept")
    }

    suite("ProfileSync: engine save / pull / legacy / backstop") {
        let server = FakeProfileServer()
        server.legacyUpsert(json(#"{"lifetimeXP":100,"coins":500,"solvedCaseIDs":["s"],"position":"FY1"}"#))
        let a = SimSyncDevice("A"), b = SimSyncDevice("B")
        checkEqual(a.sync(server), "ok", "A first sync")
        checkEqual(b.sync(server), "ok", "B first sync")
        checkEqual(server.state?["position"] as? String, "FY1", "unknown (Android) key preserved")
        a.play("c1", 30, "cardio", 1, 1)
        a.local["caseXP"] = ["c1": 30]                     // a key only the other platform writes
        checkEqual(a.sync(server), "ok", "A saves")
        let saved = SimSyncDevice.saveIdOf(server.state, "A")
        check(saved != nil, "save id stamped in _sync.saves.A")
        checkEqual(int(((server.state?["_sync"] as? [String: Any])?["saves"] as? [String: Any]).flatMap { ($0["A"] as? [String: Any])?["n"] }), 1, "n = 1")
        let writes = server.writes
        checkEqual(a.sync(server), "ok", "nothing new")
        checkEqual(server.writes, writes, "no write when local == base (pull)")
        b.play("c2", 20, "neuro", 1, 2)
        checkEqual(b.sync(server), "ok", "B conflicts, merges, saves")
        check(server.state?["caseXP"] != nil && server.state?["position"] != nil, "other platform's keys survive merges")
        checkEqual(a.sync(server), "ok", "A pulls B's progress")
        check(ProfileMerge.deepEqual(a.local, server.state), "A has the server state")
        checkEqual(Set(((server.state?["_sync"] as? [String: Any])?["saves"] as? [String: Any])?.keys ?? [:].keys), ["A", "B"], "both devices' save ids")

        // Backstop (migration 7): the stored state differs from the sent one → merged back.
        server.backstop = true
        a.local["lifetimeXP"] = 1                          // a buggy regression on this device
        a.local["coins"] = int(a.local["coins"]) + 5
        checkEqual(a.sync(server), "ok", "saved (adjusted)")
        checkEqual(int(server.state?["lifetimeXP"]), 150, "server kept the higher XP")
        checkEqual(int(a.local["lifetimeXP"]), 150, "device took the stored XP back")
        check(a.record.pending == nil && ProfileMerge.deepEqual(a.record.base, server.state), "base = stored, nothing pending")
        server.backstop = false

        // Old server (migration 7 missing): save_profile 404 PGRST202 → legacy upsert.
        server.legacy = true
        a.play("c3", 7, "neuro", 2, 3)
        checkEqual(a.sync(server), "ok", "saved via the legacy upsert")
        checkEqual(server.legacyCalls, 1, "one legacy upsert")
        check(a.record.version == nil, "version cleared (legacy)")
        checkEqual(int(server.state?["lifetimeXP"]), 157, "state written")
        a.play("c4", 1, "neuro", 2, 4)
        a.sync(server)
        checkEqual(server.legacyCalls, 2, "still the legacy upsert")
    }

    suite("ProfileSync: conflicts every round → stop after 4, keep progress") {
        let server = FakeProfileServer()
        let a = SimSyncDevice("A"), b = SimSyncDevice("B")
        a.sync(server); b.sync(server)
        server.beforeRPC = { var s = server.state ?? [:]; s["other"] = int(s["other"]) + 1; _ = server.handle(.legacy(state: s)) }
        a.play("c1", 9, "cardio", 1, 1)
        let before = server.rpcCalls
        checkEqual(a.sync(server), "network", "gave up")
        checkEqual(server.rpcCalls - before, 4, "exactly 4 sends")
        check(a.record.pending != nil, "pending kept")
        checkEqual(int(a.local["lifetimeXP"]), 9, "local progress kept")
        server.beforeRPC = nil
        checkEqual(a.sync(server), "ok", "next sync succeeds")
        checkEqual(int(server.state?["lifetimeXP"]), 9, "XP saved once")
        check(a.record.pending == nil, "pending cleared")
    }

    suite("ProfileSync: bind with a record — pending kept across sign-out is merged") {
        let server = FakeProfileServer()
        let a = SimSyncDevice("A"), b = SimSyncDevice("B")
        a.sync(server); b.sync(server)
        a.play("c1", 40, "cardio", 1, 1)
        checkEqual(a.sync(server, net: { .lostRequest }), "network", "offline")
        var e = ProfileSyncEngine(record: a.record, deviceId: "A")
        check(e.record.pending != nil, "pending on disk")
        b.play("c2", 25, "neuro", 1, 2); b.sync(server)
        // Signed out (local reset), signed back in: the live state isn't this account's.
        guard case .found(let s?, let v) = server.load() else { check(false, "row"); return }
        let m = e.serverLoaded(state: s, version: v, localForAccount: nil)
        checkEqual(int(m.apply["lifetimeXP"]), 65, "pending merged with B's progress")
        check(m.saveNow, "save right away")
        // Nothing pending → the server state is applied as-is.
        var fresh = ProfileSyncEngine(record: ProfileSyncRecord(version: 1, base: [:], bootstrapped: true), deviceId: "Z")
        let m2 = fresh.serverLoaded(state: s, version: v, localForAccount: nil)
        check(ProfileMerge.deepEqual(m2.apply, s) && !m2.saveNow, "nothing pending → server applied")
        // Not bootstrapped → no pending recorded (start covers it).
        var nb = ProfileSyncEngine(deviceId: "N")
        check(!nb.notePending(local: s), "no record → nothing recorded")
        check(nb.noteSignIn(local: [:]) && !nb.noteSignIn(local: s), "start recorded once")
    }

    suite("ProfileSync: guest start the account lacks → server applied, play since sign-in kept as recovery") {
        let guestStart = json(#"{"coins":100,"solvedCaseIDs":["g1"]}"#)
        let local = json(#"{"coins":200,"solvedCaseIDs":["g1","c2"]}"#)
        let server = json(#"{"coins":50,"solvedCaseIDs":["x"]}"#)
        var e = ProfileSyncEngine(record: ProfileSyncRecord(start: guestStart), deviceId: "G")
        let r = e.bootstrap(server: server, version: 3, local: local, ownership: .guest, history: nil)
        checkEqual(r.outcome.rawValue, "server_applied", "guest never merged into a non-empty account")
        check(ProfileMerge.deepEqual(r.apply, server), "server copy applied")
        check(r.recoveryLocal.map { ProfileMerge.deepEqual($0, local) } ?? false, "play since sign-in kept as a recovery copy")
        checkEqual(r.recoveryReason ?? "", "guest_start_not_merged", "same reason as Android")
        // No play since sign-in → nothing to keep.
        var e2 = ProfileSyncEngine(record: ProfileSyncRecord(start: guestStart), deviceId: "G2")
        let r2 = e2.bootstrap(server: server, version: 3, local: guestStart, ownership: .guest, history: nil)
        check(r2.recoveryLocal == nil, "untouched guest profile → no recovery copy")
    }

    simulationTests()
}

extension SimSyncDevice {
    static func saveIdOf(_ state: ProfileJSON?, _ device: String) -> String? {
        ProfileSyncEngine.saveId(in: state, deviceId: device)
    }
}

// MARK: - sync_simulation_test.ts

private func simulationTests() {
    suite("Sim: two devices complete DIFFERENT cases offline → every play and every case counted") {
        let server = FakeProfileServer(), A = SimSyncDevice("A"), B = SimSyncDevice("B"), T = SimTruth()
        settle(server, [A, B])
        T.play(A, "c1", 40, "cardio", 1, 10); T.play(A, "c2", 35, "neuro", 1, 11)
        T.play(B, "c3", 50, "cardio", 1, 12)
        settle(server, [A, B])
        T.check(server.state, "different cases")
    }

    suite("Sim: two devices earn IDENTICAL XP from different cases → both counted") {
        let server = FakeProfileServer(), A = SimSyncDevice("A"), B = SimSyncDevice("B"), T = SimTruth()
        T.play(A, "c0", 10, "x", 1, 1); settle(server, [A, B])
        T.play(A, "c1", 30, "cardio", 2, 10)
        T.play(B, "c2", 30, "cardio", 2, 11)
        settle(server, [A, B])
        T.check(server.state, "identical XP")
    }

    suite("Sim: the same case on both devices → two plays; specialty and daily reward once") {
        let server = FakeProfileServer(), A = SimSyncDevice("A"), B = SimSyncDevice("B"), T = SimTruth()
        settle(server, [A, B])
        T.play(A, "c1", 30, "cardio", 3, 10)
        T.play(B, "c1", 45, "cardio", 3, 11)
        settle(server, [A, B])
        T.check(server.state, "same case")
    }

    suite("Sim: repeated sync with no new progress changes nothing and writes nothing") {
        let server = FakeProfileServer(), A = SimSyncDevice("A"), B = SimSyncDevice("B"), T = SimTruth()
        T.play(A, "c1", 30, "cardio", 1, 10); T.play(B, "c2", 20, "neuro", 1, 11)
        settle(server, [A, B])
        let writes = server.writes, snap = str(server.state)
        for _ in 0..<20 { A.sync(server); B.sync(server) }
        check(server.writes == writes && str(server.state) == snap, "no churn")
        T.check(server.state, "repeated sync")
    }

    suite("Sim: request lost, then reply lost, play continues, another device writes → exact") {
        let server = FakeProfileServer(), A = SimSyncDevice("A"), B = SimSyncDevice("B"), T = SimTruth()
        settle(server, [A, B])
        T.play(A, "c1", 30, "cardio", 1, 10)
        checkEqual(A.sync(server, net: { .lostRequest }), "network", "lost request")
        T.play(A, "c2", 25, "neuro", 1, 11)
        checkEqual(A.sync(server, net: { .lostReply }), "network", "lost reply (it landed)")
        T.play(A, "c3", 15, "neuro", 2, 12)
        T.play(B, "c4", 40, "cardio", 2, 13); B.sync(server)
        settle(server, [A, B])
        T.check(server.state, "interrupted")
    }

    suite("Sim: the same progress uploaded repeatedly (lost replies, retries) is never inflated") {
        let server = FakeProfileServer(), A = SimSyncDevice("A"), B = SimSyncDevice("B"), T = SimTruth()
        settle(server, [A, B])
        T.play(A, "c1", 30, "cardio", 1, 10)
        for _ in 0..<4 { A.sync(server, net: { .lostReply }) }
        T.play(B, "c2", 20, "cardio", 1, 11)
        for _ in 0..<3 { B.sync(server, net: { .lostReply }) }
        settle(server, [A, B])
        T.check(server.state, "repeated uploads")
    }

    suite("Sim: three devices syncing at the same time (interleaved conflicts) → exact") {
        let server = FakeProfileServer(), ds = ["A", "B", "C"].map { SimSyncDevice($0) }, T = SimTruth()
        settle(server, ds)
        for (i, d) in ds.enumerated() { T.play(d, "c\(i)", 10 * (i + 1), "cardio", 5, i) }
        let r = ds.map { $0.sync(server) }
        check(r.allSatisfy { $0 == "ok" }, "each eventually saved")
        settle(server, ds)
        T.check(server.state, "simultaneous")
    }

    suite("Sim: first sync after upgrading, with server history → exact") {
        let server = FakeProfileServer(), T = SimTruth()
        let old = SimSyncDevice("old")
        T.play(old, "c1", 30, "cardio", 1, 10)
        server.legacyUpsert(old.local)
        T.play(old, "c2", 20, "neuro", 2, 20)
        let B = SimSyncDevice("B"); B.sync(server)
        T.play(B, "c3", 50, "cardio", 2, 21); B.sync(server)
        let A = SimSyncDevice("A", local: old.local)
        checkEqual(A.bootstrap(server, "acct"), "merged_with_history", "history provides the common base")
        settle(server, [A, B])
        T.check(server.state, "upgrade with history")
        checkEqual(A.recovery.count, 1, "a recovery copy is always kept on an upgrade merge")
    }

    suite("Sim: first sync without server history → no inflation, nothing identified lost, recovery kept") {
        let server = FakeProfileServer(); server.historyEnabled = false
        let old = SimSyncDevice("old")
        old.play("c1", 30, "cardio", 1, 10); server.legacyUpsert(old.local)
        old.play("c2", 20, "neuro", 2, 20)
        let B = SimSyncDevice("B"); B.sync(server); B.play("c3", 50, "cardio", 2, 21); B.sync(server)
        let A = SimSyncDevice("A", local: old.local)
        checkEqual(A.bootstrap(server, "acct"), "merged_without_base", "no base")
        settle(server, [A, B])
        let xp = int(server.state?["lifetimeXP"])
        check(xp >= 80 && xp <= 100, "never above the truth (100): \(xp)")
        checkEqual(ids(server.state?["solvedCaseIDs"]).isSuperset(of: ["c1", "c2", "c3"]), true, "every solved case kept")
        check(A.recovery.count == 1 && A.recovery[0].shortfall["lifetimeXP"] != nil, "recovery copy + shortfall reported")
    }

    suite("Sim: offline play on a fresh sign-in (first load failed) merged exactly from the reset profile") {
        let server = FakeProfileServer(), A = SimSyncDevice("A"), B = SimSyncDevice("B"), T = SimTruth()
        T.play(A, "c1", 30, "cardio", 1, 10); A.sync(server)
        T.play(B, "c1", 20, "cardio", 2, 11); T.play(B, "c2", 25, "neuro", 2, 12)
        checkEqual(B.bootstrap(server, "acct"), "merged_from_start", "certain base")
        settle(server, [A, B])
        T.check(server.state, "fresh sign-in offline")
    }

    suite("Sim: randomised upgrades (300) never inflate and never drop a solved case") {
        var rnd = JSRandom(seed: 7)
        var exact = 0, bad = 0
        for run in 0..<300 {
            let server = FakeProfileServer(), T = SimTruth(), old = SimSyncDevice("old"), B = SimSyncDevice("B")
            var t = 0, day = 1
            func playOld() {
                let c = Int(rnd.next() * 40), xp = 5 + Int(rnd.next() * 4) * 5
                T.play(old, "c\(c)", xp, c % 2 == 1 ? "cardio" : "neuro", day, { t += 1; return t }())
            }
            func playB() {
                let c = Int(rnd.next() * 40)
                T.play(B, "c\(c)", 5 + Int(rnd.next() * 4) * 5, c % 2 == 1 ? "cardio" : "neuro", day, { t += 1; return t }())
            }
            var i = 0
            while i < 1 + Int(rnd.next() * 4) { playOld(); i += 1 }   // JS re-evaluates the bound each time
            server.legacyUpsert(old.local)
            for _ in 0..<6 {
                if rnd.next() < 0.2 { day += 1 }
                if rnd.next() < 0.5 { playOld() } else { playB(); B.sync(server) }
            }
            let A = SimSyncDevice("A", local: old.local)
            A.bootstrap(server, "acct")
            var clean = true
            for _ in 0..<3 { for d in [A, B] where d.sync(server) != "ok" { clean = false } }
            let s = server.state
            let xp = int(s?["lifetimeXP"]), fin = int(s?["casesFinished"])
            let okRun = clean && xp <= T.xp && fin <= T.finished && ids(s?["solvedCaseIDs"]).isSuperset(of: Set(T.cases.keys))
                && A.recovery.count == 1 && ProfileMerge.deepEqual(A.local, s) && ProfileMerge.deepEqual(B.local, s)
            if !okRun { bad += 1; if bad <= 3 { print("    run \(run): xp \(xp)/\(T.xp) finished \(fin)/\(T.finished)") } }
            if xp == T.xp && fin == T.finished { exact += 1 }
        }
        checkEqual(bad, 0, "no run inflated, dropped a solved case, lost its recovery copy or failed to converge")
        print("    upgrade merges exact in \(exact)/300 random runs (reference: 291/300)")
        check(exact >= 240, "exact in \(exact)/300 (≥ 240)")
        checkEqual(exact, 291, "same exactness as the TypeScript reference")
    }

    suite("Sim: account switch — progress owned by account A is never merged into account B") {
        let sA = FakeProfileServer(), sB = FakeProfileServer()
        let phone = SimSyncDevice("P", local: [:], owner: "A")
        phone.play("c1", 30, "cardio", 1, 10); phone.sync(sA, "A")
        phone.play("c2", 99, "cardio", 1, 11)
        let unsyncedA = clone(phone.local)!
        let other = SimSyncDevice("Q", local: [:], owner: "B"); other.play("x", 5, "neuro", 1, 1); other.sync(sB, "B")
        let bBefore = str(sB.state)
        let phoneAsB = SimSyncDevice("P", local: unsyncedA, owner: "A")
        phoneAsB.sync(sB, "B")
        checkEqual(str(sB.state), bBefore, "B's profile untouched by A's progress")
        check(ProfileMerge.deepEqual(phoneAsB.local, sB.state), "phone now shows B's profile")
        phone.sync(sA, "A")
        checkEqual(int(sA.state?["lifetimeXP"]), 129, "A kept its offline progress")
    }

    suite("Sim: randomised 300 runs × 3 devices, random plays/days/network failures → ground truth") {
        var rnd = JSRandom(seed: 42)
        let nets: [SimNet] = [.ok, .ok, .ok, .lostRequest, .lostReply]
        var failedRuns = 0
        let checksBefore = harnessFailures
        for run in 0..<300 {
            let server = FakeProfileServer(), ds = ["A", "B", "C"].map { SimSyncDevice($0) }, T = SimTruth()
            var day = 1, t = 0
            for _ in 0..<40 {
                let d = ds[Int(rnd.next() * 3)]
                let r = rnd.next()
                if r < 0.1 { day += 1 }
                else if r < 0.6 {
                    let c = Int(rnd.next() * 12)
                    t += 1
                    T.play(d, "c\(c)", 5 + Int(rnd.next() * 4) * 5, c % 2 == 1 ? "cardio" : "neuro", day, t)
                } else {
                    d.sync(server, net: { nets[Int(rnd.next() * Double(nets.count))] })   // drawn per send, as in JS
                }
            }
            var clean = true
            for _ in 0..<3 { for d in ds where d.sync(server) != "ok" { clean = false } }
            let converged = ds.allSatisfy { ProfileMerge.deepEqual($0.local, server.state) }
            let before = harnessFailures
            T.check(server.state, "run \(run)")
            if !clean || !converged || harnessFailures != before {
                failedRuns += 1
                if !clean || !converged { print("    run \(run): clean \(clean) converged \(converged)") }
            }
        }
        checkEqual(failedRuns, 0, "every run exact, clean and converged")
        _ = checksBefore
    }
}
