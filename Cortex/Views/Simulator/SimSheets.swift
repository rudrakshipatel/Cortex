import SwiftUI

// =============================================================================
// Simulator — immersive sheets: Transcript, Chart, ACT (examine / order / treat
// / diagnose) and the Debrief. All dark, self-contained (Sim.* palette).
// =============================================================================

// MARK: - Transcript

struct SimTranscriptSheet: View {
    @ObservedObject var store: SimulatorStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SimSheetScaffold(title: "Transcript") {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(store.transcript) { line in
                        HStack {
                            if line.speaker == .doctor { Spacer(minLength: 40) }
                            Text(line.text).font(Sim.title(14)).foregroundStyle(Sim.text)
                                .padding(.horizontal, 13).padding(.vertical, 9)
                                .background(line.speaker == .doctor ? Sim.green.opacity(0.18) : Sim.glass2,
                                            in: RoundedRectangle(cornerRadius: 14))
                            if line.speaker == .patient { Spacer(minLength: 40) }
                        }
                    }
                    if store.transcript.isEmpty {
                        Text("No conversation yet.").font(Sim.mono(12)).foregroundStyle(Sim.faint).padding(.top, 40)
                    }
                }.padding(16)
            }
        }
    }
}

// MARK: - Chart / monitor

struct SimMonitorSheet: View {
    @ObservedObject var store: SimulatorStore
    var body: some View {
        SimSheetScaffold(title: "Monitor") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let m = store.monitor {
                        // Animated ICU live monitor.
                        VStack(alignment: .leading, spacing: 10) {
                            Text("LIVE MONITOR").font(Sim.mono(10, .semibold)).foregroundStyle(Sim.faint).tracking(1.5)
                            SimLiveMonitor(vitals: m.vitals)
                        }
                    } else {
                        Text("No data yet.").font(Sim.mono(12)).foregroundStyle(Sim.faint)
                    }
                }.padding(16)
            }
        }
    }

    private func chartSection<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Sim.mono(10, .semibold)).foregroundStyle(Sim.faint).tracking(1.5)
            SimGlass { VStack(alignment: .leading, spacing: 8) { content() }.frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
    private func monitorRow(_ name: String, _ value: String, abnormal: Bool = false, critical: Bool = false) -> some View {
        HStack(alignment: .top) {
            Text(name).font(Sim.title(14, .medium)).foregroundStyle(Sim.dim).frame(width: 120, alignment: .leading)
            Text(value).font(Sim.title(14)).foregroundStyle(critical ? Sim.red : (abnormal ? Sim.amber : Sim.text))
            Spacer(minLength: 0)
        }
    }
}

struct SimVitalsRow: View {
    let vitals: SimVitals
    var body: some View {
        HStack(spacing: 0) {
            SimVitalChip(label: "HR", value: vitals.hr.map(String.init), status: SimVitalRules.hr(vitals.hr))
            SimVitalChip(label: "BP", value: vitals.bp, status: SimVitalRules.sbp(vitals.sbp))
            SimVitalChip(label: "SPO₂", value: vitals.spo2.map(String.init), status: SimVitalRules.spo2(vitals.spo2))
            SimVitalChip(label: "RR", value: vitals.rr.map(String.init), status: SimVitalRules.rr(vitals.rr))
            SimVitalChip(label: "T°", value: vitals.tempC.map { String(format: "%.1f", $0) }, status: SimVitalRules.temp(vitals.tempC))
        }
    }
}

// MARK: - ACT hub ("Clinical Moves")

struct SimActSheet: View {
    @ObservedObject var store: SimulatorStore
    /// The in-encounter walkthrough (steps 7–8 live here). nil outside the tour.
    var walkthrough: SimWalkthrough? = nil
    @State private var showDrVix = false

