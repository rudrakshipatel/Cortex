import SwiftUI

// =============================================================================
// AMC exam mode — Me tab: the Exam mode row + settings sheet (toggle, exam
// picker with PLAB "coming soon", exam month), and AMC Insights.
// =============================================================================

/// Me ▸ settings row: "Exam mode   AMC · On  ›".
struct ExamModeRow: View {
    @EnvironmentObject var app: AppState
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 12) {
                Text("Exam mode").font(CX.heading(17)).foregroundStyle(CX.ink)
                Spacer(minLength: 12)
                Text(app.examMode.on ? "\(app.examMode.exam == ExamModeState.amc ? "AMC" : app.examMode.exam) · On" : "Off")
                    .font(CX.body(16)).foregroundStyle(CX.muted)
                Image(systemName: "chevron.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.ink)
            }
            .padding(.vertical, 19)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(CX.divider).frame(height: 1) }
        }
        .buttonStyle(PressStyle())
        .sheet(isPresented: $open) { ExamModeSheet().presentationDetents([.large]) }
    }
}

struct ExamModeSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var on = false
    @State private var month = Date()
    @State private var hasMonth = false
    @State private var showPro = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        DoctorFigure("Doctor_Idea", height: 120)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Exam mode").font(CX.title(26)).foregroundStyle(CX.ink)
                            Text("The whole app switches to your exam: exam-style stations, exam marking and separate progress. Try one station free; the full station bank is part of Curion Pro.")
                                .font(CX.body(14)).foregroundStyle(CX.navySoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    CXCard {
                        HStack {
                            Text("Exam mode").font(CX.heading(17)).foregroundStyle(CX.ink)
                            Spacer()
                            Toggle("Exam mode", isOn: $on.withToggleFeedback()).labelsHidden()
                                .toggleStyle(CurionSwitchStyle(tint: CX.mustard))
                                // Anyone can switch it on: free players get the free station
                                // (their one free case in the app); everything else is Pro.
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("EXAM").cxKicker(CX.ink.opacity(0.65), size: 10)
                        ForEach(ExamModeState.exams, id: \.name) { e in
                            HStack(spacing: 12) {
                                Image(systemName: e.available ? "checkmark.circle.fill" : "clock")
                                    .foregroundStyle(e.available ? CX.olive : CX.muted)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.name).font(CX.heading(16)).foregroundStyle(e.available ? CX.ink : CX.muted)
                                    Text(e.available ? "Australian Medical Council clinical exam" : "Coming soon")
                                        .font(CX.label(12)).foregroundStyle(CX.muted)
                                }
                                Spacer()
                                if e.available {
                                    Text("SELECTED").cxKicker(CX.onCta, size: 9)
                                        .padding(.horizontal, 8).padding(.vertical, 4).background(CX.cta, in: Capsule())
                                }
                            }
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 16).fill(CX.card))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(CX.hairline))
                            .opacity(e.available ? 1 : 0.7)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("EXAM DATE").cxKicker(CX.ink.opacity(0.65), size: 10)
                        CXCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Toggle("I know my exam month", isOn: $hasMonth).font(CX.body(15)).tint(CX.mustard)
                                if hasMonth {
                                    DatePicker("Month", selection: $month, in: Date()..., displayedComponents: .date)
                                        .font(CX.body(15))
                                }
                            }
                        }
                        Text("Used for “weeks to exam” in Insights.").font(CX.label(12)).foregroundStyle(CX.muted)
                    }
                }
                .padding(20)
            }
            .background(CX.bgTop.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { save(); dismiss() }.font(CX.heading(16)) }
            }
        }
        .sheet(isPresented: $showPro) { GoProSheet() }
        .onAppear {
            on = app.examMode.on
            if let m = app.examMode.month, let d = ExamModeState.monthFormatter.date(from: m) { month = d; hasMonth = true }
        }
    }

    private static var demo: Bool {
        #if DEBUG
        return AMCDemo.on
        #else
        return false
        #endif
    }

    private func save() {
        let m = hasMonth ? ExamModeState.monthFormatter.string(from: month) : nil
        let next = ExamModeState(on: on, exam: ExamModeState.amc, month: m)
        guard next != app.examMode else { return }
        app.examMode = next
        Analytics.capture("exam_mode_changed", ["on": on, "exam": next.exam])
        if !Self.demo { Task { await app.pushProfileNow() } }
    }
}

// MARK: - AMC Insights

