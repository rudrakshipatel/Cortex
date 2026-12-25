import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - AMC Stations (admin)
//
// Author AMC exam-mode stations — separate from Simulator cases. Build the
// station's task bar (exactly 8:00 of fixed timed tasks), add the scenario,
// photos of ONLY the relevant notes and guidelines from the Australian / AMC
// library, then generate the 4-part AMC station (candidate info, SP script,
// examiner info, mark sheet) with Gemini. Review / edit the JSON, save as a
// draft, test-play it in the player app (admins see drafts), then publish.
// Investigation images are always the real ones uploaded here — never generated.

struct AMCStationsView: View {
    @EnvironmentObject var sb: SupabaseService
    @State private var rows: [SupabaseService.AdminAMCStationRow] = []
    @State private var loading = false
    @State private var error: String?
    @State private var busyId: String?

    var body: some View {
        List {
            if let error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
            if !sb.isAdminSignedIn {
                Section { Text("Sign in under Cloud sync to author AMC stations.").foregroundStyle(.secondary) }
            }
            Section {
                NavigationLink { AMCStationBuilder(reload: reload) } label: {
                    Label("New station (task bar + AI)", systemImage: "sparkles").foregroundStyle(CX.teal)
                }
                NavigationLink { AMCGuidelineLibraryView() } label: {
                    Label("AU / AMC guideline library", systemImage: "books.vertical.fill").foregroundStyle(CX.blue)
                }
                NavigationLink { AMCStationJSONEditor(initialJSON: "", reload: reload) } label: {
                    Label("Paste station JSON", systemImage: "curlybraces").foregroundStyle(CX.navy)
                }
            } footer: {
                Text("Stations are 2 minutes' reading + exactly 8 minutes of tasks. Nothing goes live until you publish it. Admins can test-play drafts in the Curion app with exam mode on.")
            }
            Section("Stations") {
                if loading && rows.isEmpty { ProgressView() }
                if !loading && rows.isEmpty { Text("No AMC stations yet.").foregroundStyle(.secondary) }
                ForEach(rows) { r in
                    NavigationLink { AMCStationJSONEditor(initialJSON: r.json, reload: reload) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.title).font(.headline)
                            Text("\(AMCDiscipline(rawValue: r.discipline)?.label ?? r.discipline) · \(AMCSpecialties.bucket(r.specialty, in: r.discipline)) · \(AMCFocus(rawValue: r.focus)?.label ?? r.focus)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(r.isPublished ? "Published" : "Draft").font(.caption.bold())
                                .foregroundStyle(r.isPublished ? .green : .orange)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { delete(r) } label: { Label("Delete", systemImage: "trash") }
                        Button { togglePublish(r) } label: {
                            Label(r.isPublished ? "Unpublish" : "Publish", systemImage: r.isPublished ? "eye.slash" : "eye")
                        }.tint(r.isPublished ? .orange : .green)
                    }
                    .disabled(busyId == r.id)
                }
            }
        }
        .navigationTitle("AMC Stations")
        .task { await load() }
        .refreshable { await load() }
    }

    private func reload() { Task { await load() } }

