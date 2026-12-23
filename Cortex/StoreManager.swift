import Foundation
import RevenueCat

/// A simplified, view-friendly subscription plan derived from a RevenueCat package.
struct ProPlan: Identifiable {
    let id: String            // RevenueCat package identifier
    let title: String
    let priceString: String   // e.g. "$4.99"
    let periodLabel: String   // e.g. "$4.99 / month"
    let isAnnual: Bool
    /// For an annual plan, the per-month equivalent of the yearly price (e.g.
    /// "$20.00"), localized in the product's currency. nil for non-annual plans.
    let monthlyEquivalentString: String?
    // e.g. "7-day free trial" if this plan advertises an intro offer AND this
    // user is still eligible for it. Cleared once eligibility is checked and the
    // user has already used their trial (see StoreManager.applyTrialEligibility).
    var trialLabel: String?
    let package: Package      // underlying RevenueCat package for purchase
}

/// An AI-credit top-up pack (consumable in-app purchase).
struct CreditPack: Identifiable {
    let id: String            // App Store product id
    let credits: Int
    let fallbackPrice: String // shown until the store price loads
    var priceString: String?  // localized store price, once loaded
    var product: StoreProduct?

    static let all: [CreditPack] = [
        CreditPack(id: "com.docriddles.cortex.credits500",  credits: 500,  fallbackPrice: "$9.99"),
        CreditPack(id: "com.docriddles.cortex.credits1000", credits: 1000, fallbackPrice: "$19.99"),
        CreditPack(id: "com.docriddles.cortex.credits2000", credits: 2000, fallbackPrice: "$34.99"),
    ]
}

/// Subscription manager backed by **RevenueCat**. Loads the current offering's
/// packages, runs purchases/restores through RevenueCat, and exposes the live
/// "pro" entitlement as `isPro`.
///
/// Requires `RevenueCatConfig.apiKey` set, products in App Store Connect, and a
/// RevenueCat dashboard configured with an offering + the `pro` entitlement.
@MainActor
final class StoreManager: ObservableObject {
    @Published private(set) var plans: [ProPlan] = []
    @Published private(set) var isPro = false
    /// Whether the active subscription will auto-renew. False once the user has
    /// cancelled (they keep Pro until `proExpiration`).
    @Published private(set) var proWillRenew = false
    /// When the current Pro period ends.
    @Published private(set) var proExpiration: Date?
    /// When this subscriber first got Pro ("Member since …").
    @Published private(set) var proSince: Date?
    /// App Store product behind the active Pro entitlement (yearly vs monthly).
    @Published private(set) var proProductID: String?
    @Published private(set) var purchasingID: String?
    @Published private(set) var loadFailed = false
    /// AI credit top-up packs; `product` is nil until loaded from the store.
    @Published private(set) var creditPacks: [CreditPack] = CreditPack.all

    private static var didConfigure = false

    init() {
        configureIfNeeded()
        listenForCustomerInfo()
        Task {
            await refreshEntitlement()
            await loadOfferings()
            await loadCreditPacks()
        }
    }

    /// Configure the RevenueCat SDK once, before any other Purchases call.
    private func configureIfNeeded() {
        guard !Self.didConfigure, RevenueCatConfig.isConfigured else { return }
        Purchases.logLevel = .warn
        Purchases.configure(withAPIKey: RevenueCatConfig.apiKey)
        Self.didConfigure = true
    }

    // MARK: Loading

    func loadOfferings() async {
        guard RevenueCatConfig.isConfigured else {
            loadFailed = true
            Analytics.capture("plans_load_failed", ["reason": "not_configured"])
            return
        }
        do {
            let offerings = try await Purchases.shared.offerings()
            // Subscriptions only — the one-time Lifetime plan is hidden (matches Android).
            let packages = (offerings.current?.availablePackages ?? [])
                .filter { $0.packageType != .lifetime }
            plans = packages
                .map { ProPlan(package: $0) }
                .sorted { $0.package.storeProduct.price < $1.package.storeProduct.price }
            loadFailed = plans.isEmpty
            // Same event as Android: the store returned no plans at all.
            if loadFailed { Analytics.capture("plans_load_failed", ["reason": "not_offered"]) }
            await applyTrialEligibility()
        } catch {
            plans = []
            loadFailed = true
            let code = (error as NSError).code
            Analytics.capture("plans_load_failed", [
                "reason": code == ErrorCode.networkError.rawValue ? "network" : "store_error", "code": code])
        }
    }