    var body: some View {
        NavigationStack {
            ZStack {
                Sim.background
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("CLINICAL MOVES").font(Sim.mono(11, .bold)).foregroundStyle(Sim.faint).tracking(1.5)

                        // 6-card grid — the full set of clinical moves (one tour target).
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            moveCard(tone: 0, "Examine", "stethoscope", "Hands on the patient") { SimExamineView(store: store) }
                            moveCard(tone: 1, "Order", "cross.case.fill", "Labs · imaging · drugs") { SimOrderView(store: store) }
                            moveCard(tone: 2, "Initial Treatment", "syringe.fill", "Stabilise the patient now") { SimInitialTreatmentView(store: store) }
                            moveCard(tone: 3, "Refer", "arrow.triangle.branch", "Loop in specialist team(s)") { SimReferView(store: store) }
                            moveCard(tone: 4, "Discharge", "figure.walk.departure", "Send home — close the case") { SimDischargeView(store: store) }
                            moveCard(tone: 1, "Transfer", "arrow.up.forward.square.fill", "Critical patient → a unit (not discharge)") { SimTransferView(store: store) }
                        }
                        .simTourTarget(.clinicalMoves)
                        .simTourScrollID(.clinicalMoves)

                        // Stuck? Ask Dr. Vix, the mentor.
                        VStack(alignment: .leading, spacing: 10) {
                            Label("STUCK?", systemImage: "graduationcap").font(Sim.mono(11, .bold)).foregroundStyle(Sim.faint).tracking(1)
                            Button { showDrVix = true } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "stethoscope").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                                        .frame(width: 40, height: 40).background(Sim.accent, in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Ask Dr. Vix").font(Sim.title(17, .semibold)).foregroundStyle(Sim.text)
                                        Text("What to do next · what you're missing").font(Sim.mono(11)).foregroundStyle(Sim.faint)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.right").foregroundStyle(Sim.faint)
                                }
                                .padding(14)
                                .background(Sim.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(CX.ink, lineWidth: 1.5))
                            }.buttonStyle(.plain)
                            .simTourTarget(.askDrVix)
                            Text("Dr. Vix is your mentor — ask anything and get guided with questions and next steps. Leaning on the mentor costs a few points; your own decisions score higher.")
                                .font(Sim.mono(11)).foregroundStyle(Sim.faint)
                        }
                        .simTourScrollID(.askDrVix)
                    }.padding(16)
                }
                .background {
                    if let walkthrough { SimTourScrollProxy(tour: walkthrough, proxy: proxy, owns: [.clinicalMoves, .askDrVix]) }
                }
                }
            }
            .navigationTitle("Perform").navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.light, for: .navigationBar)
            .sheet(isPresented: $showDrVix) { SimDrVixSheet(store: store) }
            // Don't let a swipe dismiss the sheet mid-walkthrough (step 7→8).
            .interactiveDismissDisabled(walkthrough?.isActive == true)
            .simWalkthroughHostIfPresent(walkthrough, host: .perform)
        }
    }


    /// A coloured print tile per clinical move (rotating Curion tones), with
    /// the move's icon in a white disc and a serif title.
    private func moveCard<D: View>(tone: Int, _ title: String, _ icon: String, _ sub: String, @ViewBuilder dest: @escaping () -> D) -> some View {
        let t = CXTone.at(tone)
        return NavigationLink { dest() } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(t.fill == CX.ink ? CX.ink : t.fill)
                        .frame(width: 44, height: 44).background(Circle().fill(Color.white))
                    Spacer()
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(t.discIcon)
                        .frame(width: 28, height: 28).background(Circle().fill(t.disc))
                }
                Spacer(minLength: 6)
                Text(title).font(Sim.title(20, .semibold)).foregroundStyle(t.text)
                    .lineLimit(2).minimumScaleFactor(0.8)
                Text(sub).font(.system(size: 12, weight: .medium)).foregroundStyle(t.sub).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
            .padding(16)
            .cxTile(t.fill, pattern: t.pattern, corner: 22)
            .shadow(color: CX.ink.opacity(0.10), radius: 8, y: 4)
        }.buttonStyle(PressStyle())
    }
}

// MARK: - Dr. Vix (the mentor)
//
// The in-case mentor. The student can ask anything ("what should I do next?",
// "what am I missing?") and Dr. Vix guides them Socratically (via the tutor
// agent). Using the mentor costs points — the exchange lives in store.mentorChat.

struct SimDrVixSheet: View {
    @ObservedObject var store: SimulatorStore
    @State private var draft = ""
    private let quick = ["What should I do next?",
                         "What's the most dangerous diagnosis to rule out?",
                         "What am I missing?",
                         "Which test should I order?"]

    var body: some View {
        SimSheetScaffold(title: "Dr. Vix") {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            header
                            ForEach(store.mentorChat) { bubble($0) }
                            if store.busy {
                                HStack(spacing: 8) { ProgressView().tint(Sim.accent)
                                    Text("Dr. Vix is thinking…").font(Sim.mono(11)).foregroundStyle(Sim.faint) }
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }.padding(16)
                    }
                    .onChange(of: store.mentorChat.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
                composer
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                DrVix(pose: .idea, size: 40)
                    .frame(width: 52, height: 52).background(CX.mustard, in: Circle())
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text("Dr. Vix").font(Sim.title(20, .semibold)).foregroundStyle(Sim.text)
                    Text("Your clinical mentor").font(Sim.mono(10)).foregroundStyle(Sim.faint)
                }
            }
            if store.mentorChat.isEmpty {
                Text("Stuck? Ask me anything about this case — what to do next, what you might be missing, or which test makes sense. I'll point you in the right direction.")
                    .font(Sim.title(14)).foregroundStyle(Sim.dim)
                SimFlowLayout(spacing: 8) {
                    ForEach(quick, id: \.self) { q in SimChip(text: q, selected: false) { ask(q) } }
                }
            }
        }
    }

    private func bubble(_ line: SimMentorLine) -> some View {
        HStack {
            if !line.fromMentor { Spacer(minLength: 40) }
            Text(line.text).font(CX.body(15)).foregroundStyle(line.fromMentor ? CX.ink : CX.cream)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background {
                    if line.fromMentor {
                        CXTileBackground(color: CX.mustard, pattern: .hatch, corner: 18)
                    } else {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CX.ink)
                    }
                }
                .frame(maxWidth: .infinity, alignment: line.fromMentor ? .leading : .trailing)
            if line.fromMentor { Spacer(minLength: 40) }
        }
    }

    // Type-only: the mentor is asked by typing and answers in text (no mic, no speech).
    private var composer: some View {
        HStack(spacing: 10) {
            TextField("", text: $draft, prompt: Text("Ask Dr. Vix…").foregroundColor(Sim.faint), axis: .vertical)
                .font(CX.body(15)).foregroundStyle(Sim.text).tint(CX.ink)
                .textFieldStyle(.plain).padding(.horizontal, 16).padding(.vertical, 12)
                .background(Sim.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.ink, lineWidth: 1.5))
                .onSubmit { ask(draft) }
            Button { ask(draft) } label: {
                let empty = draft.trimmingCharacters(in: .whitespaces).isEmpty || store.busy
                Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                    .foregroundStyle(CX.cream)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(CX.ink.opacity(empty ? 0.35 : 1)))
            }.buttonStyle(.plain).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)
        }.padding(.horizontal, 16).padding(.bottom, 12).padding(.top, 6)
    }

    private func ask(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        draft = ""
        Task { await store.askDrVix(t) }
    }
}

