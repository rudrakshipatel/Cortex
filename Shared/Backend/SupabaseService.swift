import Foundation

/// A thin, dependency-free Supabase client (PostgREST + Auth over URLSession).
/// Used to broadcast content from the admin device and to sync it
/// down to every user. No-ops cleanly when SupabaseConfig isn't filled in.
@MainActor
final class SupabaseService: ObservableObject {
    static let shared = SupabaseService()
    private init() {
        Self.migrateLegacyTokensIfNeeded()
        adminToken = Keychain.get(K.adminToken)
        refreshToken = Keychain.get(K.adminRefresh)
        userToken = Keychain.get(K.userToken)
    }

    /// Keychain account names for the bearer tokens (the only true secrets).
    /// Production: exactly these names. Staging / unconfigured builds get an
    /// environment suffix (StorageNamespace), so a production session is never
    /// sent to staging and vice versa.
    private enum K {
        static let adminToken   = StorageNamespace.keychainAccount("cx.sbToken")
        static let adminRefresh = StorageNamespace.keychainAccount("cx.sbRefresh")
        static let userToken    = StorageNamespace.keychainAccount("cx.sbUserToken")
        static let userRefresh  = StorageNamespace.keychainAccount("cx.sbUserRefresh")
    }
    /// Session details (email, user id, name): `UserDefaults.standard` in
    /// production, a separate suite in staging / unconfigured builds.
    private static var store: UserDefaults { StorageNamespace.defaults }

    /// One-time move of any tokens left in UserDefaults by older builds into the
    /// Keychain, then scrub them from the plist.
    private static func migrateLegacyTokensIfNeeded() {
        let d = SupabaseService.store
        for key in [K.adminToken, K.adminRefresh, K.userToken, K.userRefresh] {
            if Keychain.get(key) == nil, let legacy = d.string(forKey: key) {
                Keychain.set(legacy, for: key)
            }
            d.removeObject(forKey: key)
        }
    }

    // Tokens live in the Keychain (encrypted, excluded from backups); emails are
    // not secrets and stay in UserDefaults.
    @Published private(set) var adminEmail: String? = SupabaseService.store.string(forKey: "cx.sbEmail")
    private var adminToken: String? { didSet { Keychain.set(adminToken, for: K.adminToken) } }
    private var refreshToken: String? { didSet { Keychain.set(refreshToken, for: K.adminRefresh) } }

    // MARK: Player account (Sign in with Google / Apple)
    @Published private(set) var userEmail: String? = SupabaseService.store.string(forKey: "cx.sbUserEmail")
    /// The signed-in player's auth user id — the key for their cloud profile and
    /// their leaderboard identity. Not a secret, so it stays in UserDefaults.
    @Published private(set) var userId: String? = SupabaseService.store.string(forKey: "cx.sbUserId")
    /// The account holder's name as the provider reported it (Google/Apple put it
    /// in `user_metadata`). Nil for email-code sign-ins, which carry no name.
    @Published private(set) var userName: String? = SupabaseService.store.string(forKey: "cx.sbUserName")
    private var userToken: String? { didSet { Keychain.set(userToken, for: K.userToken) } }

    // MARK: AI credits
    /// The player's AI credit balance (1 credit = $0.10 of AI cost). Pro gets 100
    /// free credits a month (spent first, no carry-over); purchased top-ups never
    /// expire. Nil until first loaded / when signed out.
    struct CreditBalance: Equatable {
        var free: Double
        var paid: Double
        var periodEnd: Date?
        var isPro: Bool
        /// Whether credits are switched on server-side. While off, nothing is
        /// charged and Pro falls back to the 30-simulator-cases-a-week limit.
        var enabled: Bool
        /// In a free trial (monthly 3-day = 50, yearly 7-day = 100 credits).
        var trial: Bool = false
        /// Size of the current free grant (1,000, or the trial's 50 / 100).
        var allowance: Double = 1000
        var total: Double { free + paid }
    }
    @Published private(set) var credits: CreditBalance?
    /// Set when the server refuses an AI call for lack of credits — the UI shows
    /// the top-up sheet and clears it.
    @Published var outOfCredits = false

    /// The best name available for the signed-in account: the provider's own,
    /// else a tidied form of the email's local part ("john.doe@x.com" → "John
    /// Doe"). Nil when there's nothing to go on.
    var accountDisplayName: String? {
        if let n = userName?.trimmed, !n.isEmpty { return n }
        return Self.nameFromEmail(userEmail)
    }

    /// Pull the provider-supplied name out of an auth user object.
    static func providerName(from user: [String: Any]) -> String? {
        guard let meta = user["user_metadata"] as? [String: Any] else { return nil }
        for key in ["full_name", "name", "preferred_username", "given_name"] {
            if let v = (meta[key] as? String)?.trimmed, !v.isEmpty { return v }
        }
        return nil
    }

