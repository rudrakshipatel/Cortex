import Foundation

// Pure decision logic for binding the signed-in account's cloud profile.
// Foundation only — exercised by the standalone harness in Tests/Harness.
//
// The rule it enforces: the device is only ever marked "bound" (which is what
// lets autosave upsert local state over the cloud profile) once the server
// profile was loaded AND decoded AND applied, or once a genuinely-empty profile
// was successfully created. A failed load, an undecodable profile, or an
// account switch mid-flight never binds — so local/default state can never
// overwrite a real server profile.

/// What a profile load returned, reduced to what the decision needs.
enum ProfileLoadKind: Equatable {
    /// A row with state exists. `decodes` = it decoded into the app's profile.
    case found(decodes: Bool)
    /// The account genuinely has no profile row yet.
    case empty
    /// The request failed (network / auth / 5xx / unreadable reply).
    case failed(reason: String)
}

/// What the app should do with a load result.
enum ProfileBindDecision: Equatable {
    /// Apply the decoded server profile, then bind.
    case applyAndBind
    /// No profile yet: (optionally reset local progress, when the device last
    /// held a different account), create the row, and bind only if the create
    /// succeeded.
    case createFresh(resetLocal: Bool)
    /// Leave local progress untouched, stay unbound, try again later.
    case retry(reason: String)
    /// The signed-in account changed while this attempt ran — drop the result.
    case ignoreStale
}

/// Single-flight, account-aware state machine for profile binding.
struct ProfileBindMachine {
    /// The account the current in-flight attempt was started for (nil = idle).
    private(set) var inFlightUser: String?
    /// The account whose profile is bound (autosave allowed only for it).
    private(set) var boundUser: String?
    /// Consecutive failed attempts for `retryUser` (drives the backoff).
    private(set) var failures = 0
    private(set) var retryUser: String?

    /// Retry delays: 2 s, 5 s, 15 s, 30 s, then every 60 s.
    static let backoff: [TimeInterval] = [2, 5, 15, 30]
    static let steadyRetry: TimeInterval = 60

    static func retryDelay(afterFailures n: Int) -> TimeInterval {
        guard n >= 1 else { return backoff[0] }
        return n <= backoff.count ? backoff[n - 1] : steadyRetry
    }

    var isInFlight: Bool { inFlightUser != nil }

    /// Whether `user` is bound (autosave / push allowed).
    func isBound(_ user: String?) -> Bool {
        guard let user, !user.isEmpty else { return false }
        return boundUser == user
    }

    /// Try to start an attempt for `user`. False if one is already running
    /// (single-flight) or there's no user.
    mutating func begin(user: String?) -> Bool {
        guard let user, !user.isEmpty, inFlightUser == nil else { return false }
        if retryUser != user { retryUser = user; failures = 0 }
        if boundUser != user { boundUser = nil }   // a different account → not bound
        inFlightUser = user
        return true
    }

    /// Decide what to do with a load result. `currentUser` is who is signed in
    /// NOW; `startedFor` is who the attempt was started for.
    static func decide(load: ProfileLoadKind, startedFor: String, currentUser: String?,
                       deviceHadAccount: Bool) -> ProfileBindDecision {
        guard currentUser == startedFor else { return .ignoreStale }
        switch load {
        case .found(let decodes):
            // Never overwrite a server profile we can't read.
            return decodes ? .applyAndBind : .retry(reason: "decode")
        case .empty:
            return .createFresh(resetLocal: deviceHadAccount)
        case .failed(let reason):
            return .retry(reason: reason)
        }
    }

    /// Finish the in-flight attempt. `bound` = the profile was applied or created.
    /// Returns the delay before the next retry, or nil when no retry is needed
    /// (bound, or the account changed / signed out).
    mutating func finish(user: String, bound: Bool, currentUser: String?) -> TimeInterval? {
        if inFlightUser == user { inFlightUser = nil }
        guard currentUser == user else { return nil }      // switched / signed out → no retry
        if bound {
            boundUser = user; failures = 0
            return nil
        }
        failures += 1
        return Self.retryDelay(afterFailures: failures)
    }

    /// An attempt failed before the user id was even known (offline cold
    /// launch). Counts toward the backoff; returns the delay before the retry.
    mutating func noteFailureWithoutUser() -> TimeInterval {
        failures += 1
        return Self.retryDelay(afterFailures: failures)
    }

    /// Forget everything (sign-out / account deletion).
    mutating func reset() {
        inFlightUser = nil; boundUser = nil; failures = 0; retryUser = nil
    }
}
