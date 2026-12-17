import Foundation

// AppEnvironment.select: Release → production always; Debug → staging only when
// explicitly + validly configured, otherwise unconfigured (never production).

private func b64url(_ obj: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: obj)
    return data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// Fake (unsigned) JWT: header.payload.sig with a base64url payload.
private func fakeJWT(_ claims: [String: Any]) -> String {
    "\(b64url(["alg": "HS256", "typ": "JWT"])).\(b64url(claims)).fakesignature"
}

private let stagingRef = "abcdefghij0123456789"
private let stagingAnon = fakeJWT(["iss": "supabase", "ref": stagingRef, "role": "anon"])
private let stagingRC = "appl_stagingSandboxKey123"

private func vals(ref: String? = stagingRef, anon: String? = stagingAnon, rc: String? = nil) -> [String: String] {
    var v: [String: String] = [:]
    if let ref { v[AppEnvironment.stagingRefKey] = ref }
    if let anon { v[AppEnvironment.stagingAnonKeyKey] = anon }
    if let rc { v[AppEnvironment.stagingRevenueCatKeyKey] = rc }
    return v
}

private func debug(_ v: [String: String]) -> BackendEnvironment {
    AppEnvironment.select(isReleaseBuild: false, values: v)
}

private func checkUnconfigured(_ e: BackendEnvironment, _ msg: String, mentions: String? = nil) {
    checkEqual(e.kind, .unconfigured, "\(msg): kind")
    checkEqual(e.supabaseURL, "", "\(msg): empty URL")
    checkEqual(e.anonKey, "", "\(msg): empty anon key")
    checkEqual(e.revenueCatKey, nil, "\(msg): no RevenueCat key")
    check(!(e.problem ?? "").isEmpty, "\(msg): has a problem message")
    if let mentions {
        check((e.problem ?? "").contains(mentions), "\(msg): problem mentions \(mentions) (got \(e.problem ?? "nil"))")
    }
}

