import SwiftUI

/// The Curion Pro paywall (Pokito-style). One screen used everywhere a free
/// player meets Pro: the PRO button / any locked feature (via `GoProSheet`),
/// the onboarding step right after sign-in, and the first-case paywall.
///
/// Layout: Dr. Vix + "curion Pro" header · a chip and headline personalised
/// from the onboarding goal / exam · a scrolling Free-vs-Pro table that fades
/// under the plans · Yearly and Monthly plans (billed amount largest; per-month note secondary) · trial CTA.
struct CurionPaywall: View {
    /// Close (X) tapped, or nothing to buy.
    var onClose: () -> Void
    /// Purchase or restore succeeded. Defaults to `onClose`.
    var onPurchased: (() -> Void)? = nil

    @EnvironmentObject var store: StoreManager
    @EnvironmentObject var app: AppState
    @Environment(\.openURL) private var openURL
    @State private var selectedID: String?
    @State private var working = false
    @State private var message: String?

    var body: some View {
        AppBackground {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 20).padding(.top, 14)
                pitchBlock
                    .padding(.horizontal, 20).padding(.top, 14)
                featureList
                    .padding(.top, 16)
                bottom
            }
        }
        .onAppear { selectedID = selectedID ?? defaultPlanID }
        .onChange(of: store.plans.count) { _, _ in selectedID = selectedID ?? defaultPlanID }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            PaywallVixFace(size: 48)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                OnbWordmark(size: 26)
                Text("Pro").font(CX.serif(26, .semibold)).foregroundStyle(CX.ink)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Curion Pro")
            Spacer(minLength: 8)
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CX.ink)
                    .frame(width: 36, height: 36)
                    .overlay(Circle().stroke(CX.ink, lineWidth: 1.6))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Close")
        }
    }

    // MARK: Personalised pitch

    private var pitchBlock: some View {
        let p = PaywallPitch.current(goalTitle: app.trainingGoal)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(CX.tomato).frame(width: 7, height: 7)
                Text(p.chip).font(.system(size: 11.5, weight: .bold)).foregroundStyle(CX.ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(CX.sand, in: Capsule())
            VStack(alignment: .leading, spacing: 0) {
                Text(p.line1)
                    .lineLimit(1).minimumScaleFactor(0.6)
                (Text("having seen it ") + Text("before").italic().foregroundColor(CX.tomato) + Text("."))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .font(CX.serif(28, .semibold))
            .foregroundStyle(CX.ink)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Free vs Pro table

    private var featureList: some View {
        ScrollView(showsIndicators: false) {
            PaywallTable(rows: PaywallFeature.all)
                .padding(.horizontal, 20)
                .padding(.bottom, 44)   // lets the last row scroll clear of the fade
        }
        // Rows fade out as they slide under the plans.
        .mask(
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 64)
            }
        )
    }

    // MARK: Plans + CTA

    private var bottom: some View {
        VStack(spacing: 0) {
            plansRow
            if let message {
                Text(message).font(CX.label(12.5)).foregroundStyle(CX.tomato)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            Button { Task { await subscribe() } } label: {
                HStack(spacing: 8) {
                    if working { ProgressView().tint(CX.onCtaCream) }
                    Text(working ? "Processing…" : ctaTitle)
                }
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(CX.onCtaCream)
                .frame(maxWidth: .infinity).frame(height: 55)
                .background(CX.cta, in: Capsule())
            }
            .buttonStyle(PressStyle())
            .disabled(working || selectedPlan == nil)
            .opacity(selectedPlan == nil ? 0.5 : 1)
            .padding(.top, 10)

            Text(termsLine)
                .font(.system(size: 11)).foregroundStyle(CX.muted)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                .padding(.top, 9)

            HStack(spacing: 20) {
                Button("Restore") { Task { await restore() } }.disabled(working)
                Button("Redeem code") { store.redeemCode() }
                Button("Terms") { openURL(CX.termsURL) }
                Button("Privacy") { openURL(CX.privacyURL) }
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(CX.muted)
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
    }

    @ViewBuilder private var plansRow: some View {
        if let yearly, let monthly {
            HStack(spacing: 12) {
                planCard(yearly, tag: yearlyTag, price: yearly.priceString, period: "/year",
                         line2: "Billed yearly", line3: Text(Self.perMonthNote(yearly)))
                planCard(monthly, tag: monthly.trialLabel.flatMap(PaywallTrial.tag), price: monthly.priceString, period: "/month",
                         line2: "Billed monthly", line3: Text("Cancel anytime"))
            }
        } else if !store.plans.isEmpty {
            // Unusual store setup (one plan only): show what we have.
            HStack(spacing: 12) {
                ForEach(orderedPlans) { p in
                    planCard(p, tag: p.trialLabel.flatMap(PaywallTrial.tag),
                             price: p.priceString, period: p.isAnnual ? "/year" : "/month",
                             line2: p.isAnnual ? "Billed yearly" : "Billed monthly",
                             line3: Text(p.isAnnual ? Self.perMonthNote(p) : "Cancel anytime"))
                }
            }
        } else {
            VStack(spacing: 6) {
                if !RevenueCatConfig.isConfigured {
                    // Debug build without a staging RevenueCat key: purchases are off on purpose.
                    Text("Purchases are unavailable in this build.").font(CX.body(14)).foregroundStyle(CX.ink)
                    Text(SupabaseConfig.environment.displayName).font(CX.label(12)).foregroundStyle(CX.muted)
                } else if store.loadFailed {
                    Text("Plans are unavailable right now.").font(CX.body(14)).foregroundStyle(CX.ink)
                    Text("Check your connection and try again.").font(CX.label(12)).foregroundStyle(CX.muted)
                } else {
                    ProgressView().tint(CX.ink)
                    Text("Loading plans…").font(CX.label(12)).foregroundStyle(CX.muted)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 100)
        }
    }

    /// Small, secondary per-month breakdown for the yearly plan. App Review
    /// (guideline 3.1.2(c)): the BILLED amount must be the most prominent price,
    /// so this sits below it in small muted type.
    private static func perMonthNote(_ p: ProPlan) -> String {
        guard let m = p.monthlyEquivalentString else { return "Cancel anytime" }
        return "Works out to \(m)/month"
    }

    /// `price` is the amount actually billed each period (shown largest).
    private func planCard(_ plan: ProPlan, tag: String?, price: String, period: String, line2: String, line3: Text) -> some View {
        let on = plan.id == selectedID
        let sub = on ? CX.onCtaCream.opacity(0.78) : CX.muted
        return Button {
            Feedback.play(.buttonTapped)
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selectedID = plan.id }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    ZStack {
                        if on {
                            Circle().fill(CX.mustard)
                            Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(CX.inkFixed)
                        } else {
                            Circle().stroke(CX.hairline, lineWidth: 1.6)
                        }
                    }
                    .frame(width: 16, height: 16)
                    Text(plan.isAnnual ? "Yearly" : "Monthly")
                        .font(.system(size: 15, weight: .semibold))
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(price).font(CX.serif(23, .semibold))
                    Text(period).font(.system(size: 12.5, weight: .semibold)).opacity(0.8)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.top, 5)
                Text(line2).font(.system(size: 11.5)).foregroundStyle(sub).padding(.top, 2)
                line3.font(.system(size: 11.5)).foregroundStyle(sub)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.top, 1)
            }
            .foregroundStyle(on ? CX.onCtaCream : CX.ink)
            .padding(.horizontal, 12).padding(.top, 12)
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
            .background(on ? CX.cta : Color.clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(on ? Color.clear : CX.hairline, lineWidth: 1.6))
            .overlay(alignment: .topLeading) {
                if let tag {
                    Text(tag)
                        .font(.system(size: 10, weight: .heavy)).kerning(0.8)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(plan.isAnnual ? Color.white : CX.ink)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(plan.isAnnual ? CX.tomato : CX.sand, in: Capsule())
                        .overlay(Capsule().stroke(plan.isAnnual ? Color.clear : CX.hairline, lineWidth: 1.2))
                        .padding(.leading, 12)
                        .offset(y: -11)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Plan logic

    private var orderedPlans: [ProPlan] { store.plans.sorted { ($0.isAnnual ? 0 : 1) < ($1.isAnnual ? 0 : 1) } }
    private var yearly: ProPlan? { store.plans.first(where: \.isAnnual) }
    private var monthly: ProPlan? { store.plans.first { !$0.isAnnual && $0.package.packageType == .monthly } }
    private var selectedPlan: ProPlan? { store.plans.first { $0.id == selectedID } }
    private var defaultPlanID: String? { orderedPlans.first?.id }

    /// "7 DAYS FREE · 33% OFF" (each part only when it applies).
    private var yearlyTag: String? {
        let parts = [yearly?.trialLabel.flatMap(PaywallTrial.tag), discountPercent.map { "\($0)% OFF" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Yearly saving vs paying monthly for 12 months, e.g. 33.
    private var discountPercent: Int? {
        guard let y = yearly, let m = monthly else { return nil }
        let yp = NSDecimalNumber(decimal: y.package.storeProduct.price).doubleValue
        let mp = NSDecimalNumber(decimal: m.package.storeProduct.price).doubleValue
        guard mp > 0 else { return nil }
        let pct = Int(((1 - yp / (mp * 12)) * 100).rounded(.down))
        return pct >= 5 ? pct : nil
    }

    private var ctaTitle: String {
        if let t = selectedPlan?.trialLabel { return "Start \(t)" }   // "Start 7-day free trial"
        return "Get Curion Pro"
    }

    private var termsLine: String {
        guard let p = selectedPlan else { return "Cancel anytime in Settings." }
        let period = p.isAnnual ? "a year" : "a month"
        if let t = p.trialLabel, let free = PaywallTrial.free(t) {
            return "\(free), then \(p.priceString) \(period). Cancel anytime in Settings."
        }
        return "\(p.priceString) \(period), renews automatically. Cancel anytime in Settings."
    }

    // MARK: Actions

    private func subscribe() async {
        guard let plan = selectedPlan else { return }
        working = true; message = nil
        defer { working = false }
        do {
            switch try await store.purchase(plan) {
            case .success:   (onPurchased ?? onClose)()
            case .pending:   message = "Your purchase is pending approval."
            case .cancelled: break
            }
        } catch {
            message = "Purchase couldn't be completed. Please try again."
        }
    }

    private func restore() async {
        working = true; message = nil
        await store.restore()
        working = false
        if store.isPro { (onPurchased ?? onClose)() } else { message = "No active subscription found to restore." }
    }
}

// MARK: - Dr. Vix face

/// Dr. Vix's face in a sand circle with an ink outline — the onboarding avatar,
/// cropped on his glasses so the face sits symmetrically in the circle (the
/// drawing's face is slightly left of the image centre).
struct PaywallVixFace: View {
    var size: CGFloat = 48
    var body: some View {
        ZStack(alignment: .top) {
            Circle().fill(CX.sand)
            Image("DrVix").resizable().scaledToFit()
                .frame(width: size * 2.75, height: size * 2.75 * 1.5)
                .offset(x: size * 0.0215, y: -size * 0.299)
        }
        .frame(width: size, height: size, alignment: .top)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(CX.inkFixed, lineWidth: 2))
        .accessibilityHidden(true)
    }
}

// MARK: - Personalised chip + headline

/// The chip and first headline line, built from the onboarding answers:
/// the chosen exam ("Walk into PLAB 2"), or the goal when there is no exam.
struct PaywallPitch {
    let chip: String
    let line1: String

    static func current(goalTitle: String) -> PaywallPitch {
        let goal = OnbGoal.allCases.first { $0.title == goalTitle }
        let exam = (UserDefaults.standard.string(forKey: "cx.examName") ?? "")
            .trimmingCharacters(in: .whitespaces)
        switch goal {
        case .exam?, .osce?:
            if exam == "Uni OSCE" || (goal == .osce && exam.isEmpty) {
                return .init(chip: "Built for your OSCE prep", line1: "Walk into your OSCEs")
            }
            if exam.isEmpty { return .init(chip: "Built for your exam prep", line1: "Walk into your exam") }
            return .init(chip: "Built for your \(exam) prep", line1: "Walk into \(exam)")
        case .rotations?: return .init(chip: "Built for your rotations", line1: "Walk onto the wards")
        case .exposure?:  return .init(chip: "Built for real clinical exposure", line1: "Walk onto the wards")
        case .retention?: return .init(chip: "Built to make it stick", line1: "Walk into every case")
        case .practice?:  return .init(chip: "Built for your clinical practice", line1: "Walk into every shift")
        case nil:         return .init(chip: "Built for your clinical training", line1: "Walk into every case")
        }
    }
}

// MARK: - Trial label helpers

enum PaywallTrial {
    /// "7-day free trial" → (7, "day").
    private static func parse(_ label: String) -> (Int, String)? {
        let head = label.split(separator: " ").first ?? ""
        let bits = head.split(separator: "-")
        guard bits.count == 2, let n = Int(bits[0]) else { return nil }
        return (n, String(bits[1]))
    }
    /// "7-day free trial" → "7 DAYS FREE".
    static func tag(_ label: String) -> String? {
        free(label)?.uppercased()
    }
    /// "7-day free trial" → "7 days free".
    static func free(_ label: String) -> String? {
        guard let (n, unit) = parse(label) else { return nil }
        return "\(n) \(n == 1 ? unit : unit + "s") free"
    }
}

// MARK: - Free vs Pro table

struct PaywallFeature: Identifiable {
    enum Cell { case text(String), value(String), perMonth(String), check, greyCheck, dash, unlimited }
    let icon: String
    let tint: Color
    let title: String
    let sub: String
    let free: Cell
    let pro: Cell
    var id: String { title }

    static let all: [PaywallFeature] = [
        .init(icon: "waveform.path.ecg", tint: CX.blue, title: "Simulator cases",
              sub: "Voice patients in a live hospital ward", free: .text("1 case"), pro: .unlimited),
        .init(icon: "mic.fill", tint: CX.olive, title: "Talk to your patient",
              sub: "Ask out loud, hear them answer back", free: .text("Typed"), pro: .check),
        .init(icon: "plus.bubble.fill", tint: CX.mustard, title: "Ask Dr. Vix",
              sub: "Your AI tutor, right inside the case", free: .text("1 case"), pro: .unlimited),
        .init(icon: "bolt.fill", tint: CX.tomato, title: "AI credits",
              sub: "A fresh 1,000 every month, on both plans", free: .dash, pro: .perMonth("1,000")),
        .init(icon: "book.fill", tint: CX.blue, title: "Practice cases",
              sub: "Classic cases, solved step by step", free: .greyCheck, pro: .check),
        .init(icon: "lightbulb.fill", tint: CX.mustard, title: "Clinical insights",
              sub: "Why the other diagnoses didn\u{2019}t fit", free: .dash, pro: .check),
        .init(icon: "stairs", tint: CX.olive, title: "Senior-level cases",
              sub: "Registrar-grade emergencies", free: .dash, pro: .check),
        .init(icon: "bubble.left.and.bubble.right.fill", tint: CX.tomato, title: "Full mentor reasoning",
              sub: "Every decision in your debrief explained", free: .dash, pro: .check),
        .init(icon: "chart.bar.fill", tint: CX.blue, title: "Insights & notebook",
              sub: "Your skill map and saved notes", free: .greyCheck, pro: .check),
    ]
}

/// Icon · feature · Free · Pro, with the Pro column in a mustard capsule.
struct PaywallTable: View {
    let rows: [PaywallFeature]
    private let freeW: CGFloat = 62
    private let proW: CGFloat = 44

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("Free").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(CX.muted)
                    .frame(width: freeW)
                Text("Pro").font(.system(size: 11.5, weight: .bold)).foregroundStyle(CX.inkFixed)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(CX.mustard, in: Capsule())
                    .frame(width: proW)
            }
            .frame(height: 34)
            ForEach(rows) { r in row(r) }
        }
        .padding(.bottom, 4)
        .background(alignment: .trailing) {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [Color.dyn(0xF1CD8A, 0x3E3020), Color.dyn(0xF3DDB2, 0x342A22)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(CX.mustard, lineWidth: 1.6))
                .frame(width: proW)
                .padding(.top, -1)
        }
    }

    private func row(_ r: PaywallFeature) -> some View {
        HStack(spacing: 0) {
            Image(systemName: r.icon)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 23, height: 23)
                .background(r.tint, in: Circle())
                .frame(width: 32, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.ink)
                Text(r.sub).font(.system(size: 10.6)).foregroundStyle(CX.muted)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            cell(r.free, pro: false).frame(width: freeW)
            cell(r.pro, pro: true).frame(width: proW)
        }
        .frame(height: 39)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func cell(_ c: PaywallFeature.Cell, pro: Bool) -> some View {
        switch c {
        case .text(let s):
            Text(s).font(.system(size: 9.6)).foregroundStyle(CX.muted).lineLimit(1).minimumScaleFactor(0.8)
        case .value(let s):
            Text(s).font(.system(size: 12, weight: .bold)).foregroundStyle(CX.ink).lineLimit(1).minimumScaleFactor(0.7)
        case .perMonth(let s):
            // "1,000 / month": a monthly allowance on BOTH plans (yearly included).
            VStack(spacing: 0) {
                Text(s).font(.system(size: 12, weight: .bold))
                Text("/month").font(.system(size: 8.5, weight: .semibold)).opacity(0.75)
            }
            .foregroundStyle(CX.ink).lineLimit(1).minimumScaleFactor(0.7)
        case .check:
            tick(fill: CX.cta, mark: CX.onCtaCream)
        case .greyCheck:
            tick(fill: CX.muted, mark: CX.onCta)
        case .dash:
            Capsule().fill(CX.hairline).frame(width: 9, height: 1.5)
        case .unlimited:
            Image(systemName: "infinity").font(.system(size: 15, weight: .heavy)).foregroundStyle(CX.ink)
        }
    }

    private func tick(fill: Color, mark: Color) -> some View {
        Image(systemName: "checkmark")
            .font(.system(size: 8, weight: .heavy))
            .foregroundStyle(mark)
            .frame(width: 17, height: 17)
            .background(fill, in: Circle())
    }
}