    /// Best-effort human name from an email address: take the local part, drop
    /// any "+tag", split on separators, strip trailing digits and capitalise.
    /// Returns nil when nothing sensible survives.
    static func nameFromEmail(_ email: String?) -> String? {
        guard let local = email?.split(separator: "@").first.map(String.init),
              let base = local.split(separator: "+").first else { return nil }
        let words = base.split(whereSeparator: { ".-_".contains($0) })
            .map { $0.drop(while: \.isNumber).reversed().drop(while: \.isNumber).reversed() }
            .map(String.init)
            .filter { $0.count >= 2 }
            .map(\.capitalized)
        let name = words.joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    var isConfigured: Bool { SupabaseConfig.isConfigured }
    var isAdminSignedIn: Bool { adminToken != nil }
    /// Whether a player is signed in with Google / Apple.
    var isSignedIn: Bool { userToken != nil }

    /// Sign in the player via a Supabase OAuth provider ("google" or "apple"),
    /// using a web auth session. Returns the account email on success.
    /// Provider credentials live in the Supabase dashboard, not in the app.
    func signInWithOAuth(provider: String) async throws -> String? {
        guard isConfigured else { throw SBError.notConfigured }
        let scheme = "cortexauth"
        var comps = URLComponents(string: "\(SupabaseConfig.url)/auth/v1/authorize")!
        comps.queryItems = [
            URLQueryItem(name: "provider", value: provider),
            URLQueryItem(name: "redirect_to", value: "\(scheme)://login-callback"),
        ]
        let callback = try await WebAuthSession.start(url: comps.url!, callbackScheme: scheme)
        // Supabase returns the session in the URL fragment (implicit flow).
        let params = Self.parseFragment(callback.fragment ?? "")
        guard let access = params["access_token"] else {
            throw SBError.http(401, params["error_description"] ?? "Sign-in was cancelled or failed.")
        }
        userToken = access
        Keychain.set(params["refresh_token"], for: K.userRefresh)
        let user = try? await fetchUser(access)
        userEmail = user?.email
        userId = user?.id
        userName = user?.name
        SupabaseService.store.set(user?.email, forKey: "cx.sbUserEmail")
        SupabaseService.store.set(user?.id, forKey: "cx.sbUserId")
        SupabaseService.store.set(user?.name, forKey: "cx.sbUserName")
        return user?.email
    }

    func signOutPlayer() {
        userToken = nil
        userEmail = nil
        userId = nil
        userName = nil
        credits = nil
        Keychain.delete(K.userRefresh)
        SupabaseService.store.removeObject(forKey: "cx.sbUserEmail")
        SupabaseService.store.removeObject(forKey: "cx.sbUserId")
        SupabaseService.store.removeObject(forKey: "cx.sbUserName")
    }

    // MARK: Email sign-in (6-digit code)

    /// Email an account a 6-digit sign-in code (creates the account if new).
    /// NOTE: for a CODE (not a magic link) to be sent, the Supabase "Magic Link"
    /// email template must include `{{ .Token }}` (Supabase ▸ Auth ▸ Templates).
    func sendEmailCode(_ email: String) async throws {
        guard isConfigured, let url = URL(string: "\(SupabaseConfig.url)/auth/v1/otp") else { throw SBError.notConfigured }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "create_user": true])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw SBError.http((resp as? HTTPURLResponse)?.statusCode ?? 0,
                               Self.authError(data) ?? "Couldn't send the code. Check the email and try again.")
        }
    }

    /// Verify the 6-digit code and start the player session. Returns the email.
    @discardableResult
    func verifyEmailCode(_ email: String, code: String) async throws -> String? {
        guard isConfigured, let url = URL(string: "\(SupabaseConfig.url)/auth/v1/verify") else { throw SBError.notConfigured }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["type": "email", "email": email, "token": code])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String else {
            throw SBError.http((resp as? HTTPURLResponse)?.statusCode ?? 0,
                               Self.authError(data) ?? "That code didn't work. Check it or request a new one.")
        }
        userToken = access
        Keychain.set(obj["refresh_token"] as? String, for: K.userRefresh)
        let userObj = obj["user"] as? [String: Any]
        userId = userObj?["id"] as? String
        userEmail = (userObj?["email"] as? String) ?? email
        userName = userObj.flatMap(Self.providerName(from:))
        SupabaseService.store.set(userEmail, forKey: "cx.sbUserEmail")
        SupabaseService.store.set(userId, forKey: "cx.sbUserId")
        SupabaseService.store.set(userName, forKey: "cx.sbUserName")
        return userEmail
    }

    /// Pull a human-readable message out of a Supabase auth error body.
    private static func authError(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["msg"] ?? obj["error_description"] ?? obj["error"] ?? obj["message"]) as? String
    }

    /// GET /auth/v1/user to read the signed-in account's id, email and name.
    private func fetchUser(_ accessToken: String) async throws -> (id: String, email: String?, name: String?)? {
        guard let url = URL(string: "\(SupabaseConfig.url)/auth/v1/user") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String else { return nil }
        return (id, obj["email"] as? String, Self.providerName(from: obj))
    }

    /// Resolve the current user id, fetching it from the server if we only have
    /// a token (e.g. after a cold launch with a restored session).
    func currentUserId() async -> String? {
        if let id = userId { return id }
        guard let token = userToken, let user = try? await fetchUser(token) else { return nil }
        userId = user.id
        userEmail = user.email
        userName = user.name
        SupabaseService.store.set(user.id, forKey: "cx.sbUserId")
        SupabaseService.store.set(user.name, forKey: "cx.sbUserName")
        return user.id
    }

    // MARK: - Cloud profile (per-account game state)

    /// Result of a profile load — distinguishes "no row yet" (a genuinely new
    /// account) from "the request failed" (network/auth/5xx/unreadable reply), so
    /// a transient blip is never mistaken for a fresh account and used to wipe
    /// progress. `failed` carries a PII-free reason (network | timeout |
    /// http_<code> | not_signed_in | decode | no_user).
    ///
    /// `version` (PROFILE_SYNC.md) is the row's `profiles.version`, or nil when
    /// the column doesn't exist yet (old server). `rowExists` tells an empty
    /// row (state null) from no row at all.
    enum ProfileLoad {
        case found(Data, version: Int64?)
        case empty(rowExists: Bool, version: Int64?)
        case failed(reason: String)
    }

    /// Load the profile row of `userId` (the account the caller is binding).
    /// `select=*`: the `version` column doesn't exist before the migration.
    func loadProfile(userId uid: String) async -> ProfileLoad {
        guard isConfigured else { return .failed(reason: "not_configured") }
        let data: Data
        do {
            (data, _) = try await send(method: "GET",
                path: "rest/v1/profiles?user_id=eq.\(uid)&select=*", player: true)
        } catch {
            return .failed(reason: Telemetry.reason(error))
        }
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return .failed(reason: "decode")
        }
        let version = rows.first.flatMap { ProfileSyncRecord.int64($0["version"]) }
        // No row, or a row whose state is null → genuinely no profile yet.
        guard let first = rows.first, let state = first["state"], !(state is NSNull) else {
            return .empty(rowExists: !rows.isEmpty, version: version)
        }
        // Anything else is a real (possibly unreadable) profile: hand it over as
        // found, so an undecodable one is never treated as empty and overwritten.
        let blob = (try? JSONSerialization.data(withJSONObject: state, options: .fragmentsAllowed)) ?? Data()
        return .found(blob, version: version)
    }

    /// `save_profile(p_state, p_expected_version)` (PROFILE_SYNC.md): the
    /// compare-and-swap save. `expectedUserId` = the account the state belongs
    /// to: if a different account is signed in by now, nothing is written.
    func saveProfileVersioned(_ state: [String: Any], expectedVersion: Int64,
                              expectedUserId: String) async -> ProfileSaveResponse {
        guard isConfigured else { return .failed(reason: "not_configured") }
        guard let uid = await currentUserId(), uid == expectedUserId else {
            Telemetry.nonFatal("profile_save_failed", ["reason": "account_changed"])
            return .failed(reason: "account_changed")
        }
        let args: [String: Any] = ["p_state": state, "p_expected_version": NSNumber(value: expectedVersion)]
        guard let body = try? JSONSerialization.data(withJSONObject: args) else {
            Telemetry.nonFatal("profile_save_failed", ["reason": "encode"])
            return .failed(reason: "encode")
        }
        let resp: ProfileSaveResponse
        do {
            let (data, http) = try await send(method: "POST", path: "rest/v1/rpc/save_profile", body: body, player: true)
            resp = ProfileSaveResponse.parse(status: http.statusCode, body: data)
        } catch SBError.http(let code, let msg) {
            resp = ProfileSaveResponse.parse(status: code, body: Data(msg.utf8))
        } catch {
            resp = .failed(reason: Telemetry.reason(error))
        }
        if case .failed(let reason) = resp { Telemetry.nonFatal("profile_save_failed", ["reason": reason]) }
        return resp
    }

    /// `profile_merge_candidates(p_limit)` (migration 8): the account's recent
    /// server versions, newest first, for a device's first sync (PROFILE_SYNC.md §5).
    /// 404 / PGRST202 / 42P01 (migration not applied) → `.unavailable`.
    func profileMergeCandidates(limit: Int = 10) async -> ProfileHistoryResponse {
        guard isConfigured, isSignedIn else { return .failed }
        guard let body = try? JSONSerialization.data(withJSONObject: ["p_limit": limit]) else { return .failed }
        do {
            let (data, http) = try await send(method: "POST", path: "rest/v1/rpc/profile_merge_candidates",
                                              body: body, player: true)
            return ProfileHistoryResponse.parse(status: http.statusCode, body: data)
        } catch SBError.http(let code, let msg) {
            return ProfileHistoryResponse.parse(status: code, body: Data(msg.utf8))
        } catch {
            return .failed
        }
    }

    /// Upload a pre-merge recovery copy to `profile_recovery` (migration 8, insert
    /// own rows only). Best effort: when the table is missing (404 / 42P01) or the
    /// call fails, the copy stays on the device only. Returns true when stored.
    @discardableResult
    func uploadProfileRecovery(reason: String, local: [String: Any], server: [String: Any]?,
                               shortfall: [String: [String: Any]], expectedUserId: String) async -> Bool {
        guard isConfigured, let uid = await currentUserId(), uid == expectedUserId else { return false }
        var row: [String: Any] = ["reason": reason, "client": String(Self.clientVersion.prefix(64)),
                                  "local_state": local, "shortfall": shortfall]
        if let server { row["server_state"] = server }
        guard let body = try? JSONSerialization.data(withJSONObject: row) else { return false }
        do {
            _ = try await send(method: "POST", path: "rest/v1/profile_recovery", body: body, player: true,
                               extraHeaders: ["Prefer": "return=minimal"])
            return true
        } catch {
            Telemetry.nonFatal("profile_recovery_upload_failed", ["reason": Telemetry.reason(error)])
            return false
        }
    }

    /// The legacy upsert of this account's game state (old server: no
    /// `save_profile` RPC). `expectedUserId` = the account the state belongs to:
    /// if a different account is signed in by now, nothing is written. Returns
    /// true on success.
    @discardableResult
    func saveProfile(_ state: [String: Any], expectedUserId: String) async -> Bool {
        guard isConfigured else { return false }
        guard let uid = await currentUserId(), uid == expectedUserId else {
            Telemetry.nonFatal("profile_save_failed", ["reason": "account_changed"])
            return false
        }
        let iso = ISO8601DateFormatter().string(from: Date())
        let row: [[String: Any]] = [["user_id": uid, "state": state, "updated_at": iso]]
        guard let body = try? JSONSerialization.data(withJSONObject: row) else {
            Telemetry.nonFatal("profile_save_failed", ["reason": "encode"])
            return false
        }
        do {
            _ = try await send(method: "POST", path: "rest/v1/profiles", body: body, player: true,
                               extraHeaders: ["Prefer": "resolution=merge-duplicates,return=minimal"])
            return true
        } catch {
            Telemetry.nonFatal("profile_save_failed", ["reason": Telemetry.reason(error)])
            return false
        }
    }

    private static func parseFragment(_ fragment: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
        }
        return out
    }

    enum SBError: LocalizedError {
        case notConfigured, notSignedIn, http(Int, String), badJSON, badRequest(String)
        var errorDescription: String? {
            switch self {
            case .notConfigured: return "No backend in this build. Set up staging in Config/Staging.local.xcconfig (see the .example file), then rebuild."
            case .notSignedIn:   return "Your admin session expired — sign in again under Cloud sync, then retry."
            case .http(let c, let m): return "Server error \(c): \(m)"
            case .badJSON:       return "Unexpected response from server."
            case .badRequest(let m): return m
            }
        }
    }

    // MARK: - Device registration (every install)
    /// Registers the APNs token plus this device's timezone for push delivery.
    func registerDevice(token: String) async {
        guard isConfigured else { return }
        let body = try? JSONSerialization.data(withJSONObject: [
            "p_token": token,
            "p_timezone": TimeZone.current.identifier,
            "p_platform": "ios",
        ])
        // Sent with the player's token when signed in, so the server can link the
        // device to the account (admins test broadcasts on their own phone).
        do {
            _ = try await send(method: "POST", path: "rest/v1/rpc/register_push_device", body: body, player: true)
        } catch {
            // Server not migrated yet → the original 2-arg registration.
            let old = try? JSONSerialization.data(withJSONObject: [
                "p_token": token, "p_timezone": TimeZone.current.identifier,
            ])
            do {
                _ = try await send(method: "POST", path: "rest/v1/rpc/register_device", body: old)
            } catch let fallbackError {
                Telemetry.nonFatal("push_register_failed", [
                    "reason": Telemetry.reason(fallbackError), "first_reason": Telemetry.reason(error)])
            }
        }
    }

    // MARK: - Content sync (every install, on launch)
    /// Pulls published content with the answer key STRIPPED OUT (the raw tables
    /// are no longer readable). Each case carries a `remote` ref so the attempt
    /// can be graded server-side.
    ///
    /// Incremental (contract §4): `get_cases_delta` returns only rows changed
    /// since the last sync plus every published id (to drop deleted ones). The
    /// raw rows + cursor are cached on disk next to the content cache, and the
    /// cursor only advances after the delta was applied. If the RPC isn't
    /// deployed yet, falls back to the full `get_cases`. On any failure the
    /// existing (offline) content is left untouched.
    func syncContent(into store: ContentStore) async {
        guard isConfigured else { return }
        var cache = ContentRowCache.load(from: Self.contentRowsURL)
        // Rows without a cursor (or a cursor without rows) can't be trusted →
        // start from scratch.
        if cache.cursor == nil || cache.rows.isEmpty { cache = .empty }
        switch await fetchContentDelta(since: cache.cursor) {
        case .missingRPC:
            await syncContentFull(into: store)
        case .failed(let reason):
            Telemetry.nonFatal("content_sync_failed", ["reason": reason, "mode": "delta"])
        case .ok(var reply):
            var merged = ContentDelta.merge(cached: cache.rows, reply: reply)
            if !merged.missing.isEmpty, cache.cursor != nil {
                // The cache lost rows the server still publishes → refetch all.
                guard case .ok(let full) = await fetchContentDelta(since: nil) else {
                    Telemetry.nonFatal("content_sync_failed", ["reason": "refetch", "mode": "delta"])
                    return
                }
                reply = full
                merged = ContentDelta.merge(cached: [], reply: full)
            }
            if cache.cursor == nil || !ContentDelta.isUnchanged(cached: cache.rows, merged: merged.rows) {
                applyContentRows(merged.rows, into: store)
            }
            do {
                try ContentRowCache(cursor: reply.serverTime, rows: merged.rows).save(to: Self.contentRowsURL)
            } catch {
                Telemetry.nonFatal("content_sync_failed", ["reason": "cache_write", "mode": "delta"])
            }
        }
    }

    private enum DeltaFetch { case ok(ContentDeltaReply), missingRPC, failed(String) }

    private func fetchContentDelta(since: String?) async -> DeltaFetch {
        let args: [String: Any] = ["p_since": since ?? NSNull()]
        guard let body = try? JSONSerialization.data(withJSONObject: args) else { return .failed("encode") }
        do {
            let (data, _) = try await send(method: "POST", path: "rest/v1/rpc/get_cases_delta", body: body)
            guard let reply = ContentDelta.parse(data) else { return .failed("decode") }
            return .ok(reply)
        } catch SBError.http(let code, let msg) where ContentDelta.isMissingRPC(status: code, body: msg) {
            return .missingRPC
        } catch {
            return .failed(Telemetry.reason(error))
        }
    }

    /// The original full sync through `get_cases` (fallback for an old server).
    private func syncContentFull(into store: ContentStore) async {
        let data: Data
        do {
            (data, _) = try await send(method: "POST", path: "rest/v1/rpc/get_cases", body: Data("{}".utf8))
        } catch {
            Telemetry.nonFatal("content_sync_failed", ["reason": Telemetry.reason(error), "mode": "full"])
            return
        }
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            Telemetry.nonFatal("content_sync_failed", ["reason": "decode", "mode": "full"])
            return
        }
        let parsed: [ContentRow] = rows.compactMap { row in
            guard let id = row["id"] as? String, let kind = row["kind"] as? String,
                  let payload = row["payload"],
                  let pdata = try? JSONSerialization.data(withJSONObject: payload, options: .fragmentsAllowed)
            else { return nil }
            return ContentRow(id: id, kind: kind, payload: pdata)
        }
        // Authoritative: mirror exactly what the server returned (we only reach
        // here on a successful fetch, so an empty server clears local content).
        applyContentRows(parsed, into: store)
    }

    /// Decode raw rows into cases and make the store mirror them.
    private func applyContentRows(_ rows: [ContentRow], into store: ContentStore) {
        var clinical: [ClinicalCase] = [], daily: [DailyCase] = []
        for row in rows {
            let ref = RemoteRef(source: "content", id: row.id)
            switch row.kind {
            case "clinical":
                if var c = try? JSONDecoder().decode(CaseDTO.self, from: row.payload).toModel("server", requireKey: false) {
                    c.remote = ref; clinical.append(c)
                }
            case "daily":
                if var d = try? JSONDecoder().decode(DailyDTO.self, from: row.payload).toModel("server", requireKey: false) {
                    d.clinicalCase.remote = ref; daily.append(d)
                }
            default: break
            }
        }
        store.setServerContent(clinical: clinical, daily: daily)
    }

    /// Raw content rows + delta cursor (beside ContentStore's cortex_content.json).
    private static let contentRowsURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("cortex_content_rows.json")
    }()

    // MARK: - MCQs (every install, on launch)
    /// Pulls every published MCQ (with answer + explanation, for instant
    /// feedback) through `get_mcqs`. Authoritative on success.
    func syncMCQs(into store: ContentStore) async {
        guard isConfigured else { return }
        guard let (data, _) = try? await send(method: "POST",
                path: "rest/v1/rpc/get_mcqs", body: Data("{}".utf8)),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        var out: [MCQ] = []
        for row in rows {
            guard let id = row["id"] as? String, let payload = row["payload"],
                  let pdata = try? JSONSerialization.data(withJSONObject: payload),
                  let p = try? JSONDecoder().decode(MCQPayload.self, from: pdata),
                  p.options.count == 4 else { continue }
            out.append(p.toModel(id: id))
        }
        store.setServerMCQs(out)
    }

    // MARK: - Server-side grading
    /// Result of grading an attempt: the score-derived rewards plus the full
    /// (answer-bearing) case, returned only in response to a submitted attempt.
    struct GradeResult {
        let score: Double
        let earnedXP: Int
        let earnedCoins: Int
        let fullCase: ClinicalCase
    }

    /// Submit an attempt (pick indices) to `grade_case`; the server scores it
    /// against the stored answers and returns the score + the full case.
    func gradeCase(_ ref: RemoteRef, testIdx: [Int], dxIdx: Int?, txIdx: [Int],
                   testNames: [String] = [], dxName: String? = nil, txNames: [String] = [])
        async -> (result: GradeResult?, error: String?) {
        guard isConfigured else { return (nil, nil) }
        var args: [String: Any] = [
            "p_source": ref.source, "p_id": ref.id,
            "p_test_idx": testIdx, "p_tx_idx": txIdx,
            "p_test_names": testNames, "p_tx_names": txNames,
        ]
        if let dxIdx { args["p_dx_idx"] = dxIdx }
        if let dxName { args["p_dx_name"] = dxName }
        // Prefer name-based grading. If the database hasn't been migrated to the
        // name-aware grade_case yet, that call 404s — fall back to index-only so
        // grading still works everywhere.
        let first = await callGrade(args, ref: ref)
        if first.result != nil { return first }
        for k in ["p_test_names", "p_tx_names", "p_dx_name"] { args.removeValue(forKey: k) }
        return await callGrade(args, ref: ref)
    }

    private func callGrade(_ args: [String: Any], ref: RemoteRef) async -> (result: GradeResult?, error: String?) {
        guard let body = try? JSONSerialization.data(withJSONObject: args),
              let (data, _) = try? await send(method: "POST", path: "rest/v1/rpc/grade_case",
                                              body: body, player: true) else {
            return (nil, "Couldn't reach the server. Check your connection and try again.")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, "The server sent an unexpected response.")
        }
        // The RPC returns { "error": ... } for auth / rate-limit / not-found.
        if let serverError = obj["error"] as? String {
            switch serverError {
            case "rate limited":
                return (nil, "You've graded a lot of cases in a short time. Please wait a little and try again.")
            case "not found":
                return (nil, "This case is no longer available — reopen the app to refresh, then try again.")
            case "auth required":
                return (nil, "Please sign in to have your case scored.")
            default:
                return (nil, "Couldn't score this case. Please try again.")
            }
        }
        guard let caseObj = obj["case"], !(caseObj is NSNull),
              let pdata = try? JSONSerialization.data(withJSONObject: caseObj),
              // requireKey:false so a case whose answer key wasn't saved still
              // renders the outcome (with the server's score) instead of going blank.
              let full = try? JSONDecoder().decode(CaseDTO.self, from: pdata).toModel("graded", requireKey: false)
        else { return (nil, "Couldn't read the graded case.") }
        var graded = full
        graded.remote = ref
        let score = (obj["score"] as? NSNumber)?.doubleValue ?? 0
        let xp = (obj["earned_xp"] as? NSNumber)?.intValue ?? 0
        let coins = (obj["earned_coins"] as? NSNumber)?.intValue ?? 0
        return (GradeResult(score: score, earnedXP: xp, earnedCoins: coins, fullCase: graded), nil)
    }

    /// Report this player's lifetime XP (upsert). No-ops when not configured.
    func submitScore(playerId: String, username: String, xp: Int) async {
        guard isConfigured else { return }
        let body = try? JSONSerialization.data(withJSONObject: [
            "p_player": playerId, "p_username": username, "p_xp": xp,
        ])
        _ = try? await send(method: "POST", path: "rest/v1/rpc/submit_score", body: body)
    }

    // MARK: - Weekly leagues (real players, rooms of ≤30)

    struct LeagueMember: Decodable {
        let player_id: String
        let username: String
        let weekly_xp: Int
        let total_xp: Int
        let trophies: Int
        let rank: Int
    }

    /// Join (or update) the signed-in player's league room for the week. The
    /// server places them in a room of the same `kind` with a free seat, or a new
    /// room when all are full. No-ops when not signed in.
    func reportLeague(week: Int, kind: String, weeklyXP: Int, totalXP: Int,
                      trophies: Int, username: String) async {
        guard isConfigured, isSignedIn,
              let body = try? JSONSerialization.data(withJSONObject: [
                "p_week": week, "p_kind": kind, "p_weekly_xp": weeklyXP,
                "p_total_xp": totalXP, "p_trophies": trophies, "p_username": username]) else { return }
        _ = try? await send(method: "POST", path: "rest/v1/rpc/report_league", body: body, player: true)
    }

    /// The ≤30 real players in the caller's league room for the week, ranked.
    func fetchLeague(week: Int) async -> [LeagueMember] {
        guard isConfigured, isSignedIn,
              let body = try? JSONSerialization.data(withJSONObject: ["p_week": week]),
              let (data, _) = try? await send(method: "POST", path: "rest/v1/rpc/get_league", body: body, player: true),
              let rows = try? JSONDecoder().decode([LeagueMember].self, from: data)
        else { return [] }
        return rows
    }

    // MARK: - Admin auth
    func signIn(email: String, password: String) async throws {
        guard isConfigured else { throw SBError.notConfigured }
        let body = try JSONSerialization.data(withJSONObject: ["email": email, "password": password])
        let (data, _) = try await send(method: "POST", path: "auth/v1/token?grant_type=password", body: body)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["access_token"] as? String else { throw SBError.badJSON }
        adminToken = token
        refreshToken = obj["refresh_token"] as? String
        adminEmail = email
        SupabaseService.store.set(email, forKey: "cx.sbEmail")
    }

    func signOut() {
        adminToken = nil; refreshToken = nil; adminEmail = nil
        SupabaseService.store.removeObject(forKey: "cx.sbEmail")
    }

    // MARK: Session refresh (API_CONTRACT.md, "Auth session refresh")
    //
    // Single-flight: concurrent 401s await ONE refresh. The session is cleared
    // only when auth/v1/token definitively rejects the refresh token (400/401/
    // 403); offline, timeouts, 5xx and 429 keep the tokens
    // (Shared/Logic/AuthRefreshPolicy).
    private var adminRefreshTask: Task<AuthRefreshOutcome, Never>?
    private var playerRefreshTask: Task<AuthRefreshOutcome, Never>?

    /// Exchange the admin refresh token for a fresh access token.
    private func refreshSession() async -> AuthRefreshOutcome {
        if let running = adminRefreshTask { return await running.value }
        let task = Task { await self.performRefresh(admin: true) }
        adminRefreshTask = task
        let outcome = await task.value
        adminRefreshTask = nil
        return outcome
    }

    /// Exchange the player's refresh token for a fresh access token (player
    /// access tokens expire ~hourly).
    private func refreshPlayerSession() async -> AuthRefreshOutcome {
        if let running = playerRefreshTask { return await running.value }
        let task = Task { await self.performRefresh(admin: false) }
        playerRefreshTask = task
        let outcome = await task.value
        playerRefreshTask = nil
        return outcome
    }

    private func performRefresh(admin: Bool) async -> AuthRefreshOutcome {
        guard isConfigured, let url = URL(string: "\(SupabaseConfig.url)/auth/v1/token?grant_type=refresh_token")
        else { return .transient }
        guard let rt = admin ? refreshToken : Keychain.get(K.userRefresh) else {
            let stored: Bool? = admin ? false : Keychain.exists(K.userRefresh)
            Telemetry.nonFatal("auth_refresh_failed", ["reason": "no_refresh_token", "admin": admin,
                                                       "keychain": stored.map { $0 ? "present" : "absent" } ?? "unreadable"])
            return AuthRefreshPolicy.missingRefreshToken(stored: stored)
        }
        let tokenAtStart = admin ? adminToken : userToken
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": rt])
        var status: Int?
        var obj: [String: Any]?
        do {
            let (data, resp) = try await Self.http.data(for: req)
            status = (resp as? HTTPURLResponse)?.statusCode
            obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            status = nil
        }
        let token = obj?["access_token"] as? String
        let outcome = AuthRefreshPolicy.classify(status: status, hasAccessToken: token != nil)
        // Signed out / switched account while this ran: never resurrect or clear
        // a session this refresh didn't start from.
        guard (admin ? adminToken : userToken) == tokenAtStart else { return .transient }
        switch outcome {
        case .refreshed:
            if admin {
                adminToken = token
                refreshToken = (obj?["refresh_token"] as? String) ?? refreshToken
            } else {
                userToken = token
                if let newRT = obj?["refresh_token"] as? String { Keychain.set(newRT, for: K.userRefresh) }
            }
        case .rejected:
            Telemetry.nonFatal("auth_refresh_failed", ["reason": "rejected", "status": status ?? 0, "admin": admin])
        case .transient:
            Telemetry.nonFatal("auth_refresh_failed",
                               ["reason": status.map { "http_\($0)" } ?? "network", "admin": admin])
        }
        return outcome
    }

    // MARK: - Admin publishing
    private struct OutRow<P: Encodable>: Encodable { let kind: String; let payload: P }

    // MARK: - Case images (admin uploads a test's result image)

    /// The public Storage bucket result images live in. Created by setup_all.sql.
    static let caseImageBucket = "case-images"

    /// Upload a result image and return its public URL, ready to store on the
    /// test. Admin-only: the bucket's RLS lets anyone read but only an admin write.
    func uploadCaseImage(_ data: Data, fileExtension: String = "jpg") async throws -> String {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let name = "\(UUID().uuidString.lowercased()).\(fileExtension)"
        let mime = fileExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
        _ = try await send(method: "POST",
                           path: "storage/v1/object/\(Self.caseImageBucket)/\(name)",
                           body: data, admin: true,
                           extraHeaders: ["Content-Type": mime, "x-upsert": "true"])
        return "\(SupabaseConfig.url)/storage/v1/object/public/\(Self.caseImageBucket)/\(name)"
    }

    // MARK: - Simulator result pictures (admin; see SimPictureMaker)

    /// Store a result picture under a fixed name (replacing it) and return its public URL.
    func uploadCaseImage(_ jpeg: Data, named name: String) async throws -> String {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        _ = try await send(method: "POST", path: "storage/v1/object/\(Self.caseImageBucket)/\(name)", body: jpeg, admin: true,
                           extraHeaders: ["Content-Type": "image/jpeg", "x-upsert": "true"])
        return "\(SupabaseConfig.url)/storage/v1/object/public/\(Self.caseImageBucket)/\(name)"
    }

    /// The public URL of a stored picture, or nil when there is none.
    func existingCaseImage(named name: String) async -> String? {
        let link = "\(SupabaseConfig.url)/storage/v1/object/public/\(Self.caseImageBucket)/\(name)"
        guard isConfigured, let url = URL(string: link) else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "HEAD"
        guard let (_, resp) = try? await Self.http.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return link
    }

    /// Ask the server for one picture: `image_base64`.
    func makeResultPicture(_ i: SimResultImage, age: Any?, ageMonths: Any?, sex: String?) async throws -> [String: Any] {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        var args: [String: Any] = ["type": i.type, "name": i.investigation, "description": i.description]
        if i.motion != nil { args["film"] = true }
        if let age = age as? NSNumber { args["age"] = age }
        if let ageMonths = ageMonths as? NSNumber { args["age_months"] = ageMonths }
        if let sex { args["sex"] = sex.lowercased() }
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/sim-case-image",
                                           body: try JSONSerialization.data(withJSONObject: args), admin: true, timeout: 150)
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SBError.badJSON }
            return o
        } catch let SBError.http(code, msg) where code != 404 {
            let o = try? JSONSerialization.jsonObject(with: Data(msg.utf8)) as? [String: Any]
            throw SBError.badRequest(o?["error"] as? String ?? "The picture couldn't be made. Try again.")
        }
    }

    /// One simulator case as it is on the server now.
    func fetchSimulatorCaseAdmin(id: String) async throws -> [String: Any]? {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(method: "GET", path: "rest/v1/simulator_cases?select=slug,is_published,intro,truth&id=eq.\(id)", admin: true)
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first
    }

    func saveSimulatorCaseTruth(id: String, truth: [String: Any]) async throws {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        _ = try await send(method: "PATCH", path: "rest/v1/simulator_cases?id=eq.\(id)",
                           body: try JSONSerialization.data(withJSONObject: ["truth": truth]), admin: true,
                           extraHeaders: ["Prefer": "return=minimal"])
    }

    /// Upload a guideline PDF and return its public URL — stored on a simulator
    /// case's `intro.guidelines` so it opens from the debrief. Admin-only; reuses
    /// the public case-images bucket (anyone reads, only admins write).
    func uploadGuidelinePDF(_ data: Data) async throws -> String {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let name = "guideline-\(UUID().uuidString.lowercased()).pdf"
        _ = try await send(method: "POST",
                           path: "storage/v1/object/\(Self.caseImageBucket)/\(name)",
                           body: data, admin: true,
                           extraHeaders: ["Content-Type": "application/pdf", "x-upsert": "true"])
        return "\(SupabaseConfig.url)/storage/v1/object/public/\(Self.caseImageBucket)/\(name)"
    }

    /// Publish parsed bulk content to all users. Returns how many items went up.
    @discardableResult
    func publish(_ payload: ImportPayload) async throws -> Int {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        var count = 0
        if let c = payload.clinical, !c.isEmpty {
            try await insert(c.map { OutRow(kind: "clinical", payload: $0) }); count += c.count
        }
        if let d = payload.daily, !d.isEmpty {
            try await insert(d.map { OutRow(kind: "daily", payload: $0) }); count += d.count
        }
        return count
    }

    /// Publish MCQs to all users (one `content` row of kind "mcq" each).
    @discardableResult
    func publishMCQs(_ mcqs: [MCQ]) async throws -> Int {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        guard !mcqs.isEmpty else { return 0 }
        try await insert(mcqs.map { OutRow(kind: "mcq", payload: MCQPayload($0)) })
        return mcqs.count
    }

    /// Every published MCQ (admin view), newest first.
    func fetchPublishedMCQs() async throws -> [MCQ] {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(method: "GET",
            path: "rest/v1/content?select=id,payload&kind=eq.mcq&order=created_at.desc", admin: true)
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["id"] as? String, let payload = row["payload"],
                  let pdata = try? JSONSerialization.data(withJSONObject: payload),
                  let p = try? JSONDecoder().decode(MCQPayload.self, from: pdata) else { return nil }
            return p.toModel(id: id)
        }
    }

    /// Save an edited MCQ (e.g. after attaching an image).
    func updatePublishedMCQ(_ m: MCQ) async throws {
        try await patch(id: m.id, path: "rest/v1/content", row: OutRow(kind: "mcq", payload: MCQPayload(m)))
    }

    private func insert<T: Encodable>(_ rows: [T], path: String = "rest/v1/content") async throws {
        let body = try JSONEncoder().encode(rows)
        _ = try await send(method: "POST", path: path, body: body, admin: true,
                           extraHeaders: ["Prefer": "return=minimal"])
    }

    // MARK: - Admin content management (edit / delete published content)
    //
    // The admin signs in as a user listed in public.admins, whose JWT is granted
    // full access to the content table (the "admin write … for all" RLS policies).
    // So an admin can read the RAW rows — full payload *with* the answer key,
    // unlike the answer-stripped get_cases() players use — and PATCH or DELETE
    // them by id. These power the "Manage published content" screen.

    /// A published clinical/daily row fetched with its server id, ready to edit.
    struct AdminCaseRow: Identifiable {
        let id: String            // server uuid
        let kind: String          // "clinical" | "daily"
        var clinicalCase: ClinicalCase
        var date: Date?           // daily only — the GMT day it appears on
    }

    /// Fetch every published clinical & daily case (newest first), with answers.
    func fetchPublishedCases() async throws -> [AdminCaseRow] {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(method: "GET",
            path: "rest/v1/content?select=id,kind,payload,created_at&order=created_at.desc", admin: true)
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var out: [AdminCaseRow] = []
        for row in rows {
            guard let id = row["id"] as? String, let kind = row["kind"] as? String,
                  let payload = row["payload"],
                  let pdata = try? JSONSerialization.data(withJSONObject: payload) else { continue }
            switch kind {
            case "clinical":
                if let c = try? JSONDecoder().decode(CaseDTO.self, from: pdata).toModel("published", requireKey: false) {
                    out.append(AdminCaseRow(id: id, kind: kind, clinicalCase: c, date: nil))
                }
            case "daily":
                if let d = try? JSONDecoder().decode(DailyDTO.self, from: pdata).toModel("published", requireKey: false) {
                    out.append(AdminCaseRow(id: id, kind: kind, clinicalCase: d.clinicalCase, date: d.date))
                }
            default: break   // ignore other kinds (mcq/mastery)
            }
        }
        return out
    }

    func updatePublishedClinical(id: String, case c: ClinicalCase) async throws {
        try await patch(id: id, path: "rest/v1/content",
                        row: OutRow(kind: "clinical", payload: CaseDTO(from: c)))
    }

    func updatePublishedDaily(id: String, case c: ClinicalCase, date: Date) async throws {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: "GMT"); f.dateFormat = "yyyy-MM-dd"
        try await patch(id: id, path: "rest/v1/content",
                        row: OutRow(kind: "daily",
                                    payload: DailyDTO(date: f.string(from: date), clinicalCase: CaseDTO(from: c))))
    }

    func deletePublishedCase(id: String) async throws {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        _ = try await send(method: "DELETE", path: "rest/v1/content?id=eq.\(id)", admin: true,
                           extraHeaders: ["Prefer": "return=minimal"])
    }

    private func patch<T: Encodable>(id: String, path: String, row: T) async throws {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let body = try JSONEncoder().encode(row)
        _ = try await send(method: "PATCH", path: "\(path)?id=eq.\(id)", body: body, admin: true,
                           extraHeaders: ["Prefer": "return=minimal"])
    }

    // MARK: - Simulator case authoring (admin)
    //
    // Simulator cases carry ground truth (findings, answers, rubric) that must
    // NEVER reach a player, so — unlike clinical content — they are authored as
    // raw JSON straight into `simulator_cases`, which has no public-read policy.
    // The admin's JWT (a row in public.admins) satisfies the table's admin RLS,
    // so these read/write the table directly by id/slug.

    /// A simulator case row as the admin sees it: the list-facing metadata plus
    /// the full authored JSON (with ground truth) for round-trip editing.
    struct AdminSimCaseRow: Identifiable {
        let id: String
        let slug: String
        let title: String
        let difficulty: String
        let isPublished: Bool
        let isFree: Bool       // the one case free players can play
        let json: String       // pretty-printed full row, for the editor
    }

    /// Every simulator case (published or not), newest first, with ground truth.
    func fetchSimulatorCasesAdmin() async throws -> [AdminSimCaseRow] {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(method: "GET",
            path: "rest/v1/simulator_cases?select=id,slug,title,difficulty,est_minutes,is_published,is_free,free_old_apps,intro,truth,rubric&order=created_at.desc",
            admin: true)
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["id"] as? String, let slug = row["slug"] as? String else { return nil }
            // Present the editable JSON without the server id (it upserts on slug).
            var editable = row; editable.removeValue(forKey: "id")
            // Which case is free isn't edited here, so re-saving a case can't change it.
            editable.removeValue(forKey: "is_free"); editable.removeValue(forKey: "free_old_apps")
            let pretty = (try? JSONSerialization.data(withJSONObject: editable,
                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
                              .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return AdminSimCaseRow(id: id, slug: slug,
                                   title: row["title"] as? String ?? "Simulator Case",
                                   difficulty: row["difficulty"] as? String ?? "Resident",
                                   isPublished: row["is_published"] as? Bool ?? false,
                                   isFree: row["is_free"] as? Bool == true && row["free_old_apps"] as? Bool != true,
                                   json: pretty)
        }
    }

    /// Create or update simulator cases from authored JSON. Accepts EITHER a
    /// single case object OR an array of them (bulk). Upserts on `slug`, so
    /// re-saving an existing slug edits it in place. Returns how many were saved.
    @discardableResult
    func upsertSimulatorCases(json: String) async throws -> Int {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        // Accept a bare object or an array of objects.
        let parsed = try? JSONSerialization.jsonObject(with: Data(json.utf8))
        var rows: [[String: Any]]
        if let arr = parsed as? [[String: Any]] { rows = arr }
        else if let obj = parsed as? [String: Any] { rows = [obj] }
        else { throw SBError.badRequest("The JSON must be a case object, or an array of case objects.") }
        guard !rows.isEmpty else { throw SBError.badRequest("No cases found in the JSON.") }
        // Validate each and strip any server-managed fields the author left in.
        var clean: [[String: Any]] = []
        for var row in rows {
            guard let slug = (row["slug"] as? String)?.trimmed, !slug.isEmpty else {
                throw SBError.badRequest("Every case needs a non-empty \"slug\".")
            }
            guard let title = row["title"] as? String else {
                throw SBError.badRequest("Case \"\(slug)\" is missing a \"title\".")
            }
            row.removeValue(forKey: "id"); row.removeValue(forKey: "created_at")
            // Save-time guard: if the title gives away the diagnosis, regenerate a
            // neutral presentation title so players never see the answer on the card.
            if let truth = row["truth"] as? [String: Any],
               let dx = (truth["diagnosis"] as? String) ?? (truth["correctDiagnosis"] as? String),
               Self.titleLeaksDiagnosis(title: title, diagnosis: dx) {
                let intro = row["intro"] as? [String: Any]
                let patient = intro?["patient"] as? [String: Any]
                if let neutral = try? await neutralTitle(
                        complaint: (intro?["chief_complaint"] as? String) ?? title,
                        age: patient?["age"], sex: (patient?["sex"] as? String) ?? "", diagnosis: dx),
                   !neutral.isEmpty {
                    row["title"] = neutral
                }
            }
            clean.append(row)
        }
        // The JSON being saved may be older than the pictures made since it was opened.
        let existing = try await existingRows(table: "simulator_cases", select: "slug,truth",
                                              slugs: clean.compactMap { $0["slug"] as? String })
        for i in clean.indices {
            if let truth = clean[i]["truth"] as? [String: Any],
               let saved = existing[(clean[i]["slug"] as? String)?.trimmed ?? ""]?["truth"] as? [String: Any] {
                clean[i]["truth"] = SimResultImages.keepingPictures(of: saved, in: truth)
            }
        }
        let body = try JSONSerialization.data(withJSONObject: clean)
        // Upsert on the `slug` unique column (not the primary key) so re-saving an
        // existing case UPDATES it in place instead of hitting a duplicate-slug 409.
        _ = try await send(method: "POST", path: "rest/v1/simulator_cases?on_conflict=slug", body: body, admin: true,
                           extraHeaders: ["Prefer": "resolution=merge-duplicates,return=minimal",
                                          "Content-Type": "application/json"])
        return clean.count
    }

    /// Rows already saved under these slugs, keyed by slug (admin read).
    func existingRows(table: String, select: String, slugs: [String]) async throws -> [String: [String: Any]] {
        let list = slugs.map { $0.trimmed }.filter { !$0.isEmpty }
        guard !list.isEmpty else { return [:] }
        let quoted = list.map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"" }.joined(separator: ",")
        let filter = "(\(quoted))".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let (data, _) = try await send(method: "GET", path: "rest/v1/\(table)?select=\(select)&slug=in.\(filter)", admin: true)
        let rows = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return Dictionary(rows.compactMap { r in (r["slug"] as? String).map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
    }

    /// True when the case title contains a significant word from the diagnosis, so
    /// it would reveal the answer on the player's case card. Diagnosis words of 5+
    /// letters (minus generic qualifiers like "acute"/"left") are matched against
    /// the title — e.g. "Acute …Pericarditis" title vs diagnosis "…pericarditis".
    private static func titleLeaksDiagnosis(title: String, diagnosis: String) -> Bool {
        let t = " " + title.lowercased() + " "
        let stop: Set<String> = ["acute", "chronic", "severe", "unspecified", "complicated",
            "features", "alarm", "suspected", "likely", "onset", "viral", "rapid", "response",
            "ventricular", "right", "left", "lower", "upper", "sided", "bilateral", "patient",
            "male", "female", "with", "and", "the", "new"]
        let tokens = diagnosis.lowercased().split { !$0.isLetter }.map(String.init)
            .filter { $0.count >= 5 && !stop.contains($0) }
        return tokens.contains { t.contains($0) }
    }

    /// Ask the server for a short, neutral presentation title (never the diagnosis).
    /// Returns "" on any failure so the caller keeps the original title.
    private func neutralTitle(complaint: String, age: Any?, sex: String, diagnosis: String) async throws -> String {
        var args: [String: Any] = ["complaint": complaint, "diagnosis": diagnosis, "sex": sex]
        if let age { args["age"] = age }
        let body = try JSONSerialization.data(withJSONObject: args)
        let (data, _) = try await send(method: "POST", path: "functions/v1/simulator-title", body: body, admin: true)
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let t = (obj["title"] as? String)?.trimmed, !t.isEmpty { return t }
        return ""
    }

    /// Flip a simulator case between draft and published (players only ever see
    /// published cases, via get_simulator_cases()).
    func setSimulatorCasePublished(id: String, published: Bool) async throws {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let body = try JSONSerialization.data(withJSONObject: ["is_published": published])
        _ = try await send(method: "PATCH", path: "rest/v1/simulator_cases?id=eq.\(id)", body: body,
                           admin: true, extraHeaders: ["Prefer": "return=minimal"])
    }

    func deleteSimulatorCase(id: String) async throws {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        _ = try await send(method: "DELETE", path: "rest/v1/simulator_cases?id=eq.\(id)",
                           admin: true, extraHeaders: ["Prefer": "return=minimal"])
    }

    /// Generate a complete simulator case from a short free-text brief, server-side
    /// (the LLM key never leaves the server; admins only). Returns the case as
    /// pretty-printed JSON, ready to review in the editor and save. The generator
    /// never publishes — `is_published` comes back false.
    func generateSimulatorCase(brief: String, url: String = "", sourceText: String = "",
                               facts: [String: Any] = [:], difficulty: String?) async throws -> String {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        var args: [String: Any] = [:]
        if !brief.isEmpty { args["brief"] = brief }
        if !url.isEmpty { args["url"] = url }
        if !sourceText.isEmpty { args["source_text"] = sourceText }
        if !facts.isEmpty { args["facts"] = facts }
        if let difficulty, !difficulty.isEmpty { args["difficulty"] = difficulty }
        let body = try JSONSerialization.data(withJSONObject: args)
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/simulator-author",
                                           body: body, admin: true)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let caseObj = obj["case"] else {
                throw SBError.badRequest("The server didn't return a case.")
            }
            let pretty = try JSONSerialization.data(withJSONObject: caseObj,
                                                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return String(data: pretty, encoding: .utf8) ?? "{}"
        } catch let SBError.http(_, msg) {
            if let d = msg.data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let e = o["error"] as? String { throw SBError.badRequest(e) }
            throw SBError.badRequest("The case generator had a problem. Please try again.")
        }
    }

    // MARK: - AI credits

    /// Reload the balance from `get_my_credits` (also applies the monthly refill).
    func refreshCredits() async {
        #if DEBUG
        // Screenshot/QA aid: CX_FAKE_CREDITS="free,paid[,trialAllowance]" shows a
        // fake, switched-on Pro (or trial) balance without touching the server.
        if let fake = ProcessInfo.processInfo.environment["CX_FAKE_CREDITS"] {
            let p = fake.split(separator: ",").compactMap { Double($0) }
            let trial = p.count > 2
            let next = trial ? Calendar.current.date(byAdding: .day, value: p[2] >= 100 ? 7 : 3, to: .now)
                : Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: .now))
                    .flatMap { Calendar.current.date(byAdding: .month, value: 1, to: $0) }
            credits = CreditBalance(free: p.first ?? 840, paid: p.count > 1 ? p[1] : 0,
                                    periodEnd: next, isPro: true, enabled: true,
                                    trial: trial, allowance: trial ? p[2] : 1000)
            return
        }
        #endif
        guard isConfigured, isSignedIn else { credits = nil; return }
        let data: Data
        do {
            (data, _) = try await send(method: "POST", path: "rest/v1/rpc/get_my_credits",
                                       body: Data("{}".utf8), player: true)
        } catch {
            Telemetry.nonFatal("credits_load_failed", ["reason": Telemetry.reason(error)])
            return
        }
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Telemetry.nonFatal("credits_load_failed", ["reason": "decode"])
            return
        }
        func num(_ k: String) -> Double { (o[k] as? Double) ?? Double(o[k] as? Int ?? 0) }
        var end: Date?
        if let s = o["free_period_end"] as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            end = f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        credits = CreditBalance(free: num("free"), paid: num("paid"), periodEnd: end,
                                isPro: o["is_pro"] as? Bool ?? false,
                                enabled: o["enabled"] as? Bool ?? false,
                                trial: o["trial"] as? Bool ?? false,
                                allowance: o["allowance"] == nil ? 1000 : num("allowance"))
    }

    /// Apply a new total reported by a metered call, spending free credits first
    /// (mirrors the server), so the tile updates without another round-trip.
    func applyCreditTotal(_ total: Double) {
        guard var c = credits else { Task { await refreshCredits() }; return }
        let spent = max(0, c.total - total)
        let fromFree = min(c.free, spent)
        c.free -= fromFree
        c.paid = max(0, c.paid - (spent - fromFree))
        if total > c.total { c.paid += total - c.total }   // a top-up landed meanwhile
        credits = c
    }

    /// The server said "insufficient_credits": zero the local balance and raise
    /// the flag that presents the top-up sheet.
    func noteInsufficientCredits() {
        if var c = credits { c.free = 0; c.paid = 0; credits = c }
        outOfCredits = true
    }

    /// Whether the player can start something that costs AI credits right now.
    /// Unknown balance (not loaded yet / offline) is allowed — the server gates.
    var hasCredits: Bool {
        guard let c = credits, c.enabled else { return true }   // off → never blocks
        return c.total > 0
    }

    /// Credits needed to START a simulator case: more than this (a case usually
    /// costs more). A case already running is never stopped for credits.
    static let minCreditsToStartCase: Double = 10

    /// Whether the player may start a (paid) simulator case right now.
    /// Unknown balance / credits off → allowed (the server re-checks).
    var canStartSimCase: Bool {
        guard let c = credits, c.enabled else { return true }
        return c.total > Self.minCreditsToStartCase
    }

    /// Credits are confirmed ON. False when switched off OR not loaded yet (then
    /// the app keeps the old weekly simulator limit — the safe default).
    var creditsActive: Bool { credits?.enabled == true }

    private static func isInsufficientCredits(_ code: Int, _ msg: String) -> Bool {
        code == 402 || msg.contains("insufficient_credits")
    }

    // MARK: - AI case tutor (Pro "Ask AI about this case")

    /// One chat turn sent to / from the AI tutor. `role` is "user" or "assistant".
    struct AIMessage: Codable { let role: String; let content: String }
    private struct AIRequest: Encodable {
        let provider: String       // "gemini"
        let caseContext: String
        let messages: [AIMessage]
    }

    /// Ask the case tutor a follow-up question through the `ask-ai` Edge Function
    /// (which holds the provider key server-side). Returns the reply text.
    func askAI(provider: String, caseContext: String, messages: [AIMessage]) async throws -> String {
        guard isConfigured else { throw SBError.notConfigured }
        guard isSignedIn else { throw SBError.notSignedIn }
        let body = try JSONEncoder().encode(AIRequest(provider: provider, caseContext: caseContext, messages: messages))
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/ask-ai", body: body, player: true)
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let reply = obj["reply"] as? String, !reply.isEmpty {
                Task { await refreshCredits() }   // it was charged
                return reply
            }
            throw SBError.http(0, "The AI returned an empty response. Try again.")
        } catch let SBError.http(code, msg) {
            if Self.isInsufficientCredits(code, msg) {
                noteInsufficientCredits()
                throw SBError.http(402, "You're out of Credits. Top up to keep asking Dr. Vix.")
            }
            // The function replies with { "error": "..." } on failure — surface it.
            if let d = msg.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let err = obj["error"] as? String {
                throw SBError.http(0, err)
            }
            throw SBError.http(0, "Couldn't reach the AI tutor. Check your connection and try again.")
        }
    }

    // MARK: - Account deletion (App Store 5.1.1)

    /// Permanently delete the signed-in user's account + data through the
    /// `delete-account` Edge Function, then clear the local session.
    func deleteAccount() async throws {
        guard isConfigured, isSignedIn else { throw SBError.notSignedIn }
        do {
            _ = try await send(method: "POST", path: "functions/v1/delete-account",
                               body: Data("{}".utf8), player: true)
        } catch let SBError.http(_, msg) {
            if let d = msg.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let err = obj["error"] as? String {
                throw SBError.http(0, err)
            }
            throw SBError.http(0, "Couldn't delete your account. Check your connection and try again.")
        }
        signOutPlayer()
    }

    // MARK: - Simulator Cases (Pro-only AI voice-patient module)
    //
    // All ground truth (findings, results, correct diagnosis, scoring) lives on
    // the server and is reached only through these gated RPCs / Edge Functions —
    // the client never holds the answer key. Pro is enforced server-side; a
    // `pro_required` from the RPC surfaces here as `.proRequired`.

    /// POST a security-definer RPC; detect the server-side Pro gate.
    private func simRPC(_ name: String, _ args: [String: Any]) async
        -> (data: Data?, proRequired: Bool, error: String?) {
        let r = await simRPCRaw(name, args)
        return (r.data, r.proRequired, r.error)
    }

    /// One simulator RPC call, with the HTTP status (0 = no response) and body
    /// kept for retry decisions.
    private struct SimRPCResult {
        var data: Data?
        var proRequired = false
        var error: String?
        var status = 0
        var body = ""
        var isNetwork = false
    }

    private func simRPCRaw(_ name: String, _ args: [String: Any]) async -> SimRPCResult {
        var r = SimRPCResult()
        guard isConfigured, isSignedIn else { r.error = "Please sign in to use Simulator Cases."; return r }
        let body = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        do {
            let (data, http) = try await send(method: "POST", path: "rest/v1/rpc/\(name)", body: body, player: true)
            r.data = data; r.status = http.statusCode
        } catch let SBError.http(code, msg) {
            r.status = code; r.body = msg
            if msg.contains("insufficient_credits") {
                noteInsufficientCredits()
                r.error = "insufficient_credits"
            } else if msg.contains("pro_required") || msg.contains("free_case_used") {
                // `free_case_used` = the server-side one-free-case limit (a non-Pro user
                // already completed the free case). Surface it as the Pro gate so the UI
                // shows the paywall, matching the client-side lock.
                r.proRequired = true
            } else if msg.contains("not_your_encounter") || msg.contains("case_not_found") {
                r.error = "This encounter is no longer available."
            } else {
                r.error = "The simulator server had a problem. Please try again."
            }
        } catch SBError.notSignedIn {
            r.error = "Please sign in to use Simulator Cases."
        } catch {
            r.isNetwork = true
            r.error = "Couldn't reach the server. Check your connection."
        }
        return r
    }

    /// Streaming voice turn: POST recorded audio to `simulator-voice` and invoke
    /// `onFrame` for each NDJSON frame (audio / meta / done / error) as it arrives.
    /// Throws on transport failure so the caller can fall back to the batch turn.
    /// Stream a patient voice turn. Supply EITHER recorded `audioBase64` (server does
    /// STT) OR pre-transcribed `text` (client already did streaming STT → skips server
    /// STT, the lowest-latency path).
    ///
    /// `requestId` (contract §2) is reused by the caller for a retry or the batch
    /// fallback of the same question. A non-2xx reply throws `SBError.http(status,
    /// body)` with the server's JSON error body. Timeouts (contract §6): 30 s to
    /// the first byte, then 60 s idle — both surface as `URLError(.timedOut)`.
    func simVoiceStream(encounterId: String, caseId: String, audioBase64: String = "", mime: String = "audio/mp4",
                        text: String? = nil, sttSeconds: Double = 0, requestId: String? = nil,
                        onFrame: @escaping ([String: Any]) -> Void) async throws {
        guard isConfigured, isSignedIn,
              let url = URL(string: "\(SupabaseConfig.url)/functions/v1/simulator-voice") else {
            throw SBError.notConfigured
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = SimTimeouts.voiceIdle
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(userToken ?? SupabaseConfig.anonKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.clientVersion, forHTTPHeaderField: "X-Client-Version")
        var body: [String: Any] = ["encounter_id": encounterId, "case_id": caseId]
        if let requestId { body["request_id"] = requestId }
        if let text, !text.isEmpty {
            body["text"] = text
            // Seconds of mic audio streamed to realtime STT for this turn (metered).
            if sttSeconds > 0 { body["stt_seconds"] = (sttSeconds * 10).rounded() / 10 }
        }
        else { body["audio_base64"] = audioBase64; body["mime"] = mime }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let request = req

        let flags = StreamFlags()
        let work = Task { @MainActor () throws -> Void in
            let (bytes, resp) = try await Self.http.bytes(for: request)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(status) else {
                // Read the (small) JSON error body so the caller can act on it.
                var errBody = Data()
                for try await b in bytes {
                    flags.gotFirstByte = true
                    errBody.append(b)
                    if errBody.count > 64_000 { break }
                }
                let text = String(data: errBody, encoding: .utf8) ?? ""
                if status == 402 || text.contains("insufficient_credits") {
                    self.noteInsufficientCredits()
                    throw SBError.http(402, text.isEmpty ? "insufficient_credits" : text)
                }
                throw SBError.http(status, text.isEmpty ? "voice stream failed" : text)
            }
            var line = Data()
            func emit(_ raw: Data) {
                guard let t = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !t.isEmpty, let d = t.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
                onFrame(obj)
            }
            for try await b in bytes {
                flags.gotFirstByte = true
                if b == 0x0A { emit(line); line.removeAll(keepingCapacity: true) } else { line.append(b) }
            }
            if !line.isEmpty { emit(line) }
        }
        // 30 s to the first byte (the URLRequest's own timeout is the 60 s idle gap).
        let watchdog = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(SimTimeouts.voiceFirstByte * 1_000_000_000))
            if !Task.isCancelled, !flags.gotFirstByte { flags.firstByteTimedOut = true; work.cancel() }
        }
        defer { watchdog.cancel() }
        do {
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch {
            if flags.firstByteTimedOut { throw URLError(.timedOut) }
            throw error
        }
    }

    /// Mutable flags shared by the voice stream and its first-byte watchdog.
    private final class StreamFlags { var gotFirstByte = false; var firstByteTimedOut = false }

    /// POST an Edge Function (JWT-authenticated); returns the decoded JSON object.
    func simFunction(_ name: String, _ args: [String: Any],
                             timeout: TimeInterval = SimTimeouts.turn) async -> (obj: [String: Any]?, error: String?) {
        guard isConfigured, isSignedIn else { return (nil, "Please sign in.") }
        let body = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/\(name)", body: body, player: true,
                                           timeout: timeout)
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any], nil)
        } catch let SBError.http(code, msg) {
            if Self.isInsufficientCredits(code, msg) {
                noteInsufficientCredits()
                return (nil, "insufficient_credits")
            }
            if let d = msg.data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let e = o["error"] as? String { return (nil, e) }
            return (nil, "The simulator server had a problem. Please try again.")
        } catch { return (nil, "Couldn't reach the server. Check your connection.") }
    }

    /// Mint an ElevenLabs Scribe v2 Realtime single-use token for client-side
    /// streaming STT. Returns the token, or (nil, error).
    func simSttToken(caseId: String? = nil) async -> (token: String?, error: String?) {
        let r = await simFunction("elevenlabs-stt-token", caseId.map { ["case_id": $0] } ?? [:])
        return (r.obj?["token"] as? String, r.error)
    }

    /// Published simulator cases (Pro-gated). Returns raw case dicts for the store to map.
    func simulatorCases() async -> (cases: [[String: Any]]?, proRequired: Bool, error: String?) {
        let r = await simRPC("get_simulator_cases", [:])
        if r.proRequired { return (nil, true, nil) }
        if let data = r.data, let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return (arr, false, nil)
        }
        return (nil, false, r.error ?? "Couldn't load simulator cases.")
    }

    /// Start an encounter. Returns the encounter id + safe intro metadata.
    ///
    /// `requestId` (API_CONTRACT.md, final pass): one UUID per Start tap. The
    /// server returns the SAME encounter for the same id, so the automatic
    /// retry of a timed-out / dropped start reuses it. An old server answers
    /// the two-argument call with 404 PGRST202 → called again with only `p_case`
    /// (and then never auto-retried).
    func simStart(caseId: String, requestId: String) async
        -> (encounterId: String?, intro: [String: Any]?, proRequired: Bool, error: String?) {
        var policy = SimStartRetryState()
        var rid: String? = requestId
        while true {
            let r = await simRPCRaw("sim_start_encounter", SimStartRetryState.args(caseId: caseId, requestId: rid))
            if r.proRequired { return (nil, nil, true, nil) }
            if let data = r.data {
                if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let id = o["encounter_id"] as? String {
                    return (id, o["intro"] as? [String: Any], false, nil)
                }
                return (nil, nil, false, "Couldn't start the encounter.")
            }
            if r.error == "insufficient_credits" { return (nil, nil, false, r.error) }
            switch policy.next(status: r.status, body: r.body, isNetwork: r.isNetwork) {
            case .retrySameId(let delay):
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            case .retryWithoutRequestId:
                rid = nil
            case .fail:
                return (nil, nil, false, r.error ?? "Couldn't start the encounter.")
            }
        }
    }

    /// Generate a small, illustrative image for an imaging result (X-ray/CT/etc.).
    /// Returns PNG bytes, or nil if generation isn't available. Cost-controlled +
    /// cached by the caller (generated at most once per result).
    /// `prompt` is the Investigation Result Engine's structured imageGenerationPrompt
    /// when present — used verbatim by the server for an accurate illustration.
    func simInvestigationImage(name: String, result: String, prompt: String? = nil,
                               caseId: String? = nil, encounterId: String? = nil) async -> Data? {
        var body: [String: Any] = ["name": name, "result": result]
        if let prompt, !prompt.isEmpty { body["prompt"] = prompt }
        if let caseId { body["case_id"] = caseId }            // free case → not charged
        if let encounterId { body["encounter_id"] = encounterId }
        // Image generation keeps the previous 60 s (not a simulator turn).
        let (obj, _) = await simFunction("simulator-image", body, timeout: 60)
        if let b64 = obj?["image_base64"] as? String {
            Task { await refreshCredits() }   // it was charged
            return Data(base64Encoded: b64)
        }
        return nil
    }

    /// One turn of the multi-agent Simulation Engine (Orchestrator). `input` is
    /// `["text": "..."]`, `["action": [...]]`, or `["audio_base64":..., "mime":...]`.
    /// Returns the Orchestrator's structured `response` object, or why it failed.
    ///
    /// `requestId` (contract §1): one UUID per user-initiated request, reused on
    /// its retries. `debriefMode: "async"` only with `end` / `complete_debrief`.
    func simTurn(encounterId: String, caseId: String, input: [String: Any],
                 requestId: String? = nil, debriefMode: String? = nil,
                 timeout: TimeInterval = SimTimeouts.turn) async -> SimTurnResult {
        let t0 = Date()
        var r = await simTurnRequest(encounterId: encounterId, caseId: caseId, input: input,
                                     requestId: requestId, debriefMode: debriefMode, timeout: timeout)
        r.latencyMs = Int(Date().timeIntervalSince(t0) * 1000)
        return r
    }

    private func simTurnRequest(encounterId: String, caseId: String, input: [String: Any],
                                requestId: String?, debriefMode: String?,
                                timeout: TimeInterval) async -> SimTurnResult {
        var r = SimTurnResult()
        guard isConfigured, isSignedIn else {
            r.error = "Please sign in to use Simulator Cases."; r.failure = .invalidResponse; return r
        }
        var args: [String: Any] = ["encounter_id": encounterId, "case_id": caseId, "input": input]
        if let requestId { args["request_id"] = requestId }
        if let debriefMode { args["debrief_mode"] = debriefMode }
        let body = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        do {
            let (data, http) = try await send(method: "POST", path: "functions/v1/simulator-turn",
                                              body: body, player: true, timeout: timeout)
            r.status = http.statusCode
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let resp = obj?["response"] as? [String: Any] else {
                let e = obj?["error"] as? String
                if e == "pro_required" { r.proRequired = true; return r }
                r.failure = .invalidResponse
                r.error = e ?? "The simulation hit a problem. Please try again."
                return r
            }
            r.replayed = obj?["replayed"] as? Bool ?? false
            if let total = resp["credits"] as? [String: Any],
               let t = (total["total"] as? Double) ?? (total["total"] as? Int).map(Double.init) {
                applyCreditTotal(t)
            }
            r.response = resp
        } catch SBError.http(let code, let msg) {
            r.status = code
            let se = SimServerError.classify(status: code, body: msg)
            r.serverError = se
            r.failure = SimFailureKind.classify(status: code, body: msg)
            switch se {
            case .insufficientCredits:
                noteInsufficientCredits()
                r.error = "insufficient_credits"
            case .proRequired:
                r.proRequired = true
            default:
                let legacy = (msg.data(using: .utf8)).flatMap {
                    (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["error"] as? String }
                r.error = se.userMessage ?? legacy ?? "The simulator server had a problem. Please try again."
            }
        } catch SBError.notSignedIn {
            r.status = 401; r.failure = .invalidResponse
            r.error = "Please sign in to use Simulator Cases."
        } catch {
            r.status = 0
            r.failure = Telemetry.reason(error) == "timeout" ? .timeout : .network
            r.error = "Couldn't reach the server. Check your connection."
        }
        return r
    }

    // MARK: - HTTP core
    @discardableResult
    func send(method: String, path: String, body: Data? = nil,
                      admin: Bool = false, player: Bool = false,
                      extraHeaders: [String: String] = [:],
                      retrying: Bool = false,
                      timeout: TimeInterval? = nil) async throws -> (Data, HTTPURLResponse) {
        guard isConfigured, let url = URL(string: "\(SupabaseConfig.url)/\(path)") else { throw SBError.notConfigured }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        // Explicit timeouts (contract §6): REST/RPC 20 s; Edge Functions pass
        // their own (simulator-turn 45 s, debrief_status 15 s). Anything else
        // keeps the previous 60 s.
        req.timeoutInterval = timeout ?? Self.defaultTimeout(for: path)
        if path.hasPrefix("functions/v1/") {
            req.setValue(Self.clientVersion, forHTTPHeaderField: "X-Client-Version")
        }
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Bearer: admin token for admin writes, the signed-in player's token when
        // an authenticated action is needed (grading), else the public anon key.
        let bearer = admin  ? (adminToken ?? SupabaseConfig.anonKey)
                   : player ? (userToken ?? SupabaseConfig.anonKey)
                   :          SupabaseConfig.anonKey
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }

        let usedToken = admin ? adminToken : (player ? userToken : nil)
        let (data, resp) = try await Self.http.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw SBError.badJSON }

        // Access token expired? Refresh once (single-flight) and retry. Sign out
        // ONLY when the auth server definitively rejects the refresh token;
        // offline / 5xx / 429 keep the session and fail this call as a
        // recoverable network error.
        if http.statusCode == 401, !retrying, (admin || player) {
            guard usedToken != nil else { throw SBError.notSignedIn }   // nothing to refresh
            let current = admin ? adminToken : userToken
            let outcome: AuthRefreshOutcome
            switch AuthRefreshPolicy.onUnauthorized(usedToken: usedToken, currentToken: current) {
            case .retryWithCurrentToken: outcome = .refreshed           // another call already refreshed
            case .refresh: outcome = admin ? await refreshSession() : await refreshPlayerSession()
            case .sessionChanged: throw SBError.notSignedIn             // belongs to the previous account
            }
            switch outcome {
            case .refreshed:
                return try await send(method: method, path: path, body: body,
                                      admin: admin, player: player, extraHeaders: extraHeaders, retrying: true,
                                      timeout: timeout)
            case .rejected:
                if admin { adminToken = nil; refreshToken = nil } else { userToken = nil }
                throw SBError.notSignedIn
            case .transient:
                throw URLError(.networkConnectionLost)
            }
        }
        guard (200...299).contains(http.statusCode) else {
            throw SBError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return (data, http)
    }

    /// The session every Supabase call uses. Per-request `timeoutInterval`s set
    /// the real limits (see `send`); this only caps them from above, so a
    /// request's own (shorter) timeout always applies.
    static let http: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 150
        c.timeoutIntervalForResource = 600
        return URLSession(configuration: c)
    }()

    /// REST/RPC calls: 20 s (contract §6). Auth, Storage and Edge Functions
    /// without an explicit timeout keep the previous 60 s.
    static func defaultTimeout(for path: String) -> TimeInterval {
        path.hasPrefix("rest/v1/") ? 20 : 60
    }

    /// `X-Client-Version` (contract §5), e.g. "ios/1.2.4(9)".
    static let clientVersion = ClientVersion.header(platform: "ios", info: Bundle.main.infoDictionary)
}

