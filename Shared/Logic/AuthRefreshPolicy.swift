import Foundation

// Auth session refresh rules (docs/production-readiness/API_CONTRACT.md,
// "Auth session refresh"). Foundation only — exercised by Tests/Harness.
//
// The session is cleared ONLY when auth/v1/token definitively rejects the
// refresh token (HTTP 400/401/403, e.g. invalid_grant / refresh_token_not_found).
// Network errors, timeouts, 5xx, 429 or an unreadable 2xx keep the tokens: that
// request fails as a recoverable network error and the next call retries.

/// The result of one `auth/v1/token?grant_type=refresh_token` call.
enum AuthRefreshOutcome: Equatable {
    /// New access token received.
    case refreshed
    /// The auth server rejected the refresh token for good → sign out.
    case rejected
    /// Offline / timeout / 5xx / 429 / unreadable reply → keep the tokens.
    case transient
}

/// What a request that got a 401 should do.
enum UnauthorizedAction: Equatable {
    /// Another caller already refreshed since this request was sent: just
    /// retry with the current token.
    case retryWithCurrentToken
    /// Refresh (single-flight), then retry once.
    case refresh
    /// The session now belongs to a different user (sign-out / account switch
    /// while this request was in flight): never resend it with that user's token.
    case sessionChanged
}

enum AuthRefreshPolicy {
    /// Classify a refresh reply. `status` nil = no HTTP response at all
    /// (network error / timeout). `hasAccessToken` = a 2xx body carried an
    /// `access_token`.
    static func classify(status: Int?, hasAccessToken: Bool) -> AuthRefreshOutcome {
        guard let status else { return .transient }
        if (200...299).contains(status) { return hasAccessToken ? .refreshed : .transient }
        if [400, 401, 403].contains(status) { return .rejected }
        return .transient                      // 408, 429, 5xx, anything else: keep the session
    }

    /// No refresh token could be read. `stored`: true/false from the Keychain, nil
    /// when it couldn't be read (e.g. before the first unlock). Unreadable is
    /// transient (never signs out); definitely absent means the session can't
    /// be recovered (otherwise the user would stay "signed in" with every call failing).
    static func missingRefreshToken(stored: Bool?) -> AuthRefreshOutcome {
        stored == false ? .rejected : .transient
    }

    /// The `sub` (user id) claim of a JWT, or nil if it can't be read.
    static func subject(ofJWT jwt: String?) -> String? {
        guard let jwt else { return nil }
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["sub"] as? String
    }

    /// A request sent with `usedToken` got a 401 while the session now holds
    /// `currentToken`.
    static func onUnauthorized(usedToken: String?, currentToken: String?) -> UnauthorizedAction {
        if let currentToken, let usedToken, currentToken != usedToken {
            // Same user → another call refreshed; different (or unreadable) user → don't resend.
            let a = subject(ofJWT: usedToken), b = subject(ofJWT: currentToken)
            return (a != nil && a == b) ? .retryWithCurrentToken : .sessionChanged
        }
        if usedToken != nil, currentToken == nil { return .sessionChanged }   // signed out meanwhile
        return .refresh
    }
}
