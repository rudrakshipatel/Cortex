import SwiftUI
import StoreKit

/// What a Pro subscriber sees from the PRO button: their membership card with
/// Dr. Vix typing on top, this month's AI credits, what's unlocked, and
/// Manage subscription.
///
/// Light theme: an ink card with a mustard PRO pill. Dark theme: a gold card
/// with ink text. A soft shine sweeps across the card once when it opens.
struct ProMemberView: View {
    var onClose: () -> Void
    @EnvironmentObject var store: StoreManager
    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @Environment(\.colorScheme) private var scheme
    @State private var shine: CGFloat = -0.6

    private var gold: Bool { scheme == .dark }
    private var cancelled: Bool { store.isPro && !store.proWillRenew }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.top, 14)
                    Text("YOUR MEMBERSHIP").cxKicker(CX.muted, size: 11).padding(.top, 22)
                    memberCard.padding(.top, 68)
                    if cancelled { endingNotice.padding(.top, 14) }
                    creditsCard.padding(.top, 18)
                    unlocked.padding(.top, 20)
                    actions.padding(.top, 30)
                }
                .padding(.horizontal, 20).padding(.bottom, 24)
            }
        }
        .task { await store.refreshEntitlement(); await sb.refreshCredits() }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).delay(0.35)) { shine = 1.6 }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                OnbWordmark(size: 26)
                Text("Pro").font(CX.serif(26, .semibold)).foregroundStyle(CX.ink)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Curion Pro")
            Spacer(minLength: 8)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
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

    // MARK: Membership card

    private var cardText: Color { gold ? CX.inkFixed : CX.cream }

    private var memberName: String {
        let n = app.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return (n.isEmpty || n.lowercased().hasPrefix("guest")) ? "Curion member" : n
    }

    private var memberCard: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                OnbWordmark(size: 22, color: cardText)
                Text("PRO")
                    .font(.system(size: 11, weight: .heavy)).kerning(1.1)
                    .foregroundStyle(CX.inkFixed)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(gold ? Color.clear : CX.mustard))
                    .overlay(Capsule().stroke(gold ? CX.inkFixed : .clear, lineWidth: 1.6))
            }
            Spacer(minLength: 16)
            Text(memberName)
                .font(CX.serif(24, .semibold)).foregroundStyle(cardText)
                .lineLimit(1).minimumScaleFactor(0.7)
            if let since = store.proSince {
                Text("Member since \(since.formatted(.dateTime.month(.wide).year()))")
                    .font(.system(size: 12, weight: gold ? .semibold : .regular))
                    .foregroundStyle(cardText.opacity(0.7))
                    .padding(.top, 2)
            }
            HStack(spacing: 28) {
                cardField("PLAN", store.proPlanName ?? "Pro")
                if let exp = store.proExpiration {
                    cardField(cancelled ? "ENDS" : "RENEWS", exp.formatted(.dateTime.day().month(.abbreviated).year()))
                }
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 206, alignment: .leading)
        .background {
            ZStack {
                if gold {
                    LinearGradient(colors: [Color(hex: 0xF1CD8A), Color(hex: 0xE3A23E), Color(hex: 0xC98A2E)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    CXPattern(kind: .ripples, color: .white, opacity: 0.22)
                } else {
                    CX.inkFixed
                    CXPattern(kind: .ripples, color: CX.cream, opacity: 0.12)
                }
                // One soft light sweep across the card.
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(gold ? 0.38 : 0.13), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.45)
                        .rotationEffect(.degrees(18))
                        .offset(x: geo.size.width * shine)
                        .frame(height: geo.size.height * 1.6)
                        .offset(y: -geo.size.height * 0.3)
                }
                .allowsHitTesting(false)
            }
            .clipShape(shape)
        }
        .overlay(shape.stroke(.white.opacity(gold ? 0.35 : 0), lineWidth: 1.5))
        .shadow(color: (gold ? Color.black : CX.inkFixed).opacity(gold ? 0.45 : 0.28), radius: 14, y: 10)
        // Dr. Vix sits on the top-right of the card, typing.
        .overlay(alignment: .topTrailing) {
            DoctorTyping(height: 150).offset(x: -8, y: -94)
        }
        .accessibilityElement(children: .combine)
    }

    private func cardField(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 9.5, weight: .heavy)).kerning(1.3)
                .foregroundStyle(cardText.opacity(0.6))
            Text(value).font(.system(size: 14, weight: .semibold)).foregroundStyle(cardText)
        }
    }

    /// Shown only after cancelling: Pro stays until the period ends.
    private var endingNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.badge.xmark.fill")
                .font(.system(size: 20)).foregroundStyle(CX.tomato)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your subscription won't renew").font(CX.heading(15)).foregroundStyle(CX.ink)
                Text(store.proExpiration.map { "You keep every Pro feature until \($0.formatted(date: .abbreviated, time: .omitted))." }
                     ?? "You keep every Pro feature until the current period ends.")
                    .font(CX.body(13)).foregroundStyle(CX.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CX.paper))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.tomato, lineWidth: 1.6))
    }

    // MARK: Credits

    private var creditsCard: some View {
        let active = sb.creditsActive
        let free = sb.credits?.free ?? 0
        let frac = active ? min(1, max(0, free / 1000)) : 1
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("AI CREDITS THIS MONTH").cxKicker(CX.muted, size: 11)
                Spacer()
                if active {
                    (Text(creditString(free)).foregroundStyle(CX.ink)
                     + Text(" / 1,000").foregroundStyle(CX.muted))
                        .font(.system(size: 14, weight: .bold)).monospacedDigit()
                } else {
                    Text("1,000 a month").font(.system(size: 14, weight: .bold)).foregroundStyle(CX.ink)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(CX.paper)
                    Capsule().fill(CX.mustard)
                        .overlay(CXPattern(kind: .hatch, color: CX.inkFixed, opacity: 0.42, fadeFrom: .leading).clipShape(Capsule()))
                        .frame(width: max(18, (geo.size.width - 6) * frac))
                        .padding(3)
                    Capsule().stroke(CX.ink, lineWidth: 2.4)
                }
            }
            .frame(height: 22)
            .padding(.top, 10)
            Text(creditsCaption(active: active))
                .font(CX.body(12)).foregroundStyle(CX.muted)
                .padding(.top, 8)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(CX.paper))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
    }

    private func creditsCaption(active: Bool) -> String {
        guard active else { return "Included with Pro and refreshed every month." }
        if let end = sb.credits?.periodEnd {
            return "A fresh 1,000 lands on \(end.formatted(.dateTime.day().month(.abbreviated))) and every month after."
        }
        return "A fresh 1,000 lands every month."
    }

    // MARK: Unlocked

    private struct Perk: Identifiable {
        let icon: String, title: String, tint: Color
        var id: String { title }
    }
    private let perks: [Perk] = [
        Perk(icon: "waveform.path.ecg", title: "Unlimited cases", tint: CX.blue),
        Perk(icon: "mic.fill", title: "Voice patients", tint: CX.olive),
        Perk(icon: "plus.bubble.fill", title: "Ask Dr. Vix", tint: CX.mustard),
        Perk(icon: "stairs", title: "Senior-level cases", tint: CX.tomato),
        Perk(icon: "bubble.left.and.bubble.right.fill", title: "Mentor reasoning", tint: CX.purple),
        Perk(icon: "chart.bar.fill", title: "Insights & notebook", tint: CX.blue),
    ]

    private var unlocked: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("UNLOCKED").cxKicker(CX.muted, size: 11)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 12) {
                ForEach(perks) { p in
                    HStack(spacing: 9) {
                        Image(systemName: p.icon)
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(p.tint))
                        Text(p.title).font(CX.label(14)).foregroundStyle(CX.ink)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: 14) {
            Button { manageSubscriptions() } label: {
                Text("Manage subscription")
                    .font(CX.heading(16)).foregroundStyle(CX.ink)
                    .frame(maxWidth: .infinity).frame(height: 54)
                    .overlay(Capsule().stroke(CX.ink, lineWidth: 1.8))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            HStack(spacing: 22) {
                Button("Restore purchases") { Task { await store.restore() } }
                Button("Redeem code") { store.redeemCode() }
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(CX.muted)
        }
    }

    /// Apple's native Manage Subscriptions sheet (the only sanctioned way to
    /// cancel an auto-renewing subscription — it can't be cancelled in-app).
    private func manageSubscriptions() {
        guard let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else {
            if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                UIApplication.shared.open(url)
            }
            return
        }
        Task {
            try? await AppStore.showManageSubscriptions(in: scene)
            await store.refreshEntitlement()   // reflect a just-made cancellation
        }
    }
}
