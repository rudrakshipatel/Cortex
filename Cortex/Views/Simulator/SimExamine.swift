import SwiftUI

// =============================================================================
// Simulator — Examine tab. A comprehensive clinical taxonomy: pick a system to
// expand it, then run the Full exam, a specific technique (inspection / palpation
// / percussion / auscultation) or a NAMED special test / manoeuvre (Ortolani,
// Barlow, Murphy's, Kernig, McMurray…). Each move calls the deterministic
// Examination Engine and reveals its finding inline (and in Chart → Exam).
// =============================================================================

struct SimExamSystem: Identifiable {
    var id: String { name }
    let name: String            // display
    let subtitle: String
    let icon: String            // SF symbol
    let backend: String         // engine system key
    let techniques: [String]    // Inspection / Palpation / Percussion / Auscultation
    let maneuvers: [String]     // signs & special tests
}

/// The full examination taxonomy shown in the Examine tab.
let SIM_EXAM_TAXONOMY: [SimExamSystem] = [
    .init(name: "General", subtitle: "Appearance, comfort, hydration", icon: "person.fill", backend: "General",
          techniques: ["Inspection"],
          maneuvers: ["Capillary refill time", "Skin turgor", "Clubbing & cyanosis check", "Peripheral edema assessment", "Lymph node survey"]),
    .init(name: "HEENT", subtitle: "Eyes, throat, lymph nodes", icon: "eye.fill", backend: "Head & Neck",
          techniques: ["Inspection", "Palpation"],
          maneuvers: ["Pupillary examination", "Lymph node survey", "Thyroid examination"]),
    .init(name: "Cardiac", subtitle: "Heart sounds, JVP, pulses", icon: "heart.fill", backend: "Cardiovascular",
          techniques: ["Inspection", "Palpation", "Auscultation"],
          maneuvers: ["JVP assessment", "Peripheral edema assessment", "Capillary refill time", "Peripheral pulses", "Carotid auscultation"]),
    .init(name: "Pulmonary", subtitle: "Air entry, added sounds", icon: "lungs.fill", backend: "Respiratory",
          techniques: ["Inspection", "Palpation", "Percussion", "Auscultation"],
          maneuvers: ["Egophony", "Tactile fremitus", "Clubbing & cyanosis check"]),
    .init(name: "Abdomen", subtitle: "Tenderness, organs, bowel sounds", icon: "waveform.path.ecg", backend: "Abdominal",
          techniques: ["Inspection", "Auscultation", "Percussion", "Palpation"],
          maneuvers: ["Murphy's sign", "McBurney's point tenderness", "Rebound tenderness", "Rovsing's sign",
                      "Psoas sign", "Obturator sign", "Shifting dullness", "Fluid thrill",
                      "Costovertebral angle tenderness", "Hernial orifices"]),
    .init(name: "Neuro", subtitle: "Mental status, focal signs, meningism", icon: "brain.head.profile", backend: "Neurological",
          techniques: ["Inspection"],
          maneuvers: ["Glasgow Coma Scale", "Mental Status Examination", "Pupillary examination",
                      "Neck stiffness", "Kernig's sign", "Brudzinski's sign",
                      "Cranial nerve examination", "Motor examination", "Sensory examination",
                      "Deep tendon reflexes", "Plantar (Babinski) response", "Gait assessment",
                      "Romberg test", "Pronator drift", "Cerebellar examination"]),
    .init(name: "Musculoskeletal", subtitle: "Joints, hips, knees, special tests", icon: "figure.walk", backend: "Musculoskeletal",
          techniques: ["Inspection", "Palpation"],
          maneuvers: ["Range of movement", "Gait assessment",
                      "Ortolani test", "Barlow test", "Galeazzi sign", "Trendelenburg test",
                      "Thomas test", "FABER (Patrick) test", "Leg length measurement",
                      "McMurray test", "Lachman test", "Anterior drawer test", "Posterior drawer test",
                      "Clarke's (patellar grind) test", "Patellar tap (effusion)",
                      "Straight leg raise", "Apley grind test", "Peripheral pulses"]),
    .init(name: "Skin", subtitle: "Rashes, turgor, perfusion", icon: "hand.raised.fingers.spread.fill", backend: "Skin",
          techniques: ["Inspection", "Palpation"],
          maneuvers: ["Skin turgor", "Capillary refill time", "Clubbing & cyanosis check", "Nikolsky's sign"]),
]

// MARK: - Examine tab

struct SimExamineView: View {
    @ObservedObject var store: SimulatorStore
    @State private var freeText = ""
    @State private var expanded: Set<String> = []
    @State private var pending: String?        // resultKey currently in flight

