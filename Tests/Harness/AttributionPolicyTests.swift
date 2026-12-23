import Foundation

func runAttributionPolicyTests() {
    suite("AttributionPolicy: configuration") {
        check(AttributionPolicy.isConfigured(devKey: "AbCdEf0123456789XyZ"), "valid key")
        check(!AttributionPolicy.isConfigured(devKey: ""), "blank")
        check(!AttributionPolicy.isConfigured(devKey: nil), "missing")
        check(!AttributionPolicy.isConfigured(devKey: "$(APPSFLYER_DEV_KEY)"), "unexpanded")
        check(!AttributionPolicy.isConfigured(devKey: "short"), "too short")
        check(!AttributionPolicy.isConfigured(devKey: "has space in it 12345"), "spaces")
    }
    suite("AttributionPolicy: when it starts") {
        for r in ["DE", "GB", "CH", "", nil] as [String?] {
            check(!AttributionPolicy.mayStart(configured: true, region: r, tracking: .notAsked, onboarded: true), "\(r ?? "nil") waits for consent")
            check(!AttributionPolicy.mayStart(configured: true, region: r, tracking: .refused, onboarded: true), "\(r ?? "nil") refused stays off")
            check(AttributionPolicy.mayStart(configured: true, region: r, tracking: .allowed, onboarded: false), "\(r ?? "nil") runs once allowed")
        }
        for r in ["US", "IN", "AU", "AE"] {
            check(!AttributionPolicy.mayStart(configured: true, region: r, tracking: .notAsked, onboarded: false), "\(r) waits for the question in onboarding")
            check(AttributionPolicy.mayStart(configured: true, region: r, tracking: .refused, onboarded: false), "\(r) runs after a refusal")
            check(AttributionPolicy.mayStart(configured: true, region: r, tracking: .notAsked, onboarded: true), "\(r) existing user runs without a prompt")
        }
        check(!AttributionPolicy.mayStart(configured: false, region: "US", tracking: .allowed, onboarded: true), "never runs unconfigured")
    }
    suite("AttributionPolicy: install source") {
        let paid: [AnyHashable: Any] = ["is_first_launch": true, "af_status": "Non-organic",
                                        "media_source": "Facebook Ads", "campaign": "Launch"]
        check(AttributionPolicy.source(fromConversion: paid) == .init(mediaSource: "Facebook Ads", campaign: "Launch"), "paid")
        let link: [AnyHashable: Any] = ["is_first_launch": "true", "af_status": "Non-organic",
                                        "media_source": "instagram", "campaign": "null"]
        check(AttributionPolicy.source(fromConversion: link) == .init(mediaSource: "instagram", campaign: nil), "owned link, null campaign")
        check(AttributionPolicy.source(fromConversion: ["is_first_launch": true, "af_status": "Organic"])
              == .init(mediaSource: "organic", campaign: nil), "organic")
        check(AttributionPolicy.source(fromConversion: ["is_first_launch": false, "af_status": "Organic"]) == nil, "not first launch")
        check(AttributionPolicy.source(fromConversion: ["is_first_launch": true]) == nil, "no status")
        check(AttributionPolicy.source(fromConversion: ["is_first_launch": true, "af_status": "Non-organic"])
              == .init(mediaSource: "non_organic", campaign: nil), "restricted network")
    }
}