    private func load() async {
        guard sb.isAdminSignedIn else { return }
        loading = true; defer { loading = false }
        do { rows = try await sb.fetchAMCStationsAdmin(); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func togglePublish(_ r: SupabaseService.AdminAMCStationRow) {
        busyId = r.id
        Task {
            do { try await sb.setAMCStationPublished(id: r.id, published: !r.isPublished) } catch { self.error = error.localizedDescription }
            busyId = nil
            await load()
        }
    }

    private func delete(_ r: SupabaseService.AdminAMCStationRow) {
        busyId = r.id
        Task {
            do { try await sb.deleteAMCStation(id: r.id) } catch { self.error = error.localizedDescription }
            busyId = nil
            await load()
        }
    }
}

// MARK: - Builder

struct AMCStationBuilder: View {
    @EnvironmentObject var sb: SupabaseService
    var reload: () -> Void

    @State private var discipline: AMCDiscipline = .medicine
    /// The bucket inside the discipline ("" = not chosen yet).
    @State private var specialty = ""
    @State private var focus: AMCFocus = .history
    @State private var slug = ""
    @State private var scenario = ""
    @State private var tasks: [AMCTask] = []
    @State private var customTypes: [SupabaseService.AMCCustomTaskType] = []
    @State private var showCustom = false

    @State private var notePicks: [PhotosPickerItem] = []
    @State private var notesDone = 0
    @State private var notePaths: [String] = []
    @State private var noteThumbs: [UIImage] = []
    @State private var uploadingNotes = false
    @State private var readingStem = false
    @State private var stemNotes: [String] = []

    @State private var guidelines: [SupabaseService.AMCGuideline] = []
    @State private var pickedGuidelines: Set<String> = []

    @State private var imageTaskKey: String?
    @State private var imagePick: PhotosPickerItem?

    @State private var generating = false
    @State private var error: String?
    @State private var generatedJSON: String?

    private var total: Int { tasks.reduce(0) { $0 + $1.seconds } }
    private var totalText: String { "\(total / 60):\(String(format: "%02d", total % 60)) / 8:00" }
    private var imagesMissing: Bool { tasks.contains { $0.onScreen == .image && ($0.imageURL ?? "").isEmpty } }
    private var canGenerate: Bool {
        total == 480 && !scenario.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !generating && !uploadingNotes && !readingStem && !imagesMissing && !specialty.isEmpty
    }

    var body: some View {
        Form {
            if let error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }

            Section("Station") {
                Picker("Discipline", selection: $discipline) { ForEach(AMCDiscipline.allCases) { Text($0.label).tag($0) } }
                Picker("Specialty", selection: $specialty) {
                    Text("Choose…").tag("")
                    ForEach(AMCSpecialties.list(discipline.rawValue), id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: discipline) { _, d in
                    if !AMCSpecialties.list(d.rawValue).contains(specialty) { specialty = "" }
                }
                Picker("Main focus (PAA)", selection: $focus) { ForEach(AMCFocus.allCases) { Text($0.label).tag($0) } }
                TextField("Slug (optional, e.g. amc-chest-pain-1)", text: $slug)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }

            Section {
                PhotosPicker(selection: $notePicks, maxSelectionCount: nil, selectionBehavior: .ordered, matching: .images) {
                    Label(notePaths.isEmpty ? "Add photos of the relevant notes" : "\(notePaths.count) note photo(s) — change",
                          systemImage: "camera.fill")
                }
                if uploadingNotes { ProgressView("Uploading notes… \(notesDone) of \(notePicks.count)") }
                if !noteThumbs.isEmpty {
                    ScrollView(.horizontal) {
                        HStack { ForEach(Array(noteThumbs.enumerated()), id: \.offset) { _, img in
                            Image(uiImage: img).resizable().scaledToFill().frame(width: 64, height: 64).clipped().cornerRadius(8)
                        } }
                    }
                }
                if readingStem {
                    HStack(spacing: 8) { ProgressView(); Text("Reading the first photo — scenario, tasks and times…").font(.subheadline) }
                } else if !notePaths.isEmpty {
                    Button { Task { await readStem() } } label: {
                        Label("Read the first photo again", systemImage: "text.viewfinder")
                    }
                }
                ForEach(stemNotes, id: \.self) { n in
                    Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
                }
            } header: { Text("Your notes") } footer: {
                Text("Put the question page FIRST (the case with the tasks listed under it): Curion writes the scenario from it and adds the tasks with their times — History 4 min, other tasks 2 min unless the page says. Then add the other pages you need — no limit. Check everything before generating.")
            }

            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AMCTask.builtIns, id: \.type) { t in chip(t.label) { add(t) } }
                        ForEach(customTypes) { c in
                            chip(c.label) {
                                add(AMCTask(key: c.key, type: c.key, label: c.label, seconds: 120,
                                            talksTo: c.talksTo, whoAnswers: c.whoAnswers, onScreen: c.onScreen))
                            }
                        }
                        Button { showCustom = true } label: {
                            Image(systemName: "plus").font(.headline).padding(10).background(Circle().fill(CX.teal.opacity(0.15)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                }
            } header: { Text("Task bar — tap to add") } footer: {
                Text("“+” adds a custom task: name it and choose who the candidate talks to, who answers and what's on screen.")
            }

            Section {
                ForEach($tasks) { $t in taskRow($t) }
                    .onMove { tasks.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { tasks.remove(atOffsets: $0) }
                HStack {
                    Text("Total").font(.headline)
                    Spacer()
                    Text(totalText).font(.headline.monospacedDigit()).foregroundStyle(total == 480 ? .green : .red)
                }
            } header: {
                HStack { Text("Timeline"); Spacer(); EditButton().font(.caption) }
            } footer: {
                Text("Each task has a set time (players can tap Next to move on early). The total must be exactly 8:00 before you can generate or save.")
            }

            Section {
                TextEditor(text: $scenario).frame(minHeight: 140)
            } header: { Text("Scenario") } footer: {
                Text("Written from your first photo — edit it if needed. Candidates read this word for word in reading time, so it must not give away the diagnosis or findings. The generator also uses it to write the station.")
            }

            Section {
                if guidelines.isEmpty {
                    Text("No guidelines in the library yet — add AU / AMC links (or PDFs) in the guideline library.").foregroundStyle(.secondary)
                }
                ForEach(guidelines) { g in
                    Button {
                        if pickedGuidelines.contains(g.id) { pickedGuidelines.remove(g.id) } else { pickedGuidelines.insert(g.id) }
                    } label: {
                        HStack {
                            Image(systemName: pickedGuidelines.contains(g.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(pickedGuidelines.contains(g.id) ? CX.teal : .secondary)
                            VStack(alignment: .leading) {
                                Text(g.title).foregroundStyle(.primary)
                                Text([g.url.flatMap { URL(string: $0)?.host } ?? "PDF",
                                      g.discipline.flatMap { AMCDiscipline(rawValue: $0)?.label }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: g.url != nil ? "link" : "doc.richtext").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("Guidelines (Australian / AMC)") } footer: {
                Text("Kept separate from the simulator's US guidelines.")
            }

            Section {
                Button {
                    Task { await generate() }
                } label: {
                    HStack {
                        if generating { ProgressView() }
                        Text(generating ? "Generating… (up to 2 min)" : "Generate station")
                    }
                }
                .disabled(!canGenerate)
                if specialty.isEmpty { Text("Choose the specialty first — it's the bucket players find the case in.").font(.caption).foregroundStyle(.orange) }
                if imagesMissing { Text("Upload the real image for every image task first.").font(.caption).foregroundStyle(.orange) }
            } footer: {
                Text("Generates candidate info, the SP script, examiner info (aim, expectations, findings item by item, diagnosis) and the mark sheet. You review and save it as a draft.")
            }
        }
        .navigationTitle("New AMC station")
        .navigationDestination(isPresented: Binding(get: { generatedJSON != nil }, set: { if !$0 { generatedJSON = nil } })) {
            if let j = generatedJSON { AMCStationJSONEditor(initialJSON: j, reload: reload) }
        }
        .sheet(isPresented: $showCustom) {
            AMCCustomTaskSheet { label, talks, answers, screen in
                Task {
                    do {
                        try await sb.addAMCTaskType(label: label, talksTo: talks, whoAnswers: answers, onScreen: screen)
                        customTypes = (try? await sb.fetchAMCTaskTypes()) ?? customTypes
                        if let c = customTypes.first(where: { $0.label == label }) {
                            add(AMCTask(key: c.key, type: c.key, label: c.label, seconds: 120,
                                        talksTo: c.talksTo, whoAnswers: c.whoAnswers, onScreen: c.onScreen))
                        }
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
        .onChange(of: notePicks) { _, items in Task { await uploadNotes(items) } }
        .onChange(of: imagePick) { _, item in if let item, let key = imageTaskKey { Task { await uploadImage(item, key: key) } } }
        .task {
            customTypes = (try? await sb.fetchAMCTaskTypes()) ?? []
            guidelines = (try? await sb.fetchAMCGuidelines()) ?? []
        }
    }

    private func chip(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(CX.teal.opacity(0.15)))
                .foregroundStyle(CX.teal)
        }
        .buttonStyle(.plain)
    }

    private func add(_ t: AMCTask) {
        var t = t
        // Each instance needs its own key so the same task type can appear twice.
        let n = tasks.filter { $0.type == t.type }.count
        t.key = n == 0 ? t.type : "\(t.type)_\(n + 1)"
        let left = 480 - total
        if left > 0 { t.seconds = min(t.seconds, max(60, left)) }
        tasks.append(t)
    }

    @ViewBuilder private func taskRow(_ t: Binding<AMCTask>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(t.wrappedValue.label).font(.headline)
                Spacer()
                Stepper(t.wrappedValue.minutesText, value: t.seconds, in: 60...480, step: 30).fixedSize()
            }
            if t.wrappedValue.type != "ask_examiner" {
                Picker("Candidate talks to", selection: Binding(
                    get: { t.wrappedValue.talksTo },
                    set: { t.wrappedValue.setAudience($0) })) {
                    ForEach(AMCTalksTo.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Text("Talks to \(t.wrappedValue.talksTo.label.lowercased()) · \(t.wrappedValue.whoAnswers.label) answers · shows \(t.wrappedValue.onScreen.label.lowercased())")
                .font(.caption).foregroundStyle(.secondary)
            TextField("Instruction shown to the candidate (optional — the generator writes one)", text: t.instruction, axis: .vertical)
                .font(.subheadline)
            if t.wrappedValue.onScreen == .image {
                HStack {
                    if let s = t.wrappedValue.imageURL, let u = URL(string: s) {
                        AsyncImage(url: u) { $0.resizable().scaledToFill() } placeholder: { ProgressView() }
                            .frame(width: 56, height: 56).clipped().cornerRadius(6)
                    }
                    PhotosPicker(selection: Binding(get: { imagePick }, set: { imageTaskKey = t.wrappedValue.key; imagePick = $0 }),
                                 matching: .images) {
                        Label((t.wrappedValue.imageURL ?? "").isEmpty ? "Upload the real image" : "Replace image", systemImage: "photo")
                            .font(.subheadline)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func uploadNotes(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        uploadingNotes = true; notesDone = 0
        defer { uploadingNotes = false }
        // No limit on photos: upload 4 at a time, keep the order they were picked in.
        var results = [(path: String, thumb: UIImage)?](repeating: nil, count: items.count)
        var failed = 0
        await withTaskGroup(of: (Int, (String, UIImage)?).self) { group in
            var next = 0
            func add() {
                guard next < items.count else { return }
                let i = next, item = items[i]; next += 1
                group.addTask {
                    guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) else { return (i, nil) }
                    // Long edge ≤ 2400 px: still sharp for small print, light enough for a big stack.
                    let small = img.amcScaled(maxSide: 2400)
                    guard let jpg = small.jpegData(compressionQuality: 0.8),
                          let path = try? await SupabaseService.shared.uploadAMCNote(jpg) else { return (i, nil) }
                    return (i, (path, small.amcScaled(maxSide: 200)))
                }
            }
            for _ in 0..<min(4, items.count) { add() }
            for await (i, r) in group {
                if let r { results[i] = (r.0, r.1) } else { failed += 1 }
                notesDone += 1
                add()
            }
        }
        let ok = results.compactMap { $0 }
        let firstUploaded = results.first.map { $0 != nil } ?? false   // the question page
        notePaths = ok.map(\.path); noteThumbs = ok.map(\.thumb)
        if failed > 0 { error = "\(failed) photo(s) didn't upload. Pick them again to retry." }
        if firstUploaded { await readStem() }
        else if !ok.isEmpty { error = "The first photo (the question page) didn't upload, so the case wasn't read. Pick the photos again." }
    }

    /// Fill the scenario, tasks and times from the first photo (the question page).
    private func readStem() async {
        guard let first = notePaths.first else { return }
        readingStem = true; stemNotes = []
        defer { readingStem = false }
        do {
            let d = try await sb.readAMCStem(notePath: first, customTypes: customTypes)
            if !d.scenario.isEmpty { scenario = d.scenario }
            if let x = d.discipline { discipline = x }
            if let x = d.focus { focus = x }
            if !d.tasks.isEmpty { tasks = d.tasks }
            stemNotes = d.notes
        } catch { self.error = error.localizedDescription }
    }

    private func uploadImage(_ item: PhotosPickerItem, key: String) async {
        defer { imagePick = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data),
              let jpg = img.jpegData(compressionQuality: 0.9) else { return }
        do {
            let url = try await sb.uploadAMCStationImage(jpg)
            if let i = tasks.firstIndex(where: { $0.key == key }) { tasks[i].imageURL = url }
        } catch { self.error = error.localizedDescription }
    }

    private func generate() async {
        generating = true; error = nil
        defer { generating = false }
        do {
            generatedJSON = try await sb.generateAMCStation(
                scenario: scenario, discipline: discipline.rawValue, specialty: specialty, focus: focus.rawValue, tasks: tasks,
                notePaths: notePaths, guidelineIds: Array(pickedGuidelines),
                slug: slug.trimmingCharacters(in: .whitespaces))
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Custom task ("+")

struct AMCCustomTaskSheet: View {
    var onAdd: (String, AMCTalksTo, AMCWhoAnswers, AMCOnScreen) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var talksTo: AMCTalksTo = .examiner
    @State private var whoAnswers: AMCWhoAnswers = .nobody
    @State private var onScreen: AMCOnScreen = .examiner

    var body: some View {
        NavigationStack {
            Form {
                TextField("Task name (e.g. Interpret the ECG)", text: $name)
                Picker("Candidate talks to", selection: $talksTo) { ForEach(AMCTalksTo.allCases, id: \.self) { Text($0.label).tag($0) } }
                Picker("Who answers", selection: $whoAnswers) { ForEach(AMCWhoAnswers.allCases, id: \.self) { Text($0.label).tag($0) } }
                Picker("On screen", selection: $onScreen) { ForEach(AMCOnScreen.allCases, id: \.self) { Text($0.label).tag($0) } }
            }
            .navigationTitle("Custom task")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(name.trimmingCharacters(in: .whitespaces), talksTo, whoAnswers, onScreen)
                        dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - JSON review / edit / save

struct AMCStationJSONEditor: View {
    @EnvironmentObject var sb: SupabaseService
    @Environment(\.dismiss) private var dismiss
    let initialJSON: String
    var reload: () -> Void
    @State private var json = ""
    @State private var saving = false
    @State private var error: String?
    @State private var saved = false

    private static let template = """
    {
      "slug": "amc-example-1",
      "title": "Chest pain",
      "discipline": "medicine",
      "specialty": "Cardiology",
      "main_focus": "history_taking",
      "reading_seconds": 120,
      "is_published": false,
      "tasks": [],
      "candidate": {},
      "patient": {},
      "examiner": {},
      "marking": {},
      "sources": {}
    }
    """

    var body: some View {
        VStack(spacing: 0) {
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(8) }
            if saved { Text("Saved as \(isPublishedInJSON ? "published" : "draft").").font(.footnote).foregroundStyle(.green).padding(8) }
            TextEditor(text: $json)
                .font(.system(.footnote, design: .monospaced))
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .padding(.horizontal, 8)
        }
        .navigationTitle("Review station")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { Task { await save() } } label: { if saving { ProgressView() } else { Text("Save") } }
                    .disabled(saving)
            }
        }
        .onAppear { if json.isEmpty { json = initialJSON.isEmpty ? Self.template : initialJSON } }
    }

    private var isPublishedInJSON: Bool {
        ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any])?["is_published"] as? Bool ?? false
    }

    private func save() async {
        saving = true; error = nil; saved = false
        defer { saving = false }
        do { try await sb.upsertAMCStation(json: json); saved = true; reload() }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - Guideline library

struct AMCGuidelineLibraryView: View {
    @EnvironmentObject var sb: SupabaseService
    @State private var items: [SupabaseService.AMCGuideline] = []
    @State private var error: String?
    /// Links pasted in one go (one per line) and PDFs picked in one go, waiting to be saved.
    @State private var linkText = ""
    @State private var pending: [Pending] = []
    @State private var discipline: AMCDiscipline?
    @State private var importing = false
    @State private var saving = false
    @State private var savedCount = 0

    struct Pending: Identifiable {
        let id = UUID()
        var title: String
        let url: String?      // a link…
        let pdf: Data?        // …or a PDF
    }

    var body: some View {
        List {
            if let error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }

            Section {
                TextField("Paste links — one per line", text: $linkText, axis: .vertical)
                    .lineLimit(2...8)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { addLinks() } label: {
                    Label(linkCount == 1 ? "Add 1 link" : "Add \(linkCount) links", systemImage: "link.badge.plus")
                }.disabled(linkCount == 0)
                Button { importing = true } label: { Label("Upload PDFs", systemImage: "doc.badge.plus") }
            } header: { Text("Add guidelines") } footer: {
                Text("Paste as many links as you like (one per line), or pick several PDFs at once. Use links for sites the AI can open and PDFs for the rest. Australian / AMC sources only. The AI reads each link fresh every time you generate a station.")
            }

            if !pending.isEmpty {
                Section {
                    ForEach($pending) { $p in
                        HStack(spacing: 10) {
                            Image(systemName: p.url != nil ? "link" : "doc.richtext").foregroundStyle(.secondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                TextField("Title", text: $p.title)
                                Text(p.url.flatMap { URL(string: $0)?.host } ?? "PDF · \(ByteCountFormatter.string(fromByteCount: Int64(p.pdf?.count ?? 0), countStyle: .file))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { pending.remove(atOffsets: $0) }
                    Picker("Discipline (for all)", selection: $discipline) {
                        Text("Any").tag(AMCDiscipline?.none)
                        ForEach(AMCDiscipline.allCases) { Text($0.label).tag(Optional($0)) }
                    }
                    Button { Task { await saveAll() } } label: {
                        HStack {
                            if saving { ProgressView(); Text("Saving \(savedCount) of \(pending.count)…") }
                            else { Text(pending.count == 1 ? "Save 1 guideline" : "Save \(pending.count) guidelines") }
                        }
                    }.disabled(saving || pending.contains { $0.title.trimmingCharacters(in: .whitespaces).isEmpty })
                } header: { Text("Ready to save") } footer: {
                    Text("Check the titles — they're what you'll see when picking guidelines for a station. Swipe to remove one.")
                }
            }

            Section("Library") {
                if items.isEmpty { Text("Empty").foregroundStyle(.secondary) }
                ForEach(items) { g in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: g.url != nil ? "link" : "doc.richtext").foregroundStyle(.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.title)
                            Text([g.url.flatMap { URL(string: $0)?.host } ?? "PDF",
                                  g.discipline.flatMap { AMCDiscipline(rawValue: $0)?.label }].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { items[$0].id }
                    Task {
                        for id in ids { try? await sb.deleteAMCGuideline(id: id) }
                        await load()
                    }
                }
            }
        }
        .navigationTitle("Guideline library")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    pending.append(Pending(title: Self.niceTitle(url.deletingPathExtension().lastPathComponent), url: nil, pdf: data))
                }
            }
        }
        .task { await load() }
    }

    /// The pasted text split into web links (one per line; spaces/commas also split).
    private var parsedLinks: [String] {
        linkText.split(whereSeparator: { $0.isNewline || $0 == " " || $0 == "," })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.lowercased().hasPrefix("http") ? $0 : "https://" + $0 }
            .filter { URL(string: $0)?.host?.contains(".") == true }
    }
    private var linkCount: Int { parsedLinks.count }

    private func addLinks() {
        let known = Set(items.compactMap(\.url) + pending.compactMap(\.url))
        for link in parsedLinks where !known.contains(link) {
            pending.append(Pending(title: Self.title(forLink: link), url: link, pdf: nil))
        }
        linkText = ""
    }

    /// A readable starting title from the link: its last path part, else the site name.
    static func title(forLink link: String) -> String {
        guard let u = URL(string: link) else { return link }
        let last = u.deletingPathExtension().lastPathComponent
        let t = niceTitle(last.removingPercentEncoding ?? last)
        return (t.count >= 4 && t != "/") ? t : (u.host ?? link)
    }
    static func niceTitle(_ raw: String) -> String {
        let t = raw.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    private func load() async {
        do { items = try await sb.fetchAMCGuidelines(); error = nil } catch { self.error = error.localizedDescription }
    }

    private func saveAll() async {
        saving = true; savedCount = 0
        defer { saving = false }
        var failed: [Pending] = []
        for p in pending {
            let title = p.title.trimmingCharacters(in: .whitespaces)
            do {
                if let url = p.url { try await sb.addAMCGuidelineLink(url, title: title, discipline: discipline?.rawValue) }
                else if let data = p.pdf { try await sb.uploadAMCGuideline(data, title: title, discipline: discipline?.rawValue) }
                savedCount += 1
            } catch {
                failed.append(p); self.error = error.localizedDescription
            }
        }
        pending = failed
        if failed.isEmpty { discipline = nil; error = nil }
        await load()
    }
}

private extension UIImage {
    /// Downscale so the longest side is at most `maxSide` points (never upscales).
    func amcScaled(maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let k = maxSide / longest
        let target = CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        let fmt = UIGraphicsImageRendererFormat.default(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: target, format: fmt).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}
