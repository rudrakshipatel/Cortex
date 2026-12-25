import Foundation

/// Creator (affiliate) links: who GoMarketMe runs for. Pure, so
/// Tests/run_harness.sh can test it.
enum CreatorLinkPolicy {
    enum State: String {
        case pending    // new install, not checked yet
        case referred   // came through a creator's link
        case off        // everyone else
    }

    static func isConfigured(apiKey: String?) -> Bool {
        guard let apiKey else { return false }
        return (20...128).contains(apiKey.utf8.count) && apiKey.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
        }
    }

    /// First launch with this feature. Someone already using Curion wasn't
    /// brought by a creator, so they are never checked.
    static func initial(onboarded: Bool) -> State { onboarded ? .off : .pending }

    /// After asking GoMarketMe. No answer (offline) = ask again next launch.
    static func afterCheck(_ state: State, answered: Bool, hasCreator: Bool) -> State {
        guard state == .pending, answered else { return state }
        return hasCreator ? .referred : .off
    }

    struct Creator: Equatable {
        let campaign: String
        let link: String
    }

    /// The creator in the answer GoMarketMe saved on this device. Its iOS kit
    /// (6.0.2) returns nothing for a creator who left their country or a social
    /// account blank, though the install is credited, so read the answer itself.
    static func savedCreator(in defaults: [String: Any]) -> Creator? {
        for (key, value) in defaults where key.hasPrefix("gomarketme.install.") && key.hasSuffix(".attribution") {
            guard let data = value as? Data,
                  let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let link = answer["affiliate_campaign_code"] as? String, !link.isEmpty else { continue }
            return Creator(campaign: (answer["campaign"] as? [String: Any])?["name"] as? String ?? "", link: link)
        }
        return nil
    }
}
