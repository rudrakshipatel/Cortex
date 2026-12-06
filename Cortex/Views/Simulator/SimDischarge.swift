import SwiftUI

// =============================================================================
// Simulator — Discharge Summary wizard (matching the reference): a multi-step
// flow — DIAGNOSIS → THE SCRIPT → WATCH FOR → FOLLOW-UP — that ends the case and
// runs the scored debrief. Step 1 is "What's your diagnosis?" with the searchable
// dropdown of every diagnosis (SimDiagnosisPicker).
// =============================================================================

struct SimDischargeView: View {
    @ObservedObject var store: SimulatorStore
    @Environment(\.dismiss) private var dismiss

    enum Step: Int, CaseIterable {
        case diagnosis, script, watchFor, followUp
        var label: String {
            switch self { case .diagnosis: return "DIAGNOSIS"; case .script: return "TREATMENT"
            case .watchFor: return "WATCH FOR"; case .followUp: return "FOLLOW-UP" }
        }
    }

    @State private var step: Step = .diagnosis
    @State private var dx = ""
    // Differential diagnoses — start with 3 boxes (at least one is mandatory); the
    // "+ Add" button appends more.
    @State private var differentials: [String] = ["", "", ""]
    // The script
    @State private var drug = ""
    @State private var dose = ""
    @State private var freq = "—"
    // Watch for
    @State private var counselling: Set<String> = []
    @State private var safetyNet = ""
    @State private var documentation: Set<String> = []
    @State private var note = ""
    // Follow-up
    @State private var followUp = ""

    private let counsellingItems = ["Explained the diagnosis", "Explained why each medicine", "Covered side effects", "Stressed finishing the course", "Discussed cost / affordability", "Invited questions"]
    private let documentationItems = ["Diagnosis in the notes", "Treatment rationale", "Red flags to watch", "Follow-up plan"]
    private let freqs = ["—", "OD", "BD", "TDS", "QID", "PRN", "STAT", "Continuous"]