// MARK: - Initial Treatment (acute stabilisation)
//
// Everything you can GIVE to stabilise the patient now — drugs, antibiotics,
// supportive care, monitoring and procedures — browsed by category. Long-term
// therapy is decided later in Discharge. Tapping an item opens the infusion
// form pre-filled; "Custom drug / infusion" is a free entry.

struct SimInitialTreatmentView: View {
    @ObservedObject var store: SimulatorStore
    @State private var category = "Medications"
    @State private var query = ""

    private var items: [SimOrderItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return SIM_ORDER_CATALOG.filter { it in
            guard SIM_TREATMENT_CATEGORIES.contains(it.category) else { return false }
            if !q.isEmpty { return it.name.lowercased().contains(q) || it.subtitle.lowercased().contains(q) }
            return it.category == category
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        SimActList(title: "Initial Treatment") {
            Text("Give what's needed to STABILISE the patient now. Long-term medications are prescribed later, in Discharge, once you've made the diagnosis.")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(CX.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14).padding(.vertical, 4)
                .overlay(alignment: .leading) { Capsule().fill(CX.mustard).frame(width: 4) }

            NavigationLink { SimTreatView(store: store) } label: {
                HStack(spacing: 12) {
                    SimToneIcon(icon: "syringe.fill", tone: .tomato)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Custom drug / infusion").font(.system(size: 17, weight: .semibold)).foregroundStyle(CX.ink)
                        Text("Dose · route · frequency").font(.system(size: 13, weight: .medium)).foregroundStyle(CXTone.tomato.deep)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(CXTone.tomato.deep)
                }
                .padding(14)
                .simOutlinedCard(.tomato)
            }.buttonStyle(.plain)

            // Search
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(CX.blue)
                TextField("", text: $query, prompt: Text("Search treatments…").foregroundColor(Sim.faint))
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Sim.text).tint(CX.ink).textFieldStyle(.plain)
            }
            .padding(13).background(CX.paper, in: Capsule()).overlay(Capsule().stroke(CX.blue, lineWidth: 2))

            // Category chips
            if query.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(SIM_TREATMENT_CATEGORIES.enumerated()), id: \.element) { i, c in
                            SimToneChip(text: c, tone: CXTone.at(i + 2), selected: category == c) { category = c }
                        }
                    }.padding(.vertical, 2)
                }
            }

            // Generic catalog only — the case's own treatment options are NEVER
            // listed here (that would reveal the answer). The player gives any drug
            // from the standard catalog, or types one via "Custom drug / infusion".
            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                let t = CXTone.at(i + 3)
                NavigationLink { SimTreatView(store: store, presetDrug: it.name) } label: {
                    HStack(spacing: 12) {
                        SimToneIcon(icon: it.isDrug ? "pills.fill" : "cross.case.fill", tone: t, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(CX.ink)
                            Text(it.subtitle).font(.system(size: 13, weight: .medium)).foregroundStyle(t.deep)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(t.deep)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .simOutlinedCard(t)
                }.buttonStyle(.plain)
            }
        }
    }
}

// SimDischargeView now lives in SimDischarge.swift (the discharge-summary wizard).
private struct _SimDischargePlaceholder {
}

// MARK: - Order tests

// SimOrderView now lives in SimOrderCatalog.swift (the full "Place Orders" catalog).

// MARK: - Diagnose

struct SimDiagnoseView: View {
    @ObservedObject var store: SimulatorStore
    @Environment(\.dismiss) private var dismiss
    @State private var custom = ""
    var body: some View {
        SimActList(title: "Diagnosis") {
            ForEach(store.activeCase?.menus.diagnosis ?? [], id: \.self) { dx in
                Button { Task { await store.submitDiagnosis(dx); dismiss() } } label: {
                    HStack {
                        Text(dx).font(Sim.title(15)).foregroundStyle(Sim.text)
                        Spacer()
                        if store.diagnosisChoice == dx {
                            Image(systemName: store.diagnosisCorrect == true ? "checkmark.circle.fill" : "circle.fill")
                                .foregroundStyle(store.diagnosisCorrect == true ? Sim.ok : Sim.green)
                        }
                    }
                    .padding(14)
                    .background(Sim.glass, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Sim.hair, lineWidth: 1))
                }.buttonStyle(.plain).disabled(store.busy)
            }
            // Custom free-text diagnosis — commit any diagnosis not in the list.
            VStack(alignment: .leading, spacing: 8) {
                Text("OTHER DIAGNOSIS").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1)
                HStack(spacing: 10) {
                    TextField("", text: $custom, prompt: Text("Type your own diagnosis…").foregroundColor(Sim.faint))
                        .font(Sim.title(15)).foregroundStyle(Sim.text).tint(Sim.accent).textFieldStyle(.plain)
                        .padding(14).background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Sim.hair, lineWidth: 1.5))
                        .onSubmit { commitCustom() }
                    Button { commitCustom() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)).foregroundStyle(Sim.accent)
                    }.buttonStyle(.plain).disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)
                }
            }.padding(.top, 4)
        }
    }

    private func commitCustom() {
        let t = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Task { await store.submitDiagnosis(t); dismiss() }
    }
}

