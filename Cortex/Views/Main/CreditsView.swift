import SwiftUI

// MARK: - AI credits UI
//
// 1 credit = $0.01 of real AI cost (no markup). Pro gets 1,000 free credits a month
// (spent first, reset monthly; 10 or fewer left carry over; trials get 50 / 100);
// a sim case needs MORE than 10 to start but is never stopped once running.
// Top-up packs never expire. The
// balance lives on SupabaseService (`credits`), refreshed from `get_my_credits`.

/// Formats a credit amount for display: whole numbers from 10 up, one decimal
/// below (so a nearly-empty balance doesn't read as a misleading "0").
func creditString(_ v: Double) -> String {
    let x = max(0, v)
    if x >= 10 { return String(Int(x.rounded(.down))) }
    let one = (x * 10).rounded(.down) / 10
    return one == one.rounded() ? String(Int(one)) : String(format: "%.1f", one)
}

/// The mustard credit coin with a lightning bolt, used everywhere credits show.
struct CreditCoin: View {
    var size: CGFloat = 18
    var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0xB97F25)).offset(y: size * 0.06)
            Circle().fill(CX.mustard)
            Image(systemName: "bolt.fill")
                .font(.system(size: size * 0.5, weight: .heavy))
                .foregroundStyle(CX.inkFixed)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Height shared by the credits pill and the PRO pill in the top bar.
let topBarPillHeight: CGFloat = 36

/// The credits pill beside PRO: same capsule shape and height as PRO, outlined
/// paper with the coin + balance. Tap → the Credits pop-up.
/// Hidden until Credits are switched on server-side.
struct CreditsTile: View {
    @EnvironmentObject var sb: SupabaseService
    @State private var show = false

    var body: some View {
        Group {
            if sb.creditsActive { pill } else { Color.clear.frame(width: 1, height: 1) }
        }
        .task(id: sb.userId) { await sb.refreshCredits() }
    }

