import Foundation

// Pure request/error policy for the simulator endpoints (simulator-turn and
// simulator-voice), per docs/production-readiness/API_CONTRACT.md §1–§3, §6.
// Foundation only — exercised by the standalone harness in Tests/Harness.

/// A structured server error from a simulator endpoint (contract §3).
enum SimServerError: Equatable {
    case inputTooLong(message: String)
    case insufficientCredits
    case requestInProgress
    case stateConflict
    case encounterCompleted(message: String)
    case rateLimited(message: String, retryAfter: Double?)
    case featureDisabled(message: String)
    /// 503 `temporarily_unavailable` (final-pass addition): the server couldn't
    /// verify limits/credits. Keep the case, show `message`, auto-retry at most
    /// once after `retryAfter` with the SAME request id.
    case temporarilyUnavailable(message: String, retryAfter: Double?)
    case proRequired
    /// Any other failure (5xx, unknown 4xx, unreadable body).
    case other(status: Int, message: String?)

    static let defaultRateLimitMessage = "You're going a little fast. Please wait a moment and try again."
    static let defaultInputTooLongMessage = "That's too long. Please shorten it and try again."
    static let defaultDisabledMessage = "This feature is unavailable right now. Please try again later."
    static let defaultUnavailableMessage = "The simulator is busy right now. Please try again in a moment."

    /// Classify a non-2xx response from its HTTP status + body text.
    static func classify(status: Int, body: String) -> SimServerError {
        let obj = (body.data(using: .utf8))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let code = (obj?["error"] as? String) ?? ""
        let message = (obj?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = (message?.isEmpty == false) ? message : nil
        if status == 402 || code == "insufficient_credits" || body.contains("insufficient_credits") {
            return .insufficientCredits
        }
        if code == "pro_required" || code == "free_case_used" { return .proRequired }
        switch (status, code) {
        case (_, "input_too_long"):
            return .inputTooLong(message: msg ?? defaultInputTooLongMessage)
        case (_, "request_in_progress"):
            return .requestInProgress
        case (_, "state_conflict"):
            return .stateConflict
        case (_, "encounter_completed"):
            return .encounterCompleted(message: msg ?? "This case has ended.")
        case (429, _), (_, "rate_limited"):
            let ra = (obj?["retry_after_seconds"] as? NSNumber)?.doubleValue
            return .rateLimited(message: msg ?? defaultRateLimitMessage, retryAfter: ra)
        case (_, "feature_disabled"):
            return .featureDisabled(message: msg ?? defaultDisabledMessage)
        case (_, "temporarily_unavailable"):
            let ra = (obj?["retry_after_seconds"] as? NSNumber)?.doubleValue
            return .temporarilyUnavailable(message: msg ?? defaultUnavailableMessage, retryAfter: ra)
        case (400, _) where msg != nil:
            return .inputTooLong(message: msg!)   // any other 400 with a presentable message: final
        case (503, _) where msg != nil:
            return .featureDisabled(message: msg!)
        default:
            return .other(status: status, message: msg ?? (code.isEmpty ? nil : code))
        }
    }

    /// The contract's `error` code (for analytics), or nil for `.other`.
    var wire: String? {
        switch self {
        case .inputTooLong: return "input_too_long"
        case .insufficientCredits: return "insufficient_credits"
        case .requestInProgress: return "request_in_progress"
        case .stateConflict: return "state_conflict"
        case .encounterCompleted: return "encounter_completed"
        case .rateLimited: return "rate_limited"
        case .featureDisabled: return "feature_disabled"
        case .temporarilyUnavailable: return "temporarily_unavailable"
        case .proRequired: return "pro_required"
        case .other: return nil
        }
    }

    /// A message to show the player, for errors that must be surfaced as-is
    /// (and must not be retried automatically).
    var userMessage: String? {
        switch self {
        case .inputTooLong(let m), .featureDisabled(let m): return m
        case .rateLimited(let m, _), .temporarilyUnavailable(let m, _): return m
        default: return nil
        }
    }

    /// Final for this request: no automatic retry, no voice→batch fallback.
    var isFinal: Bool {
        switch self {
        case .inputTooLong, .insufficientCredits, .encounterCompleted,
             .rateLimited, .featureDisabled, .proRequired:
            return true
        case .requestInProgress, .stateConflict, .temporarilyUnavailable:
            return false   // handled by the same-id retry policy, never by a fallback
        case .other:
            return false
        }
    }
}

/// What to do after one attempt of a request (same request_id).
enum SimRetryStep: Equatable {
    case retrySameId(after: TimeInterval)
    case stop
}

/// Per-request retry bookkeeping (one instance per user-initiated request).
struct SimRetryState {
    private(set) var inProgressRetries = 0
    private(set) var conflictRetried = false
    private(set) var unavailableRetried = false

