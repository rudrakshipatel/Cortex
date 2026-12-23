import SwiftUI

/// Admin ▸ Notifications. Three broadcasts, each sent to every device:
///  • Custom notification — write a title + message.
///  • App updated — a preset message; tapping it opens the App Store / Play Store.
///  • Rate us — shows the rate-us banner in the app (after any case in progress).
/// Every send can go to "my devices only" first (devices signed in to an admin account).
struct NotificationsAdminView: View {
    @EnvironmentObject var sb: SupabaseService

    /// Rate us ▸ the "Ward applause" screen (user's design, 13 Dec 2026).
    static let rateUsEnabled = true

    enum Kind: String, CaseIterable, Identifiable {
        case custom, update, rateUs = "rate_us"
        var id: String { rawValue }
        var label: String {
            switch self { case .custom: "Custom"; case .update: "App updated"; case .rateUs: "Rate us" }
        }
    }

    /// Creative "app updated" messages; the admin picks one and can still edit it.
    static let updatePresets: [(title: String, body: String)] = [
        ("Fresh scrubs, new features 🩺✨", "Curion just got an upgrade. Tap to update and see what Dr. Vix has been building."),
        ("Dr. Vix has been busy 👨‍⚕️", "A brand-new version of Curion is waiting in the store. Update now and jump back in."),
        ("Your app just had a check-up ✅", "Clean bill of health, plus a few new tricks. Tap to update Curion."),
        ("New version, who dis? 🚀", "Curion's latest update is live: smoother cases, sharper patients. Tap to grab it."),
    ]

    @State private var kind: Kind = .custom
    @State private var title = ""
    @State private var message = ""
    @State private var presetIndex = 0
    @State private var testOnly = true
    /// The outcome of a send, shown in a centred pop-up (always visible, iPad too).
    @State private var outcome: (title: String, text: String)?
    @State private var sending = false
    @State private var result: String?
    @State private var errorText: String?
    @State private var history: [SupabaseService.BroadcastRow] = []

    private var canSend: Bool {
        guard sb.isAdminSignedIn, !sending else { return false }
        if kind == .rateUs { return true }
        return !title.trimmed.isEmpty && !message.trimmed.isEmpty
    }

