import Foundation

// =============================================================================
// Backend environment selection (production vs staging).
//
//  • Release builds ALWAYS talk to production. Staging values are ignored even
//    if they somehow reach a Release build's Info.plist (the plist is not read).
//  • Debug builds ALSO talk to production by default (user decision 2026-12-18:
//    test builds use the live Cortex project, as before 2026-12-17).
//  • Staging is opt-in: set CURION_USE_STAGING = YES (plus the staging ref and
//    anon key) in Config/Staging.local.xcconfig (git-ignored; see the .example).
//    Then a Debug build uses staging when validly configured, otherwise it is
//    "unconfigured" (offline) — an opted-in staging build never falls back to
//    production, and its RevenueCat key is the staging one or nothing.
//
// Foundation-only so the logic harness (Tests/run_harness.sh) can test `select`.
// =============================================================================

enum AppEnvironmentKind: String, Equatable {
    case production, staging, unconfigured
}

struct BackendEnvironment: Equatable {
    let kind: AppEnvironmentKind
    /// "https://<ref>.supabase.co", or "" when unconfigured.
    let supabaseURL: String
    /// Public anon key (JWT), or "" when unconfigured.
    let anonKey: String
    /// Public RevenueCat App Store key, or nil when purchases are disabled.
    let revenueCatKey: String?
    let projectRef: String?
    /// Human-readable reason when `kind == .unconfigured`.
    let problem: String?

    /// Short label for an about/version row: "Production", "Staging <ref>", "No backend".
    var displayName: String {
        switch kind {
        case .production:   return "Production"
        case .staging:      return "Staging \(projectRef ?? "")"
        case .unconfigured: return "No backend (staging not configured)"
        }
    }
}

enum AppEnvironment {

    // MARK: Production (public client keys — safe to ship)

    static let productionProjectRef = "lrzvmzkrtwawpiqxrkik"
    static let productionSupabaseURL = "https://lrzvmzkrtwawpiqxrkik.supabase.co"
    /// The public "anon" key (role = anon). Safe to ship.
    static let productionAnonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImxyenZtemtydHdhd3BpcXhya2lrIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODE4ODI3MzYsImV4cCI6MjA5NzQ1ODczNn0.Wl1a9zNr2BfJSeZaL9pkic_wDy7clQNchfHHJ5D23tA"
    /// Public RevenueCat App Store SDK key (starts with `appl_`). Safe to ship.
    static let productionRevenueCatKey = "appl_zOPEjiMmZmXtFuKhYqSyGypicFv"

    static let production = BackendEnvironment(
        kind: .production,
        supabaseURL: productionSupabaseURL,
        anonKey: productionAnonKey,
        revenueCatKey: productionRevenueCatKey,
        projectRef: productionProjectRef,
        problem: nil)

    // MARK: Staging keys

    static let stagingRefKey = "CURION_STAGING_PROJECT_REF"
    static let stagingAnonKeyKey = "CURION_STAGING_ANON_KEY"
    static let stagingRevenueCatKeyKey = "CURION_STAGING_REVENUECAT_KEY"

    /// Info.plist key → CURION_STAGING_* name (Config/Cortex-Info.plist,
    /// Config/CortexAdmin-Info.plist; values come from the xcconfigs).
    static let infoPlistKeys: [String: String] = [
        "CurionStagingProjectRef": stagingRefKey,
        "CurionStagingAnonKey": stagingAnonKeyKey,
        "CurionStagingRevenueCatKey": stagingRevenueCatKeyKey,
    ]

    // MARK: Current

    /// Chosen once per launch. Release: production, Info.plist not consulted.
    /// Debug: production too (user decision 2026-12-18), unless staging is
    /// explicitly switched on with CURION_USE_STAGING = YES in
    /// Config/Staging.local.xcconfig — then the staging rules below apply.
    static let current: BackendEnvironment = {
        #if DEBUG
        let info = Bundle.main.infoDictionary
        let useStaging = ((info?["CurionUseStaging"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "YES"
        return select(isReleaseBuild: !useStaging, values: valuesFromInfoPlist(info))
        #else
        return select(isReleaseBuild: true, values: [:])
        #endif
    }()

    static func valuesFromInfoPlist(_ info: [String: Any]?) -> [String: String] {
        var out: [String: String] = [:]
        for (plistKey, name) in infoPlistKeys {
            if let v = info?[plistKey] as? String { out[name] = v }
        }
        return out
    }

    // MARK: Selection (pure)

    static func select(isReleaseBuild: Bool, values: [String: String]) -> BackendEnvironment {
        if isReleaseBuild { return production }

        func value(_ key: String) -> String {
            (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let ref = value(stagingRefKey)
        let anon = value(stagingAnonKeyKey)
        let rc = value(stagingRevenueCatKeyKey)

        func unconfigured(_ why: String) -> BackendEnvironment {
            BackendEnvironment(kind: .unconfigured, supabaseURL: "", anonKey: "",
                               revenueCatKey: nil, projectRef: nil, problem: why)
        }

        if ref.isEmpty && anon.isEmpty {
            return unconfigured("Staging is not configured. Copy Config/Staging.local.xcconfig.example to "
                + "Config/Staging.local.xcconfig, fill in the staging project ref and anon key, then rebuild. "
                + "Debug builds never use production.")
        }
        if ref.isEmpty { return unconfigured("CURION_STAGING_PROJECT_REF is empty.") }
        guard isValidProjectRef(ref) else {
            return unconfigured("CURION_STAGING_PROJECT_REF must be the 20-character lowercase project ref "
                + "(not a URL).")
        }
        if ref == productionProjectRef {
            return unconfigured("CURION_STAGING_PROJECT_REF is the PRODUCTION project. Debug builds never use production.")
        }
        if anon.isEmpty { return unconfigured("CURION_STAGING_ANON_KEY is empty.") }
        guard let claims = jwtPayload(anon) else {
            return unconfigured("CURION_STAGING_ANON_KEY is not a valid JWT.")
        }
        let role = claims["role"] as? String
        if role == "service_role" {
            return unconfigured("CURION_STAGING_ANON_KEY is a SERVICE_ROLE key. Never put it in an app — "
                + "use the anon (public) key.")
        }
        guard role == "anon" else {
            return unconfigured("CURION_STAGING_ANON_KEY must have role \"anon\" (found \(role.map { "\"\($0)\"" } ?? "none")).")
        }
        guard (claims["ref"] as? String) == ref else {
            return unconfigured("CURION_STAGING_ANON_KEY belongs to a different project than CURION_STAGING_PROJECT_REF.")
        }

        let revenueCat: String? = (rc.hasPrefix("appl_") && rc.count > 5 && rc != productionRevenueCatKey) ? rc : nil

        return BackendEnvironment(kind: .staging,
                                  supabaseURL: "https://\(ref).supabase.co",
                                  anonKey: anon,
                                  revenueCatKey: revenueCat,
                                  projectRef: ref,
                                  problem: nil)
    }

    /// ^[a-z0-9]{20}$
    static func isValidProjectRef(_ s: String) -> Bool {
        s.utf8.count == 20 && s.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) }
    }

    /// Decodes a JWT's payload (no signature check — this only guards against
    /// configuration mistakes; the server verifies the signature).
    static func jwtPayload(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }
}