func runEnvironmentTests() {
    suite("AppEnvironment: Release is always production") {
        let full = vals(rc: stagingRC)
        for v in [[:], full, vals(ref: "lrzvmzkrtwawpiqxrkik"), vals(anon: "garbage")] {
            let e = AppEnvironment.select(isReleaseBuild: true, values: v)
            checkEqual(e, AppEnvironment.production, "release → production (\(v.count) values)")
        }
        let e = AppEnvironment.select(isReleaseBuild: true, values: full)
        checkEqual(e.kind, .production, "release kind")
        checkEqual(e.supabaseURL, "https://lrzvmzkrtwawpiqxrkik.supabase.co", "release URL")
        checkEqual(e.anonKey, AppEnvironment.productionAnonKey, "release anon key")
        checkEqual(e.revenueCatKey, AppEnvironment.productionRevenueCatKey, "release RC key")
        checkEqual(e.projectRef, "lrzvmzkrtwawpiqxrkik", "release ref")
        checkEqual(e.problem, nil, "release no problem")
        check(e.anonKey != stagingAnon && e.revenueCatKey != stagingRC, "staging values never used in release")
        // Sanity: the shipped production anon key really is an anon key for the production ref.
        let claims = AppEnvironment.jwtPayload(AppEnvironment.productionAnonKey)
        checkEqual(claims?["role"] as? String, "anon", "production key role anon")
        checkEqual(claims?["ref"] as? String, AppEnvironment.productionProjectRef, "production key ref")
    }

    suite("AppEnvironment: Debug unconfigured") {
        checkUnconfigured(debug([:]), "nothing set", mentions: "Staging.local.xcconfig")
        checkUnconfigured(debug(vals(ref: "", anon: "")), "empty strings")
        checkUnconfigured(debug(vals(ref: "   ", anon: "  ")), "whitespace only")
        checkUnconfigured(debug(vals(ref: nil)), "missing ref", mentions: "CURION_STAGING_PROJECT_REF")
        checkUnconfigured(debug(vals(anon: nil)), "missing anon key", mentions: "CURION_STAGING_ANON_KEY")
        // Unexpanded build setting (should never happen, but must not pass).
        checkUnconfigured(debug(vals(ref: "$(CURION_STAGING_PROJECT_REF)")), "unexpanded variable")
    }

    suite("AppEnvironment: Debug valid staging") {
        let e = debug(vals())
        checkEqual(e.kind, .staging, "kind staging")
        checkEqual(e.supabaseURL, "https://\(stagingRef).supabase.co", "staging URL")
        checkEqual(e.anonKey, stagingAnon, "staging anon key")
        checkEqual(e.projectRef, stagingRef, "staging ref")
        checkEqual(e.problem, nil, "no problem")
        checkEqual(e.displayName, "Staging \(stagingRef)", "display name")
        // Surrounding whitespace from xcconfig is tolerated.
        checkEqual(debug(vals(ref: " \(stagingRef) ", anon: "\(stagingAnon) ")).kind, .staging, "trimmed")
    }

    suite("AppEnvironment: Debug rejects bad anon keys") {
        let service = fakeJWT(["iss": "supabase", "ref": stagingRef, "role": "service_role"])
        checkUnconfigured(debug(vals(anon: service)), "service_role JWT", mentions: "SERVICE_ROLE")
        checkUnconfigured(debug(vals(anon: fakeJWT(["ref": stagingRef, "role": "authenticated"]))),
                          "authenticated role", mentions: "anon")
        checkUnconfigured(debug(vals(anon: fakeJWT(["ref": stagingRef]))), "no role claim", mentions: "anon")
        checkUnconfigured(debug(vals(anon: fakeJWT(["ref": "zzzzzzzzzzzzzzzzzzzz", "role": "anon"]))),
                          "JWT ref mismatch", mentions: "different project")
        checkUnconfigured(debug(vals(anon: fakeJWT(["role": "anon"]))), "JWT without ref", mentions: "different project")
        // The production anon key with a staging ref: ref mismatch.
        checkUnconfigured(debug(vals(anon: AppEnvironment.productionAnonKey)), "production anon key as staging")
        checkUnconfigured(debug(vals(anon: "not-a-jwt")), "not a JWT", mentions: "JWT")
        checkUnconfigured(debug(vals(anon: "a.b")), "two segments", mentions: "JWT")
        checkUnconfigured(debug(vals(anon: "a.!!!.c")), "bad base64", mentions: "JWT")
        checkUnconfigured(debug(vals(anon: "sb_publishable_xyz")), "non-JWT key", mentions: "JWT")
    }

    suite("AppEnvironment: Debug rejects bad project refs") {
        let prodAnon = fakeJWT(["ref": AppEnvironment.productionProjectRef, "role": "anon"])
        checkUnconfigured(debug(vals(ref: AppEnvironment.productionProjectRef, anon: prodAnon)),
                          "production ref as staging", mentions: "PRODUCTION")
        checkUnconfigured(debug(vals(ref: AppEnvironment.productionProjectRef, anon: AppEnvironment.productionAnonKey)),
                          "full production values as staging", mentions: "PRODUCTION")
        for bad in ["https://\(stagingRef).supabase.co", "https:", "ABCDEFGHIJ0123456789",
                    "abcdefghij012345678", "abcdefghij01234567890", "abcdefghij-123456789", "abcdéfghij012345678"] {
            let anon = fakeJWT(["ref": bad, "role": "anon"])
            checkUnconfigured(debug(vals(ref: bad, anon: anon)), "malformed ref \(bad)", mentions: "20-character")
        }
    }

    suite("AppEnvironment: RevenueCat staging key") {
        checkEqual(debug(vals()).revenueCatKey, nil, "absent → nil")
        checkEqual(debug(vals(rc: "")).revenueCatKey, nil, "empty → nil")
        checkEqual(debug(vals(rc: AppEnvironment.productionRevenueCatKey)).revenueCatKey, nil, "production RC key → nil")
        checkEqual(debug(vals(rc: " \(AppEnvironment.productionRevenueCatKey) ")).revenueCatKey, nil, "padded production RC key → nil")
        checkEqual(debug(vals(rc: "goog_abc123")).revenueCatKey, nil, "non-appl_ key → nil")
        checkEqual(debug(vals(rc: "appl_")).revenueCatKey, nil, "bare prefix → nil")
        checkEqual(debug(vals(rc: stagingRC)).revenueCatKey, stagingRC, "valid appl_ key used")
        checkEqual(debug(vals(rc: stagingRC)).kind, .staging, "still staging with RC key")
        checkEqual(debug(vals(rc: "goog_abc123")).kind, .staging, "bad RC key does not unconfigure Supabase")
        // RC key without Supabase staging does not enable anything.
        checkUnconfigured(debug([AppEnvironment.stagingRevenueCatKeyKey: stagingRC]), "RC key alone")
    }

    suite("AppEnvironment: Debug never returns production") {
        let prodAnon = fakeJWT(["ref": AppEnvironment.productionProjectRef, "role": "anon"])
        let cases: [[String: String]] = [
            [:], vals(), vals(rc: stagingRC), vals(rc: AppEnvironment.productionRevenueCatKey),
            vals(ref: AppEnvironment.productionProjectRef, anon: prodAnon),
            vals(ref: AppEnvironment.productionProjectRef, anon: AppEnvironment.productionAnonKey,
                 rc: AppEnvironment.productionRevenueCatKey),
            vals(anon: AppEnvironment.productionAnonKey),
            vals(ref: "https://lrzvmzkrtwawpiqxrkik.supabase.co"),
        ]
        for (i, v) in cases.enumerated() {
            let e = debug(v)
            check(e.kind != .production, "case \(i): kind not production")
            check(e.supabaseURL != AppEnvironment.productionSupabaseURL, "case \(i): not production URL")
            check(!e.supabaseURL.contains(AppEnvironment.productionProjectRef), "case \(i): no production ref in URL")
            check(e.anonKey != AppEnvironment.productionAnonKey, "case \(i): not production anon key")
            check(e.revenueCatKey != AppEnvironment.productionRevenueCatKey, "case \(i): not production RC key")
        }
    }

    suite("AppEnvironment: Info.plist key mapping") {
        let v = AppEnvironment.valuesFromInfoPlist([
            "CurionStagingProjectRef": stagingRef, "CurionStagingAnonKey": stagingAnon,
            "CurionStagingRevenueCatKey": stagingRC, "Unrelated": "x"])
        checkEqual(v, [AppEnvironment.stagingRefKey: stagingRef, AppEnvironment.stagingAnonKeyKey: stagingAnon,
                       AppEnvironment.stagingRevenueCatKeyKey: stagingRC], "mapped to CURION_STAGING_*")
        checkEqual(AppEnvironment.valuesFromInfoPlist(nil), [:], "nil plist")
        checkEqual(debug(v).kind, .staging, "plist values select staging in Debug")
    }
}