// MARK: - Treat (drug · dose · route · frequency · duration)

struct SimTreatView: View {
    @ObservedObject var store: SimulatorStore
    var presetDrug: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var drug = ""
    @State private var dose = ""
    @State private var route = "IV"
    @State private var freq = "STAT"
    @State private var duration = ""
    @State private var done = false

    private let routes = ["IV", "PO", "IM", "SC", "SL", "NEB", "PR", "Topical", "O2"]
    private let freqs = ["STAT", "OD", "BD", "TDS", "QID", "q4h", "q6h", "q8h", "q12h", "Continuous"]

    var body: some View {
        ZStack {
            Sim.background
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SimGlass {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("READ-BACK").font(Sim.mono(10, .semibold)).foregroundStyle(Sim.faint).tracking(1)
                            Text(readback).font(Sim.title(15)).foregroundStyle(Sim.text)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    field("DRUG") { simInput($drug, "e.g. Aspirin, Ringer lactate") }
                    field("DOSE") { simInput($dose, "e.g. 300 mg, 100 mL/kg") }
                    field("ROUTE") { chipWrap(routes, $route) }
                    field("FREQUENCY") { chipWrap(freqs, $freq) }
                    field("DURATION (OPTIONAL)") { simInput($duration, "e.g. 5 days, until review") }

                    Button { Task { await store.treat(drug: drug, dose: dose, route: route, frequency: freq, duration: duration); done = true } } label: {
                        HStack {
                            if store.busy { ProgressView().tint(.white) }
                            Text(done ? "Order sent ✓" : "Place order").font(Sim.title(16, .semibold)).foregroundStyle(.white)
                        }.frame(maxWidth: .infinity).padding(.vertical, 15)
                        .background(done ? Sim.greenDk : Sim.blue, in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(.plain).disabled(drug.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)

                    if let outcome = treatmentNote { Text(outcome).font(Sim.mono(12)).foregroundStyle(Sim.amber) }
                }.padding(16)
            }
        }
        .navigationTitle("Treat").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.light, for: .navigationBar)
        .onAppear { if drug.isEmpty, let p = presetDrug { drug = p } }
        // Changing the order resets the confirmation, so a second order says "Place order".
        .onChange(of: drug) { _, _ in done = false }
        .onChange(of: dose) { _, _ in done = false }
        .onChange(of: route) { _, _ in done = false }
        .onChange(of: freq) { _, _ in done = false }
        .onChange(of: duration) { _, _ in done = false }
    }

    private var readback: String {
        let parts = [drug, dose, route, freq, duration].filter { !$0.isEmpty }
        return parts.isEmpty ? "Enter a drug to prescribe." : "“\(parts.joined(separator: " · ")) — confirm?”"
    }
    private var treatmentNote: String? { done ? "Recorded. You can continue the case or order more." : nil }

    private func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Sim.mono(10, .semibold)).foregroundStyle(Sim.faint).tracking(1)
            content()
        }
    }
    private func simInput(_ text: Binding<String>, _ prompt: String) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundColor(Sim.faint))
            .font(Sim.title(15)).foregroundStyle(Sim.text).tint(Sim.green).textFieldStyle(.plain).padding(13)
            .background(Sim.glass2, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1))
    }
    private func chipWrap(_ items: [String], _ sel: Binding<String>) -> some View {
        FlowChips(items, selected: sel.wrappedValue) { sel.wrappedValue = $0 }
    }
}

// MARK: - Debrief

struct SimDebriefView: View {
    @ObservedObject var store: SimulatorStore
    @EnvironmentObject var app: AppState
    var onClose: () -> Void

