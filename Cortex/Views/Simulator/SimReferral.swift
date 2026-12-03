import SwiftUI

// =============================================================================
// Simulator — Refer: loop the patient in to one or more specialty teams, with an
// optional (non-compulsory) referral note. Multi-select — e.g. a stroke can go to
// Neurology AND Cardiology at once. The referral is recorded server-side and feeds
// the Management / disposition marking (it never reveals the diagnosis). Warm ivory
// Sim.* theme, matching the rest of Perform.
// =============================================================================

/// The full specialty directory the player can refer to. Deliberately broad (not
/// case-specific) so the choice is a real clinical decision — picking the right
/// team(s) is what's scored, not recognising a short pre-filtered list.
let SIM_REFERRAL_SPECIALTIES: [String] = [
    "Cardiology", "Respiratory / Pulmonology", "Gastroenterology", "Hepatology",
    "Neurology", "Neurosurgery", "Stroke team", "Nephrology", "Endocrinology",
    "Haematology", "Oncology", "Clinical oncology", "Rheumatology",
    "Infectious diseases", "Immunology / Allergy", "Dermatology",
    "General surgery", "Vascular surgery", "Cardiothoracic surgery",
    "Upper GI surgery", "Colorectal surgery", "Urology", "Orthopaedics / Trauma",
    "ENT (Otolaryngology)", "Ophthalmology", "Maxillofacial surgery",
    "Plastic surgery", "Obstetrics & Gynaecology", "Paediatrics",
    "Neonatology", "Geriatrics", "Acute medicine", "Intensive care (ICU/HDU)",
    "Anaesthetics", "Emergency medicine", "Pain team", "Palliative care",
    "Psychiatry", "Psychiatric liaison", "Toxicology / Poisons", "Clinical genetics",
    "Microbiology", "Radiology (interventional)", "Rehabilitation medicine",
    "Physiotherapy", "Occupational therapy", "Speech & language therapy",
    "Dietetics / Nutrition", "Social work", "Diabetes specialist nurse",
]

/// Refer the patient to specialty team(s), with an optional referral note.
struct SimReferView: View {
    @ObservedObject var store: SimulatorStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [String] = []
    @State private var note = ""
    @State private var query = ""
    @State private var sent = false
    @State private var listOpen = false

    private var matches: [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return SIM_REFERRAL_SPECIALTIES }
        return SIM_REFERRAL_SPECIALTIES.filter { $0.lowercased().contains(q) }
    }

    private func isSelected(_ s: String) -> Bool {
        selected.contains { $0.caseInsensitiveCompare(s) == .orderedSame }
    }
    private func toggle(_ s: String) {
        if let i = selected.firstIndex(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) {
            selected.remove(at: i)
        } else { selected.append(s) }
        sent = false
    }

    var body: some View {
        SimActList(title: "Refer") {
            Text("Refer this patient to the team(s) who should take over or co-manage their care. Pick one or more — then add a referral note if you'd like (optional).")
                .font(Sim.mono(12)).foregroundStyle(Sim.faint).frame(maxWidth: .infinity, alignment: .leading)

            // Already referred this encounter.
            if !store.referredSpecialties.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("ALREADY REFERRED").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1)
                    SimFlowLayout(spacing: 8) {
                        ForEach(store.referredSpecialties, id: \.self) { s in
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Sim.ok)
                                Text(s).font(Sim.title(13)).foregroundStyle(Sim.text)
                            }
                            .padding(.horizontal, 11).padding(.vertical, 7)
                            .background(Sim.ok.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }

            // Current selection (removable).
            if !selected.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("REFERRING TO").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1)
                    SimFlowLayout(spacing: 8) {
                        ForEach(selected, id: \.self) { s in
                            Button { toggle(s) } label: {
                                HStack(spacing: 6) {
                                    Text(s).font(Sim.title(13, .semibold)).foregroundStyle(.white)
                                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Sim.accent, in: Capsule())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }

            // Specialty picker — a collapsed dropdown so the note + Refer button stay
            // within easy reach; tap to expand the searchable multi-select list.
            VStack(spacing: 8) {
                Button { withAnimation(.easeInOut(duration: 0.18)) { listOpen.toggle() } } label: {
                    HStack {
                        Text(selected.isEmpty ? "Choose specialties…" : "\(selected.count) selected — tap to change")
                            .font(Sim.title(15, selected.isEmpty ? .regular : .semibold))
                            .foregroundStyle(selected.isEmpty ? Sim.faint : Sim.text)
                        Spacer()
                        Image(systemName: listOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: 13, weight: .bold)).foregroundStyle(Sim.faint)
                    }
                    .padding(14)
                    .background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected.isEmpty ? Sim.hair : Sim.accent, lineWidth: 1.5))
                }.buttonStyle(.plain)

                if listOpen {
                    // Search.
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Sim.faint)
                        TextField("", text: $query, prompt: Text("Search specialties…").foregroundColor(Sim.faint))
                            .font(Sim.title(14)).foregroundStyle(Sim.text).tint(Sim.accent).textFieldStyle(.plain)
                    }
                    .padding(12).background(Sim.card, in: Capsule()).overlay(Capsule().stroke(Sim.hair, lineWidth: 1.5))

                    // Multi-select list, capped height + scrollable.
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(matches, id: \.self) { s in
                                Button { toggle(s) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: isSelected(s) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 18)).foregroundStyle(isSelected(s) ? Sim.accent : Sim.faint)
                                        Text(s).font(Sim.title(15)).foregroundStyle(Sim.text)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Divider().overlay(Sim.hair)
                            }
                        }
                    }
                    .frame(maxHeight: 300)
                    .background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Sim.hair, lineWidth: 1.5))
                }
            }

            // Optional referral note.
            VStack(alignment: .leading, spacing: 8) {
                Text("REFERRAL NOTE (OPTIONAL)").font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(1)
                TextField("", text: $note, prompt: Text("e.g. 72M, acute onset left-sided weakness and facial droop, BP 168/94 — please review for thrombolysis.").foregroundColor(Sim.faint), axis: .vertical)
                    .font(Sim.title(14)).foregroundStyle(Sim.text).tint(Sim.accent).textFieldStyle(.plain)
                    .lineLimit(3...6)
                    .padding(13).background(Sim.glass2, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1))
                    .onChange(of: note) { _, _ in sent = false }
            }.padding(.top, 2)

            // Send.
            Button {
                let picked = selected
                Task {
                    await store.refer(specialties: picked, note: note)
                    sent = true
                    selected = []; note = ""
                }
            } label: {
                HStack(spacing: 8) {
                    if store.busy { ProgressView().tint(.white) }
                    Image(systemName: sent ? "checkmark.circle.fill" : "paperplane.fill")
                    Text(sent ? "Referral sent ✓" : "Send referral").font(Sim.title(16, .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 15)
                .background(sent ? Sim.greenDk : Sim.accent, in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .disabled(selected.isEmpty || store.busy)
            .opacity(selected.isEmpty ? 0.5 : 1)

            Text("You can refer to more than one team, and come back to refer again. Referring to the right team(s) counts towards your Management score.")
                .font(Sim.mono(11)).foregroundStyle(Sim.faint)
        }
    }
}
