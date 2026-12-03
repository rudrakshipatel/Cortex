import SwiftUI
import UniformTypeIdentifiers

/// Admin: import MCQs from JSON, review/edit them (incl. attaching a question
/// image) and publish them to every player's MCQ tab. Also lists published MCQs
/// for editing or deletion.
struct MCQAdminView: View {
    @EnvironmentObject var sb: SupabaseService

    @State private var text = ""
    @State private var drafts: [MCQ] = []
    @State private var showFileImporter = false
    @State private var alert: (title: String, message: String)?
    @State private var publishing = false

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 200)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Paste MCQ JSON here…").font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.secondary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
                        }
                    }
            } header: {
                Text("MCQ JSON")
            } footer: {
                Text("An array, or { \"mcqs\": [ … ] }. Each MCQ: \"question\", \"options\" (4), \"correct_answer\" (A–D, 1–4 or the option text), \"explanation\", \"speciality\", \"topic\", and optional \"image\" (a public image URL — or attach one below after checking).")
            }

            Section {
                Button { showFileImporter = true } label: { Label("Import a .json file", systemImage: "doc.badge.plus") }
                Button { text = MCQImport.template } label: { Label("Load example", systemImage: "text.badge.star") }
                if !text.isEmpty {
                    Button(role: .destructive) { text = ""; drafts = [] } label: { Label("Clear", systemImage: "trash") }
                }
                Button { check() } label: {
                    Label("Check JSON", systemImage: "checkmark.seal").fontWeight(.semibold)
                }.disabled(text.trimmed.isEmpty)
            }

            if !drafts.isEmpty {
                Section {
                    ForEach($drafts) { $m in
                        NavigationLink {
                            MCQEditorView(mcq: $m, mode: .draft)
                        } label: { MCQRow(mcq: m) }
                    }
                    .onDelete { drafts.remove(atOffsets: $0) }
                } header: {
                    Text("Ready to publish · \(drafts.count)")
                } footer: {
                    Text("Tap a question to edit it or attach an image. Swipe to remove.")
                }

                Section {
                    Button { publish() } label: {
                        HStack {
                            if publishing { ProgressView() }
                            Label("Publish \(drafts.count) MCQ\(drafts.count == 1 ? "" : "s") to all users",
                                  systemImage: "icloud.and.arrow.up.fill").fontWeight(.semibold)
                        }.frame(maxWidth: .infinity)
                    }
                    .disabled(!sb.isAdminSignedIn || publishing)
                    .listRowBackground(sb.isAdminSignedIn ? CX.teal : Color.gray.opacity(0.3))
                    .foregroundStyle(.white)
                } footer: {
                    Text(sb.isAdminSignedIn ? "They appear in every player's MCQ tab on next launch."
                                            : "Sign in under Cloud sync to publish.")
                }
            }

            Section {
                NavigationLink { PublishedMCQsView() } label: {
                    Label("Published MCQs", systemImage: "list.bullet.rectangle.portrait")
                }
            } footer: {
                Text("Edit, attach images to, or delete MCQs that are already live.")
            }
        }
        .navigationTitle("MCQs")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json, .plainText]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let s = try? String(contentsOf: url, encoding: .utf8) { text = s; check() }
        }
        .alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK") {}
        } message: { Text(alert?.message ?? "") }
    }

    private func check() {
        do {
            drafts = try MCQImport.parse(text)
            let specs = Set(drafts.map(\.specialty)).count
            alert = ("Looks good", "\(drafts.count) MCQ\(drafts.count == 1 ? "" : "s") across \(specs) specialt\(specs == 1 ? "y" : "ies"). Review below, then publish.")
        } catch {
            drafts = []
            alert = ("Couldn't read the JSON", error.localizedDescription)
        }
    }

    private func publish() {
        publishing = true
        Task {
            defer { publishing = false }
            do {
                let n = try await sb.publishMCQs(drafts)
                drafts = []; text = ""
                alert = ("Published", "\(n) MCQ\(n == 1 ? "" : "s") are now live for all users.")
            } catch {
                alert = ("Publish failed", error.localizedDescription)
            }
        }
    }
}