    /// Overall score out of 100.
    private func overall(_ d: SimDebrief) -> Int { store.score?.overall ?? d.overall }
    /// A simulator case passes at its pass mark (20/100); below it the case stays unsolved
    /// and nothing is added to the profile (lifetime total or case count).
    private func passed(_ d: SimDebrief) -> Bool { overall(d) >= AppState.simPassingScore }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let d = store.debrief, let s = store.score {
                    // READY — the scored debrief, laid out like a newspaper report.
                    Group {
                        masthead(d, s)
                        drVix(d)
                        section("Competencies") { competencies(d) }
                        if !d.strengths.isEmpty {
                            section("What You Did Well") { dashList(d.strengths, CXTone.olive.deep) }
                        }
                        if !d.mistakesByCategory.isEmpty {
                            SimDebriefCategorizedSection(title: "Clinical Decisions · Where You Went Wrong", groups: d.mistakesByCategory, color: CX.tomato, icon: "exclamationmark.triangle.fill")
                        }
                        if !d.missedByCategory.isEmpty {
                            SimDebriefCategorizedSection(title: "Missed · Should Have Done", groups: d.missedByCategory, color: CXTone.mustard.deep, icon: "eye.slash.fill")
                        }
                        if !d.idealManagement.isEmpty {
                            section("How To Ideally Manage This Patient") { dashList(d.idealManagement, CXTone.olive.deep) }
                        }
                        guidelinesCard(d)
                    }
                    .transition(.opacity)
                    Button(action: onClose) {
                        Text("Done").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 17)
                            .background(CXTileBackground(color: Color(hex: 0x5B3E8E), pattern: .hatch, corner: 30))
                            .shadow(color: Color(hex: 0x5B3E8E).opacity(0.35), radius: 12, y: 6)
                    }.buttonStyle(PressStyle()).padding(.top, 6)
                } else if store.debrief == nil, store.debriefText != nil {
                    // FAILED — generation finished but produced no scored debrief.
                    SimDebriefErrorView(message: store.debriefText,
                                        onRetry: { Task { await store.finish() } },
                                        onClose: onClose)
                        .transition(.opacity)
                } else {
                    // LOADING — Dr. Vix is reviewing the case.
                    SimDebriefLoadingView(onClose: onClose)
                        .transition(.opacity)
                }
            }.padding(.horizontal, 20).padding(.vertical, 18)
        }
        // Smoothly cross-fade between loading → ready / error.
        .animation(.easeInOut(duration: 0.45), value: store.debrief != nil)
        .animation(.easeInOut(duration: 0.35), value: store.debriefText != nil)
        .onChange(of: store.debrief?.overall) { _, _ in recordResult() }
        .onAppear { recordResult() }
    }

    // Record the result on the player's profile exactly once — and only when the
    // case is passed (score ≥ the pass mark). Simulator cases have no XP of
    // their own: a pass adds its score (out of 100) to the profile's lifetime
    // total and counts as a case, so the Me tab's average score stays a true
    // average of scores. A failed attempt adds nothing and isn't marked solved.
    private func recordResult() {
        guard let d = store.debrief, !store.xpAwarded else { return }
        store.xpAwarded = true
        // Every finished case (passed or not) feeds the Me → Insights chart.
        app.recordCompetencies(competencyResult(d))
        if passed(d) {
            app.award(xp: overall(d))
            app.recordCaseFinished()     // counts toward the Me tab's case count
            if let id = store.activeCase?.id { app.markSimCaseSolved(id) }   // green "solved" tick
        }
        app.noteCaseCompleted()          // one-time Pro paywall after the first case
        app.clearSimInProgress()         // finished — nothing left to resume
    }

    /// The debrief → one case's Insights input (scores, rubric criteria, and the
    /// "went wrong / should have done" points mapped onto the five skills).
    private func competencyResult(_ d: SimDebrief) -> CaseCompetencyResult {
        let byLabel: [String: Competency] = ["History": .history, "Communication": .communication,
                                             "Management": .management, "Investigations": .management,
                                             "Diagnosis": .diagnosis, "Patient Safety": .patientSafety]
        var notes: [Competency: [String]] = [:]
        for group in d.mistakesByCategory + d.missedByCategory {
            if let c = byLabel[group.category] { notes[c, default: []] += group.items }
        }
        return CaseCompetencyResult(
            scores: [.history: d.history, .communication: d.communication, .management: d.management,
                     .diagnosis: d.diagnosis, .patientSafety: d.patientSafety],
            criteria: d.criteria, notes: notes)
    }

    // MARK: Masthead — headline, date line, then Score | Grade columns between rules
    private func masthead(_ d: SimDebrief, _ s: SimScore) -> some View {
        let ok = passed(d)
        return VStack(spacing: 10) {
            Rectangle().fill(CX.ink).frame(height: 3)
            Text("The Case Debrief").font(CX.serif(34, .bold)).foregroundStyle(CX.ink)
                .frame(maxWidth: .infinity)
            HStack {
                Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased()).cxKicker(CX.muted, size: 9)
                Spacer()
                Text((store.activeCase?.specialty ?? "Simulator").uppercased()).cxKicker(CX.muted, size: 9)
            }
            Rectangle().fill(CX.ink).frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
                column("SCORE", "\(s.overall)", "out of 100", scoreColor(s.overall))
                Rectangle().fill(CX.ink).frame(width: 1, height: 78)
                column("GRADE", grade(s.overall),
                       ok ? "Passed" : "Below the pass mark (\(AppState.simPassingScore))",
                       ok ? scoreColor(s.overall) : CX.muted)
            }
            Rectangle().fill(CX.ink).frame(height: 1)
        }
    }

    private func column(_ k: String, _ big: String, _ small: String, _ c: Color) -> some View {
        VStack(spacing: 2) {
            Text(k).cxKicker(CX.muted, size: 9)
            Text(big).font(CX.serif(40, .bold)).foregroundStyle(c)
            Text(small).font(.system(size: 12, weight: .medium)).foregroundStyle(CX.muted)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 6)
    }

    // MARK: Dr. Vix — pull quote
    private func drVix(_ d: SimDebrief) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                DrVix(pose: .idea, size: 40)
                    .frame(width: 52, height: 52).background(CX.mustard, in: Circle())
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text("Dr. Vix").font(CX.serif(22)).foregroundStyle(CX.ink)
                    Text("Your case debrief").font(.system(size: 12, weight: .medium)).foregroundStyle(CX.muted)
                }
                Spacer()
            }
            if !d.narrative.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text("\u{201C}").font(CX.serif(64, .bold)).foregroundStyle(CX.mustard).offset(y: -14)
                    Text(d.narrative).font(CX.serif(17, .medium)).italic().foregroundStyle(CX.ink)
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 4)
                .overlay(alignment: .leading) {
                    Rectangle().fill(CX.mustard).frame(width: 3).padding(.vertical, 6).offset(x: -6)
                }
            }
        }
    }

    // MARK: Sections
    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle().fill(CX.ink).frame(height: 2)
            Text(title).font(CX.serif(23)).foregroundStyle(CX.ink)
                .fixedSize(horizontal: false, vertical: true)
            content()
        }
    }

    private func competencies(_ d: SimDebrief) -> some View {
        let items: [(String, Int)] = [("History taking", d.history), ("Communication", d.communication),
                                      ("Patient safety", d.patientSafety), ("Management", d.management),
                                      ("Diagnosis", d.diagnosis)]
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(items.indices, id: \.self) { i in
                let t = CXTone.at(i)
                VStack(alignment: .leading, spacing: 2) {
                    // Not assessed for this case — show a dash rather than a misleading 0.
                    Text(items[i].1 < 0 ? "—" : "\(items[i].1)").font(CX.serif(28, .bold)).foregroundStyle(t.text)
                    Text(items[i].0.uppercased()).cxKicker(t.sub, size: 9)
                    if items[i].1 < 0 {
                        Text("Not assessed").font(.system(size: 10, weight: .medium)).foregroundStyle(t.sub)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .cxTile(t.fill, pattern: t.pattern, corner: 16)
            }
        }
    }

    private func dashList(_ items: [String], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items, id: \.self) { it in
                HStack(alignment: .top, spacing: 10) {
                    Text("\u{2014}").font(.system(size: 15, weight: .bold)).foregroundStyle(color)
                    Text(it).font(.system(size: 15, weight: .medium)).foregroundStyle(CX.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // Guidelines: just the link(s) the author attached for this case.
    @ViewBuilder private func guidelinesCard(_ d: SimDebrief) -> some View {
        let links = store.activeCase?.guidelines ?? []
        if !links.isEmpty {
            section("Guidelines") {
                ForEach(links, id: \.self) { link in
                    if let u = URL(string: link) {
                        Link(destination: u) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "link").font(.system(size: 13, weight: .bold)).foregroundStyle(CX.tomato).padding(.top, 2)
                                Text(link).font(.system(size: 14, weight: .medium)).foregroundStyle(CXTone.tomato.deep).underline()
                                    .frame(maxWidth: .infinity, alignment: .leading).lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
    }

    private func scoreColor(_ v: Int) -> Color { v >= 70 ? Sim.ok : (v >= 45 ? Sim.amber : Sim.red) }
    /// Score → grade: 80–100 A · 60–79 B · 40–59 C · 30–39 D · 20–29 E · below 20 F.
    private func grade(_ v: Int) -> String {
        switch v {
        case 80...: return "A"
        case 60..<80: return "B"
        case 40..<60: return "C"
        case 30..<40: return "D"
        case 20..<30: return "E"
        default: return "F"
        }
    }
}

/// A collapsible debrief card — tap the header to expand/collapse a long list
/// (used for Clinical decisions and Missed, which can run long).
private struct SimDebriefSection: View {
    let title: String
    let items: [String]
    let color: Color
    let icon: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(title).font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(items.count)").font(Sim.mono(12, .bold)).foregroundStyle(color)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(Sim.faint)
                }
            }.buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items, id: \.self) { it in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(color).padding(.top, 2)
                            Text(it).font(Sim.title(14)).foregroundStyle(Sim.text).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Sim.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Sim.hair, lineWidth: 1))
    }
}

/// Like SimDebriefSection but the items are grouped under clinical-category sub-headings
/// (History / Investigations / Management / Communication / Patient Safety …).
private struct SimDebriefCategorizedSection: View {
    let title: String
    let groups: [(category: String, items: [String])]
    let color: Color
    let icon: String
    @State private var expanded = false

    private var total: Int { groups.reduce(0) { $0 + $1.items.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle().fill(CX.ink).frame(height: 2)
            Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(alignment: .top, spacing: 8) {
                    Text(title).font(CX.serif(23)).foregroundStyle(CX.ink)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(total)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(color))
                        .padding(.top, 4)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(CX.ink)
                        .padding(.top, 7)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups, id: \.category) { g in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(g.category.uppercased()).cxKicker(color, size: 10)
                            ForEach(g.items, id: \.self) { it in
                                HStack(alignment: .top, spacing: 10) {
                                    Text("\u{2014}").font(.system(size: 15, weight: .bold)).foregroundStyle(color)
                                    Text(it).font(.system(size: 15, weight: .medium)).foregroundStyle(CX.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Shared building blocks

/// A sheet with a dark background, a title and a grab handle.
struct SimSheetScaffold<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Sim.background
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(Sim.title(24, .semibold)).foregroundStyle(Sim.text)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.ink)
                            .frame(width: 34, height: 34).background(Sim.glass, in: Circle())
                            .overlay(Circle().stroke(CX.ink, lineWidth: 1.5))
                    }.buttonStyle(.plain)
                }.padding(16)
                content
            }
        }
    }
}

