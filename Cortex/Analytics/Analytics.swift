import Foundation
import PostHog

// =============================================================================
// PostHog analytics — Cortex player app only (NOT CortexAdmin).
//
// The Project API key (phc_…) is a PUBLIC, client-side key — safe to ship,
// exactly like the Supabase anon key. It is NOT a secret and does not grant any
// write/admin access to your PostHog project. Paste it below from
//   PostHog → Settings → Project → Project API Key.
// Until a real `phc_…` key is set, analytics is a silent no-op and the app runs
// exactly as before.
// =============================================================================

enum AnalyticsConfig {
    /// Public project key (phc_…). Paste yours here.
    static let apiKey = "phc_BfMMKu9iTBcBuSy5dUjyL7ARgjdL2tpttjtgjyB3EfBq"
    /// US Cloud. (EU Cloud would be "https://eu.i.posthog.com".)
    static let host = "https://us.i.posthog.com"

    static var isConfigured: Bool { apiKey.hasPrefix("phc_") && apiKey.count > 12 }
}

/// Thin wrapper over the PostHog SDK so the rest of the app never imports PostHog
/// directly and every call is a no-op until a real key is configured.
@MainActor
enum Analytics {
    private(set) static var started = false

    /// Boot the SDK once, at app launch. Safe to call more than once.
    static func start() {
        guard !started, AnalyticsConfig.isConfigured else { return }
        let config = PostHogConfig(apiKey: AnalyticsConfig.apiKey, host: AnalyticsConfig.host)
        // SwiftUI has no UIViewController screens for PostHog to autocapture, so we
        // send `$screen` events ourselves via `.trackScreen(_:)`. Everything else
        // (taps, lifecycle) is captured automatically.
        config.captureScreenViews = false
        config.captureApplicationLifecycleEvents = true
        // Crash reporting: fatal crashes are saved and sent as `$exception`
        // (level "fatal") on the next launch. (Off while Xcode's debugger is attached.)
        config.errorTrackingConfig.autoCapture = true
        // Session replay OFF on iPhone (user decision 2026-12-15). In posthog-ios
        // 3.x, SwiftUI replay needs screenshot mode, which renders the whole
        // window on the MAIN thread about once a second. That froze the app
        // mid-animation when switching tabs quickly (seconds-long stalls on an
        // iPhone 14 Plus). Revisit only with an SDK that captures off-main (4.x).
        // Crash reports and events are unaffected. Android replay stays on.
        config.sessionReplay = false
        PostHogSDK.shared.setup(config)
        // Super-property on every event: production / staging / unconfigured,
        // so Debug-build traffic can be filtered out of production dashboards.
        registerEnvironment()
        started = true
    }

    /// Record a screen view (`$screen`). Used by the `.trackScreen` modifier.
    static func screen(_ name: String, _ props: [String: Any] = [:]) {
        guard started else { return }
        PostHogSDK.shared.screen(name, properties: props.isEmpty ? nil : props)
    }

    /// Record a custom event.
    static func capture(_ event: String, _ props: [String: Any] = [:]) {
        guard started else { return }
        PostHogSDK.shared.capture(event, properties: props.isEmpty ? nil : props)
    }

    /// Record an event and set person properties that are never overwritten later
    /// (e.g. where the user first came from).
    static func setOnce(_ event: String, _ props: [String: Any]) {
        guard started else { return }
        PostHogSDK.shared.capture(event, properties: props, userPropertiesSetOnce: props)
    }

    /// Tie subsequent events to a stable user id (the Supabase user id). Call on
    /// sign-in / cold launch with a restored session.
    static func identify(_ id: String?, _ props: [String: Any] = [:]) {
        guard started, let id, !id.isEmpty else { return }
        // Drop empty values so a missing email never blanks a stored one.
        let props = props.filter { !(($0.value as? String)?.isEmpty ?? false) }
        PostHogSDK.shared.identify(id, userProperties: props.isEmpty ? nil : props)
    }

    /// Drop the current identity (call on sign-out) so the next user is distinct.
    static func reset() {
        guard started else { return }
        PostHogSDK.shared.reset()
        registerEnvironment()   // reset() clears super-properties
    }

    private static func registerEnvironment() {
        PostHogSDK.shared.register(["environment": AppEnvironment.current.kind.rawValue])
    }
}

