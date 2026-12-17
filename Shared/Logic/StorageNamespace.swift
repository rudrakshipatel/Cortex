import Foundation

// Keeps a non-production build's session and account data apart from
// production's on the same device (Debug and Release share a bundle id, so
// they share the Keychain and UserDefaults).
//
//  • Production: NO namespace. Keychain account names and UserDefaults keys are
//    byte-identical to what shipped builds use (`UserDefaults.standard`, e.g.
//    "cx.sbUserToken", "cx.profileSync.<uid>") — existing users stay signed in
//    with their progress.
//  • Staging: Keychain accounts get ".staging.<ref>"; UserDefaults live in a
//    separate suite. Unconfigured: ".unconfigured" likewise.
// So a production session or profile is never sent to staging, and vice versa.

enum StorageNamespace {
    /// "" for production, ".staging.<ref>" or ".unconfigured" otherwise.
    static func suffix(for env: BackendEnvironment) -> String {
        switch env.kind {
        case .production:   return ""
        case .staging:      return ".staging.\(env.projectRef ?? "unknown")"
        case .unconfigured: return ".unconfigured"
        }
    }

    /// Keychain account name for a session item.
    static func keychainAccount(_ base: String, env: BackendEnvironment = AppEnvironment.current) -> String {
        base + suffix(for: env)
    }

    /// UserDefaults suite for account data; nil = `UserDefaults.standard` (production).
    static func defaultsSuiteName(for env: BackendEnvironment) -> String? {
        let s = suffix(for: env)
        return s.isEmpty ? nil : "curion.env\(s)"
    }

    static func userDefaults(for env: BackendEnvironment) -> UserDefaults {
        defaultsSuiteName(for: env).flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// Account / session data store for this build (production: `.standard`).
    static let defaults: UserDefaults = userDefaults(for: AppEnvironment.current)
}