/// An ACT sub-screen wrapper (dark, scrollable, titled).
struct SimActList<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        ZStack {
            Sim.background
            ScrollView { VStack(spacing: 10) { content }.padding(16) }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.light, for: .navigationBar)
    }
}

/// A tappable row that reveals a deterministic result (exam finding / test result).
struct SimRevealRow: View {
    let title: String
    let result: String?
    let busy: Bool
    var action: () async -> Void
    var body: some View {
        Button { Task { await action() } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(Sim.title(15)).foregroundStyle(Sim.text)
                    Spacer()
                    Image(systemName: result == nil ? "plus.circle" : "checkmark.circle.fill")
                        .foregroundStyle(result == nil ? Sim.dim : Sim.ok)
                }
                if let result { Text(result).font(Sim.title(13)).foregroundStyle(Sim.dim) }
            }
            .padding(14)
            .background(Sim.glass, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(result == nil ? Sim.hair : Sim.green.opacity(0.3), lineWidth: 1))
        }.buttonStyle(.plain).disabled(result != nil || busy)
    }
}

/// A simple wrapping chip row (route/frequency/suggestions).
struct FlowChips: View {
    let items: [String]
    var selected: String? = nil
    var onTap: (String) -> Void
    init(_ items: [String], selected: String? = nil, onTap: @escaping (String) -> Void) {
        self.items = items; self.selected = selected; self.onTap = onTap
    }
    var body: some View {
        SimFlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { it in
                SimChip(text: it, selected: selected == it) { onTap(it) }
            }
        }
    }
}

