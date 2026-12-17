import Foundation

/// RevenueCat configuration. The **public** App Store SDK key (starts with
/// `appl_`) comes from `AppEnvironment`: production in Release builds, the
/// staging key (Config/Staging.local.xcconfig) or nothing in Debug builds — so a
/// Debug build never sends sandbox purchases to the production webhook.
enum RevenueCatConfig {
    /// Public App Store API key (starts with `appl_`), or "" when purchases are disabled.
    static var apiKey: String { AppEnvironment.current.revenueCatKey ?? "" }

    /// The entitlement identifier you create in RevenueCat (Entitlements tab)
    /// and attach to the Curion Pro subscriptions. The user is "Pro" while this
    /// entitlement is active.
    static let entitlementID = "pro"

    static var isConfigured: Bool { apiKey.hasPrefix("appl_") }
}