    static let inProgressDelay: TimeInterval = 2
    static let inProgressMaxRetries = 3
    static let conflictDelay: TimeInterval = 0.5
    /// 503 temporarily_unavailable without `retry_after_seconds`.
    static let unavailableDefaultDelay: TimeInterval = 5
    /// Never hold the player longer than this for the one automatic retry.
    static let unavailableMaxDelay: TimeInterval = 30

    static func unavailableDelay(_ retryAfter: Double?) -> TimeInterval {
        guard let ra = retryAfter, ra.isFinite, ra > 0 else { return unavailableDefaultDelay }
        return min(max(ra, 1), unavailableMaxDelay)
    }

    /// Contract §3: request_in_progress → wait 2 s, same id, at most 3 times;
    /// state_conflict → same id once after 0.5 s; temporarily_unavailable →
    /// same id once after retry_after_seconds; everything else → stop.
    mutating func next(after error: SimServerError?) -> SimRetryStep {
        switch error {
        case .temporarilyUnavailable(_, let ra)? where !unavailableRetried:
            unavailableRetried = true
            return .retrySameId(after: Self.unavailableDelay(ra))
        case .requestInProgress? where inProgressRetries < Self.inProgressMaxRetries:
            inProgressRetries += 1
            return .retrySameId(after: Self.inProgressDelay)
        case .stateConflict? where !conflictRetried:
            conflictRetried = true
            return .retrySameId(after: Self.conflictDelay)
        default:
            return .stop
        }
    }
}

/// Why a simulator request failed — `error_type` of `simulation_error`
/// (same wire values as the Android app).
enum SimFailureKind: String {
    case timeout, network
    case invalidResponse = "invalid_response"

    /// status 0 = no HTTP response at all. 408/504/546 or a body mentioning a
    /// timeout = timeout. Anything else = invalid response.
    static func classify(status: Int, body: String?, timedOut: Bool = false) -> SimFailureKind {
        if timedOut { return .timeout }
        if status == 0 { return .network }
        let b = (body ?? "").lowercased()
        if status == 408 || status == 504 || status == 546 || b.contains("timed out") || b.contains("timeout") {
            return .timeout
        }
        return .invalidResponse
    }
}

enum SimVoicePolicy {
    /// Contract §2: the voice turn falls back to the batch turn only on a
    /// non-final failure — never on 400 / 402 / 409 / 429 / 503 (final for this
    /// request). A connectivity failure is handled by the caller (it stops and
    /// explains instead of retrying over a dead network, as before).
    static func shouldFallBackToBatch(status: Int?, serverError: SimServerError?,
                                      isNetworkError: Bool, inStreamError: Bool) -> Bool {
        if isNetworkError { return false }
        if let status, [400, 402, 409, 429, 503].contains(status) { return false }
        if let e = serverError, e.isFinal || e == .requestInProgress || e == .stateConflict { return false }
        if case .temporarilyUnavailable? = serverError { return false }
        return inStreamError || status != nil
    }
}

/// Client-side input caps (contract §6).
enum SimInputLimits {
    static let question = 1_000   // typed question / mentor question
    static let command = 500      // free-text order
    static func exceeds(_ text: String, max: Int) -> Bool { text.count > max }
}

/// Debrief state per contract §1 ("Debrief status values").
enum DebriefStatus: String {
    case none, processing, complete, partial, failed
}

/// What to do with an `end` / `complete_debrief` / `debrief_status` response.
enum DebriefStep: Equatable {
    /// Show the report. `partial` = finish it via `complete_debrief`.
    case show(partial: Bool)
    /// Keep polling `debrief_status`.
    case poll
    /// Generation failed (show the existing error + Retry).
    case failed
}

enum DebriefPlanner {
    static let pollInterval: TimeInterval = 2.5
    static let pollTimeout: TimeInterval = 120

