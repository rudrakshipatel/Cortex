import Foundation

private func body(_ obj: [String: Any]) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
}

func runSimPolicyTests() {
    suite("SimServerError: contract §3 classification") {
        checkEqual(SimServerError.classify(status: 400, body: body(["error": "input_too_long", "message": "Too long.", "field": "text", "max": 1000])),
                   .inputTooLong(message: "Too long."), "400 input_too_long")
        checkEqual(SimServerError.classify(status: 402, body: body(["error": "insufficient_credits"])),
                   .insufficientCredits, "402")
        checkEqual(SimServerError.classify(status: 409, body: body(["error": "request_in_progress", "message": "x"])),
                   .requestInProgress, "409 in progress")
        checkEqual(SimServerError.classify(status: 409, body: body(["error": "state_conflict", "message": "x"])),
                   .stateConflict, "409 conflict")
        checkEqual(SimServerError.classify(status: 409, body: body(["error": "encounter_completed", "message": "Ended."])),
                   .encounterCompleted(message: "Ended."), "409 completed")
        checkEqual(SimServerError.classify(status: 429, body: body(["error": "rate_limited", "message": "Slow down.", "retry_after_seconds": 30])),
                   .rateLimited(message: "Slow down.", retryAfter: 30), "429")
        checkEqual(SimServerError.classify(status: 429, body: ""),
                   .rateLimited(message: SimServerError.defaultRateLimitMessage, retryAfter: nil), "429 no body")
        checkEqual(SimServerError.classify(status: 503, body: body(["error": "feature_disabled", "message": "Off.", "feature": "sim"])),
                   .featureDisabled(message: "Off."), "503")
        checkEqual(SimServerError.classify(status: 403, body: body(["error": "pro_required"])), .proRequired, "pro")
        checkEqual(SimServerError.classify(status: 500, body: "boom"), .other(status: 500, message: nil), "500")
        checkEqual(SimServerError.classify(status: 502, body: body(["error": "upstream"])),
                   .other(status: 502, message: "upstream"), "502 legacy error")
        check(SimServerError.rateLimited(message: "m", retryAfter: nil).isFinal, "429 final")
        check(SimServerError.inputTooLong(message: "m").isFinal, "400 final")
        check(SimServerError.featureDisabled(message: "m").isFinal, "503 final")
        check(!SimServerError.requestInProgress.isFinal, "in-progress not final")
        check(!SimServerError.other(status: 500, message: nil).isFinal, "500 not final")
        checkEqual(SimServerError.rateLimited(message: "m", retryAfter: 3).userMessage, "m", "user message")
        checkEqual(SimServerError.insufficientCredits.userMessage, nil, "402 has no notice")
        checkEqual(SimServerError.stateConflict.wire, "state_conflict", "wire")
    }

    suite("SimRetryState: same-id retries") {
        var r = SimRetryState()
        checkEqual(r.next(after: .requestInProgress), .retrySameId(after: 2), "in progress 1")
        checkEqual(r.next(after: .requestInProgress), .retrySameId(after: 2), "in progress 2")
        checkEqual(r.next(after: .requestInProgress), .retrySameId(after: 2), "in progress 3")
        checkEqual(r.next(after: .requestInProgress), .stop, "in progress capped at 3")
        var c = SimRetryState()
        checkEqual(c.next(after: .stateConflict), .retrySameId(after: 0.5), "conflict once")
        checkEqual(c.next(after: .stateConflict), .stop, "conflict only once")
        var o = SimRetryState()
        checkEqual(o.next(after: .rateLimited(message: "m", retryAfter: 1)), .stop, "429 no auto retry")
        checkEqual(o.next(after: .encounterCompleted(message: "m")), .stop, "completed stops")
        checkEqual(o.next(after: .other(status: 500, message: nil)), .stop, "500 not retried here")
        checkEqual(o.next(after: nil), .stop, "network not retried here")
    }

    suite("SimVoicePolicy: batch fallback") {
        for status in [400, 402, 409, 429, 503] {
            check(!SimVoicePolicy.shouldFallBackToBatch(status: status, serverError: nil, isNetworkError: false, inStreamError: true),
                  "no fallback on \(status)")
        }
        check(SimVoicePolicy.shouldFallBackToBatch(status: 500, serverError: .other(status: 500, message: nil),
                                                   isNetworkError: false, inStreamError: true), "fallback on 500")
        check(SimVoicePolicy.shouldFallBackToBatch(status: 404, serverError: .other(status: 404, message: nil),
                                                   isNetworkError: false, inStreamError: true), "fallback when not deployed")
        check(SimVoicePolicy.shouldFallBackToBatch(status: nil, serverError: nil, isNetworkError: false, inStreamError: true),
              "fallback on in-stream error")
        check(!SimVoicePolicy.shouldFallBackToBatch(status: 0, serverError: nil, isNetworkError: true, inStreamError: true),
              "network → stop + explain (no fallback)")
        check(!SimVoicePolicy.shouldFallBackToBatch(status: nil, serverError: nil, isNetworkError: false, inStreamError: false),
              "no error → no fallback")
    }

    suite("SimFailureKind") {
        checkEqual(SimFailureKind.classify(status: 0, body: nil), .network, "no response")
        checkEqual(SimFailureKind.classify(status: 0, body: nil, timedOut: true), .timeout, "client timeout")
        checkEqual(SimFailureKind.classify(status: 504, body: nil), .timeout, "504")
        checkEqual(SimFailureKind.classify(status: 500, body: "model call timed out"), .timeout, "body timeout")
        checkEqual(SimFailureKind.classify(status: 500, body: "x"), .invalidResponse, "500")
        checkEqual(SimFailureKind.invalidResponse.rawValue, "invalid_response", "wire")
    }

    suite("DebriefPlanner: async debrief + old-server fallback") {
        checkEqual(DebriefPlanner.step(status: nil, hasReport: true, pendingCount: 0), .show(partial: false),
                   "old server: synchronous report = complete")
        checkEqual(DebriefPlanner.step(status: nil, hasReport: true, pendingCount: 1), .show(partial: true),
                   "old server partial (pending)")
        checkEqual(DebriefPlanner.step(status: nil, hasReport: false, pendingCount: 0), .failed, "old server no report")
        checkEqual(DebriefPlanner.step(status: "processing", hasReport: false, pendingCount: 0), .poll, "processing → poll")
        checkEqual(DebriefPlanner.step(status: "complete", hasReport: true, pendingCount: 0), .show(partial: false), "complete")
        checkEqual(DebriefPlanner.step(status: "partial", hasReport: true, pendingCount: 0), .show(partial: true), "partial")
        checkEqual(DebriefPlanner.step(status: "failed", hasReport: false, pendingCount: 0), .failed, "failed")
        checkEqual(DebriefPlanner.step(status: "none", hasReport: false, pendingCount: 0), .failed, "none")
        checkEqual(DebriefPlanner.step(status: "processing", hasReport: true, pendingCount: 0), .show(partial: false),
                   "a report shows at once")
        let t0 = Date(timeIntervalSince1970: 0)
        check(!DebriefPlanner.timedOut(started: t0, now: t0.addingTimeInterval(119)), "under 120 s")
        check(DebriefPlanner.timedOut(started: t0, now: t0.addingTimeInterval(120)), "120 s cap")
        checkEqual(DebriefPlanner.pollInterval, 2.5, "poll every 2.5 s")
    }

    suite("InvestigateMany") {
        let keys = (1...26).map { "k\($0)" }
        let b = InvestigateManyParser.batches(keys)
        checkEqual(b.map(\.count), [12, 12, 2], "batches of ≤12")
        checkEqual(b.flatMap { $0 }, keys, "order kept")
        checkEqual(InvestigateManyParser.batches([]).count, 0, "empty")
        let ok: [String: Any] = ["intent": "investigate", "results": [
            ["key": "fbc", "reply": "Hb 120"], ["key": "cxr", "reply": NSNull()], ["reply": "no key"]]]
        let parsed = InvestigateManyParser.results(ok)
        checkEqual(parsed?.map(\.key), ["fbc", "cxr"], "keys parsed")
        checkEqual(parsed?.first?.reply, "Hb 120", "reply parsed")
        let old: [String: Any] = ["intent": "unknown", "reply": "Unknown action \"investigate_many\"."]
        check(InvestigateManyParser.results(old) == nil, "old server → nil (fallback)")
        check(InvestigateManyParser.results(nil) == nil, "failed request → nil")
    }

    suite("SimInputLimits") {
        check(!SimInputLimits.exceeds(String(repeating: "a", count: 1000), max: SimInputLimits.question), "1000 ok")
        check(SimInputLimits.exceeds(String(repeating: "a", count: 1001), max: SimInputLimits.question), "1001 too long")
        check(SimInputLimits.exceeds(String(repeating: "a", count: 501), max: SimInputLimits.command), "command 501")
    }
}
