import Foundation

/// When the Facebook SDK may run. Pure, so Tests/run_harness.sh can test it.
///
///  • Off until a real App ID + Client Token are set in Config/Meta.xcconfig.
///  • EEA, UK, Switzerland (or unknown region): only after the user allows tracking.
///  • Elsewhere: runs from launch. Until the user allows tracking, iOS gives it no IDFA.
enum MetaAdsPolicy {
    static let consentRegions: Set<String> = [
        "AT", "BE", "BG", "HR", "CY", "CZ", "DK", "EE", "FI", "FR", "DE", "GR", "HU", "IE",
        "IT", "LV", "LT", "LU", "MT", "NL", "PL", "PT", "RO", "SK", "SI", "ES", "SE",
        "IS", "LI", "NO", "GB", "CH",
    ]

    static func isConfigured(appID: String?, clientToken: String?) -> Bool {
        guard let appID, let clientToken else { return false }
        return appID.utf8.count >= 5 && appID.utf8.allSatisfy { (0x30...0x39).contains($0) }
            && clientToken.utf8.count >= 16
            && clientToken.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0 | 0x20) }
    }

    static func needsConsent(region: String?) -> Bool {
        guard let region, !region.isEmpty else { return true }
        return consentRegions.contains(region.uppercased())
    }

    static func mayRun(configured: Bool, region: String?, trackingAllowed: Bool) -> Bool {
        configured && (trackingAllowed || !needsConsent(region: region))
    }
}