    private var pill: some View {
        Button { show = true } label: {
            HStack(spacing: 7) {
                CreditCoin(size: 20)
                Text(sb.credits.map { creditString($0.total) } ?? "0")
                    .font(CX.label(15)).foregroundStyle(CX.ink)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .padding(.leading, 8).padding(.trailing, 14)
            .frame(height: topBarPillHeight)
            .background(CX.paper, in: Capsule())
            .overlay(Capsule().stroke(CX.ink, lineWidth: 1.5))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Credits: \(sb.credits.map { creditString($0.total) } ?? "unknown")")
        .sheet(isPresented: $show) { CreditsSheet() }
        .animation(.snappy, value: sb.credits?.total)
    }
}

/// Red banner under the top bar when the balance drops below 100 credits.
/// Only for players who actually hold credits (Pro, or someone with top-ups),
/// so free players aren't nagged. "Top up" opens the same Credits pop-up.
struct LowCreditsBanner: View {
    static let threshold: Double = 100
    @EnvironmentObject var sb: SupabaseService
    @EnvironmentObject var app: AppState
    @State private var show = false

    private var visible: Bool {
        guard sb.creditsActive, let c = sb.credits else { return false }
        return c.total < Self.threshold && (app.isPro || c.isPro || c.paid > 0)
    }

    private var subtitle: String {
        guard let c = sb.credits else { return "" }
        if c.total <= SupabaseService.minCreditsToStartCase {
            return "Not enough to start a new case. Top up to keep going."
        }
        if c.trial, let end = c.periodEnd {
            return "Your free trial ends on \(end.formatted(.dateTime.day().month(.wide)))."
        }
        if app.isPro || c.isPro, let end = c.periodEnd {
            return "Refills to 1,000 on \(end.formatted(.dateTime.day().month(.wide)))."
        }
        return "Top up to keep your cases going."
    }

    var body: some View {
        if visible, let c = sb.credits {
            HStack(spacing: 12) {
                CreditCoin(size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.total <= 0 ? "You're out of credits" : "Only \(creditString(c.total)) credits left")
                        .font(CX.heading(16)).foregroundStyle(.white)
                    Text(subtitle)
                        .font(CX.label(13)).foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Button { show = true } label: {
                    Text("Top up").font(CX.label(15)).foregroundStyle(CX.inkFixed)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(CX.cream, in: Capsule())
                }
                .buttonStyle(PressStyle())
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(CX.tomato, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
            .sheet(isPresented: $show) { CreditsSheet() }
        }
    }
}

/// The Credits pop-up: balance ring + breakdown, then the top-up packs (Pro) or
/// the Go Pro upsell. `outOfCredits` switches the headline to "you've run out"
/// (shown when the server refuses an AI call).
struct CreditsSheet: View {
    var outOfCredits = false
    @EnvironmentObject var sb: SupabaseService
    @EnvironmentObject var store: StoreManager
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var showPro = false
    @State private var contentHeight: CGFloat = 560

    private var isPro: Bool { app.isPro || (sb.credits?.isPro ?? false) }
    private var total: Double { sb.credits?.total ?? 0 }
    private var empty: Bool { outOfCredits || (sb.credits != nil && total <= 0) }
    private var trial: Bool { sb.credits?.trial ?? false }
    /// Has a few credits, but not the more-than-10 needed to start a case.
    private var tooFewToStart: Bool { total > 0 && total <= SupabaseService.minCreditsToStartCase }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                header
                balance
                if isPro { topUps } else { proUpsell }
                if let message {
                    Text(message).font(CX.label(13)).foregroundStyle(CX.tomato)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 22).padding(.top, 30).padding(.bottom, 20)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AppBackground { Color.clear })
        .presentationDetents([.height(contentHeight)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
        .task { await sb.refreshCredits(); await store.loadCreditPacks() }
        .sheet(isPresented: $showPro) { GoProSheet() }
        .trackScreen("Credits")
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                if empty { Text("TOP UP TO CONTINUE").cxKicker(CX.tomato, size: 11) }
                Text(!empty ? "Credits" : tooFewToStart ? "Not enough credits" : "You're out of credits")
                    .font(CX.title(34)).foregroundStyle(CX.ink)
                if empty {
                    Text(tooFewToStart ? "You need more than 10 credits to start a new case."
                         : isPro ? "Top up to keep talking to patients and asking Dr. Vix."
                                 : "Go Pro to get 1,000 credits every month.")
                        .font(CX.body(14)).foregroundStyle(CX.navySoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                    .foregroundStyle(CX.ink)
                    .frame(width: 40, height: 40)
                    .overlay(Circle().stroke(CX.ink, lineWidth: 1.5))
            }
            .accessibilityLabel("Close")
        }
    }

    /// Ring (what's left of this month's 1,000, full when top-ups push past it)
    /// beside the breakdown lines.
    private var balance: some View {
        let ringFill = min(1, total / max(1, sb.credits?.allowance ?? 1000))
        return HStack(spacing: 22) {
            ZStack {
                Circle().stroke(CX.hairline, lineWidth: 12)
                Circle().trim(from: 0, to: max(0.001, ringFill))
                    .stroke(CX.mustard, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(creditString(total))
                        .font(CX.serif(36, .bold)).foregroundStyle(CX.ink)
                        .monospacedDigit().contentTransition(.numericText())
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("left").font(CX.body(13)).foregroundStyle(CX.navySoft)
                }
                .padding(.horizontal, 16)
            }
            .frame(width: 118, height: 118)
            .animation(.snappy, value: total)

            VStack(spacing: 10) {
                breakdownRow(trial ? "Free trial" : "Monthly Pro",
                             isPro ? creditString(sb.credits?.free ?? 0) : "0")
                breakdownRow("Top-up", creditString(sb.credits?.paid ?? 0))
                if isPro, let end = sb.credits?.periodEnd {
                    breakdownRow(trial ? "Trial ends" : "Refills",
                                 end.formatted(.dateTime.day().month(.abbreviated)))
                }
            }
        }
    }

    private func breakdownRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(CX.body(16)).foregroundStyle(CX.navySoft)
            Spacer(minLength: 6)
            Text(value).font(CX.label(16)).foregroundStyle(CX.ink).monospacedDigit()
        }
    }

    private var topUps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TOP UP").cxKicker(CX.navySoft, size: 11)
            ForEach(store.creditPacks) { pack in packRow(pack) }
            Group {
                if store.creditPacks.allSatisfy({ $0.product == nil }) {
                    Text("Top-ups aren't available right now. Please try again later.")
                } else {
                    Text("You need more than 10 credits to start a case. One-time purchase, charged to your Apple ID. Top-up credits never expire.")
                }
            }
            .font(CX.label(12)).foregroundStyle(CX.navySoft)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            .padding(.top, 2)
        }
    }