    /// A "free trial" line must only show to users who can actually get it —
    /// intro offers are once per subscription group, so someone who already used
    /// a trial is charged immediately. RevenueCat resolves real eligibility with
    /// the store; we hide the label wherever the user is ineligible. (`.unknown`,
    /// e.g. in some sandbox states, is left visible rather than wrongly hidden.)
    private func applyTrialEligibility() async {
        let ids = plans.filter { $0.trialLabel != nil }
            .map { $0.package.storeProduct.productIdentifier }
        guard !ids.isEmpty else { return }
        let eligibility = await Purchases.shared.checkTrialOrIntroDiscountEligibility(productIdentifiers: ids)
        plans = plans.map { plan in
            var p = plan
            if eligibility[plan.package.storeProduct.productIdentifier]?.status == .ineligible {
                p.trialLabel = nil
            }
            return p
        }
    }

    /// Load the consumable top-up products by id (they live outside the Pro offering).
    func loadCreditPacks() async {
        guard RevenueCatConfig.isConfigured else { return }
        let products = await Purchases.shared.products(CreditPack.all.map(\.id))
        let byId = Dictionary(products.map { ($0.productIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        creditPacks = CreditPack.all.map { pack in
            var p = pack
            p.product = byId[pack.id]
            p.priceString = byId[pack.id]?.localizedPriceString
            return p
        }
    }

    /// Buy a top-up pack. The RevenueCat webhook adds the credits server-side;
    /// this then polls the balance until they land (a few seconds at most).
    @discardableResult
    func purchase(_ pack: CreditPack) async throws -> PurchaseOutcome {
        guard RevenueCatConfig.isConfigured, let product = pack.product else { return .cancelled }
        purchasingID = pack.id
        defer { purchasingID = nil }
        let before = SupabaseService.shared.credits?.total ?? 0
        let result = try await Purchases.shared.purchase(product: product)
        if result.userCancelled { return .cancelled }
        apply(result.customerInfo)
        var landed = false
        for delay in [1.0, 2.0, 3.0, 5.0, 8.0] {
            try? await Task.sleep(for: .seconds(delay))
            await SupabaseService.shared.refreshCredits()
            if (SupabaseService.shared.credits?.total ?? 0) > before { landed = true; break }
        }
        // Feedback only once the credits are actually on the account.
        if landed { Feedback.play(.creditsPurchased) }
        return .success
    }

    // MARK: Purchase / restore

    enum PurchaseOutcome { case success, cancelled, pending }

    @discardableResult
    func purchase(_ plan: ProPlan) async throws -> PurchaseOutcome {
        guard RevenueCatConfig.isConfigured else { return .cancelled }
        purchasingID = plan.id
        defer { purchasingID = nil }
        let result = try await Purchases.shared.purchase(package: plan.package)
        if result.userCancelled { return .cancelled }
        apply(result.customerInfo)
        // Feedback only once RevenueCat has verified the Pro entitlement.
        if isPro { Feedback.play(.subscriptionPurchased) }
        return .success
    }

    func restore() async {
        guard RevenueCatConfig.isConfigured else { return }
        if let info = try? await Purchases.shared.restorePurchases() {
            apply(info)
        }
    }

    func refreshEntitlement() async {
        guard RevenueCatConfig.isConfigured else { return }
        if let info = try? await Purchases.shared.customerInfo() {
            apply(info)
        }
    }

    /// Tie the RevenueCat identity to the signed-in Supabase user, so purchases
    /// carry the Supabase uid as their App User ID. The RevenueCat webhook only
    /// writes server-side Pro state for events whose `app_user_id` is a Supabase
    /// uuid, so without this iOS purchases stay anonymous and never reach the
    /// `subscribers` table. Pass the uid on sign-in, or nil on sign-out.
    func identify(_ appUserID: String?) async {
        guard RevenueCatConfig.isConfigured, Self.didConfigure else { return }
        do {
            if let id = appUserID, !id.isEmpty {
                let (info, _) = try await Purchases.shared.logIn(id)
                apply(info)
            } else if !Purchases.shared.isAnonymous {
                apply(try await Purchases.shared.logOut())
            }
        } catch {
            // Non-fatal: the entitlement still refreshes via customerInfoStream.
        }
    }

    /// Attach the signed-in account's email + name to the RevenueCat customer
    /// (the `$email` / `$displayName` attributes), so subscribers can be looked
    /// up and contacted from the RevenueCat dashboard. Call after `identify`, so
    /// the attributes land on the Supabase-uid customer, not an anonymous one.
    func setContact(email: String?, name: String?) async {
        guard RevenueCatConfig.isConfigured, Self.didConfigure, !Purchases.shared.isAnonymous else { return }
        let email = email?.trimmingCharacters(in: .whitespaces)
        let name = name?.trimmingCharacters(in: .whitespaces)
        if let email, !email.isEmpty { Purchases.shared.attribution.setEmail(email) }
        if let name, !name.isEmpty { Purchases.shared.attribution.setDisplayName(name) }
        // Push now rather than waiting for the next background/foreground.
        _ = try? await Purchases.shared.syncAttributesAndOfferingsIfNeeded()
    }

    /// Present Apple's offer-code redemption sheet (for the codes you generate in
    /// App Store Connect, e.g. a code that grants the free trial). After the user
    /// redeems, the entitlement updates automatically via `customerInfoStream`.
    func redeemCode() {
        guard RevenueCatConfig.isConfigured else { return }
        Purchases.shared.presentCodeRedemptionSheet()
    }

    // MARK: Helpers

    private func apply(_ info: CustomerInfo) {
        let ent = info.entitlements[RevenueCatConfig.entitlementID]
        isPro = ent?.isActive == true
        #if DEBUG
        if ProcessInfo.processInfo.environment["CX_FORCE_FREE"] != nil { isPro = false }   // verify free-user screens
        #endif
        proWillRenew = ent?.willRenew ?? false
        proExpiration = ent?.expirationDate
        proSince = ent?.originalPurchaseDate
        proProductID = ent?.productIdentifier
    }

    /// "Yearly" / "Monthly" for the active subscription, nil if unknown.
    var proPlanName: String? {
        guard let id = proProductID else { return nil }
        if let plan = plans.first(where: { $0.package.storeProduct.productIdentifier == id }) {
            return plan.isAnnual ? "Yearly" : "Monthly"
        }
        let l = id.lowercased()
        if l.contains("year") || l.contains("annual") { return "Yearly" }
        if l.contains("month") { return "Monthly" }
        return nil
    }

    /// React to entitlement changes (renewals, expirations, cross-device restores).
    private func listenForCustomerInfo() {
        guard RevenueCatConfig.isConfigured else { return }
        Task {
            for await info in Purchases.shared.customerInfoStream {
                apply(info)
            }
        }
    }
}

private extension ProPlan {
    init(package: Package) {
        let product = package.storeProduct
        self.id = package.identifier
        self.title = product.localizedTitle.isEmpty ? package.identifier.capitalized : product.localizedTitle
        self.priceString = product.localizedPriceString
        self.isAnnual = package.packageType == .annual
        // Per-month equivalent of the annual price (for "$20/mo, billed yearly").
        if self.isAnnual {
            // Round to the cent (StoreKit's pricePerMonth truncates: $239.99 → $19.99,
            // which understates the real $19.999… — show $20.00).
            let perMonth = NSDecimalNumber(decimal: product.price / 12).rounding(
                accordingToBehavior: NSDecimalNumberHandler(roundingMode: .plain, scale: 2,
                    raiseOnExactness: false, raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false))
            self.monthlyEquivalentString = product.priceFormatter?.string(from: perMonth)
        } else {
            self.monthlyEquivalentString = nil
        }
        if let period = product.subscriptionPeriod {
            let unit: String
            switch period.unit {
            case .day:   unit = period.value == 1 ? "day" : "\(period.value) days"
            case .week:  unit = period.value == 1 ? "week" : "\(period.value) weeks"
            case .month: unit = period.value == 1 ? "month" : "\(period.value) months"
            case .year:  unit = period.value == 1 ? "year" : "\(period.value) years"
            @unknown default: unit = "period"
            }
            self.periodLabel = "\(product.localizedPriceString) / \(unit)"
        } else {
            self.periodLabel = product.localizedPriceString
        }
        // Free-trial intro offer, if eligible. Weeks are rendered as days so a
        // 1-week trial reads "7-day free trial" and pairs cleanly with "3-day".
        if let intro = product.introductoryDiscount, intro.paymentMode == .freeTrial {
            let p = intro.subscriptionPeriod
            let count: Int
            let unit: String
            switch p.unit {
            case .day:   count = p.value;     unit = "day"
            case .week:  count = p.value * 7; unit = "day"
            case .month: count = p.value;     unit = "month"
            case .year:  count = p.value;     unit = "year"
            @unknown default: count = p.value; unit = "day"
            }
            // e.g. "3-day free trial" / "7-day free trial" / "1-month free trial"
            self.trialLabel = "\(count)-\(unit) free trial"
        } else {
            self.trialLabel = nil
        }
        self.package = package
    }
}
