import Foundation

/// A tiny model of AppState's bind flow (Shared/Models/Models.swift
/// `performBind` / `pushProfileNow`) driven by ProfileBindMachine, with a fake
/// server, so the scenarios can be checked end to end: the cloud profile must
/// never be overwritten by local state unless the account is bound.
final class FakeBindDriver {
    var machine = ProfileBindMachine()
    var signedInUser: String?
    var deviceHadAccount = false
    var local = "local-progress"
    var cloud: [String: String] = [:]           // user → stored state ("<garbage>" = undecodable)
    var loadFails: [String: String] = [:]       // user → failure reason
    var saveFails = false
    var scheduledRetry: TimeInterval?
    var writes = 0
    /// Runs between the load and the decision (to simulate an account switch).
    var onAfterLoad: (() -> Void)?

    func bind() {
        guard let uid = signedInUser, machine.begin(user: uid) else { return }
        let kind: ProfileLoadKind
        var decoded: String?
        if let r = loadFails[uid] { kind = .failed(reason: r) }
        else if let state = cloud[uid] {
            decoded = state == "<garbage>" ? nil : state
            kind = .found(decodes: decoded != nil)
        } else { kind = .empty }
        onAfterLoad?(); onAfterLoad = nil
        var bound = false
        switch ProfileBindMachine.decide(load: kind, startedFor: uid, currentUser: signedInUser,
                                         deviceHadAccount: deviceHadAccount) {
        case .applyAndBind:
            local = decoded!; deviceHadAccount = true; bound = true
        case .createFresh(let reset):
            if reset { local = "fresh" }
            if !saveFails, signedInUser == uid { cloud[uid] = local; writes += 1; deviceHadAccount = true; bound = true }
        case .retry, .ignoreStale:
            break
        }
        scheduledRetry = machine.finish(user: uid, bound: bound, currentUser: signedInUser)
    }

    /// Autosave / pushProfileNow: only while bound.
    func autosave() {
        guard let uid = signedInUser, machine.isBound(uid) else { return }
        cloud[uid] = local; writes += 1
    }
}