/// Request timeouts for the simulator endpoints (contract §6).
enum SimTimeouts {
    static let turn: TimeInterval = 45
    static let debriefStatus: TimeInterval = 15
    /// `end` / `complete_debrief`: an OLD server (before the async debrief) still
    /// generates the whole report inside this one request, which can run past
    /// 45 s — cutting it off would fail a debrief that's about to arrive.
    static let syncDebrief: TimeInterval = 120
    static let voiceFirstByte: TimeInterval = 30
    static let voiceIdle: TimeInterval = 60
}

/// One simulator-turn call: the response, or why it failed.
struct SimTurnResult {
    var response: [String: Any]?
    var proRequired = false
    /// Legacy / user-facing error text ("insufficient_credits" when out of credits).
    var error: String?
    /// The structured contract error (non-2xx replies only).
    var serverError: SimServerError?
    /// HTTP status (0 = no response at all).
    var status = 0
    /// nil on success.
    var failure: SimFailureKind?
    var latencyMs = 0
    /// The server replayed a stored result for this request_id.
    var replayed = false
}

// MARK: - Broadcasts (Admin ▸ Notifications, and the rate-us banner)
extension SupabaseService {
    struct BroadcastResult: Decodable {
        let sent: Int, failed: Int, removed: Int, targeted: Int, ios: Int, android: Int
        let iosConfigured: Bool, androidConfigured: Bool
    }
    struct BroadcastRow: Decodable, Identifiable {
        let id: String
        let kind: String
        let title: String?
        let body: String?
        let test_only: Bool
        let created_at: String
        let sent: Int
        let failed: Int
    }

