import SwiftUI

/// ASO Intelligence — entry screen. Overview · Rankings · Competitors · Manage.
struct ASODashboardView: View {
    @EnvironmentObject var sb: SupabaseService
    @StateObject private var aso = ASOService.shared

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", rankings = "Rankings", competitors = "Competitors", manage = "Manage"
        var id: String { rawValue }
    }
    @State private var tab: Tab = .overview

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 10)

            if !sb.isAdminSignedIn {
                ContentUnavailableView {
                    Label("Admin sign-in required", systemImage: "lock.fill")
                } description: {
                    Text("Sign in under Cloud sync to view and manage App Store rankings.")
                }
            } else {
                switch tab {
                case .overview:    ASOOverviewView(aso: aso, openRankings: { tab = .rankings })
                case .rankings:    ASORankingsView(aso: aso)
                case .competitors: ASOCompetitorsView(aso: aso)
                case .manage:      ASOManageView(aso: aso)
                }
            }
        }
        .background(CX.appBackground.ignoresSafeArea())
        .navigationTitle("ASO Intelligence")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { Task { await aso.refreshNow() } } label: {
                        Label("Refresh all keywords now", systemImage: "arrow.clockwise")
                    }.disabled(aso.isRefreshing)
                    NavigationLink { ASORunLogView(aso: aso) } label: {
                        Label("Run log", systemImage: "list.bullet.clipboard")
                    }
                } label: {
                    if aso.isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise.circle") }
                }
                .accessibilityLabel("Refresh and run log")
            }
        }
        .task { await aso.loadAll() }
    }
}

// MARK: - Overview

struct ASOOverviewView: View {
    @ObservedObject var aso: ASOService
    var openRankings: () -> Void

    private var active: [ASOStat] { aso.activeStats }
    private var checked: [ASOStat] { active.filter { $0.currentStatus != nil } }
    private var trackedKeywords: Int { Set(active.map(\.keywordId)).count }
    private var rankingKeywords: Int { Set(active.filter(\.isRanked).map(\.keywordId)).count }
    private var notFoundKeywords: Int {
        let byKw = Dictionary(grouping: checked, by: \.keywordId)
        return byKw.values.filter { rows in rows.allSatisfy(\.isNotFound) }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ASORefreshBanner(aso: aso)
                if let e = aso.loadError { errorCard(e) }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ASOStatTile(title: "Keywords tracked", value: "\(trackedKeywords)",
                                caption: "\(active.count) keyword–country pairs", icon: "text.magnifyingglass", tint: CX.blue)
                    ASOStatTile(title: "Curion ranking", value: "\(rankingKeywords)",
                                caption: "keywords in top 200 in ≥1 country · \(active.filter(\.isRanked).count) pairs",
                                icon: "chart.line.uptrend.xyaxis", tint: CX.olive)
                    ASOStatTile(title: "Not in top 200", value: "\(notFoundKeywords)",
                                caption: "keywords absent in every country · \(active.filter(\.isNotFound).count) pairs",
                                icon: "eye.slash", tint: CX.slate)
                    ASOStatTile(title: "Countries monitored", value: "\(aso.enabledCountries.count)",
                                caption: aso.enabledCountries.map(\.label).joined(separator: " · "),
                                icon: "globe", tint: CX.purple)
                    ASOStatTile(title: "Improving", value: "\(active.filter { $0.change.isImproving }.count)",
                                caption: "pairs up since previous check", icon: "arrow.up.right", tint: CX.olive)
                    ASOStatTile(title: "Declining", value: "\(active.filter { $0.change.isDeclining }.count)",
                                caption: "pairs down since previous check", icon: "arrow.down.right", tint: CX.tomato)
                }