/// One MCQ row in the admin lists.
private struct MCQRow: View {
    let mcq: MCQ
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(mcq.question).font(.subheadline.weight(.semibold)).lineLimit(2)
            HStack(spacing: 6) {
                Text("\(mcq.specialty) · \(mcq.topic)").font(.caption).foregroundStyle(.secondary)
                Text("Answer \(mcq.correctLetter)").font(.caption.weight(.bold)).foregroundStyle(CX.teal)
                if mcq.image != nil { Image(systemName: "photo").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Edit one MCQ — question, options, correct answer, explanation, specialty,
/// topic and an optional question image (uploaded to the public bucket).
struct MCQEditorView: View {
    enum Mode { case draft, published }
    @Binding var mcq: MCQ
    let mode: Mode
    var onDeleted: (() -> Void)? = nil

    @EnvironmentObject var sb: SupabaseService
    @Environment(\.dismiss) private var dismiss
    @State private var imageURL = ""
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section("Question") {
                TextEditor(text: $mcq.question).frame(minHeight: 90)
            }
            Section {
                ResultImagePicker(imageURL: $imageURL, title: "Attach question image")
            } header: {
                Text("Image (optional)")
            } footer: {
                Text("Shown under the question — e.g. an ECG, X-ray or skin photo. Players can tap it to enlarge.")
            }
            Section("Options") {
                ForEach(0..<4, id: \.self) { i in
                    HStack {
                        Text(MCQ.letters[i]).fontWeight(.bold).frame(width: 22)
                        TextField("Option \(MCQ.letters[i])", text: Binding(
                            get: { mcq.options.indices.contains(i) ? mcq.options[i] : "" },
                            set: { v in
                                while mcq.options.count < 4 { mcq.options.append("") }
                                mcq.options[i] = v
                            }), axis: .vertical)
                    }
                }
                Picker("Correct answer", selection: $mcq.correctIndex) {
                    ForEach(0..<4, id: \.self) { Text(MCQ.letters[$0]).tag($0) }
                }.pickerStyle(.segmented)
            }
            Section("Explanation") {
                TextEditor(text: $mcq.explanation).frame(minHeight: 100)
            }
            Section("Category") {
                TextField("Speciality", text: $mcq.specialty)
                TextField("Topic", text: $mcq.topic)
            }
            if mode == .published {
                Section {
                    Button { save() } label: {
                        HStack { if saving { ProgressView() }; Text("Save changes").fontWeight(.semibold) }
                            .frame(maxWidth: .infinity)
                    }.disabled(saving || !sb.isAdminSignedIn)
                    Button("Delete MCQ", role: .destructive) { confirmDelete = true }
                        .frame(maxWidth: .infinity)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
        }
        .navigationTitle(mode == .draft ? "Edit MCQ" : "Published MCQ")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { imageURL = mcq.image ?? "" }
        .onChange(of: imageURL) { _, v in mcq.image = v.trimmed.isEmpty ? nil : v.trimmed }
        .confirmationDialog("Delete this MCQ for all users?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            defer { saving = false }
            do { try await sb.updatePublishedMCQ(mcq); dismiss() }
            catch { self.error = "Save failed: \(error.localizedDescription)" }
        }
    }

    private func delete() {
        Task {
            do { try await sb.deletePublishedCase(id: mcq.id); onDeleted?(); dismiss() }
            catch { self.error = "Delete failed: \(error.localizedDescription)" }
        }
    }
}

/// Every live MCQ, grouped by specialty, each editable.
struct PublishedMCQsView: View {
    @EnvironmentObject var sb: SupabaseService
    @State private var items: [MCQ] = []
    @State private var loading = false
    @State private var error: String?

    private var groups: [(String, [Int])] {
        Dictionary(grouping: items.indices, by: { items[$0].specialty })
            .map { ($0.key, $0.value) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    var body: some View {
        List {
            if loading { ProgressView().frame(maxWidth: .infinity) }
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if !loading && items.isEmpty && error == nil {
                Text("No MCQs published yet.").foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.0) { spec, idxs in
                Section("\(spec) · \(idxs.count)") {
                    ForEach(idxs, id: \.self) { i in
                        NavigationLink {
                            MCQEditorView(mcq: $items[i], mode: .published, onDeleted: { Task { await load() } })
                        } label: { MCQRow(mcq: items[i]) }
                    }
                }
            }
        }
        .navigationTitle("Published MCQs")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do { items = try await sb.fetchPublishedMCQs() }
        catch { self.error = sb.isAdminSignedIn ? error.localizedDescription : "Sign in under Cloud sync to see published MCQs." }
    }
}
