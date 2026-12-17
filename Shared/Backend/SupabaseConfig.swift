import Foundation

/// Supabase connection for this build, chosen by `AppEnvironment` (Shared/Logic):
/// Release → production; Debug → staging from Config/Staging.local.xcconfig, or
/// nothing at all. When not configured, all networking is skipped and the app
/// runs fully offline/local. Debug builds never talk to production.
enum SupabaseConfig {
    static var environment: BackendEnvironment { AppEnvironment.current }
    static var url: String { environment.supabaseURL }
    /// The public "anon" key (safe to ship).
    static var anonKey: String { environment.anonKey }

    static var isConfigured: Bool { !url.isEmpty && !anonKey.isEmpty }
}
