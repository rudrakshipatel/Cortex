import Foundation

func runCreatorLinkPolicyTests() {
    suite("CreatorLinkPolicy: configuration") {
        check(CreatorLinkPolicy.isConfigured(apiKey: String(repeating: "aB3", count: 13)), "valid key")
        for k in [nil, "", "$(GOMARKETME_API_KEY)", "short"] {
            check(!CreatorLinkPolicy.isConfigured(apiKey: k), "refused: \(k ?? "nil")")
        }
    }
    suite("CreatorLinkPolicy: who is tracked") {
        check(CreatorLinkPolicy.initial(onboarded: true) == .off, "existing player never checked")
        check(CreatorLinkPolicy.initial(onboarded: false) == .pending, "new install is checked")
        check(CreatorLinkPolicy.afterCheck(.pending, answered: true, hasCreator: true) == .referred, "came by link")
        check(CreatorLinkPolicy.afterCheck(.pending, answered: true, hasCreator: false) == .off, "no link")
        check(CreatorLinkPolicy.afterCheck(.pending, answered: false, hasCreator: false) == .pending, "offline: ask again")
        check(CreatorLinkPolicy.afterCheck(.referred, answered: true, hasCreator: false) == .referred, "creator is never lost")
    }
    suite("CreatorLinkPolicy: GoMarketMe's saved answer") {
        let key = "gomarketme.install.abc.def.attribution"
        let blankProfile = Data(#"{"affiliate_campaign_code":"L1","campaign":{"name":"C"},"affiliate":{"country_code":null}}"#.utf8)
        check(CreatorLinkPolicy.savedCreator(in: [key: blankProfile]) == .init(campaign: "C", link: "L1"), "creator with a blank profile")
        check(CreatorLinkPolicy.savedCreator(in: ["gomarketme.install.abc.def.acknowledged": true]) == nil, "no creator")
        check(CreatorLinkPolicy.savedCreator(in: [key: Data(#"{"affiliate_campaign_code":""}"#.utf8)]) == nil, "empty link")
        check(CreatorLinkPolicy.savedCreator(in: [key: Data("x".utf8)]) == nil, "unreadable answer")
    }
}
