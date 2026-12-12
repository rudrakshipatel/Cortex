import SwiftUI
import Charts

/// One keyword: position history chart, country comparison, the apps Apple
/// returned alongside Curion, and the raw history.
struct ASOKeywordDetailView: View {
    @ObservedObject var aso: ASOService
    let keywordId: String
    var initialCountry: String? = nil

    @State private var days = 30
    @State private var history: [ASOHistoryPoint] = []
    @State private var latest: [ASOLatest] = []
    @State private var resultsCountry: String = ""
    @State private var hiddenCountries: Set<String> = []
    @State private var loading = false
    @State private var error: String?
    @State private var showEditor = false
    @State private var trackError: String?

    private var keyword: ASOKeyword? { aso.keywords.first { $0.id == keywordId } }
    private var stats: [ASOStat] {
        aso.stats.filter { $0.keywordId == keywordId }
            .sorted { (aso.country($0.countryCode)?.sortOrder ?? 0) < (aso.country($1.countryCode)?.sortOrder ?? 0) }
    }
    private var title: String { keyword?.keyword ?? stats.first?.keyword ?? "Keyword" }

    var body: some View {
        List {
            Section { ASORefreshBanner(aso: aso).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            headerSection
            chartSection
            comparisonSection
            resultsSection
            historySection
            Section { ASODisclaimer() }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { Task { await aso.refreshNow(keywordId: keywordId); await load() } } label: {
                        Label("Check this keyword now", systemImage: "arrow.clockwise")
                    }.disabled(aso.isRefreshing)
                    Button { showEditor = true } label: { Label("Edit keyword", systemImage: "pencil") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showEditor) {
            if let keyword { NavigationStack { ASOKeywordEditor(aso: aso, keyword: keyword) } }
        }
        .task(id: days) { await load() }
        .refreshable { await aso.loadAll(); await load() }
        .alert("Couldn't add competitor", isPresented: Binding(get: { trackError != nil }, set: { if !$0 { trackError = nil } })) {
            Button("OK") {}
        } message: { Text(trackError ?? "") }
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            async let h = aso.history(keywordId: keywordId, days: days)
            async let l = aso.latestResults(keywordId: keywordId)
            (history, latest) = try await (h, l)
            if resultsCountry.isEmpty || !latest.contains(where: { $0.countryCode == resultsCountry }) {
                resultsCountry = initialCountry.flatMap { c in latest.contains { $0.countryCode == c } ? c : nil }
                    ?? latest.first?.countryCode ?? ""
            }
        } catch { self.error = ASOService.message(for: error) }
    }

    // MARK: Header

    private var headerSection: some View {
        Section {
            HStack(spacing: 8) {
                if let cat = aso.category(keyword?.categoryId) {
                    Text(cat.name).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(CX.lavender, in: Capsule()).foregroundStyle(CX.ink)
                }
                Text(keyword?.enabled == false ? "Tracking paused" : "Tracking daily")
                    .font(.caption.weight(.semibold)).foregroundStyle(keyword?.enabled == false ? CX.muted : CX.olive)
                Spacer()
                Text("Checked \(ASOFormat.relative(keyword?.lastCheckedAt))").font(.caption).foregroundStyle(CX.muted)
            }
            if let best = stats.filter({ $0.bestPosition != nil }).min(by: { $0.bestPosition! < $1.bestPosition! }) {
                HStack {
                    Image(systemName: "trophy.fill").foregroundStyle(CX.mustard)
                    Text("Best ever: #\(best.bestPosition!) in \(best.countryName) on \(ASOFormat.shortDay(best.bestCollectedOn))")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(CX.ink)
                }
            }
            if let notes = keyword?.notes, !notes.isEmpty {
                Text(notes).font(.footnote).foregroundStyle(CX.muted)
            }
        }
    }

    // MARK: Chart

    private var plotted: [ASOHistoryPoint] { history.filter { !hiddenCountries.contains($0.countryCode) } }
    private var chartCountries: [String] {
        Array(Set(history.map(\.countryCode)))
            .sorted { (aso.country($0)?.sortOrder ?? 0) < (aso.country($1)?.sortOrder ?? 0) }
    }
    private let palette: [Color] = [CX.tomato, CX.blue, CX.olive, CX.mustard, CX.purple, CX.inkSoft, CX.orangeDark, CX.tealDark]
    private func color(_ code: String) -> Color {
        palette[(chartCountries.firstIndex(of: code) ?? 0) % palette.count]
    }
    private var yMax: Int {
        let worst = plotted.compactMap(\.position).max() ?? 10
        return plotted.contains { $0.status == .notFound } ? 200 : max(10, Int((Double(worst) * 1.15).rounded(.up)))
    }

    private var chartSection: some View {
        Section {
            Picker("Range", selection: $days) {
                Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365)
            }
            .pickerStyle(.segmented)

            if history.isEmpty {
                Text(loading ? "Loading…" : "No history yet for this range.")
                    .font(.footnote).foregroundStyle(CX.muted).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart {
                    ForEach(plotted.filter { $0.status == .ranked }) { p in
                        LineMark(x: .value("Date", p.date, unit: .day),
                                 y: .value("Position", p.position ?? 0),
                                 series: .value("Country", p.countryCode.uppercased()))
                            .foregroundStyle(color(p.countryCode))
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("Date", p.date, unit: .day), y: .value("Position", p.position ?? 0))
                            .foregroundStyle(color(p.countryCode))
                            .symbolSize(18)
                    }
                    ForEach(plotted.filter { $0.status == .notFound }) { p in
                        PointMark(x: .value("Date", p.date, unit: .day), y: .value("Position", 200))
                            .foregroundStyle(color(p.countryCode).opacity(0.6))
                            .symbol(.cross).symbolSize(30)
                    }
                }
                .chartYScale(domain: [yMax, 1])   // #1 at the top
                .chartYAxis {
                    AxisMarks(position: .leading) { v in
                        AxisGridLine(); AxisValueLabel { if let i = v.as(Int.self) { Text("#\(i)") } }
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 220)
                .padding(.vertical, 6)
                .accessibilityLabel("Position history for \(title)")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chartCountries, id: \.self) { c in
                            let hidden = hiddenCountries.contains(c)
                            Button {
                                if hidden { hiddenCountries.remove(c) } else { hiddenCountries.insert(c) }
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(color(c)).frame(width: 8, height: 8)
                                    Text("\(ASOFormat.flag(c)) \(c.uppercased())").font(.system(size: 12, weight: .semibold))
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(CX.sandLight.opacity(hidden ? 0.4 : 1), in: Capsule())
                                .opacity(hidden ? 0.45 : 1)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(hidden ? "Show" : "Hide") \(c.uppercased())")
                        }
                    }
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(CX.tomato) }
        } header: {
            Text("Position over time")
        } footer: {
            Text("Higher is better. ✕ at #200 marks a day Curion wasn't in Apple's top 200 results. Tap a country to show/hide it.")
        }
    }

    // MARK: Country comparison

    private var comparisonSection: some View {
        Section("Country comparison") {
            if stats.isEmpty { Text("Not assigned to any country.").foregroundStyle(CX.muted) }
            ForEach(stats) { s in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(ASOFormat.flag(s.countryCode)) \(s.countryName)").font(.system(size: 15, weight: .semibold))
                        if !s.countryEnabled { Text("Country paused").font(.caption2.bold()).foregroundStyle(CX.muted) }
                        Spacer()
                        ASOPositionText(status: s.currentStatus, position: s.currentPosition, size: 20)
                    }
                    HStack(spacing: 0) {
                        metric("Previous", ASOFormat.position(s.previousStatus, s.previousPosition, short: true), badge: s.change)
                        metric("vs 7 days", nil, badge: s.weekChange)
                        metric("vs 30 days", nil, badge: s.monthChange)
                        metric("Best", s.bestPosition.map { "#\($0)" } ?? "—", badge: nil)
                    }
                    HStack(spacing: 4) {
                        Text("Checked \(ASOFormat.dateTime(s.currentCheckedAt))")
                        if let n = s.currentResultCount { Text("· \(n) results returned") }
                    }
                    .font(.caption2).foregroundStyle(CX.muted)
                    if s.lastAttemptFailed, let e = s.latestError {
                        Label("Last attempt failed: \(e)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2).foregroundStyle(CX.mustard)
                    }
                }
                .padding(.vertical, 4)
                .swipeActions {
                    Button { Task { await aso.refreshNow(keywordId: keywordId, countryCode: s.countryCode); await load() } } label: {
                        Label("Check now", systemImage: "arrow.clockwise")
                    }.tint(CX.blue)
                }
            }
        }
    }

    private func metric(_ label: String, _ value: String?, badge: ASOMovement?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(CX.muted)
            HStack(spacing: 4) {
                if let value { Text(value).font(.system(size: 13, weight: .bold).monospacedDigit()).foregroundStyle(CX.ink) }
                if let badge, value == nil || label == "Previous" { ASOChangeBadge(movement: badge, compact: true) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Apps in the same results

    private var resultsSection: some View {
        let current = latest.first { $0.countryCode == resultsCountry }
        let tracked = Set(aso.competitors.map(\.trackId))
        let curionId = aso.config?.appTrackId
        return Section {
            if latest.count > 1 {
                Picker("Country", selection: $resultsCountry) {
                    ForEach(latest.map(\.countryCode).sorted(), id: \.self) { Text("\(ASOFormat.flag($0)) \($0.uppercased())").tag($0) }
                }
            }
            if let current {
                HStack {
                    Text("Curion").font(.subheadline.weight(.semibold))
                    Spacer()
                    ASOPositionText(status: current.status, position: current.position)
                }
                ForEach(current.topResults) { app in
                    let isCurion = app.id == curionId
                    HStack(spacing: 10) {
                        Text("\(app.p)").font(.system(size: 13, weight: .bold).monospacedDigit())
                            .foregroundStyle(CX.muted).frame(width: 26, alignment: .trailing)
                        ASOAppIcon(url: app.icon, size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name ?? "App \(app.id)").font(.system(size: 14, weight: isCurion ? .bold : .semibold))
                                .foregroundStyle(isCurion ? CX.tomato : CX.ink).lineLimit(1)
                            Text([app.developer, app.ratings.map { "\($0.formatted()) ratings" }].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(CX.muted).lineLimit(1)
                        }
                        Spacer()
                        if isCurion {
                            Text("Curion").font(.caption2.bold()).foregroundStyle(CX.tomato)
                        } else if tracked.contains(app.id) {
                            Image(systemName: "binoculars.fill").foregroundStyle(CX.blue).accessibilityLabel("Tracked competitor")
                        } else {
                            Button {
                                Task {
                                    do { try await aso.addCompetitor(trackId: app.id, name: app.name, developer: app.developer, icon: app.icon) }
                                    catch { trackError = ASOService.message(for: error) }
                                }
                            } label: { Text("Track").font(.caption.bold()) }
                            .buttonStyle(.bordered).tint(CX.blue)
                        }
                    }
                }
            } else {
                Text("No successful check yet.").foregroundStyle(CX.muted)
            }
        } header: {
            Text("Apps in the same results")
        } footer: {
            if let current {
                Text("Top \(current.topResults.count) of \(current.resultCount ?? 0) results Apple returned on \(ASOFormat.shortDay(current.collectedOn)). Track an app to follow its position on every keyword.")
            }
        }
    }

    // MARK: Raw history

    private var historySection: some View {
        let rows = history.reversed().prefix(60)
        return Section("Ranking history") {
            if rows.isEmpty { Text("No history yet.").foregroundStyle(CX.muted) }
            ForEach(Array(rows)) { p in
                HStack {
                    Text(ASOFormat.shortDay(p.collectedOn)).font(.system(size: 13, weight: .medium).monospacedDigit())
                        .frame(width: 60, alignment: .leading)
                    ASOCountryTag(code: p.countryCode)
                    Spacer()
                    ASOPositionText(status: p.status, position: p.position, size: 15)
                }
            }
        }
    }
}
