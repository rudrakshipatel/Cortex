import Foundation

/// When AppsFlyer may start, and how its install data is read. Pure, so
/// Tests/run_harness.sh can test it.
///
///  • Off until a real Dev Key is set in Config/AppsFlyer.xcconfig.
///  • EEA, UK, Switzerland (or unknown region): only after the user allows tracking.
///  • Elsewhere: once the tracking question has been answered, or for people who
///    finished onboarding before it existed (they are never asked mid-app).
enum AttributionPolicy {
    enum Tracking: Equatable { case notAsked, allowed, refused }

    static func isConfigured(devKey: String?) -> Bool {
        guard let devKey else { return false }
        return (10...64).contains(devKey.utf8.count)
            && devKey.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }
    }

    static func mayStart(configured: Bool, region: String?, tracking: Tracking, onboarded: Bool) -> Bool {
        guard configured else { return false }
        if MetaAdsPolicy.needsConsent(region: region) { return tracking == .allowed }
        return tracking != .notAsked || onboarded
    }

    /// Where a new install came from.
    struct Source: Equatable {
        let mediaSource: String
        let campaign: String?
    }

    /// Reads AppsFlyer's install ("conversion") data. Only the first launch counts:
    /// later launches repeat the same data and must not overwrite it.
    static func source(fromConversion data: [AnyHashable: Any]) -> Source? {
        guard flag(data["is_first_launch"]) else { return nil }
        let status = text(data["af_status"])?.lowercased()
        if status == "organic" { return Source(mediaSource: "organic", campaign: nil) }
        guard status == "non-organic" else { return nil }
        return Source(mediaSource: text(data["media_source"]) ?? "non_organic",
                      campaign: text(data["campaign"]))
    }

    private static func flag(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let s = v as? String { return s.lowercased() == "true" }
        return false
    }

    private static func text(_ v: Any?) -> String? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty, s.lowercased() != "null" else { return nil }
        return s
    }
}
