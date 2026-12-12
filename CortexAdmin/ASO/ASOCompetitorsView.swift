import SwiftUI

/// Competitor analysis: tracked competitors vs Curion on each keyword × country
/// (latest check), plus apps discovered in the stored top results.
struct ASOCompetitorsView: View {
    @ObservedObject var aso: ASOService
    @State private var showAdd = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                if aso.competitors.isEmpty {
                    Text("No tracked competitors yet. Add one by App Store ID, or tap Track on an app below.")
                        .font(.footnote).foregroundStyle(CX.muted)
                }
                ForEach(aso.competitors) { c in
                    NavigationLink { ASOCompetitorDetailView(aso: aso, competitor: c) } label: {
                        ASOCompetitorRow(competitor: c, rows: aso.competitorPositions.filter { $0.competitorId == c.id })
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { aso.competitors[$0].id }
                    Task { for id in ids { do { try await aso.deleteCompetitor(id) } catch { self.error = ASOService.message(for: error) } } }
                }
                Button { showAdd = true } label: { Label("Add competitor by App Store ID", systemImage: "plus.circle.fill") }
            } header: {
                Text("Tracked competitors · \(aso.competitors.count)")
            } footer: {
                Text("Positions are recorded for tracked apps on every check (within Apple's 200 results). New competitors appear from the next check onward.")
            }

            Section {
                let list = aso.discovered.filter { !$0.isTracked }
                if list.isEmpty { Text("Appears after the first checks.").foregroundStyle(CX.muted) }
                ForEach(list.prefix(30)) { app in
                    HStack(spacing: 10) {
                        ASOAppIcon(url: app.icon, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name ?? "App \(app.trackId)").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            Text("\(app.keywordCount) keyword\(app.keywordCount == 1 ? "" : "s") · \(app.countries.map { $0.uppercased() }.joined(separator: " ")) · best #\(app.bestPosition ?? 0)")
                                .font(.caption).foregroundStyle(CX.muted).lineLimit(1)
                            Text("ID \(String(app.trackId))").font(.caption2.monospacedDigit()).foregroundStyle(CX.muted)
                        }
                        Spacer()
                        Button {
                            Task {
                                do { try await aso.addCompetitor(trackId: app.trackId, name: app.name, developer: app.developer, icon: app.icon) }
                                catch { self.error = ASOService.message(for: error) }
                            }
                        } label: { Text("Track").font(.caption.bold()) }
                        .buttonStyle(.bordered).tint(CX.blue)
                    }
                }
            } header: {
                Text("Frequently in the same results")
            } footer: {
                Text("Apps found in the top \(25) results of the latest checks, by how often they appear.")
            }

            Section { ASODisclaimer() }
        }
        .refreshable { await aso.loadAll() }
        .sheet(isPresented: $showAdd) { NavigationStack { ASOAddCompetitorSheet(aso: aso) } }
        .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }
}

struct ASOCompetitorRow: View {
    let competitor: ASOCompetitor
    let rows: [ASOCompetitorPosition]

    var body: some View {
        let present = rows.filter { $0.competitorPosition != nil }
        let ahead = rows.filter { $0.competitorAhead == true }.count
        let behind = rows.filter { $0.competitorAhead == false }.count
        HStack(spacing: 10) {
            ASOAppIcon(url: competitor.artworkUrl, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(competitor.displayName).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text("ID \(String(competitor.trackId))\(competitor.developer.map { " · \($0)" } ?? "")")
                    .font(.caption2).foregroundStyle(CX.muted).lineLimit(1)
                if rows.isEmpty {
                    Text("Not checked yet").font(.caption).foregroundStyle(CX.muted)
                } else {
                    Text("In \(present.count) of \(rows.count) results · \(Set(present.map(\.countryCode)).count) countries")
                        .font(.caption).foregroundStyle(CX.muted)
                }
            }
            Spacer()
            if !rows.isEmpty {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Curion ahead \(behind)").font(.caption2.bold()).foregroundStyle(CX.olive)
                    Text("They're ahead \(ahead)").font(.caption2.bold()).foregroundStyle(CX.tomato)
                }
            }
        }
    }
}

struct ASOCompetitorDetailView: View {
    @ObservedObject var aso: ASOService
    let competitor: ASOCompetitor

