import SwiftUI

extension SupabaseService {
    /// Admin only: credit use over the last `days` × 24 hours (7, 30 or 90), added up in the database.
    func creditAnalytics(days: Int) async throws -> CreditAnalytics {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        do {
            let (data, _) = try await send(method: "POST", path: "rest/v1/rpc/admin_credit_analytics",
                                           body: JSONSerialization.data(withJSONObject: ["p_days": days]), admin: true)
            return try JSONDecoder().decode(CreditAnalytics.self, from: data)
        } catch SBError.http(let status, let body) {
            throw SBError.badRequest(CreditAnalytics.problem(status: status, body: body))
        }
    }
}

/// Credit Analytics: how many AI credits are used, on which provider, and how much of
/// their month each subscriber uses. Credit value (100 credits = $1), never API spend.
struct CreditAnalyticsView: View {
    @EnvironmentObject private var sb: SupabaseService
    @State private var days = 30
    @State private var loaded: [Int: CreditAnalytics] = [:]
    @State private var problem: String?

    private var data: CreditAnalytics? { loaded[days] }

    var body: some View {
        Group {
            if sb.isAdminSignedIn {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        if let problem { problemCard(problem) }
                        if let data {
                            CreditAnalyticsContent(data: data)
                        } else if problem == nil {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
                        }
                    }
                    .frame(maxWidth: 1080)
                    .padding(16)
                    .frame(maxWidth: .infinity)
                }
                .refreshable { await load(days) }
                .task(id: days) { await load(days) }
            } else {
                ContentUnavailableView {
                    Label("Admin sign-in required", systemImage: "lock.fill")
                } description: {
                    Text("Sign in under Cloud sync to see credit analytics.")
                }
            }
        }
        .background(CX.appBackground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Credit Analytics").font(CX.title(30)).foregroundStyle(CX.ink)
                .accessibilityAddTraits(.isHeader)
            Picker("Period", selection: $days) {
                ForEach([7, 30, 90], id: \.self) { Text("\($0) Days").tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 420)
        }
    }

    private func problemCard(_ text: String) -> some View {
        CXCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .font(CX.body(14)).foregroundStyle(CX.ink)
                Button("Try again") { Task { await load(days) } }
                    .font(CX.heading(14)).foregroundStyle(CX.orange)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The last figures stay on screen while new ones load.
    private func load(_ period: Int) async {
        problem = nil
        do {
            let fresh = try await sb.creditAnalytics(days: period)
            loaded[period] = fresh
        } catch {
            guard !Task.isCancelled, period == days else { return }
            problem = error.localizedDescription
        }
    }
}

/// The dashboard itself, from one set of figures.
struct CreditAnalyticsContent: View {
    let data: CreditAnalytics