    var body: some View {
        SimActList(title: "Examine") {
            ForEach(Array(SIM_EXAM_TAXONOMY.enumerated()), id: \.element.id) { i, sys in
                systemCard(sys, tone: CXTone.at(i))
            }
            // Examine anything (free text → command).
            HStack(spacing: 8) {
                TextField("", text: $freeText, prompt: Text("Examine anything… e.g. the wound").foregroundColor(Sim.faint))
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Sim.text).tint(CX.ink).textFieldStyle(.plain)
                Button {
                    let q = "examine \(freeText)"; freeText = ""
                    Task { await store.command(q) }
                } label: {
                    Text("Examine").font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.ink)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(CX.mustard, in: Capsule())
                }.buttonStyle(.plain).disabled(freeText.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
            .background(CXTone.tomato.pastel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.top, 4)
        }
    }

    private func toggle(_ name: String) {
        withAnimation(.easeInOut(duration: 0.18)) {
            if expanded.contains(name) { expanded.remove(name) } else { expanded.insert(name) }
        }
    }

    /// A system card: tap the header to expand into the full exam + each technique
    /// + each named special test. Each move reveals its finding inline.
    /// Pastel-tinted card per system (rotating Curion tones).
    @ViewBuilder private func systemCard(_ sys: SimExamSystem, tone t: CXTone) -> some View {
        let isOpen = expanded.contains(sys.name)
        VStack(spacing: 8) {
            Button { toggle(sys.name) } label: {
                HStack(spacing: 14) {
                    Image(systemName: sys.icon).font(.system(size: 19, weight: .semibold)).foregroundStyle(t.deep)
                        .frame(width: 48, height: 48).background(Circle().fill(Color.white))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sys.name).font(CX.serif(20)).foregroundStyle(CX.ink)
                        Text(sys.subtitle).font(.system(size: 13, weight: .medium)).foregroundStyle(CX.muted)
                    }
                    Spacer()
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(CX.muted)
                }
                .padding(14)
                .background(
                    ZStack(alignment: .trailing) {
                        t.pastel
                        CXPattern(kind: t.pattern, color: t.deep, opacity: 0.10).frame(width: 150)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                )
            }.buttonStyle(.plain)

            if isOpen {
                let tone = t
                VStack(spacing: 6) {
                    moveRow(sys, tone: t, title: "Full examination", icon: "stethoscope", resultKey: sys.name) {
                        await store.examine(system: sys.backend, technique: nil, resultKey: sys.name)
                    }
                    ForEach(sys.techniques, id: \.self) { t in
                        let key = "\(sys.name) · \(t)"
                        moveRow(sys, tone: tone, title: t, icon: "hand.point.up.left.fill", resultKey: key) {
                            await store.examine(system: sys.backend, technique: t.lowercased(), resultKey: key)
                        }
                    }
                    if !sys.maneuvers.isEmpty {
                        Text("SPECIAL TESTS & SIGNS").font(Sim.mono(9, .bold)).tracking(1)
                            .foregroundStyle(Sim.faint).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4).padding(.leading, 6)
                    }
                    ForEach(sys.maneuvers, id: \.self) { m in
                        let key = "\(sys.name) · \(m)"
                        moveRow(sys, tone: t, title: m, icon: "target", resultKey: key) {
                            await store.examine(system: sys.backend, technique: "special", resultKey: key, maneuver: m)
                        }
                    }
                }
                .padding(.leading, 8)
            }
        }
    }

    /// One tappable exam move with its finding revealed inline.
    @ViewBuilder private func moveRow(_ sys: SimExamSystem, tone: CXTone, title: String, icon: String,
                                      resultKey: String, action: @escaping () async -> Void) -> some View {
        let finding = store.examResults[resultKey]
        let loading = pending == resultKey && finding == nil
        VStack(spacing: 0) {
            Button {
                pending = resultKey
                Task { await action(); if pending == resultKey { pending = nil } }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.system(size: 13)).foregroundStyle(tone.deep).frame(width: 22)
                    Text(title).font(Sim.title(15)).foregroundStyle(Sim.text)
                        .frame(maxWidth: .infinity, alignment: .leading).lineLimit(2)
                    if loading { ProgressView().controlSize(.small) }
                    else if finding != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(Sim.ok) }
                    else { Image(systemName: "plus.circle").foregroundStyle(Sim.faint) }
                }
                .padding(.horizontal, 13).padding(.vertical, 11).contentShape(Rectangle())
                .background(tone.pastel.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(finding == nil ? tone.deep.opacity(0.25) : Sim.ok.opacity(0.4), lineWidth: 1))
            }
            .buttonStyle(.plain).disabled(store.busy || finding != nil)

            if let f = finding {
                Text(f).font(Sim.title(13)).foregroundStyle(Sim.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13).padding(.top, 5)
            }
        }
    }
}
