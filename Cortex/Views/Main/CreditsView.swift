import SwiftUI

// MARK: - AI credits UI
//
// 1 credit = $0.01 of real AI cost (no markup). Pro gets 1,000 free credits a month
// (spent first, reset monthly, no carry-over); top-up packs never expire. The
// balance lives on SupabaseService (`credits`), refreshed from `get_my_credits`.

/// Formats a credit amount for display: whole numbers from 10 up, one decimal
/// below (so a nearly-empty balance doesn't read as a misleading "0").
func creditString(_ v: Double) -> String {
    let x = max(0, v)
    if x >= 10 { return String(Int(x.rounded(.down))) }
    let one = (x * 10).rounded(.down) / 10
    return one == one.rounded() ? String(Int(one)) : String(format: "%.1f", one)
}

/// The top-left credit tile — the same ink capsule + white text as the PRO tile.
struct CreditsTile: View {
    @EnvironmentObject var sb: SupabaseService
    @State private var show = false

    var body: some View {
        // Hidden until Credits are switched on server-side (the tile would show a
        // balance that never moves while the weekly limit is in charge).
        Group {
            if sb.creditsActive { tile } else { Color.clear.frame(width: 1, height: 1) }
        }
        .task(id: sb.userId) { await sb.refreshCredits() }
    }

    private var tile: some View {
        Button { show = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(CX.mustard)
                Text("\(sb.credits.map { creditString($0.total) } ?? "0") CREDITS")
                    .font(CX.label(14)).kerning(0.8)
                    .foregroundStyle(Color.white)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(CX.ink, in: Capsule())
        }
        .accessibilityLabel("Credits: \(sb.credits.map { creditString($0.total) } ?? "unknown")")
        .sheet(isPresented: $show) { CreditsSheet() }
        .animation(.snappy, value: sb.credits?.total)
    }
}

/// Balance breakdown + top-up packs. `outOfCredits` switches the headline to the
/// "you've run out" message (shown when the server refuses an AI call).
struct CreditsSheet: View {
    var outOfCredits = false
    @EnvironmentObject var sb: SupabaseService
    @EnvironmentObject var store: StoreManager
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var showPro = false