    private typealias F = CreditAnalytics
    private var period: String { "Last \(data.days) days" }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 12, alignment: .top)], spacing: 12) {
                    tile("Active Pro Subscribers", data.subscribers.paying.formatted(), "Right now", subscriberNote)
                    tile("Total Credits Consumed", F.credits(data.consumed.total), period,
                         "\(F.value(data.consumed.total)) credit value")
                    tile("Credits Allocated", F.credits(data.allocated.total), period,
                         "\(F.value(data.allocated.total)) credit value")
                    tile("Consumption Rate", F.percentText(data.consumptionRate), period,
                         "Consumed ÷ allocated in this period")
                }
                Text(notes).font(.footnote).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
            }
            providerCard
            distributionCard
        }
    }

    private var subscriberNote: String {
        var parts: [String] = []
        if data.subscribers.trial > 0 { parts.append("\(data.subscribers.trial) on trial") }
        if data.subscribers.granted > 0 { parts.append("\(data.subscribers.granted) with free access") }
        return parts.isEmpty ? "Paying subscribers" : "Paying, plus " + parts.joined(separator: ", ")
    }

    private var notes: String {
        let c = data.consumed
        var s = ["Used by paying subscribers: \(F.credits(c.paying)). Trials: \(F.credits(c.trial)). Free access: \(F.credits(c.granted)). No longer Pro: \(F.credits(c.ended))."]
        if data.topups.count > 0 || c.topup > 0 {
            s.append("Top-ups: \(F.credits(data.topups.credits)) bought, \(F.credits(c.topup)) used. Bought credits aren't counted as allocated.")
        }
        if data.adjustments != 0 { s.append("Refunds and corrections: \(F.credits(data.adjustments)), not counted above.") }
        if let start = data.chargesStartedInPeriod {
            s.append("Credits have been charged since \(start.formatted(date: .abbreviated, time: .omitted)).")
        }
        return s.joined(separator: " ")
    }

    private func tile(_ title: String, _ value: String, _ window: String, _ note: String) -> some View {
        CXCard(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(CX.label(12)).foregroundStyle(CX.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(value).font(CX.title(34)).foregroundStyle(CX.ink)
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text(window).font(.system(size: 12, weight: .semibold)).foregroundStyle(CX.ink)
                Text(note).font(.system(size: 12)).foregroundStyle(CX.muted)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Providers

    private var providerCard: some View {
        card("API Usage Breakdown", period) {
            if data.consumed.total <= 0 {
                Text("No credits were used in this period.").font(CX.body(14)).foregroundStyle(CX.muted)
            } else {
                ForEach(data.providerRows, id: \.provider) { row in
                    let look = Look(row.provider)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Image(systemName: look.icon)
                                .font(.system(size: 14, weight: .bold)).foregroundStyle(look.color)
                                .frame(width: 32, height: 32)
                                .background(look.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(look.name).font(CX.heading(15)).foregroundStyle(CX.ink)
                                Text(look.note).font(.caption).foregroundStyle(CX.muted)
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("\(F.credits(row.credits)) credits").font(CX.heading(15)).foregroundStyle(CX.ink)
                                Text("\(F.value(row.credits)) · \(F.percentText(row.percent))").font(.caption).foregroundStyle(CX.muted)
                            }
                            .monospacedDigit()
                        }
                        CreditBar(percent: row.percent, color: look.color)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Text("Dollar figures are what the credits are worth (100 credits = $1), not what the providers bill Curion.")
                .font(.caption).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One fixed colour per provider, checked for colour-blind readers in light and dark.
    private struct Look {
        let name, note, icon: String
        let color: Color
        init(_ p: CreditAnalytics.Provider) {
            switch p {
            case .gemini: (name, note, icon, color) = ("Gemini", "Google", "sparkle", .dyn(0x2A72A6, 0x4A8FC4))
            case .elevenlabs: (name, note, icon, color) = ("ElevenLabs", "Voice and speech", "waveform", .dyn(0xE3A23E, 0xCB8E2C))
            case .openai: (name, note, icon, color) = ("ChatGPT", "OpenAI", "hexagon.fill", .dyn(0x667A2E, 0x6A7F30))
            case .other: (name, note, icon, color) = ("Other / Unattributed", "No provider recorded", "questionmark", CX.slate)
            }
        }
    }

    // MARK: Distribution

    private var distributionCard: some View {
        card("Subscriber Consumption Distribution", "Current billing cycle") {
            Text("How much of their own monthly credits each paying subscriber has used since their last renewal. The period above doesn't change this.")
                .font(.footnote).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline) {
                Text("Used this cycle").font(CX.heading(15)).foregroundStyle(CX.ink)
                Spacer(minLength: 8)
                Text("\(F.credits(data.cycle.used)) of \(F.credits(data.cycle.allocated)) credits · \(F.percentText(data.cycleRate))")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.ink).monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
            Divider().overlay(CX.divider)
            ForEach(data.categoryRows, id: \.category) { row in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.category.rawValue).font(CX.heading(15)).foregroundStyle(CX.ink)
                        Text(row.category.range).font(.system(size: 13)).foregroundStyle(CX.muted)
                        Spacer(minLength: 8)
                        Text(row.count.formatted()).font(CX.title(20)).foregroundStyle(CX.ink)
                    }
                    CreditBar(percent: row.percent, color: CX.muted)
                    Text(row.category.about).font(.caption).foregroundStyle(CX.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func card<C: View>(_ title: String, _ window: String, @ViewBuilder _ content: () -> C) -> some View {
        CXCard {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(CX.heading(18)).foregroundStyle(CX.ink).accessibilityAddTraits(.isHeader)
                    Text(window).font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.muted)
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A thin bar; anything above zero stays visible.
private struct CreditBar: View {
    let percent: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(CX.hairline.opacity(0.7))
                if percent > 0 {
                    Capsule().fill(color).frame(width: max(8, g.size.width * min(percent, 100) / 100))
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}