func runStorageNamespaceTests() {
    suite("StorageNamespace: production keys are byte-identical") {
        let prod = AppEnvironment.production
        checkEqual(StorageNamespace.suffix(for: prod), "", "no suffix in production")
        for k in ["cx.sbToken", "cx.sbRefresh", "cx.sbUserToken", "cx.sbUserRefresh"] {
            checkEqual(StorageNamespace.keychainAccount(k, env: prod), k, "keychain account \(k) unchanged")
        }
        checkEqual(StorageNamespace.defaultsSuiteName(for: prod), nil, "production uses UserDefaults.standard")
        check(StorageNamespace.userDefaults(for: prod) === UserDefaults.standard, "production defaults object is .standard")
        checkEqual(ProfileSyncRecord.key("abc"), "cx.profileSync.abc", "sync record key unchanged")
        checkEqual(ProfileRecoveryStore.key("abc"), "cx.profileRecovery.abc", "recovery key")
    }

    suite("StorageNamespace: staging / unconfigured are kept apart") {
        let ref = "abcdefghij0123456789"
        let staging = BackendEnvironment(kind: .staging, supabaseURL: "https://\(ref).supabase.co", anonKey: "x",
                                         revenueCatKey: nil, projectRef: ref, problem: nil)
        let none = AppEnvironment.select(isReleaseBuild: false, values: [:])
        checkEqual(StorageNamespace.suffix(for: staging), ".staging.\(ref)", "staging suffix")
        checkEqual(StorageNamespace.suffix(for: none), ".unconfigured", "unconfigured suffix")
        checkEqual(StorageNamespace.keychainAccount("cx.sbUserToken", env: staging), "cx.sbUserToken.staging.\(ref)", "staging keychain account")
        checkEqual(StorageNamespace.keychainAccount("cx.sbUserToken", env: none), "cx.sbUserToken.unconfigured", "unconfigured keychain account")
        checkEqual(StorageNamespace.defaultsSuiteName(for: staging), "curion.env.staging.\(ref)", "staging suite")
        checkEqual(StorageNamespace.defaultsSuiteName(for: none), "curion.env.unconfigured", "unconfigured suite")
        check(StorageNamespace.userDefaults(for: staging) !== UserDefaults.standard, "staging never uses .standard")
        check(StorageNamespace.keychainAccount("cx.sbToken", env: staging) != "cx.sbToken", "staging never reads the production token")
    }
}