func runProfileBindTests() {
    suite("ProfileBind: backoff schedule") {
        checkEqual(ProfileBindMachine.retryDelay(afterFailures: 1), 2, "1st retry")
        checkEqual(ProfileBindMachine.retryDelay(afterFailures: 2), 5, "2nd retry")
        checkEqual(ProfileBindMachine.retryDelay(afterFailures: 3), 15, "3rd retry")
        checkEqual(ProfileBindMachine.retryDelay(afterFailures: 4), 30, "4th retry")
        checkEqual(ProfileBindMachine.retryDelay(afterFailures: 5), 60, "5th retry")
        checkEqual(ProfileBindMachine.retryDelay(afterFailures: 50), 60, "steady retry")
    }

    suite("ProfileBind: network failure keeps local, never writes, retries") {
        let d = FakeBindDriver()
        d.signedInUser = "A"; d.cloud["A"] = "server-progress"; d.loadFails["A"] = "network"
        var delays: [TimeInterval] = []
        for _ in 0..<6 { d.bind(); delays.append(d.scheduledRetry ?? -1); d.autosave() }
        checkEqual(delays, [2, 5, 15, 30, 60, 60], "retry delays")
        checkEqual(d.cloud["A"], "server-progress", "server profile untouched")
        checkEqual(d.local, "local-progress", "local progress untouched")
        checkEqual(d.writes, 0, "no writes while unbound")
        check(!d.machine.isBound("A"), "not bound")
        // Network back → loads, applies, binds, autosave allowed.
        d.loadFails["A"] = nil
        d.bind()
        check(d.machine.isBound("A"), "bound after recovery")
        checkEqual(d.local, "server-progress", "server state applied")
        check(d.scheduledRetry == nil, "no retry once bound")
        d.local = "server-progress+1"; d.autosave()
        checkEqual(d.cloud["A"], "server-progress+1", "autosave after bind")
    }

    suite("ProfileBind: HTTP failures are failures, not empty") {
        for reason in ["http_401", "http_500", "http_503", "decode", "timeout"] {
            let decision = ProfileBindMachine.decide(load: .failed(reason: reason), startedFor: "A",
                                                     currentUser: "A", deviceHadAccount: true)
            checkEqual(decision, .retry(reason: reason), "\(reason) → retry")
        }
    }

    suite("ProfileBind: undecodable server profile is never overwritten") {
        let d = FakeBindDriver()
        d.signedInUser = "A"; d.cloud["A"] = "<garbage>"; d.deviceHadAccount = true
        checkEqual(ProfileBindMachine.decide(load: .found(decodes: false), startedFor: "A", currentUser: "A",
                                             deviceHadAccount: true), .retry(reason: "decode"), "decode → retry")
        for _ in 0..<3 { d.bind(); d.autosave() }
        checkEqual(d.cloud["A"], "<garbage>", "server profile kept")
        checkEqual(d.writes, 0, "never written")
        check(!d.machine.isBound("A"), "stays unbound")
        checkEqual(d.local, "local-progress", "local untouched")
        check(d.scheduledRetry != nil, "keeps retrying")
    }

    suite("ProfileBind: missing profile → create, bind only on success") {
        // First account on the device claims local progress.
        let d = FakeBindDriver()
        d.signedInUser = "A"
        d.saveFails = true
        d.bind()
        check(!d.machine.isBound("A"), "create failed → unbound")
        checkEqual(d.scheduledRetry, 2, "create failed → retry")
        d.saveFails = false
        d.bind()
        check(d.machine.isBound("A"), "create succeeded → bound")
        checkEqual(d.cloud["A"], "local-progress", "first account claims local progress")
        // A different account on a device that had one starts fresh.
        checkEqual(ProfileBindMachine.decide(load: .empty, startedFor: "B", currentUser: "B", deviceHadAccount: true),
                   .createFresh(resetLocal: true), "other account → reset")
        checkEqual(ProfileBindMachine.decide(load: .empty, startedFor: "B", currentUser: "B", deviceHadAccount: false),
                   .createFresh(resetLocal: false), "first account → claim")
    }

    suite("ProfileBind: successful link") {
        let d = FakeBindDriver()
        d.signedInUser = "A"; d.cloud["A"] = "server-progress"
        d.bind()
        check(d.machine.isBound("A"), "bound")
        checkEqual(d.local, "server-progress", "applied")
        checkEqual(d.writes, 0, "no write during load")
        check(d.scheduledRetry == nil, "no retry")
    }

    suite("ProfileBind: account switch mid-retry is a no-op") {
        let d = FakeBindDriver()
        d.signedInUser = "A"; d.cloud["A"] = "A-progress"; d.cloud["B"] = "B-progress"
        d.loadFails["A"] = "network"
        d.bind()
        checkEqual(d.scheduledRetry, 2, "A scheduled a retry")
        // A signs out, B signs in while A's retry is pending; A's load now succeeds
        // but lands after the switch.
        d.loadFails["A"] = nil
        var m = d.machine
        check(m.begin(user: "A"), "A's retry starts")
        let decision = ProfileBindMachine.decide(load: .found(decodes: true), startedFor: "A",
                                                 currentUser: "B", deviceHadAccount: true)
        checkEqual(decision, .ignoreStale, "stale result ignored")
        check(m.finish(user: "A", bound: false, currentUser: "B") == nil, "no retry for A after switch")
        check(!m.isBound("A") && !m.isBound("B"), "nobody bound by the stale attempt")
        // Switch happening between load and decision inside one attempt.
        let d2 = FakeBindDriver()
        d2.signedInUser = "A"; d2.cloud["A"] = "A-progress"; d2.cloud["B"] = "B-progress"
        d2.onAfterLoad = { d2.signedInUser = "B" }
        d2.bind()
        checkEqual(d2.local, "local-progress", "A's profile not applied under B")
        check(!d2.machine.isBound("A") && !d2.machine.isBound("B"), "nothing bound")
        check(d2.scheduledRetry == nil, "no retry for the old account")
        d2.autosave()
        checkEqual(d2.writes, 0, "no autosave into B's profile")
        // B now binds normally.
        d2.bind()
        check(d2.machine.isBound("B"), "B binds")
        checkEqual(d2.local, "B-progress", "B's state applied")
    }

    suite("ProfileBind: single-flight and reset") {
        var m = ProfileBindMachine()
        check(m.begin(user: "A"), "first begin")
        check(!m.begin(user: "A"), "second begin refused while in flight")
        check(!m.begin(user: "B"), "other user refused while in flight")
        check(!m.begin(user: nil), "no user refused")
        _ = m.finish(user: "A", bound: true, currentUser: "A")
        check(m.isBound("A"), "bound")
        check(!m.isInFlight, "idle")
        check(m.begin(user: "B"), "B can begin")
        check(!m.isBound("A") && !m.isBound("B"), "switching clears the old binding")
        m.reset()
        check(!m.isInFlight && !m.isBound("B"), "reset clears everything")
        check(!m.isBound(nil) && !m.isBound(""), "nil/empty never bound")
        var n = ProfileBindMachine()
        checkEqual(n.noteFailureWithoutUser(), 2, "no-user failure backoff 1")
        checkEqual(n.noteFailureWithoutUser(), 5, "no-user failure backoff 2")
    }
}
