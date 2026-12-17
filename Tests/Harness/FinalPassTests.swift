import Foundation

// Final-pass additions (API_CONTRACT.md, 2026-12-17): auth refresh rules,
// idempotent Start, 503 temporarily_unavailable.

private func body(_ obj: [String: Any]) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
}

/// A model of SupabaseService.send()'s 401 handling: single-flight refresh,
/// sign out only on a definitive rejection.
final class FakeAuthClient {
    var accessToken: String? = "t0"
    var refreshReplies: [(status: Int?, token: String?)] = []
    private(set) var refreshCalls = 0
    private var refreshing: [() -> Void]? = nil     // waiters while a refresh "runs"
    private var lastOutcome: AuthRefreshOutcome?

    /// Start a refresh, or join the one in flight. `done` runs when it ends.
    func refresh(_ done: @escaping (AuthRefreshOutcome) -> Void) {
        if refreshing != nil { refreshing!.append { done(self.lastOutcome!) }; return }
        refreshing = [{ done(self.lastOutcome!) }]
    }
    /// The refresh request answers.
    func completeRefresh() {
        refreshCalls += 1
        let r = refreshReplies.isEmpty ? (status: Int?(200), token: String?("t1")) : refreshReplies.removeFirst()
        let outcome = AuthRefreshPolicy.classify(status: r.status, hasAccessToken: r.token != nil)
        switch outcome {
        case .refreshed: accessToken = r.token
        case .rejected: accessToken = nil           // sign out
        case .transient: break                      // keep the tokens
        }
        lastOutcome = outcome
        let waiters = refreshing ?? []
        refreshing = nil
        waiters.forEach { $0() }
    }
}