/// Minimal flow layout that wraps chips onto multiple lines.
struct SimFlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW { x = 0; y += lineH + spacing; lineH = 0 }
            x += sz.width + spacing; lineH = max(lineH, sz.height)
        }
        return CGSize(width: maxW == .infinity ? x : maxW, height: y + lineH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX { x = bounds.minX; y += lineH + spacing; lineH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; lineH = max(lineH, sz.height)
        }
    }
}

// MARK: - Debrief loading experience ("Dr. Vix at work")
//
// Replaces the bare spinner while the backend scores the case (~5–10s). A warm,
// on-brand scene: Dr. Vix (thinking) in a soft pulsing halo, a scanning ECG
// trace, a focus glyph that tracks the current review stage, and contextual
// messages that rotate on a loop (NOT a fake progress bar — they cycle forever
// so the wait never looks stalled if the backend is slow). Honours Reduce Motion,
// and after a long wait reveals a gentle escape so the user is never trapped.
private struct SimDebriefLoadingView: View {
    var onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// (focus glyph, message) for each review stage — looped, not monotonic.
    private let stages: [(icon: String, text: String)] = [
        ("stethoscope",                "Reviewing your clinical approach…"),
        ("text.bubble.fill",           "Evaluating your history-taking…"),
        ("flask.fill",                 "Analysing your investigation choices…"),
        ("brain.head.profile",         "Checking your clinical reasoning…"),
        ("checkmark.seal.fill",        "Preparing your performance feedback…"),
    ]
    private let ticker = Timer.publish(every: 2.2, on: .main, in: .common).autoconnect()

    @State private var stage = 0
    @State private var pulse = false
    @State private var breathe = false
    @State private var showEscape = false

    var body: some View {
        VStack(spacing: 20) {
            drVixScene
            if !reduceMotion {
                SimECGLine().frame(height: 42).padding(.horizontal, 24)
            }
            message
            dots
            Text("Dr. Vix is reviewing your case")
                .font(Sim.mono(11)).foregroundStyle(Sim.faint)
            if showEscape {
                Button(action: onClose) {
                    Text("Taking longer than usual — tap to close")
                        .font(Sim.mono(11, .semibold)).foregroundStyle(Sim.dim)
                        .underline()
                }
                .buttonStyle(.plain)
                .transition(.opacity)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 26)
        .onAppear {
            pulse = true; breathe = true
            // A gentle escape appears only after a long wait (never traps the user).
            DispatchQueue.main.asyncAfter(deadline: .now() + 22) {
                withAnimation(.easeInOut(duration: 0.4)) { showEscape = true }
            }
        }
        .onReceive(ticker) { _ in
            withAnimation(reduceMotion ? .easeInOut(duration: 0.4) : .spring(response: 0.5, dampingFraction: 0.8)) {
                stage = (stage + 1) % stages.count
            }
        }
    }

    // Dr. Vix in a soft halo, with a focus glyph badge tracking the stage.
    private var drVixScene: some View {
        ZStack {
            if !reduceMotion {
                ForEach(0..<2, id: \.self) { i in
                    Circle()
                        .stroke(Sim.accent.opacity(0.22), lineWidth: 2)
                        .frame(width: 150, height: 150)
                        .scaleEffect(pulse ? 1.3 : 0.85)
                        .opacity(pulse ? 0 : 0.7)
                        .animation(.easeOut(duration: 2.4).repeatForever(autoreverses: false).delay(Double(i) * 0.9), value: pulse)
                }
            }
            Circle().fill(Sim.accent.opacity(0.10)).frame(width: 140, height: 140)
            VixClip(anim: .thinking, size: 132, fallback: .idea)
                .scaleEffect(reduceMotion ? 1 : (breathe ? 1.035 : 0.975))
                .animation(reduceMotion ? nil : .easeInOut(duration: 1.7).repeatForever(autoreverses: true), value: breathe)
            // Focus glyph badge — the organ/record Dr. Vix is examining right now.
            Image(systemName: stages[stage].icon)
                .font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(Sim.accent, in: Circle())
                .overlay(Circle().stroke(Sim.card, lineWidth: 3))
                .id("glyph\(stage)")
                .transition(.scale.combined(with: .opacity))
                .offset(x: 48, y: 48)
        }
        .frame(width: 170, height: 170)
    }

    private var message: some View {
        Text(stages[stage].text)
            .font(Sim.title(16, .semibold)).foregroundStyle(Sim.dim)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .id("msg\(stage)")
            .transition(reduceMotion
                ? .opacity
                : .asymmetric(insertion: .opacity.combined(with: .move(edge: .bottom)),
                              removal: .opacity.combined(with: .move(edge: .top))))
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(Sim.accent)
                    .frame(width: 7, height: 7)
                    .scaleEffect(reduceMotion ? 1 : (breathe ? 1 : 0.5))
                    .opacity(reduceMotion ? 0.6 : (breathe ? 1 : 0.35))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.6).repeatForever(autoreverses: true).delay(Double(i) * 0.18), value: breathe)
            }
        }
    }
}

