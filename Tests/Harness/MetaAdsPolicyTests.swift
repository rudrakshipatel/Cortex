import Foundation

func runMetaAdsPolicyTests() {
    let token = "0123456789abcdef0123456789abcdef"
    suite("MetaAdsPolicy: configuration") {
        check(MetaAdsPolicy.isConfigured(appID: "1234567890", clientToken: token), "valid")
        check(!MetaAdsPolicy.isConfigured(appID: "", clientToken: token), "blank id")
        check(!MetaAdsPolicy.isConfigured(appID: "1234567890", clientToken: ""), "blank token")
        check(!MetaAdsPolicy.isConfigured(appID: nil, clientToken: nil), "missing")
        check(!MetaAdsPolicy.isConfigured(appID: "$(META_APP_ID)", clientToken: token), "unexpanded id")
        check(!MetaAdsPolicy.isConfigured(appID: "1234567890", clientToken: "$(META_CLIENT_TOKEN)"), "unexpanded token")
    }
    suite("MetaAdsPolicy: consent") {
        for r in ["DE", "fr", "GB", "CH", "NO", "", nil] as [String?] {
            check(!MetaAdsPolicy.mayRun(configured: true, region: r, trackingAllowed: false), "\(r ?? "nil") waits for consent")
            check(MetaAdsPolicy.mayRun(configured: true, region: r, trackingAllowed: true), "\(r ?? "nil") runs once allowed")
        }
        for r in ["US", "CA", "AE", "SA", "AU", "NZ"] {
            check(MetaAdsPolicy.mayRun(configured: true, region: r, trackingAllowed: false), "\(r) runs from launch")
        }
        check(!MetaAdsPolicy.mayRun(configured: false, region: "US", trackingAllowed: true), "never runs unconfigured")
    }
}