                countryCard
                moversCard
                lastRunCard
                ASODisclaimer()
            }
            .padding(16)
        }
        .refreshable { await aso.loadAll() }
        .overlay { if aso.loading && aso.stats.isEmpty { ProgressView() } }
    }

    // Where Curion performs best: per country, how many pairs rank and how well.
    private var countryCard: some View {
        let rows: [(ASOCountry, ranked: Int, total: Int, avg: Double?, best: Int?)] = aso.enabledCountries.map { c in
            let s = checked.filter { $0.countryCode == c.code }
            let pos = s.compactMap { $0.isRanked ? $0.currentPosition : nil }
            return (c, pos.count, s.count, pos.isEmpty ? nil : Double(pos.reduce(0, +)) / Double(pos.count), pos.min())
        }
        .sorted { ($0.ranked, -($0.avg ?? 999)) > ($1.ranked, -($1.avg ?? 999)) }

        return CXCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Where Curion performs best").font(CX.heading(17)).foregroundStyle(CX.ink)
                if rows.allSatisfy({ $0.total == 0 }) {
                    Text("No checks yet. Use Refresh (top right) or wait for tonight's run.")
                        .font(.footnote).foregroundStyle(CX.muted)
                }
                ForEach(rows, id: \.0.code) { r in
                    HStack(spacing: 10) {
                        Text(r.0.flag).font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.0.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.ink)
                            Text(r.total == 0 ? "Not checked yet" : "Ranking for \(r.ranked) of \(r.total) keywords")
                                .font(.caption).foregroundStyle(CX.muted)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(r.avg.map { "avg #\(String(format: "%.1f", $0))" } ?? "—")
                                .font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(CX.ink)
                            Text(r.best.map { "best #\($0)" } ?? " ").font(.caption).foregroundStyle(CX.muted)
                        }
                    }
                    ProgressView(value: Double(r.ranked), total: Double(max(r.total, 1))).tint(CX.olive)
                }
            }
        }
    }

    private var moversCard: some View {
        let movers = active.filter { $0.change.isImproving || $0.change.isDeclining }
            .sorted { magnitude($0.change) > magnitude($1.change) }
            .prefix(8)
        return CXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Biggest movers").font(CX.heading(17)).foregroundStyle(CX.ink)
                    Spacer()
                    Button("All rankings", action: openRankings).font(.system(size: 13, weight: .semibold))
                }
                if movers.isEmpty {
                    Text("No movement yet — changes appear once a keyword has two days of checks.")
                        .font(.footnote).foregroundStyle(CX.muted)
                }
                ForEach(Array(movers)) { s in
                    NavigationLink { ASOKeywordDetailView(aso: aso, keywordId: s.keywordId) } label: {
                        HStack {
                            ASOCountryTag(code: s.countryCode)
                            Text(s.keyword).font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.ink).lineLimit(1)
                            Spacer()
                            ASOPositionText(status: s.currentStatus, position: s.currentPosition, short: true, size: 15)
                            ASOChangeBadge(movement: s.change, compact: true)
                        }
                    }
                }
            }
        }
    }

    private var lastRunCard: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Data collection").font(CX.heading(17)).foregroundStyle(CX.ink)
                    Spacer()
                    NavigationLink("Run log") { ASORunLogView(aso: aso) }.font(.system(size: 13, weight: .semibold))
                }
                if let run = aso.runs.first {
                    Text("Last run \(ASOFormat.relative(run.startedAt)) · \(run.trigger) · \(run.status)")
                        .font(.subheadline).foregroundStyle(CX.ink)
                    Text("\(run.checksRanked) ranked · \(run.checksNotFound) not found · \(run.checksFailed) failed")
                        .font(.caption).foregroundStyle(CX.muted)
                } else {
                    Text("No runs yet.").font(.subheadline).foregroundStyle(CX.muted)
                }
                Text("Scheduled daily between 02:00 and 06:00 UTC. Only pairs not yet checked that day are requested.")
                    .font(.caption).foregroundStyle(CX.muted)
            }
        }
    }

    private func errorCard(_ e: String) -> some View {
        Label(e, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote.weight(.semibold)).foregroundStyle(CX.tomato)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(CX.orangeSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func magnitude(_ m: ASOMovement) -> Int {
        switch m { case .up(let n), .down(let n): return n; case .entered, .dropped: return 200; default: return 0 }
    }
}

// MARK: - Rankings table

struct ASORankingsView: View {
    @ObservedObject var aso: ASOService
    @State private var search = ""
    @State private var country: String? = nil
    @State private var categoryId: String? = nil
    @State private var showDisabled = false

    enum Sort: String, CaseIterable { case keyword = "Keyword", position = "Position", change = "Change", checked = "Last checked" }
    @State private var sort: Sort = .keyword

    private var rows: [ASOStat] {
        aso.stats
            .filter { showDisabled || ($0.enabled && $0.countryEnabled) }
            .filter { country == nil || $0.countryCode == country }
            .filter { categoryId == nil || $0.categoryId == categoryId }
            .filter { search.trimmed.isEmpty || $0.keyword.localizedCaseInsensitiveContains(search.trimmed) }
            .sorted(by: sorter)
    }

    private func sorter(_ a: ASOStat, _ b: ASOStat) -> Bool {
        switch sort {
        case .keyword: return (a.keyword, a.countryCode) < (b.keyword, b.countryCode)
        case .position: return (a.currentPosition ?? 999) < (b.currentPosition ?? 999)
        case .change: return delta(a) > delta(b)
        case .checked: return (a.currentCheckedAt ?? "") > (b.currentCheckedAt ?? "")
        }
    }
    private func delta(_ s: ASOStat) -> Int {
        switch s.change { case .up(let n): return n; case .down(let n): return -n; case .entered: return 201; case .dropped: return -201; default: return 0 }
    }

    var body: some View {
        List {
            Section {
                ASORefreshBanner(aso: aso).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                filters
            }
            Section {
                if rows.isEmpty {
                    Text(aso.stats.isEmpty ? "No keywords yet — add some under Manage." : "No keywords match these filters.")
                        .foregroundStyle(CX.muted)
                }
                ForEach(rows) { s in
                    NavigationLink { ASOKeywordDetailView(aso: aso, keywordId: s.keywordId, initialCountry: s.countryCode) } label: {
                        ASORankingRow(stat: s)
                    }
                    .swipeActions(edge: .trailing) {
                        Button { Task { await aso.refreshNow(keywordId: s.keywordId, countryCode: s.countryCode) } } label: {
                            Label("Check now", systemImage: "arrow.clockwise")
                        }.tint(CX.blue)
                    }
                }
            } header: {
                Text("\(rows.count) result\(rows.count == 1 ? "" : "s")")
            } footer: {
                ASODisclaimer()
            }
        }
        .searchable(text: $search, prompt: "Search keywords")
        .refreshable { await aso.loadAll() }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Button("All countries") { country = nil }
                    ForEach(aso.countries) { c in Button("\(c.flag) \(c.name)") { country = c.code } }
                } label: { chip(country.map { "\(ASOFormat.flag($0)) \($0.uppercased())" } ?? "All countries", active: country != nil) }

                Menu {
                    Button("All categories") { categoryId = nil }
                    ForEach(aso.categories) { c in Button(c.name) { categoryId = c.id } }
                } label: { chip(aso.category(categoryId)?.name ?? "All categories", active: categoryId != nil) }

                Menu {
                    Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) } }
                } label: { chip("Sort: \(sort.rawValue)", active: false) }

                Button { showDisabled.toggle() } label: { chip("Show disabled", active: showDisabled) }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(_ text: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(text).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .foregroundStyle(active ? CX.onCta : CX.ink)
        .background(active ? CX.cta : CX.sandLight, in: Capsule())
    }
}

struct ASORankingRow: View {
    let stat: ASOStat
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(stat.keyword).font(.system(size: 16, weight: .semibold)).foregroundStyle(CX.ink).lineLimit(1)
                    if !stat.enabled { Text("Paused").font(.caption2.bold()).foregroundStyle(CX.muted) }
                }
                HStack(spacing: 6) {
                    ASOCountryTag(code: stat.countryCode)
                    if let c = stat.categoryName { Text(c).font(.caption).foregroundStyle(CX.muted).lineLimit(1) }
                }
                HStack(spacing: 4) {
                    if stat.lastAttemptFailed {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(CX.mustard)
                    }
                    Text("Checked \(ASOFormat.relative(stat.currentCheckedAt))").font(.caption2).foregroundStyle(CX.muted)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                ASOPositionText(status: stat.currentStatus, position: stat.currentPosition, short: true, size: 20)
                Text("prev \(ASOFormat.position(stat.previousStatus, stat.previousPosition, short: true))")
                    .font(.caption2).foregroundStyle(CX.muted)
            }
            ASOChangeBadge(movement: stat.change, compact: true).frame(minWidth: 52, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