    /// Paper pill rows; the best-value pack gets an ink edge and a mustard badge.
    private func packRow(_ pack: CreditPack) -> some View {
        let buying = store.purchasingID == pack.id
        var available = pack.product != nil
        #if DEBUG
        // Screenshot aid: with a faked balance, show every pack as buyable.
        if ProcessInfo.processInfo.environment["CX_FAKE_CREDITS"] != nil { available = true }
        #endif
        let best = pack.credits == 2000
        return Button { Task { await buy(pack) } } label: {
            HStack(spacing: 12) {
                CreditCoin(size: 26)
                Text("\(pack.credits.formatted()) Credits")
                    .font(CX.heading(17)).foregroundStyle(CX.ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
                if best {
                    Text("BEST VALUE").font(CX.label(10)).kerning(0.8).foregroundStyle(CX.inkFixed)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(CX.mustard, in: Capsule())
                        .fixedSize()
                }
                Spacer(minLength: 6)
                if buying {
                    ProgressView().tint(CX.ink)
                } else {
                    Text(pack.priceString ?? pack.fallbackPrice)
                        .font(CX.label(17)).foregroundStyle(CX.ink).monospacedDigit()
                }
            }
            .padding(.horizontal, 16).frame(height: 58)
            .background(CX.paper, in: Capsule())
            .overlay(Capsule().stroke(best ? CX.ink : CX.hairline, lineWidth: best ? 2 : 1.5))
            .opacity(available ? 1 : 0.6)
        }
        .buttonStyle(PressStyle())
        .disabled(!available || store.purchasingID != nil)
    }

    private var proUpsell: some View {
        VStack(spacing: 10) {
            CXButton(title: "Go Pro for 1,000 credits a month") { showPro = true }
            Text("Your one free simulator case doesn't need credits.")
                .font(CX.label(12)).foregroundStyle(CX.navySoft)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        }
    }

    private func buy(_ pack: CreditPack) async {
        message = nil
        do {
            let outcome = try await store.purchase(pack)
            if outcome == .success {
                sb.outOfCredits = false
                if outOfCredits { dismiss() }
            }
        } catch {
            message = "The purchase didn't go through. Please try again."
        }
    }
}

// MARK: - Out-of-credits presenter

/// Presents the top-up sheet whenever the server refuses an AI call for lack of
/// credits. Attach to every screen that can make such a call (the topmost one
/// that is on screen presents it).
private struct OutOfCreditsSheet: ViewModifier {
    @ObservedObject private var sb = SupabaseService.shared
    @EnvironmentObject var store: StoreManager
    @EnvironmentObject var app: AppState

    func body(content: Content) -> some View {
        content.sheet(isPresented: $sb.outOfCredits) {
            CreditsSheet(outOfCredits: true)
                .environmentObject(sb).environmentObject(store).environmentObject(app)
        }
    }
}

extension View {
    func outOfCreditsSheet() -> some View { modifier(OutOfCreditsSheet()) }
}
