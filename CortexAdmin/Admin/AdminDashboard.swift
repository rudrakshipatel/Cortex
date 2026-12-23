import SwiftUI

/// The admin console — only reachable through the PIN gate. Lets the admin
/// create clinical cases and review/delete what has been uploaded.
struct AdminDashboard: View {
    @EnvironmentObject var store: ContentStore
    @EnvironmentObject var sb: SupabaseService
    @Environment(\.dismiss) private var dismiss

    private var cloudFooter: String {
        guard sb.isConfigured else { return "Connect a backend to publish to all users." }
        return sb.isAdminSignedIn
            ? "Signed in as \(sb.adminEmail ?? "admin"). Publishing broadcasts to all users."
            : "Sign in to publish content to all users."
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    createLink("Add Clinical Case", "stethoscope", CX.orange) { ClinicalCaseForm() }
                    createLink("Add Daily Case", "calendar", CX.teal) { DailyCaseForm() }
                } header: {
                    Text("Upload cases")
                } footer: {
                    Text("Content is saved on this device and appears instantly in Home for users.")
                }

                Section {
                    createLink("Bulk import (JSON)", "square.and.arrow.down.on.square.fill", CX.gold) { BulkImportView() }
                } footer: {
                    Text("Paste or import a .json file to add many cases at once.")
                }

                Section {
                    createLink("MCQs", "checklist", CX.blue) { MCQAdminView() }
                } footer: {
                    Text("Import MCQs as JSON (question, 4 options, correct answer, explanation, speciality, topic), attach an image to any question, and publish them to the MCQ tab.")
                }

                Section {
                    createLink("Simulator cases", "waveform", CX.teal) { SimulatorCasesView() }
                } footer: {
                    Text("Author the Pro-only AI voice-patient cases. Publishing flips a case live; players only ever see published cases.")
                }

                Section {
                    createLink("AMC Stations", "timer", CX.tomato) { AMCStationsView() }
                } footer: {
                    Text("AMC exam-mode stations: build the 8-minute task bar, add notes and AU guidelines, generate, review, then publish. Separate from Simulator cases.")
                }

                Section {
                    createLink("ASO Intelligence", "chart.line.uptrend.xyaxis", CX.purple) { ASODashboardView() }
                } footer: {
                    Text("Track Curion's position in App Store search results by keyword and country, with history and competitors.")
                }

                Section {
                    createLink("Notifications", "bell.badge.fill", CX.orange) { NotificationsAdminView() }
                } footer: {
                    Text("Send a custom notification, an \"app updated\" notification that opens the store, or the rate-us screen to every user.")
                }

                Section {
                    createLink("Cloud sync", "icloud.fill", CX.teal) { CloudSyncView() }
                } footer: {
                    Text(cloudFooter)
                }

                Section {
                    createLink("Manage published content", "square.and.pencil", CX.navy) { ManageContentView() }
                } footer: {
                    Text("Edit or delete the clinical and daily cases that are live on the server for all users.")
                }

            }
            .navigationTitle("Admin Console")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .tint(CX.orange)
    }

    private func createLink<D: View>(_ title: String, _ icon: String, _ color: Color,
                                     @ViewBuilder dest: @escaping () -> D) -> some View {
        NavigationLink {
            dest().environmentObject(store).environmentObject(SupabaseService.shared)
        } label: {
            Label {
                Text(title).fontWeight(.semibold)
            } icon: {
                Image(systemName: icon).foregroundStyle(color)
            }
        }
    }
}