    /// Admin only. kind: "custom" | "update" | "rate_us". `test` sends only to
    /// devices signed in to an admin account.
    func sendBroadcast(kind: String, title: String, body: String, test: Bool) async throws -> BroadcastResult {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let payload = try JSONSerialization.data(withJSONObject: [
            "kind": kind, "title": title, "body": body, "test": test,
        ])
        let (data, _) = try await send(method: "POST", path: "functions/v1/send-push", body: payload, admin: true)
        return try JSONDecoder().decode(BroadcastResult.self, from: data)
    }

    /// Admin only: the last 30 broadcasts, newest first.
    func broadcastHistory() async throws -> [BroadcastRow] {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(
            method: "GET",
            path: "rest/v1/broadcasts?select=id,kind,title,body,test_only,created_at,sent,failed&order=created_at.desc&limit=30",
            admin: true)
        return try JSONDecoder().decode([BroadcastRow].self, from: data)
    }

    /// Player app: id of the newest rate-us broadcast (nil if none / offline).
    func latestRateUsId() async -> String? {
        guard isConfigured,
              let (data, _) = try? await send(method: "POST", path: "rest/v1/rpc/latest_rate_us", body: Data("{}".utf8))
        else { return nil }
        return try? JSONDecoder().decode(String?.self, from: data) ?? nil
    }
}