    /// At least one differential diagnosis must be filled in.
    private var hasDifferential: Bool {
        differentials.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        ZStack {
            Sim.background
            VStack(spacing: 0) {
                header
                progress
                ScrollView { content.padding(16) }
                footer
            }
        }
        .navigationTitle("Discharge").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.light, for: .navigationBar)
    }

    // MARK: Header + progress
    private var header: some View {
        HStack(spacing: 12) {
            Image(store.activeCase?.characterImage ?? "sim-man").resizable().scaledToFill()
                .frame(width: 40, height: 40).clipShape(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("DISCHARGE SUMMARY").font(Sim.mono(9, .bold)).foregroundStyle(Sim.faint).tracking(1)
                Text(store.monitor?.patientName ?? store.activeCase?.patientName ?? "Patient")
                    .font(Sim.title(17, .bold)).foregroundStyle(Sim.text)
            }
            Spacer()
        }.padding(.horizontal, 16).padding(.top, 8)
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.self) { s in
                VStack(spacing: 5) {
                    Capsule().fill(s.rawValue <= step.rawValue ? Sim.accent : Sim.hair).frame(height: 3)
                    Text(s.label).font(Sim.mono(8, .bold)).tracking(0.5)
                        .foregroundStyle(s == step ? Sim.text : Sim.faint)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    // MARK: Step content
    @ViewBuilder private var content: some View {
        switch step {
        case .diagnosis:
            VStack(alignment: .leading, spacing: 8) {
                Text("What's your diagnosis?").font(Sim.title(22, .bold)).foregroundStyle(Sim.text)
                Text("Your closing call. It's checked against the truth in your debrief.")
                    .font(Sim.title(14, .medium)).foregroundStyle(Sim.dim)
                SimDiagnosisPicker(selected: $dx) { picked in Task { await store.submitDiagnosis(picked) } }.padding(.top, 6)

                // Differential diagnoses — at least one is required.
                VStack(alignment: .leading, spacing: 10) {
                    Text("DIFFERENTIAL DIAGNOSES").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1)
                    Text("List the other diagnoses you considered — at least one.")
                        .font(Sim.mono(11)).foregroundStyle(Sim.faint)
                    ForEach(differentials.indices, id: \.self) { i in
                        HStack(spacing: 8) {
                            SimDiagnosisPicker(selected: $differentials[i]) { _ in }
                            if differentials.count > 1 {
                                Button { differentials.remove(at: i) } label: {
                                    Image(systemName: "minus.circle.fill").font(.system(size: 20)).foregroundStyle(Sim.faint)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    if differentials.count < 6 {
                        Button { differentials.append("") } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle.fill").font(.system(size: 15, weight: .bold))
                                Text("Add").font(Sim.title(14, .bold))
                            }
                            .foregroundStyle(Sim.accent)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Sim.accent.opacity(0.12), in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }.padding(.top, 14)
            }
        case .script:
            VStack(alignment: .leading, spacing: 14) {
                Text("Long-term treatments").font(Sim.title(22, .bold)).foregroundStyle(Sim.text)
                Text("Carried over from the ward — adjust dose, route and duration for home.")
                    .font(Sim.title(14, .medium)).foregroundStyle(Sim.dim)
                ForEach(store.monitor?.medications ?? [], id: \.self) { m in
                    SimGlass(padding: 14) {
                        HStack { Text(m).font(Sim.title(15, .bold)).foregroundStyle(Sim.text); Spacer()
                            Image(systemName: "pills.fill").foregroundStyle(Sim.accent) }
                    }
                }
                Text("ADD MEDICATION").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1).padding(.top, 4)
                simField("Drug name", $drug)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) { Text("DOSE").font(Sim.mono(9, .bold)).foregroundStyle(Sim.faint); simField("e.g. 500 mg", $dose) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("FREQUENCY").font(Sim.mono(9, .bold)).foregroundStyle(Sim.faint)
                        Menu { ForEach(freqs, id: \.self) { f in Button(f) { freq = f } } } label: {
                            HStack { Text(freq).font(Sim.title(15)).foregroundStyle(Sim.text); Spacer(); Image(systemName: "chevron.down").foregroundStyle(Sim.faint) }
                                .padding(13).background(Sim.card, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1.5))
                        }
                    }
                }
                Button {
                    Task { await store.treat(drug: drug, dose: dose, route: "PO", frequency: freq == "—" ? nil : freq, duration: nil); drug = ""; dose = ""; freq = "—" }
                } label: {
                    Text("Add treatment").font(Sim.title(14, .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 12).background(Sim.accent, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).disabled(drug.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)
            }
        case .watchFor:
            VStack(alignment: .leading, spacing: 16) {
                Text("What to watch for").font(Sim.title(22, .bold)).foregroundStyle(Sim.text)
                checklist("COUNSELLING", counsellingItems, $counselling)
                VStack(alignment: .leading, spacing: 8) {
                    Text("RED FLAGS — WHEN TO COME BACK").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1)
                    simField("e.g. Fever above 39°C", $safetyNet)
                }
                checklist("DOCUMENTATION", documentationItems, $documentation)
                VStack(alignment: .leading, spacing: 8) {
                    Text("DISCHARGE NOTE").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1)
                    TextField("", text: $note, prompt: Text("Diagnosis, plan, anything else worth recording…").foregroundColor(Sim.faint), axis: .vertical)
                        .font(Sim.title(14)).foregroundStyle(Sim.text).tint(Sim.accent).lineLimit(3...6).padding(13)
                        .background(Sim.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1.5))
                }
            }
        case .followUp:
            VStack(alignment: .leading, spacing: 14) {
                Text("Follow-up").font(Sim.title(22, .bold)).foregroundStyle(Sim.text)
                Text("Who sees the patient next, and when.").font(Sim.title(14, .medium)).foregroundStyle(Sim.dim)
                SimFlowLayout(spacing: 8) {
                    ForEach(["GP in 48 h", "GP in 1 week", "Clinic in 2 weeks", "Clinic in 6 weeks", "Safety-net only", "Specialist referral"], id: \.self) { opt in
                        SimChip(text: opt, selected: followUp == opt) { followUp = opt }
                    }
                }
                simField("Or write a follow-up plan…", $followUp)
            }
        }
    }

    // MARK: Footer
    private var footer: some View {
        HStack(spacing: 12) {
            if step != .diagnosis {
                Button { withAnimation { step = Step(rawValue: step.rawValue - 1) ?? .diagnosis } } label: {
                    HStack { Image(systemName: "chevron.left"); Text("Back") }.font(Sim.title(15, .bold)).foregroundStyle(Sim.text)
                        .padding(.horizontal, 20).padding(.vertical, 14)
                        .background(Sim.card, in: Capsule()).overlay(Capsule().stroke(Sim.hair, lineWidth: 1.5))
                }.buttonStyle(.plain)
            }
            Button {
                if step == .followUp { Task { await store.finish() } }
                else {
                    // Leaving the diagnosis step → record the differentials entered.
                    if step == .diagnosis {
                        let ds = differentials.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        Task { for d in ds { await store.addDifferential(d) } }
                    }
                    withAnimation { step = Step(rawValue: step.rawValue + 1) ?? .followUp }
                }
            } label: {
                HStack {
                    if store.busy && step == .followUp { ProgressView().tint(CX.onCta) }
                    Text(step == .followUp ? "Discharge & get debrief" : "Next")
                    if step != .followUp { Image(systemName: "chevron.right") }
                }.font(Sim.title(16, .bold)).foregroundStyle(CX.onCta)
                .frame(maxWidth: .infinity).padding(.vertical, 15)
                .background(Sim.primary, in: Capsule())
            }.buttonStyle(.plain)
            .disabled(store.busy || (step == .diagnosis && (dx.isEmpty || !hasDifferential)))
        }.padding(16)
    }

    // MARK: Bits
    private func simField(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundColor(Sim.faint))
            .font(Sim.title(15)).foregroundStyle(Sim.text).tint(Sim.accent).textFieldStyle(.plain).padding(13)
            .background(Sim.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1.5))
    }

    private func checklist(_ title: String, _ items: [String], _ set: Binding<Set<String>>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1); Spacer()
                Text("\(set.wrappedValue.count)/\(items.count)").font(Sim.mono(10)).foregroundStyle(Sim.faint) }
            ForEach(items, id: \.self) { it in
                Button {
                    if set.wrappedValue.contains(it) { set.wrappedValue.remove(it) } else { set.wrappedValue.insert(it) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: set.wrappedValue.contains(it) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(set.wrappedValue.contains(it) ? Sim.ok : Sim.faint)
                        Text(it).font(Sim.title(14)).foregroundStyle(Sim.text)
                        Spacer()
                    }.padding(.vertical, 6)
                }.buttonStyle(.plain)
                Divider().overlay(Sim.hair)
            }
        }
    }
}