func runFinalPassTests() {
    suite("AuthRefreshPolicy: only a definitive rejection signs out") {
        checkEqual(AuthRefreshPolicy.classify(status: 200, hasAccessToken: true), .refreshed, "200 + token")
        checkEqual(AuthRefreshPolicy.classify(status: 200, hasAccessToken: false), .transient, "200 without token")
        for s in [400, 401, 403] {
            checkEqual(AuthRefreshPolicy.classify(status: s, hasAccessToken: false), .rejected, "\(s) → sign out")
        }
        for s in [408, 429, 500, 502, 503, 504, 404] {
            checkEqual(AuthRefreshPolicy.classify(status: s, hasAccessToken: false), .transient, "\(s) keeps the session")
        }
        checkEqual(AuthRefreshPolicy.classify(status: nil, hasAccessToken: false), .transient, "offline / timeout keeps the session")
        checkEqual(AuthRefreshPolicy.missingRefreshToken(stored: nil), .transient, "unreadable Keychain (before first unlock) never signs out")
        checkEqual(AuthRefreshPolicy.missingRefreshToken(stored: true), .transient, "present but unread → transient")
        checkEqual(AuthRefreshPolicy.missingRefreshToken(stored: false), .rejected,
                   "refresh token definitely absent → session over (not stuck 'signed in' forever)")
        func jwt(_ sub: String, _ n: Int) -> String {
            let p = try! JSONSerialization.data(withJSONObject: ["sub": sub, "n": n])
            let b = p.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "eyJhbGciOiJIUzI1NiJ9.\(b).sig"
        }
        checkEqual(AuthRefreshPolicy.subject(ofJWT: jwt("user-a", 1)), "user-a", "JWT sub decoded")
        checkEqual(AuthRefreshPolicy.subject(ofJWT: "garbage"), nil, "unreadable JWT → nil")
        checkEqual(AuthRefreshPolicy.onUnauthorized(usedToken: jwt("user-a", 1), currentToken: jwt("user-a", 2)), .retryWithCurrentToken,
                   "same user, someone already refreshed → just retry")
        checkEqual(AuthRefreshPolicy.onUnauthorized(usedToken: jwt("user-a", 1), currentToken: jwt("user-b", 1)), .sessionChanged,
                   "account switched mid-request → never resend A's request with B's token")
        checkEqual(AuthRefreshPolicy.onUnauthorized(usedToken: "old", currentToken: "new"), .sessionChanged,
                   "can't tell the user → don't resend")
        checkEqual(AuthRefreshPolicy.onUnauthorized(usedToken: "t", currentToken: "t"), .refresh, "same token → refresh")
        checkEqual(AuthRefreshPolicy.onUnauthorized(usedToken: "t", currentToken: nil), .sessionChanged, "signed out meanwhile → don't resend")
        checkEqual(AuthRefreshPolicy.onUnauthorized(usedToken: nil, currentToken: nil), .refresh, "no session at all → refresh path decides")
    }

    suite("Auth refresh: concurrent 401s share one refresh") {
        let c = FakeAuthClient()
        var outcomes: [AuthRefreshOutcome] = []
        for _ in 0..<3 { c.refresh { outcomes.append($0) } }
        c.completeRefresh()
        checkEqual(c.refreshCalls, 1, "one refresh request")
        checkEqual(outcomes, [.refreshed, .refreshed, .refreshed], "every caller gets the result")
        checkEqual(c.accessToken, "t1", "new token")
        // Offline refresh: tokens kept, callers fail recoverably.
        let off = FakeAuthClient()
        off.refreshReplies = [(nil, nil)]
        var o2: [AuthRefreshOutcome] = []
        off.refresh { o2.append($0) }; off.refresh { o2.append($0) }
        off.completeRefresh()
        checkEqual(o2, [.transient, .transient], "offline → transient for both")
        checkEqual(off.accessToken, "t0", "token kept while offline")
        // 5xx then recovery.
        let flaky = FakeAuthClient()
        flaky.refreshReplies = [(503, nil), (200, "t2")]
        flaky.refresh { _ in }; flaky.completeRefresh()
        checkEqual(flaky.accessToken, "t0", "503 keeps the session")
        flaky.refresh { _ in }; flaky.completeRefresh()
        checkEqual(flaky.accessToken, "t2", "next call refreshes")
        // Revoked refresh token.
        let revoked = FakeAuthClient()
        revoked.refreshReplies = [(400, nil)]
        revoked.refresh { _ in }; revoked.completeRefresh()
        check(revoked.accessToken == nil, "invalid_grant → signed out")
    }

    suite("SimServerError: 503 temporarily_unavailable") {
        let e = SimServerError.classify(status: 503, body: body([
            "ok": false, "error": "temporarily_unavailable", "message": "Busy, try again.", "retry_after_seconds": 4]))
        checkEqual(e, .temporarilyUnavailable(message: "Busy, try again.", retryAfter: 4), "classified")
        checkEqual(e.userMessage, "Busy, try again.", "server message shown")
        check(!e.isFinal, "not final: one same-id retry allowed")
        checkEqual(e.wire, "temporarily_unavailable", "wire")
        checkEqual(SimServerError.classify(status: 503, body: body(["error": "temporarily_unavailable"])),
                   .temporarilyUnavailable(message: SimServerError.defaultUnavailableMessage, retryAfter: nil), "default message")
        checkEqual(SimServerError.classify(status: 503, body: body(["error": "feature_disabled", "message": "Off."])),
                   .featureDisabled(message: "Off."), "feature_disabled still final")
        var r = SimRetryState()
        checkEqual(r.next(after: e), .retrySameId(after: 4), "one retry after retry_after_seconds")
        checkEqual(r.next(after: e), .stop, "at most once")
        var d = SimRetryState()
        checkEqual(d.next(after: .temporarilyUnavailable(message: "m", retryAfter: nil)),
                   .retrySameId(after: SimRetryState.unavailableDefaultDelay), "default delay")
        var big = SimRetryState()
        checkEqual(big.next(after: .temporarilyUnavailable(message: "m", retryAfter: 600)),
                   .retrySameId(after: SimRetryState.unavailableMaxDelay), "delay capped")
        check(!SimVoicePolicy.shouldFallBackToBatch(status: 503, serverError: e, isNetworkError: false, inStreamError: true),
              "no voice→batch fallback on 503")
        check(!SimVoicePolicy.shouldFallBackToBatch(status: nil, serverError: e, isNetworkError: false, inStreamError: true),
              "no fallback even without a status")
    }

    suite("SimStart: request id, retry with the same id, old-server fallback") {
        let a = SimStartRetryState.args(caseId: "c1", requestId: "r1")
        checkEqual(a["p_case"] as? String, "c1", "p_case")
        checkEqual(a["p_request_id"] as? String, "r1", "p_request_id")
        check(SimStartRetryState.args(caseId: "c1", requestId: nil)["p_request_id"] == nil, "fallback args: only p_case")
        var s = SimStartRetryState()
        checkEqual(s.next(status: 0, body: "", isNetwork: true), .retrySameId(after: 1), "timeout → same id once")
        checkEqual(s.next(status: 0, body: "", isNetwork: true), .fail, "only one automatic retry")
        var old = SimStartRetryState()
        let pg = #"{"code":"PGRST202","message":"Could not find the function public.sim_start_encounter(p_case, p_request_id)"}"#
        checkEqual(old.next(status: 404, body: pg, isNetwork: false), .retryWithoutRequestId, "old server → p_case only")
        checkEqual(old.next(status: 0, body: "", isNetwork: true), .fail, "never auto-retry an id-less start")
        checkEqual(old.next(status: 404, body: pg, isNetwork: false), .fail, "fallback only once")
        var other = SimStartRetryState()
        checkEqual(other.next(status: 404, body: "nope", isNetwork: false), .fail, "plain 404 is not the fallback")
        checkEqual(other.next(status: 500, body: "x", isNetwork: false), .fail, "5xx fails (shown to the player)")
    }
}