    var body: some View {
        Form {
            Section {
                Picker("Type", selection: $kind) {
                    ForEach(Kind.allCases.filter { $0 != .rateUs || Self.rateUsEnabled }) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(kindFooter)
            }

            if kind == .update {
                Section("Pick a message") {
                    ForEach(Self.updatePresets.indices, id: \.self) { i in
                        Button {
                            presetIndex = i
                            title = Self.updatePresets[i].title
                            message = Self.updatePresets[i].body
                        } label: {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Self.updatePresets[i].title).fontWeight(.semibold)
                                    Text(Self.updatePresets[i].body).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if presetIndex == i { Image(systemName: "checkmark").foregroundStyle(CX.orange) }
                            }
                        }
                        .tint(.primary)
                    }
                }
            }

            if kind != .rateUs {
                Section {
                    TextField("Title", text: $title, axis: .vertical)
                        .onChange(of: title) { _, v in if v.count > 80 { title = String(v.prefix(80)) } }
                    TextField("Message", text: $message, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: message) { _, v in if v.count > 240 { message = String(v.prefix(240)) } }
                } header: {
                    Text(kind == .update ? "Edit (optional)" : "Your notification")
                } footer: {
                    Text("\(title.count)/80 · \(message.count)/240")
                }

                Section("Preview") { preview }
            } else {
                Section("What people see") {
                    Label("The \"Now it's your turn to rate us\" screen opens on every phone, with Apple's / Google's own star pop-up.", systemImage: "star.bubble.fill")
                    Label("Open apps show it straight away; others the next time they open Curion.", systemImage: "bolt.fill")
                    Label("Anyone in the middle of a case sees it after they leave the debrief.", systemImage: "stethoscope")
                    Label("Each phone sees each rate-us send only once.", systemImage: "checkmark.seal")
                }
                .font(.subheadline)
            }

            Section {
                Toggle("Test: only my devices", isOn: $testOnly)
                Button {
                    // One press sends. (The old confirmation appeared as a small bubble
                    // at the top of the iPad screen and was easy to miss, so nothing went out.)
                    Task { await send() }
                } label: {
                    HStack {
                        Spacer()
                        if sending { ProgressView() } else {
                            Label(testOnly ? "Send test" : "Send to everyone",
                                  systemImage: testOnly ? "iphone" : "paperplane.fill")
                                .fontWeight(.bold)
                        }
                        Spacer()
                    }
                }
                .disabled(!canSend)
            } footer: {
                if !sb.isAdminSignedIn {
                    Text("Sign in under Cloud sync first.")
                } else {
                    Text("Test sends go to phones signed in to an admin account in the Curion app. Turn it off to reach every user.")
                }
            }

            if let result {
                Section("Result") { Text(result).font(.subheadline) }
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red).font(.subheadline) }
            }

            if !history.isEmpty {
                Section("Recent sends") {
                    ForEach(history) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(label(for: row.kind)).fontWeight(.semibold)
                                if row.test_only { Text("TEST").font(.caption2.bold()).foregroundStyle(.orange) }
                                Spacer()
                                Text(shortDate(row.created_at)).font(.caption).foregroundStyle(.secondary)
                            }
                            if let t = row.title, !t.isEmpty { Text(t).font(.footnote) }
                            Text("\(row.sent) delivered · \(row.failed) failed").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .alert(outcome?.title ?? "", isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(outcome?.text ?? "")
        }
        .onChange(of: kind) { _, k in
            result = nil; errorText = nil
            if k == .update {
                title = Self.updatePresets[presetIndex].title
                message = Self.updatePresets[presetIndex].body
            } else if k == .custom {
                title = ""; message = ""
            }
        }
        .task { await loadHistory() }
        .refreshable { await loadHistory() }
    }

    private var kindFooter: String {
        switch kind {
        case .custom: "A normal notification with your own words, sent to every phone."
        case .update: "Tapping it opens Curion in the App Store (iPhone) or Google Play (Android)."
        case .rateUs: "Shows the rate-us banner inside the app. No notification is shown on the lock screen."
        }
    }

    /// Lock-screen style preview.
    private var preview: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 9).fill(Color(red: 0.89, green: 0.64, blue: 0.24))
                .frame(width: 38, height: 38)
                .overlay(Text("c").font(.system(size: 22, weight: .bold, design: .serif)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Curion").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("now").font(.caption).foregroundStyle(.secondary)
                }
                Text(title.isEmpty ? "Title" : title).font(.subheadline.weight(.semibold))
                Text(message.isEmpty ? "Message" : message).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(.secondarySystemBackground)))
        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
    }

    private func send() async {
        sending = true; result = nil; errorText = nil
        defer { sending = false }
        do {
            let r = try await sb.sendBroadcast(kind: kind.rawValue, title: title.trimmed,
                                               body: message.trimmed, test: testOnly)
            var lines = ["Delivered to \(r.sent) of \(r.ios + r.android) phones (\(r.ios) iPhone, \(r.android) Android)."]
            if r.failed > 0 { lines.append("\(r.failed) failed\(r.removed > 0 ? ", \(r.removed) uninstalled phones removed" : "").") }
            if !r.iosConfigured { lines.append("⚠️ iPhone push isn't set up yet (Apple push key missing).") }
            if !r.androidConfigured { lines.append("⚠️ Android push isn't set up yet (Firebase key missing).") }
            if kind == .rateUs && !testOnly { lines.append("Phones that are offline will see the banner next time they open Curion.") }
            result = lines.joined(separator: "\n")
            outcome = (testOnly ? "Test sent" : "Sent to everyone", result ?? "")
            // Back to test mode after a real send, so a second tap can't send it twice.
            if !testOnly { testOnly = true }
            await loadHistory()
        } catch {
            errorText = error.localizedDescription
            outcome = ("Not sent", error.localizedDescription)
        }
    }

    private func loadHistory() async {
        history = (try? await sb.broadcastHistory()) ?? history
    }

    private func label(for kind: String) -> String {
        Kind(rawValue: kind)?.label ?? kind
    }

    private func shortDate(_ iso: String) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return "" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}