    private var isPro: Bool { app.isPro || (sb.credits?.isPro ?? false) }
    private var total: Double { sb.credits?.total ?? 0 }
    private var empty: Bool { outOfCredits || (sb.credits != nil && total <= 0) }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    header
                    balanceCard
                    explainer
                    if isPro {
                        topUps
                    } else {
                        proUpsell
                    }
                    if let message {
                        Text(message).font(CX.label(13)).foregroundStyle(CX.orange)
                            .multilineTextAlignment(.center)
                    }
                    Button(empty ? "Not now" : "Done") { dismiss() }
                        .font(CX.label(15)).foregroundStyle(CX.navySoft).padding(.top, 2)
                }
                .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 24)
            }
        }
        .task { await sb.refreshCredits(); await store.loadCreditPacks() }
        .sheet(isPresented: $showPro) { GoProSheet() }
        .trackScreen("Credits")
    }

    // MARK: Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(empty ? "TOP UP TO CONTINUE" : "YOUR BALANCE").cxKicker(CX.tomato, size: 11)
            Text(empty ? "You're out of Credits" : "Credits")
                .font(CX.title(34)).foregroundStyle(CX.ink)
            Text(empty
                 ? (isPro ? "Top up to keep talking to patients and asking Dr. Vix."
                          : "Go Pro to get 1,000 Credits every month.")
                 : "Credits pay for the AI behind your cases.")
                .font(CX.body(15)).foregroundStyle(CX.navySoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Three coloured lines: total (ink), monthly Pro (mustard), top-up (blue).
    private var balanceCard: some View {
        VStack(spacing: 10) {
            balanceRow(tone: CXTone.at(1), icon: "sparkles",
                       title: "Total credits left",
                       detail: "Monthly first, then top-ups",
                       value: sb.credits.map { creditString($0.total) } ?? "0",
                       big: true)
            balanceRow(tone: CXTone.at(3), icon: "calendar",
                       title: "Monthly Pro credits",
                       detail: isPro ? resetLine : "Included with Pro",   // unused ones don't carry over
                       value: isPro ? "\(creditString(sb.credits?.free ?? 0))/1,000" : "0",
                       progress: isPro ? min(1, (sb.credits?.free ?? 0) / 1000) : nil)
            balanceRow(tone: CXTone.at(0), icon: "bag.fill",
                       title: "Top-up credits",
                       detail: "Never expire",
                       value: creditString(sb.credits?.paid ?? 0))
        }
    }

    private var resetLine: String {
        guard let end = sb.credits?.periodEnd else { return "Refills to 1,000 every month" }
        return "Refills to 1,000 on \(end.formatted(.dateTime.day().month(.abbreviated)))"
    }

    /// The total is the one bold (ink) tile; the breakdown lines are soft pastels
    /// with a deep accent, so the section stays calm but not dull.
    private func balanceRow(tone: CXTone, icon: String, title: String, detail: String, value: String,
                            big: Bool = false, progress: Double? = nil) -> some View {
        let text = big ? tone.text : CX.ink
        let sub = big ? tone.sub : CX.ink.opacity(0.62)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle().fill(big ? tone.disc : tone.deep).frame(width: 38, height: 38)
                    Image(systemName: icon).font(.system(size: 15, weight: .bold))
                        .foregroundStyle(big ? tone.discIcon : .white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(CX.heading(16)).foregroundStyle(text)
                    Text(detail).font(CX.label(12)).foregroundStyle(sub)
                }
                Spacer(minLength: 8)
                Text(value)
                    .font(big ? CX.serif(40) : CX.serif(24)).foregroundStyle(text)
                    .monospacedDigit().contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            if let progress {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(tone.deep.opacity(0.18))
                        Capsule().fill(tone.deep).frame(width: max(8, g.size.width * progress))
                    }
                }
                .frame(height: 7)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, big ? 18 : 14)
        .background {
            if big {
                CXTileBackground(color: tone.fill, pattern: tone.pattern, corner: 20)
            } else {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(tone.pastel)
            }
        }
        .shadow(color: CX.ink.opacity(big ? 0.12 : 0), radius: 8, y: 4)
    }

    private var explainer: some View {
        Text("Talking with patients, test results, imaging, debriefs and Ask Dr. Vix all use credits, based on what each one actually costs to run. Your monthly credits are always used first.")
            .font(CX.label(12)).foregroundStyle(CX.navySoft)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
    }

    private var topUps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TOP UP").cxKicker(CX.tomato, size: 11)
            ForEach(store.creditPacks) { pack in packRow(pack) }
            Group {
                if store.creditPacks.allSatisfy({ $0.product == nil }) {
                    Text("Top-ups aren't available right now. Please try again later.")
                } else {
                    Text("One-time purchase, charged to your Apple ID. Top-up credits never expire.")
                }
            }
            .font(CX.label(12)).foregroundStyle(CX.navySoft)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        }
    }

    /// Paper cards with a mustard accent; the best-value pack gets a mustard edge.
    private func packRow(_ pack: CreditPack) -> some View {
        let buying = store.purchasingID == pack.id
        let available = pack.product != nil
        let best = pack.credits == 2000
        return Button { Task { await buy(pack) } } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(CXTone.at(3).pastel).frame(width: 40, height: 40)
                    Image(systemName: "sparkles").font(.system(size: 16, weight: .bold))
                        .foregroundStyle(CXTone.at(3).deep)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(pack.credits) Credits").font(CX.heading(18)).foregroundStyle(CX.ink)
                        if best {
                            Text("BEST VALUE").font(CX.label(10)).foregroundStyle(CX.ink)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(CX.mustard, in: Capsule())
                        }
                    }
                    Text("Never expire").font(CX.label(12)).foregroundStyle(CX.navySoft)
                }
                Spacer()
                if buying {
                    ProgressView().tint(CX.ink)
                } else {
                    Text(pack.priceString ?? pack.fallbackPrice)
                        .font(CX.label(15)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(CX.ink, in: Capsule())
                }
            }
            .padding(14)
            .background(CX.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(best ? CX.mustard : CX.hairline, lineWidth: best ? 2 : 1.5))
            .opacity(available ? 1 : 0.6)
        }
        .buttonStyle(PressStyle())
        .disabled(!available || store.purchasingID != nil)
    }

    private var proUpsell: some View {
        VStack(spacing: 10) {
            CXButton(title: "Go Pro for 1,000 Credits a month") { showPro = true }
            Text("Your one free simulator case doesn't need credits.")
                .font(CX.label(12)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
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