    /// `status` = the response's `debrief_status` (nil on an OLD server, which
    /// returns the report synchronously); `hasReport` = a non-null `report`;
    /// `pendingCount` = items in the report's `pending` list.
    static func step(status: String?, hasReport: Bool, pendingCount: Int) -> DebriefStep {
        let s = status.flatMap(DebriefStatus.init(rawValue:))
        if hasReport {
            // A report is shown at once; `partial` (or a non-empty `pending` list,
            // as the old server reports it) means part of it is still to come.
            return .show(partial: s == .partial || pendingCount > 0)
        }
        // processing → poll; failed / none / no report from an old server → failed.
        return s == .processing ? .poll : .failed
    }

    /// Whether polling has run out of time.
    static func timedOut(started: Date, now: Date) -> Bool {
        now.timeIntervalSince(started) >= pollTimeout
    }
}

/// investigate_many (contract §1): parse the per-key results, or nil when the
/// server doesn't support it (old server → "Unknown action", no `results`).
enum InvestigateManyParser {
    static let maxKeys = 12

    static func results(_ response: [String: Any]?) -> [(key: String, reply: String?)]? {
        guard let arr = response?["results"] as? [[String: Any]] else { return nil }
        return arr.compactMap { r in
            guard let k = r["key"] as? String else { return nil }
            return (k, r["reply"] as? String)
        }
    }

    /// Split keys into batches of at most `maxKeys`, keeping order.
    static func batches(_ keys: [String]) -> [[String]] {
        stride(from: 0, to: keys.count, by: maxKeys).map { Array(keys[$0..<min($0 + maxKeys, keys.count)]) }
    }
}

/// `sim_start_encounter(p_case, p_request_id)` (final-pass addition): one UUID
/// per Start tap, reused on the automatic retry of that start; an OLD server
/// (404 PGRST202 for the two-argument call) is called again with only `p_case`.
enum SimStartStep: Equatable {
    /// Same request id again (a timeout / network failure; the server returns
    /// the same encounter for the same id, so it can't start a second one).
    case retrySameId(after: TimeInterval)
    /// Old server: call again with only `p_case`.
    case retryWithoutRequestId
    /// Give up and show the error.
    case fail
}

struct SimStartRetryState {
    private(set) var networkRetried = false
    private(set) var droppedRequestId = false
    static let networkRetryDelay: TimeInterval = 1

    static func args(caseId: String, requestId: String?) -> [String: Any] {
        var a: [String: Any] = ["p_case": caseId]
        if let requestId { a["p_request_id"] = requestId }
        return a
    }

    /// The two-argument function doesn't exist on this server.
    static func isMissingOverload(status: Int, body: String) -> Bool {
        status == 404 && body.contains("PGRST202")
    }

    /// Decide after a failed start. `status` 0 = no HTTP response
    /// (`isNetwork` = offline / timeout).
    mutating func next(status: Int, body: String, isNetwork: Bool) -> SimStartStep {
        if !droppedRequestId, Self.isMissingOverload(status: status, body: body) {
            droppedRequestId = true
            return .retryWithoutRequestId
        }
        // Retrying is only safe while the server dedupes by request id: never
        // auto-retry an id-less start on an old server.
        if isNetwork, !networkRetried, !droppedRequestId {
            networkRetried = true
            return .retrySameId(after: Self.networkRetryDelay)
        }
        return .fail
    }
}