// A warm, continuously-scanning ECG trace (purely decorative — no progress meaning).
private struct SimECGLine: View {
    @State private var x: CGFloat = -0.4
    var body: some View {
        GeometryReader { geo in
            SimECGShape()
                .stroke(Sim.accent.opacity(0.25), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .overlay(
                    SimECGShape()
                        .stroke(Sim.accent, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                        .shadow(color: Sim.accent.opacity(0.6), radius: 5)
                        .mask(
                            LinearGradient(colors: [.clear, .white, .white, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: geo.size.width * 0.42)
                                .offset(x: x * geo.size.width)
                        )
                )
        }
        .onAppear {
            withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) { x = 1.4 }
        }
    }
}

// Three PQRST complexes drawn across the width.
private struct SimECGShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let midY = rect.midY, h = rect.height, w = rect.width
        let beats = 3
        let bw = w / CGFloat(beats)
        p.move(to: CGPoint(x: 0, y: midY))
        for b in 0..<beats {
            let x0 = CGFloat(b) * bw
            p.addLine(to: CGPoint(x: x0 + bw * 0.14, y: midY))
            // P wave
            p.addQuadCurve(to: CGPoint(x: x0 + bw * 0.28, y: midY),
                           control: CGPoint(x: x0 + bw * 0.21, y: midY - h * 0.14))
            p.addLine(to: CGPoint(x: x0 + bw * 0.36, y: midY))
            // QRS complex
            p.addLine(to: CGPoint(x: x0 + bw * 0.40, y: midY + h * 0.12))
            p.addLine(to: CGPoint(x: x0 + bw * 0.45, y: midY - h * 0.46))
            p.addLine(to: CGPoint(x: x0 + bw * 0.50, y: midY + h * 0.24))
            p.addLine(to: CGPoint(x: x0 + bw * 0.55, y: midY))
            // T wave
            p.addQuadCurve(to: CGPoint(x: x0 + bw * 0.82, y: midY),
                           control: CGPoint(x: x0 + bw * 0.685, y: midY - h * 0.24))
            p.addLine(to: CGPoint(x: x0 + bw, y: midY))
        }
        return p
    }
}

// MARK: - Debrief error state (generation failed / timed out)
private struct SimDebriefErrorView: View {
    let message: String?
    var onRetry: () -> Void
    var onClose: () -> Void
    @State private var retrying = false

    var body: some View {
        VStack(spacing: 14) {
            VixClip(anim: .sad, size: 108, fallback: .idle).padding(.top, 10)
            Text("Dr. Vix couldn't finish the review")
                .font(Sim.title(18, .bold)).foregroundStyle(Sim.text)
                .multilineTextAlignment(.center)
            Text(friendlyMessage)
                .font(Sim.title(14)).foregroundStyle(Sim.dim)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
            Button {
                retrying = true
                onRetry()
            } label: {
                HStack(spacing: 8) {
                    if retrying { ProgressView().tint(.white) } else { Image(systemName: "arrow.clockwise") }
                    Text(retrying ? "Reviewing…" : "Try again").font(Sim.title(16, .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 15)
                .background(Sim.accent, in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain).disabled(retrying).padding(.top, 4)
            Button(action: onClose) {
                Text("Close").font(Sim.title(15, .semibold)).foregroundStyle(Sim.dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Sim.hair, lineWidth: 1.5))
            }.buttonStyle(.plain)
        }
        .padding(.top, 20)
    }

    /// Prefer a friendly line; fall back to the backend text if it looks useful.
    private var friendlyMessage: String {
        let m = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if m.isEmpty || m == "Couldn't generate the debrief." {
            return "Something interrupted the review — usually a weak connection. Your case is safe; just try again."
        }
        return m
    }
}
