import Foundation

/// Event + non-fatal error reporting for code in Shared/ (compiled into both
/// the player app and CortexAdmin). The player app routes it to PostHog in
/// `CortexApp.init`; the admin app leaves `sink` unset, so it only logs.
/// Never put tokens, keys, emails or names in the properties.
@MainActor
enum Telemetry {
    static var sink: ((String, [String: Any]) -> Void)?

    /// A product / diagnostic event.
    static func event(_ name: String, _ props: [String: Any] = [:]) {
        sink?(name, props)
    }

    /// A non-fatal failure we used to swallow silently: logged in debug builds
    /// and sent as an analytics event.
    static func nonFatal(_ name: String, _ props: [String: Any] = [:]) {
        #if DEBUG
        print("⚠️ [\(name)] \(props)")
        #endif
        sink?(name, props)
    }

    /// A short, PII-free failure reason: "timeout", "network", "http_<code>",
    /// "not_signed_in", "decode" or "error".
    static func reason(_ error: Error) -> String {
        if let e = error as? URLError { return e.code == .timedOut ? "timeout" : "network" }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return ns.code == NSURLErrorTimedOut ? "timeout" : "network" }
        if let sb = error as? SupabaseService.SBError {
            switch sb {
            case .http(let code, _): return "http_\(code)"
            case .notSignedIn: return "not_signed_in"
            case .notConfigured: return "not_configured"
            case .badJSON: return "decode"
            case .badRequest: return "bad_request"
            }
        }
        if error is DecodingError { return "decode" }
        return "error"
    }
}