    private var rows: [ASOCompetitorPosition] {
        aso.competitorPositions.filter { $0.competitorId == competitor.id }
            .sorted { ($0.keyword, $0.countryCode) < ($1.keyword, $1.countryCode) }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    ASOAppIcon(url: competitor.artworkUrl, size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(competitor.displayName).font(CX.heading(18))
                        if let d = competitor.developer { Text(d).font(.subheadline).foregroundStyle(CX.muted) }
                        Text("App Store ID \(String(competitor.trackId))").font(.caption.monospacedDigit()).foregroundStyle(CX.muted)
                    }
                }
                if let s = competitor.storeUrl, let url = URL(string: s) {
                    Link(destination: url) { Label("Open in App Store", systemImage: "arrow.up.right.square") }
                }
                if let n = competitor.notes, !n.isEmpty { Text(n).font(.footnote).foregroundStyle(CX.muted) }
            }

            let present = rows.filter { $0.competitorPosition != nil }
            Section("Where it appears") {
                LabeledContent("Countries", value: Set(present.map(\.countryCode)).sorted().map { $0.uppercased() }.joined(separator: ", ").ifEmpty("—"))
                LabeledContent("Keywords", value: "\(Set(present.map(\.keywordId)).count) of \(Set(rows.map(\.keywordId)).count)")
                if !present.isEmpty {
                    let avg = Double(present.compactMap(\.competitorPosition).reduce(0, +)) / Double(present.count)
                    LabeledContent("Average position", value: String(format: "#%.1f", avg))
                }
            }

            Section {
                if rows.isEmpty { Text("Not checked yet — appears after the next check.").foregroundStyle(CX.muted) }
                ForEach(rows) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.keyword).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            ASOCountryTag(code: r.countryCode)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Them \(r.competitorPosition.map { "#\($0)" } ?? "NF")")
                                .font(.system(size: 13, weight: .bold).monospacedDigit())
                            Text("Curion \(ASOFormat.position(r.curionStatus, r.curionPosition, short: true))")
                                .font(.system(size: 13, weight: .bold).monospacedDigit()).foregroundStyle(CX.tomato)
                        }
                        Image(systemName: r.competitorAhead == true ? "arrow.up.circle.fill"
                                          : r.competitorAhead == false ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(r.competitorAhead == true ? CX.tomato : r.competitorAhead == false ? CX.olive : CX.slate)
                            .accessibilityLabel(r.competitorAhead == true ? "Competitor ahead" : r.competitorAhead == false ? "Curion ahead" : "Neither listed")
                    }
                }
            } header: {
                Text("Head-to-head (latest check)")
            } footer: {
                Text("NF = not in Apple's top 200 results for that search.")
            }
        }
        .navigationTitle(competitor.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ASOAddCompetitorSheet: View {
    @ObservedObject var aso: ASOService
    @Environment(\.dismiss) private var dismiss
    @State private var idText = ""
    @State private var notes = ""
    @State private var saving = false
    @State private var error: String?

    /// Accepts "1234567890", "id1234567890" or a full apps.apple.com link.
    private var trackId: Int64? {
        let t = idText.trimmed
        if let r = t.range(of: "id(\\d{5,})", options: .regularExpression) {
            return Int64(t[r].dropFirst(2))
        }
        return Int64(t.filter(\.isNumber)).flatMap { t.allSatisfy(\.isNumber) ? $0 : nil }
    }

    var body: some View {
        Form {
            Section {
                TextField("App Store ID or link", text: $idText)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Notes (optional)", text: $notes, axis: .vertical)
            } footer: {
                Text("e.g. 645948529 or https://apps.apple.com/app/id645948529. The name and icon fill in automatically when the app appears in a check.")
            }
            if let error { Section { Text(error).foregroundStyle(CX.tomato).font(.footnote) } }
        }
        .navigationTitle("Add competitor")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    guard let id = trackId else { return }
                    if id == aso.config?.appTrackId { error = "That's Curion's own App Store ID."; return }
                    saving = true
                    Task {
                        do { try await aso.addCompetitor(trackId: id, notes: notes); dismiss() }
                        catch { self.error = ASOService.message(for: error) }
                        saving = false
                    }
                }
                .disabled(trackId == nil || saving)
            }
        }
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
