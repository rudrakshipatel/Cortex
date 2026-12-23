import AppsFlyerLib
import AppTrackingTransparency
import RevenueCat
import UIKit

/// AppsFlyer attribution (player app only): which ad, link or account brought
/// each install. RevenueCat sends trials and purchases to AppsFlyer from its
/// server, and AppsFlyer passes them on to Meta, TikTok and Google, so never log
/// purchases here as well.
///
/// Setup: Config/AppsFlyer.xcconfig. Rules for when it may start: AttributionPolicy.
@MainActor
enum Attribution {
    static let appleAppID = "6784620799"
    // OneLinks: curion.onelink.me/u2JA/… (applinks domain in Cortex.entitlements).

    private static var initialized = false
    private static var userID: String?
    private static let firstTouchKey = "attribution.firstTouch"

    private static var devKey: String? { Bundle.main.infoDictionary?["AppsFlyerDevKey"] as? String }

    private static var configured: Bool {
        #if DEBUG
        // Debug builds stay out of the data unless launched with CX_APPSFLYER=1.
        guard ProcessInfo.processInfo.environment["CX_APPSFLYER"] == "1" else { return false }
        #endif
        return AppEnvironment.current.kind == .production && AttributionPolicy.isConfigured(devKey: devKey)
    }

    private static var region: String? { Locale.current.region?.identifier }

    private static var tracking: AttributionPolicy.Tracking {
        switch ATTrackingManager.trackingAuthorizationStatus {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .refused
        }
    }

    private static var mayStart: Bool {
        AttributionPolicy.mayStart(configured: configured, region: region, tracking: tracking,
                                   onboarded: UserDefaults.standard.bool(forKey: "onboarded"))
    }

    /// App launch. Starts measuring each time the app comes to the foreground.
    static func configure() {
        guard configured, !initialized, let devKey else { return }
        initialized = true
        let af = AppsFlyerLib.shared()
        #if DEBUG
        af.isDebug = true
        #endif
        af.initialize(devKey: devKey, appId: appleAppID)
        af.delegate = Listener.shared
        af.deepLinkDelegate = Listener.shared
        af.registerSessionReadyListener { MainActor.assumeIsolated { start() } }
    }

    private static func start() {
        guard initialized, mayStart else { return }
        let af = AppsFlyerLib.shared()
        // Only reached in consent regions once the user has allowed tracking.
        let gdpr = MetaAdsPolicy.needsConsent(region: region)
        af.setConsentData(AppsFlyerConsent(isUserSubjectToGDPR: gdpr as NSNumber,
                                           hasConsentForDataUsage: gdpr ? true : nil,
                                           hasConsentForAdsPersonalization: gdpr ? true : nil,
                                           hasConsentForAdStorage: gdpr ? true : nil))
        if let userID { af.customerUserID = userID }
        af.start()
        linkRevenueCat()
    }

    /// Show Apple's tracking prompt once (onboarding, before the paywall).
    /// No-op when AppsFlyer isn't set up or the user already answered.
    static func requestPermission() async {
        guard configured, ATTrackingManager.trackingAuthorizationStatus == .notDetermined else { return }
        _ = await ATTrackingManager.requestTrackingAuthorization()
        start()
    }

    /// The signed-in Supabase user (nil after sign-out). Call after RevenueCat's
    /// logIn, so the ids land on the signed-in customer.
    static func setUser(_ id: String?) {
        userID = (id?.isEmpty ?? true) ? nil : id
        guard initialized else { return }
        AppsFlyerLib.shared().customerUserID = userID
        linkRevenueCat()
    }

    /// Give RevenueCat the AppsFlyer id (so trials and purchases match the install)
    /// and the install's source (so RevenueCat charts can split by it).
    private static func linkRevenueCat() {
        guard initialized, mayStart, Purchases.isConfigured else { return }
        let attribution = Purchases.shared.attribution
        attribution.collectDeviceIdentifiers()
        attribution.setAppsflyerID(AppsFlyerLib.shared().getAppsFlyerUID())
        if let source = storedSource {
            attribution.setMediaSource(source.mediaSource)
            attribution.setCampaign(source.campaign)
        }
    }

    /// OneLinks that open the app (Universal Links and curion:// links).
    static func handle(_ url: URL) {
        guard initialized else { return }
        AppsFlyerLib.shared().handleUniversalLink(url)
    }

    static func handle(_ activity: NSUserActivity) {
        guard initialized else { return }
        AppsFlyerLib.shared().continue(activity, restorationHandler: nil)
    }

    // MARK: First touch

    private static var storedSource: AttributionPolicy.Source? {
        guard let d = UserDefaults.standard.dictionary(forKey: firstTouchKey),
              let media = d["mediaSource"] as? String else { return nil }
        return .init(mediaSource: media, campaign: d["campaign"] as? String)
    }

    fileprivate static func record(conversion data: [AnyHashable: Any]) {
        guard storedSource == nil, let source = AttributionPolicy.source(fromConversion: data) else { return }
        var d: [String: String] = ["mediaSource": source.mediaSource]
        if let c = source.campaign { d["campaign"] = c }
        UserDefaults.standard.set(d, forKey: firstTouchKey)
        // PostHog person properties, set once so a later source never overwrites the first.
        var props: [String: Any] = ["acquisition_source": source.mediaSource]
        if let c = source.campaign { props["acquisition_campaign"] = c }
        Analytics.setOnce("attribution_received", props)
        linkRevenueCat()
    }

    /// SDK callbacks arrive on the main queue.
    private final class Listener: NSObject, AppsFlyerLibDelegate, AppsFlyerDeepLinkDelegate {
        static let shared = Listener()

        func onConversionDataSuccess(_ conversionInfo: [AnyHashable: Any]) {
            MainActor.assumeIsolated { Attribution.record(conversion: conversionInfo) }
        }

        func onConversionDataFail(_ error: Error) {}

        func didResolveDeepLink(_ result: DeepLinkResult) {
            // Invite links (referrals) will be read here once referrals are built.
        }
    }
}
