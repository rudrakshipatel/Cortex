import SwiftUI
import UIKit

// =============================================================================
// Simulator — the CHART: a tabbed patient record (matching the reference) with
// Treatment · Labs · Exam · Imaging · Timeline. All fed from the live
// Patient State (store.monitor). The Timeline is a single chronological stream
// built server-side from the event history so entries appear in the exact order
// they happened. Separate from the vitals-bar Live Monitor (SimMonitorSheet).
// =============================================================================

struct SimChartSheet: View {
    @ObservedObject var store: SimulatorStore
    @State private var tab = "Treatment"

    private let tabs: [(String, String)] = [
        ("Treatment", "pills.fill"), ("Labs", "drop.fill"),
        ("Exam", "stethoscope"), ("Imaging", "photo.fill"), ("Timeline", "clock.fill"),
    ]

    var body: some View {
        SimSheetScaffold(title: "Chart") {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tabs, id: \.0) { t in
                            Button { tab = t.0 } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: t.1).font(.system(size: 12, weight: .semibold))
                                    Text(t.0).font(Sim.title(14, .semibold))
                                }
                                .foregroundStyle(tab == t.0 ? .white : Sim.text)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(tab == t.0 ? Sim.accent : Sim.card, in: Capsule())
                                .overlay(Capsule().stroke(tab == t.0 ? .clear : Sim.hair, lineWidth: 1.5))
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 16)
                }.padding(.vertical, 4)
                .onAppear { if store.demoMode && tab == "Treatment" { tab = "Labs" } }

                ScrollView { content.padding(16) }
            }
        }
    }

    // MARK: Tab content
    @ViewBuilder private var content: some View {
        switch tab {
        case "Treatment":    listTab("TREATMENT GIVEN", (store.monitor?.medications ?? []).map { ($0, "", false, false) }, empty: "No treatment given yet.")
        case "Labs":         resultTab(labResults, empty: "No labs resulted yet.")
        case "Exam":         listTab("EXAMINATION", examRows, empty: "No examination performed yet.")
        case "Imaging":      imagingTab
        case "Timeline":     timelineTab
        default:             EmptyView()
        }
    }

    // One chronological stream, ordered by the backend exactly as things happened
    // (so a question asked last shows last — not grouped by type).
    private var timelineTab: some View {
        let entries = store.monitor?.timeline ?? []
        return VStack(alignment: .leading, spacing: 12) {
            if entries.isEmpty { emptyState("Nothing has happened yet.") }
            else {
                let hidden = store.hiddenFindings
                ForEach(entries) { e in
                    timelineRow(e.title, SimPictureFinding.timelineDetail(title: e.title, detail: e.detail, hidden: hidden))
                }
            }
        }
    }

    // Imaging: a result with a stored picture shows the picture first; others show their text.
    private var imagingTab: some View {
        Group {
            if imagingResults.isEmpty { emptyState("No imaging ordered yet.") }
            else {
                VStack(spacing: 0) {
                    ForEach(imagingResults) { r in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(r.name).font(Sim.title(15, .bold)).foregroundStyle(Sim.text)
                                Spacer()
                                if r.imageURL == nil {
                                    Text(r.abnormal || r.critical ? "ABNORMAL" : "NORMAL").font(Sim.mono(9, .bold))
                                        .foregroundStyle(r.critical ? Sim.danger : (r.abnormal ? Sim.warn : Sim.ok))
                                }
                            }
                            if r.imageURL != nil {
                                SimPictureResult(store: store, row: r)
                            } else {
                                Text(r.value).font(Sim.title(14)).foregroundStyle(r.critical ? Sim.danger : (r.abnormal ? Sim.warn : Sim.dim))
                                imagingImage(r)
                            }
                        }.padding(.vertical, 11)
                        Divider().overlay(Sim.hair)
                    }
                }
            }
        }
    }

    @ViewBuilder private func imagingImage(_ r: SimMonitorRow) -> some View {
        // Results without a stored picture: only real abnormal imaging (CT/MRI/X-ray/US) gets
        // an AI illustration — the engine flags those with imageRequired. ECG/labs are then
        // text-only (an image model can't draw a valid 12-lead ECG), so never request one.
        if !r.imageRequired {
            EmptyView()
        } else if let data = store.investigationImages[r.name], let ui = UIImage(data: data) {
            VStack(alignment: .leading, spacing: 4) {
                Image(uiImage: ui).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1))
                Text("AI illustration — not a real scan").font(Sim.mono(9)).foregroundStyle(Sim.faint)
            }
        } else if !store.imageFailed.contains(r.name) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Generating image…").font(Sim.mono(10)).foregroundStyle(Sim.faint)
            }
            .task { await store.imageFor(r.name, result: r.value, prompt: r.imagePrompt) }
        }
    }

    // MARK: Reusable
    private func resultTab(_ rows: [SimMonitorRow], empty: String) -> some View {
        Group {
            if rows.isEmpty { emptyState(empty) }
            else {
                VStack(spacing: 0) {
                    ForEach(rows) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(r.name).font(Sim.title(15, .bold)).foregroundStyle(Sim.text)
                                Spacer()
                                Text(r.abnormal || r.critical ? "ABNORMAL" : "NORMAL").font(Sim.mono(9, .bold))
                                    .foregroundStyle(r.critical ? Sim.danger : (r.abnormal ? Sim.warn : Sim.ok))
                            }
                            Text(r.value)
                                .font(Sim.title(14)).foregroundStyle(r.critical ? Sim.danger : (r.abnormal ? Sim.warn : Sim.dim))
                        }.padding(.vertical, 11)
                        Divider().overlay(Sim.hair)
                    }
                }
            }
        }
    }

    private func listTab(_ title: String, _ rows: [(String, String, Bool, Bool)], empty: String) -> some View {
        Group {
            if rows.isEmpty { emptyState(empty) }
            else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1).padding(.bottom, 8)
                    ForEach(rows, id: \.0) { r in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.0).font(Sim.title(15, .bold)).foregroundStyle(Sim.text)
                            if !r.1.isEmpty { Text(r.1).font(Sim.title(13)).foregroundStyle(r.2 ? Sim.warn : Sim.dim) }
                        }.padding(.vertical, 10)
                        Divider().overlay(Sim.hair)
                    }
                }
            }
        }
    }

    private func timelineRow(_ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(Sim.accent).frame(width: 7, height: 7).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Sim.title(14, .bold)).foregroundStyle(Sim.text)
                if !body.isEmpty { Text(body).font(Sim.title(13)).foregroundStyle(Sim.dim).lineLimit(3) }
            }
            Spacer(minLength: 0)
        }
    }
    private func emptyState(_ t: String) -> some View {
        Text(t).font(Sim.title(14)).foregroundStyle(Sim.faint).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 30)
    }

    // MARK: Derived data
    private func classify(_ name: String) -> (cat: String, sub: String) {
        if let it = SIM_ORDER_CATALOG.first(where: { $0.name.lowercased() == name.lowercased() }) { return (it.category, it.sub) }
        let l = name.lowercased()
        if ["x-ray", "ct", "mri", "ultrasound", "echo", "doppler", "scan", "angiogram", "radiograph", "ecg"].contains(where: l.contains) { return ("Imaging", "") }
        if ["culture", "pcr", "swab", "csf", "gram", "serolog"].contains(where: l.contains) { return ("Labs", "Microbiology") }
        return ("Labs", "Chemistry")
    }
    /// Labs vs Imaging — prefer the engine's own category when present (so an
    /// inferred "barium swallow" → xray lands in Imaging), else fall back to the
    /// name heuristic for authored/standard results.
    private func catFor(_ r: SimMonitorRow) -> String {
        if r.imageURL != nil { return "Imaging" }
        switch r.category?.lowercased() {
        case "xray", "ct", "mri", "ultrasound", "ecg": return "Imaging"
        case "bloods", "urine", "micro", "other":      return "Labs"
        default:                                        return classify(r.name).cat
        }
    }
    /// One row per examined system for the Exam tab. A system examined several ways
    /// accumulates both its real finding and "unremarkable" maneuver rows — collapse
    /// to the most informative one (abnormal > any real finding > unremarkable) so
    /// the chart reads like a proper exam record, not a wall of "unremarkable".
    private var examRows: [(String, String, Bool, Bool)] {
        let unremark = "Examination unremarkable"
        var best: [String: SimMonitorRow] = [:]
        var order: [String] = []
        for r in store.monitor?.examFindings ?? [] {
            if best[r.name] == nil { order.append(r.name) }
            let rReal = !r.value.hasPrefix(unremark)
            let eReal = best[r.name].map { !$0.value.hasPrefix(unremark) } ?? false
            if best[r.name] == nil || (r.abnormal && !(best[r.name]?.abnormal ?? false)) || (rReal && !eReal) {
                best[r.name] = r
            }
        }
        return order.compactMap { best[$0] }.map { ($0.name, $0.value, $0.abnormal, false) }
    }

    private var labResults: [SimMonitorRow] {
        (store.monitor?.investigations ?? []).filter { catFor($0) == "Labs" }
    }
    private var imagingResults: [SimMonitorRow] {
        (store.monitor?.investigations ?? []).filter { catFor($0) == "Imaging" }
    }
}
