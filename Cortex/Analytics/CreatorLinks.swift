import GoMarketMe
import Foundation

/// Creator (affiliate) links, tracked by GoMarketMe (player app only). Players
/// see and type nothing: they tap a creator's link, install, and the first
/// launch asks GoMarketMe which creator sent them.
///
/// Players who came through a link keep GoMarketMe running at every launch, so
/// their purchases are credited. For everyone else it isn't started again after
/// that first check, and players from before this feature are never checked.
/// It only reads purchases: RevenueCat still makes and finishes them.
///
/// Setup: Config/GoMarketMe.xcconfig (blank = off).
@MainActor
enum CreatorLinks {
    private static let stateKey = "creatorLink.state"
    private static let apiKey = Bundle.main.infoDictionary?["GoMarketMeAPIKey"] as? String

    private static var isAvailable: Bool {
        AppEnvironment.current.kind == .production && CreatorLinkPolicy.isConfigured(apiKey: apiKey)
    }

    private static var state: CreatorLinkPolicy.State {
        get {
            let d = UserDefaults.standard
            return d.string(forKey: stateKey).flatMap(CreatorLinkPolicy.State.init)
                ?? CreatorLinkPolicy.initial(onboarded: d.bool(forKey: "onboarded"))
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: stateKey) }
    }

    /// App launch.
    static func start() {
        guard isAvailable, let apiKey else { return }
        let before = state
        state = before   // fixed on the first launch, before onboarding can finish
        guard before != .off else { return }
        Task {
            let data = await GoMarketMe.shared.initialize(apiKey: apiKey)
            let creator = data.map { CreatorLinkPolicy.Creator(campaign: $0.campaign.name, link: $0.affiliateCampaignCode) }
                ?? CreatorLinkPolicy.savedCreator(in: UserDefaults.standard.dictionaryRepresentation())
            state = CreatorLinkPolicy.afterCheck(before, answered: GoMarketMe.shared.isInitialized, hasCreator: creator != nil)
            if before == .pending, let creator {
                Analytics.setOnce("creator_link_install", ["creator_campaign": creator.campaign,
                                                           "creator_link": creator.link])
            }
        }
    }

    /// After a Pro purchase RevenueCat has confirmed. Runs in the background.
    static func purchaseCompleted() {
        guard isAvailable, state == .referred, let apiKey else { return }
        Task {
            if !GoMarketMe.shared.isInitialized { _ = await GoMarketMe.shared.initialize(apiKey: apiKey) }
            _ = await GoMarketMe.shared.syncAllTransactions()
        }
    }
}