struct AMCInsightsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @StateObject private var amc = AMCStore()
    @State private var plan: AMCLearningPlan?
    @State private var planState: AMCPlanState = .idle
    @State private var planGen = 0

    private var marked: [AMCAttempt] { amc.marked }
    private var rated: [AMCRatedStation] { marked.compactMap(AMCRatedStation.init) }
    private var bestByStation: [String: Int] {
        var b: [String: Int] = [:]
        for a in marked { if let g = a.globalRating { b[a.stationId] = max(b[a.stationId] ?? 0, g) } }
        return b
    }
    private var results: [AMCResult] {
        marked.compactMap { a in a.result.flatMap { AMCResult($0, globalRating: a.globalRating, passed: a.passed) } }
    }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    hero
                    statTiles
                    if results.isEmpty {
                        EmptyStateCard(title: "No marked stations yet",
                                       body: "Finish an AMC station and your domain scores, pass rate and examiner feedback build up here.")
                    } else {
                        AMCRatingTiles(stations: rated)
                        AMCLearningPlanSection(stats: AMCInsightsMath.domains(rated), plan: plan, state: planState,
                                               markedCount: rated.count, stations: amc.stations, best: bestByStation,
                                               amc: amc, retry: { planGen += 1 })
                        history
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 30)
            }
        }
        .navigationTitle("AMC Insights").navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.light, for: .navigationBar)
        .hidesCortexTabBar()
        .task {
            await amc.loadAttempts()
            if amc.stations.isEmpty { await amc.load() }
        }
        .task(id: "\(marked.count)-\(planGen)") { await loadPlan() }
        .refreshable { await amc.loadAttempts(); planGen += 1 }
        // A recommended station opened from here plays here too.
        .fullScreenCover(isPresented: Binding(
            get: { amc.session != nil },
            set: { if !$0 { amc.close() } })) {
            if let s = amc.session {
                AMCStationView(session: s, onClose: { amc.close() })
                    .environmentObject(app).environmentObject(sb)
                    .trackScreen("AMC Station")
            }
        }
    }

    /// The saved plan first (instant); then, if a station was marked since, a
    /// rebuild (Pro, charged in credits). Another build already running → wait.
    private func loadPlan() async {
        guard !marked.isEmpty else { return }
        #if DEBUG
        if AMCDemo.on { plan = AMCDemo.learningPlan; planState = AMCDemo.planState; return }
        #endif
        let saved = await sb.amcInsights(build: false)
        if let p = saved.plan { plan = p }
        if saved.current { planState = .idle; return }
        guard app.isPro else { planState = .proLocked; return }
        planState = .building
        for _ in 0..<50 {
            let r = await sb.amcInsights(build: true)
            if Task.isCancelled { return }
            if r.proRequired { planState = .proLocked; return }
            if r.outOfCredits { planState = .outOfCredits; return }
            if let e = r.error { planState = .failed(e); return }
            if r.current, let p = r.plan { plan = p; planState = .idle; return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)   // another build is running
        }
        planState = .failed("Your learning plan is taking longer than usual. Pull down to try again.")
    }

    private var hero: some View {
        CXToneCard(tone: .ink) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("AMC CLINICAL").cxKicker(CXTone.ink.sub, size: 10)
                    Text("Your exam progress").font(CX.title(26)).foregroundStyle(CXTone.ink.text)
                    Text("Marked like the AMC: domains 1–7, key steps and a global rating. Pass is 4.")
                        .font(CX.body(14)).foregroundStyle(CXTone.ink.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                DoctorTyping(height: 110)
            }
        }
    }

    private var passRate: Int? {
        guard !marked.isEmpty else { return nil }
        return Int((Double(marked.filter { $0.passed == true }.count) / Double(marked.count) * 100).rounded())
    }

    private var statTiles: some View {
        HStack(spacing: 10) {
            tile("PASS RATE", passRate.map { "\($0)%" } ?? "–", CX.olive)
            tile("STATIONS", "\(marked.count)", CX.blue)
            tile("WEEKS TO EXAM", app.examMode.weeksToExam.map { "\($0)" } ?? "–", CX.tomato)
        }
    }

    private func tile(_ k: String, _ v: String, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(k).cxKicker(.white.opacity(0.8), size: 9).lineLimit(1).minimumScaleFactor(0.7)
            Text(v).font(CX.serif(28, .bold)).foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(c))
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("YOUR STATIONS").cxKicker(CX.ink.opacity(0.65), size: 10)
            ForEach(marked, id: \.id) { a in
                NavigationLink {
                    if let raw = a.result, let r = AMCResult(raw, globalRating: a.globalRating, passed: a.passed) {
                        AMCResultView(result: r, attemptId: AMCPreview.on ? nil : a.id).navigationTitle("Result").navigationBarTitleDisplayMode(.inline)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Text(a.passed == true ? "PASS" : "FAIL").font(CX.label(11)).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(a.passed == true ? CX.olive : CX.tomato))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.stationTitle).font(CX.heading(15)).foregroundStyle(CX.ink).lineLimit(1)
                            Text("\(a.discipline.label) · global \(a.globalRating ?? 0)/7").font(CX.label(12)).foregroundStyle(CX.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(CX.muted)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 16).fill(CX.card))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(CX.hairline))
                }
                .buttonStyle(PressStyle())
            }
        }
    }
}
