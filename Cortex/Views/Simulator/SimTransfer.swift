import SwiftUI

// =============================================================================
// Simulator — Transfer: the ALTERNATIVE to Discharge. For a very critical patient
// who can't go home and needs focused, higher-care management, you hand them over
// to a specialist unit instead of discharging. Two mandatory sections:
//   1. WHERE TO TRANSFER — pick the destination unit (dropdown).
//   2. ISBAR / HANDOVER — the structured handover note (why, workup, critical
//      status, pre-assumed diagnosis, advice).
// Both are required. Transferring ends the case and runs the scored debrief.
// Warm ivory Sim.* theme, matching the rest of Perform.
// =============================================================================

/// Higher-care destinations a critical patient can be transferred to. Broad on
/// purpose (picking the RIGHT unit is what's scored). A case may need a unit not
/// obviously here — pick the closest fit; "Tertiary Centre" covers escalation to
/// a higher level of care, and "Another hospital" covers inter-hospital transfer.
let SIM_TRANSFER_DESTINATIONS: [String] = [
    "ICCU (Intensive Coronary Care Unit)",
    "CCU (Coronary Care Unit)",
    "Cath ICU / Cardiac ICU (CICU)",
    "Cardiac Cath Lab (primary PCI)",
    "Medical ICU (MICU)",
    "Surgical ICU (SICU)",
    "Neuro ICU",
    "Acute Stroke Unit",
    "Neonatal ICU (NICU)",
    "Paediatric ICU (PICU)",
    "High Dependency Unit (HDU)",
    "Respiratory HDU / Respiratory Support Unit",
    "Burns ICU / Burns Unit",
    "Trauma Centre / Trauma ICU",
    "Operating Theatre (emergency surgery)",
    "Obstetric HDU / Labour Ward",
    "Renal / Dialysis Unit",
    "Liver / Transplant Unit",
    "Infectious Diseases / Isolation Unit",
    "Poisons / Toxicology Unit",
    "Tertiary Centre (higher level of care)",
    "Another hospital (inter-hospital transfer)",
]

struct SimTransferView: View {
    @ObservedObject var store: SimulatorStore
    @Environment(\.dismiss) private var dismiss
    @State private var destination = ""
    @State private var isbar = ""

    /// Light-grey, point-wise explainer shown in the empty handover box.
    private let isbarPlaceholder = """
    Write your handover, e.g.:
    • I - your name/role, patient name, age & sex
    • S - why you're transferring (main problem + how critical)
    • B - key history & the workup you've done so far
    • A - your pre-assumed diagnosis + current vitals/status
    • R - what the unit should do next (your advice)
    """

    private var canTransfer: Bool {
        !destination.trimmingCharacters(in: .whitespaces).isEmpty &&
        !isbar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            Sim.background
            VStack(spacing: 0) {
                ScrollView { content.padding(16) }
                footer
            }
        }
        .navigationTitle("Transfer").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.light, for: .navigationBar)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Transfer this critical patient to a unit that can give the focused care they need. This ends the case - it's the alternative to discharge, so you do one or the other.")
                .font(Sim.mono(12)).foregroundStyle(Sim.faint).frame(maxWidth: .infinity, alignment: .leading)

            // Section 1 — Where to transfer.
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("1", "WHERE TO TRANSFER")
                Menu {
                    ForEach(SIM_TRANSFER_DESTINATIONS, id: \.self) { d in
                        Button(d) { destination = d }
                    }
                } label: {
                    HStack {
                        Text(destination.isEmpty ? "Choose a unit…" : destination)
                            .font(Sim.title(15, destination.isEmpty ? .regular : .semibold))
                            .foregroundStyle(destination.isEmpty ? Sim.faint : Sim.text)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold)).foregroundStyle(Sim.faint)
                    }
                    .padding(14)
                    .background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(destination.isEmpty ? Sim.hair : Sim.accent, lineWidth: 1.5))
                }
            }

            // Section 2 — ISBAR / Handover.
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("2", "ISBAR / HANDOVER")
                ZStack(alignment: .topLeading) {
                    if isbar.isEmpty {
                        Text(isbarPlaceholder)
                            .font(Sim.title(14)).foregroundStyle(Sim.faint)
                            .lineSpacing(3)
                            .padding(.horizontal, 15).padding(.vertical, 18)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $isbar)
                        .font(Sim.title(14)).foregroundStyle(Sim.text).tint(Sim.accent)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 240)
                }
                .background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(isbar.isEmpty ? Sim.hair : Sim.accent, lineWidth: 1.5))
            }

            Text("Both sections are required. A clear handover to the right unit - especially your pre-assumed diagnosis and advice - scores highly in your debrief.")
                .font(Sim.mono(11)).foregroundStyle(Sim.faint)
        }
    }

    private func sectionTitle(_ n: String, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text(n).font(Sim.mono(11, .bold)).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(Sim.accent, in: Circle())
            Text(title).font(Sim.mono(11, .bold)).foregroundStyle(Sim.faint).tracking(1.5)
        }
    }

    private var footer: some View {
        Button {
            let dest = destination, note = isbar
            Task { await store.transfer(destination: dest, handover: note) }
        } label: {
            HStack {
                if store.busy { ProgressView().tint(CX.onCta) }
                Image(systemName: "arrow.up.forward.square.fill")
                Text("Transfer & get debrief").font(Sim.title(16, .bold))
            }
            .foregroundStyle(canTransfer ? CX.onCta : Color.white)
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(canTransfer ? Sim.primary : Sim.faint, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canTransfer || store.busy)
        .padding(16)
    }
}
