import SwiftUI
import UniformTypeIdentifiers
import PDFKit

/// The specialty an admin can assign to a simulator case (written to `intro.specialty`,
/// which the player app prefers over its inferred specialty when bucketing cases).
enum SimAdminSpecialty {
    static let auto = "Auto (infer from title)"
    static let options: [String] = [
        "Cardiology", "Neurology", "Pulmonology", "Nephrology", "Gastroenterology",
        "Hepatology", "Endocrinology", "Dermatology", "Ophthalmology", "ENT",
        "Haematology", "Oncology", "Rheumatology", "Infectious Diseases",
        "Paediatrics", "Obstetrics & Gynaecology", "Psychiatry", "Orthopaedics",
        "Urology", "Emergency Medicine", "General Surgery", "General Medicine",
    ]
}

// MARK: - Simulator case authoring (admin)
//
// Simulator cases carry ground truth (history facts, exam findings, results,
// correct diagnosis/treatment and the scoring rubric) that must NEVER reach a
// player, so — unlike clinical cases — they are authored as raw JSON straight
// into `simulator_cases` (no public-read policy). This screen lists every
// simulator case (published or draft), and edits/creates them via a JSON
// editor. Publishing a case just flips `is_published`; players only ever see
// published cases (and only their safe `intro`) via get_simulator_cases().

struct SimulatorCasesView: View {
    @EnvironmentObject var sb: SupabaseService
    @ObservedObject private var pictures = SimPictureMaker.shared
    @ObservedObject private var videos = SimVideoUploader.shared
    @State private var rows: [SupabaseService.AdminSimCaseRow] = []
    @State private var loading = false
    @State private var error: String?
    @State private var busyId: String?
    @State private var oldStills: [(caseId: String, image: SimResultImage)] = []
    @State private var confirmFilms = false

    var body: some View {
        List {
            if let error {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            if !sb.isAdminSignedIn {
                Section { Text("Sign in under Cloud sync to author simulator cases.").foregroundStyle(.secondary) }
            }
            if let stopped = pictures.stopped {
                Section { Text(stopped).font(.footnote).foregroundStyle(.red) }
            }

            Section {
                NavigationLink {
                    SimCaseGeneratorView(reload: reload)
                } label: {
                    Label("Generate from guidelines (AI)", systemImage: "sparkles").foregroundStyle(CX.teal)
                }
            } footer: {
                Text("Give a short brief (e.g. “DKA, resident level”) and/or paste a guideline link. The server studies it and writes the full case — you review it and save. It never publishes on its own.")
            }

            Section {
                NavigationLink {
                    SimCaseEditor(initialJSON: "", reload: reload)
                } label: {
                    Label("Import structured case (blueprint)", systemImage: "wand.and.stars").foregroundStyle(CX.teal)
                }
            } footer: {
                Text("Paste a master-blueprint case JSON, then tap “Convert blueprint → case JSON”. It maps every field — including all investigations and treatments — into the app's shape with nothing dropped. Review and Save.")
            }

            Section {
                NavigationLink {
                    SimCaseEditor(initialJSON: SimJSONTemplate.blank, reload: reload)
                } label: {
                    Label("New simulator case (blank JSON)", systemImage: "plus.circle.fill").foregroundStyle(.secondary)
                }
            } footer: {
                Text("Opens the JSON editor pre-filled with a complete example. The AI patient only speaks facts from the case — ground truth stays on the server.")
            }

            if !oldStills.isEmpty {
                Section {
                    Button { confirmFilms = true } label: {
                        Label("Turn \(oldStills.count) older scan\(oldStills.count == 1 ? "" : "s") into videos", systemImage: "film.stack").foregroundStyle(CX.teal)
                    }
                    .confirmationDialog("Make \(oldStills.count) videos?", isPresented: $confirmFilms, titleVisibility: .visible) {
                        Button("Make videos") {
                            for old in oldStills { pictures.make(old.image, caseId: old.caseId) }
                            oldStills = []
                        }
                    } message: { Text("Each one is painted by the image model and costs a few US cents. The still is replaced when its video is ready.") }
                } footer: {
                    Text("CT, MRI, ultrasound, echo and angiogram results that still show one picture. New cases get videos by themselves. Keep Curion Admin open while they are made.")
                }
            }

            Section {
                if rows.isEmpty && !loading {
                    Text("No simulator cases yet.").font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    NavigationLink {
                        SimCaseEditor(initialJSON: row.json, caseId: row.id, reload: reload)
                    } label: {
                        rowLabel(row)
                    }
                }
                .onDelete(perform: delete)
            } header: {
                Text("Simulator cases · \(rows.count)")
            } footer: {
                if let have = videos.cases, !rows.isEmpty {
                    Text("Green dot: lecture video uploaded (\(rows.filter { have[$0.id] != nil }.count) of \(rows.count)). Red dot: no video yet. Open a case to add one.")
                }
            }
        }
        .navigationTitle("Simulator Cases")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .overlay { if loading && rows.isEmpty { ProgressView() } }
        .refreshable { await load() }
        .onAppear { reload() }
        .onChange(of: pictures.made) { reload() }
    }

    /// The one simulator case that's free for non-Pro players (see
    /// `SimCase.isFree` in the player app). Marked here so it isn't forgotten.
    private static let freeSimCaseSlug = "MED_SIM_CV_003_AFIB_RVR"

    private func rowLabel(_ row: SupabaseService.AdminSimCaseRow) -> some View {
        HStack(spacing: 12) {
            if let have = videos.cases {
                Circle().fill(have[row.id] != nil ? Color.green : Color.red).frame(width: 10, height: 10)
                    .accessibilityLabel(have[row.id] != nil ? "Lecture video uploaded" : "No lecture video")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.title).font(.subheadline.weight(.semibold))
                    if row.slug == Self.freeSimCaseSlug {
                        Text("FREE")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(CX.gold.opacity(0.2))
                            .foregroundStyle(CX.gold)
                            .clipShape(Capsule())
                    }
                }
                Text("\(row.slug) · \(row.difficulty)").font(.caption).foregroundStyle(.secondary)
                let making = pictures.isWorking(on: row.id), failed = pictures.failures(on: row.id)
                if making > 0 {
                    Label("Making \(making) picture\(making == 1 ? "" : "s")…", systemImage: "photo").font(.caption).foregroundStyle(CX.teal)
                } else if failed > 0 {
                    Label("\(failed) picture\(failed == 1 ? "" : "s") failed", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                }
                switch videos.jobs[row.id] {
                case .failed: Label("Video upload failed", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                case .some(let job): Label(job.text, systemImage: "video").font(.caption).foregroundStyle(CX.teal)
                case nil: EmptyView()
                }
            }
            Spacer()
            if busyId == row.id {
                ProgressView()
            } else {
                // Tap the badge to publish / unpublish without opening the editor.
                Button {
                    togglePublished(row)
                } label: {
                    Text(row.isPublished ? "LIVE" : "DRAFT")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(row.isPublished ? CX.teal.opacity(0.15) : Color.secondary.opacity(0.15))
                        .foregroundStyle(row.isPublished ? CX.teal : .secondary)
                        .clipShape(Capsule())
                }
                .buttonStyle(.borderless)
                .disabled(!sb.isAdminSignedIn)
            }
        }
    }

    // MARK: Loading
    private func reload() { Task { await load() } }

    private func load() async {
        guard sb.isAdminSignedIn else { rows = []; return }
        loading = true; defer { loading = false }
        do {
            rows = try await sb.fetchSimulatorCasesAdmin()
            pictures.start(rows)
            oldStills = pictures.oldStills(rows)
            error = nil
            await videos.refresh()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func togglePublished(_ row: SupabaseService.AdminSimCaseRow) {
        busyId = row.id
        Task {
            defer { busyId = nil }
            do {
                try await sb.setSimulatorCasePublished(id: row.id, published: !row.isPublished)
                await load()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func delete(at offsets: IndexSet) {
        let targets = offsets.map { rows[$0] }
        rows.remove(atOffsets: offsets)
        Task { for t in targets {
            if videos.cases?[t.id] != nil { try? await sb.removeCaseVideo(caseId: t.id) }   // the stored file goes too
            try? await sb.deleteSimulatorCase(id: t.id)
        }; await load() }
    }
}

// MARK: - JSON editor for one simulator case

private struct SimCaseEditor: View {
    @EnvironmentObject var sb: SupabaseService
    @Environment(\.dismiss) private var dismiss
    let reload: () -> Void
    let caseId: String?           // existing case → enables the Clinical Intents editor

    @State private var text: String
    @State private var showFileImporter = false
    @State private var saving = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false
    @State private var didSucceed = false
    // Guidelines attached to the case (shown in the player's debrief).
    @State private var guidelineLink = ""
    @State private var guidelinePDFURL = ""
    @State private var guidelinePDFName = ""
    @State private var showGuidelinePDFImporter = false
    @State private var uploadingPDF = false
    // Specialty bucket the case appears under (intro.specialty); "Auto" = inferred.
    @State private var specialty = SimAdminSpecialty.auto

    init(initialJSON: String, caseId: String? = nil, reload: @escaping () -> Void) {
        _text = State(initialValue: initialJSON)
        self.reload = reload
        // Prefer an explicit id; else read it from the case JSON (so an existing case
        // opened for editing can manage its clinical intents).
        if let caseId, !caseId.isEmpty { self.caseId = caseId }
        else if let d = initialJSON.data(using: .utf8),
                let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                let idStr = obj["id"] as? String, !idStr.isEmpty { self.caseId = idStr }
        else { self.caseId = nil }
        // Pre-fill the guideline fields from an existing case so they're visible
        // and not accidentally overwritten.
        if let d = initialJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let intro = obj["intro"] as? [String: Any] {
            let links: [String]
            if let arr = intro["guidelines"] as? [String] { links = arr }
            else if let s = intro["guidelines"] as? String { links = [s] }
            else { links = [] }
            for l in links {
                if l.lowercased().hasSuffix(".pdf") { _guidelinePDFURL = State(initialValue: l); _guidelinePDFName = State(initialValue: "Attached PDF") }
                else { _guidelineLink = State(initialValue: l) }
            }
            if let sp = (intro["specialty"] as? String)?.trimmingCharacters(in: .whitespaces), !sp.isEmpty {
                _specialty = State(initialValue: sp)
            }
        }
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 320)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("Simulator case JSON")
            } footer: {
                Text("A single case object, OR an array [ … ] of case objects for bulk insert. Each needs slug, title, difficulty, est_minutes, is_published, and the intro / truth / rubric blocks. Saving upserts on \"slug\" — re-saving the same slug edits it in place. Set \"is_published\": true to make a case live.")
            }


            if SimBlueprintConverter.isBlueprint(text) {
                Section {
                    Button { convertBlueprint() } label: {
                        Label("Convert blueprint → case JSON", systemImage: "wand.and.stars")
                            .fontWeight(.semibold)
                    }
                    .listRowBackground(CX.teal).foregroundStyle(.white)
                } footer: {
                    Text("This is a master-blueprint case. Convert it to the app's shape (intro / truth / rubric) — every investigation and treatment is mapped across exactly. Review the result, then Save.")
                }
            }

            SimMonitorECGSection(text: $text)

            if let caseId, sb.isAdminSignedIn { SimPicturesSection(caseId: caseId) }

            if sb.isAdminSignedIn { SimVideoSection(caseId: caseId) }

            Section {
                TextField("https://…", text: $guidelineLink)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                if guidelinePDFName.isEmpty {
                    Button { showGuidelinePDFImporter = true } label: {
                        HStack {
                            if uploadingPDF { ProgressView() }
                            Label(uploadingPDF ? "Uploading…" : "Attach guideline PDF", systemImage: "doc.badge.plus")
                        }
                    }.disabled(uploadingPDF || !sb.isAdminSignedIn)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.fill").foregroundStyle(CX.teal)
                        Text(guidelinePDFName).font(.subheadline).lineLimit(1)
                        Spacer()
                        Button { guidelinePDFName = ""; guidelinePDFURL = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Guidelines (optional)")
            } footer: {
                Text("Paste a guideline link and/or attach a PDF (uploaded and hosted). Whatever you add here is saved to the case and shown to players in the debrief. Applied automatically when you Save (and when you Convert a blueprint).")
            }

            Section {
                Picker("Specialty", selection: $specialty) {
                    Text(SimAdminSpecialty.auto).tag(SimAdminSpecialty.auto)
                    ForEach(SimAdminSpecialty.options, id: \.self) { Text($0).tag($0) }
                }
            } header: {
                Text("Specialty")
            } footer: {
                Text("Which specialty bucket this case appears under for players. “Auto” lets the app infer it from the title and complaint. Applied when you Save (writes intro.specialty).")
            }

            Section {
                Button { showFileImporter = true } label: {
                    Label("Import a .json file", systemImage: "doc.badge.plus")
                }
                Button { text = SimJSONTemplate.blank } label: {
                    Label("Load single-case example", systemImage: "text.badge.star")
                }
                Button { text = SimJSONTemplate.bulk } label: {
                    Label("Load bulk (array) example", systemImage: "square.stack.3d.up.fill")
                }
            }

            Section {
                Button { save() } label: {
                    HStack {
                        if saving { ProgressView() }
                        Label("Save to server", systemImage: "icloud.and.arrow.up.fill")
                            .fontWeight(.semibold)
                    }.frame(maxWidth: .infinity)
                }
                .disabled(text.trimmed.isEmpty || !sb.isAdminSignedIn || saving)
                .listRowBackground(text.trimmed.isEmpty || !sb.isAdminSignedIn ? Color.gray.opacity(0.3) : CX.teal)
                .foregroundStyle(.white)
            } footer: {
                Text(sb.isAdminSignedIn ? "Creates or updates this simulator case for all Pro users."
                                        : "Sign in under Cloud sync to save.")
            }
        }
        .navigationTitle("Edit Simulator Case")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.json], allowsMultipleSelection: false) { handleFile($0) }
        .fileImporter(isPresented: $showGuidelinePDFImporter,
                      allowedContentTypes: [.pdf], allowsMultipleSelection: false) { handleGuidelinePDF($0) }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK") { if didSucceed { reload(); dismiss() } }
        } message: { Text(alertMessage) }
    }

    /// The guideline links to attach: the pasted URL and/or the uploaded PDF URL.
    private var guidelineLinks: [String] {
        [guidelineLink, guidelinePDFURL].map { $0.trimmed }.filter { !$0.isEmpty }
    }

    private func convertBlueprint() {
        do {
            var out = SimResultImages.attach(fromBlueprint: text, to: try SimBlueprintConverter.convert(text))
            out = try SimBlueprintConverter.applyGuidelines(to: out, links: guidelineLinks)
            text = out
        } catch {
            didSucceed = false
            alertTitle = "Couldn't convert"
            alertMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            showAlert = true
        }
    }

    private func handleGuidelinePDF(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            alertTitle = "Couldn't read PDF"; alertMessage = "That file couldn't be read."
            didSucceed = false; showAlert = true; return
        }
        let fileName = url.lastPathComponent
        uploadingPDF = true
        Task {
            defer { uploadingPDF = false }
            do {
                let publicURL = try await sb.uploadGuidelinePDF(data)
                guidelinePDFURL = publicURL
                guidelinePDFName = fileName
            } catch {
                alertTitle = "Upload failed"
                alertMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                didSucceed = false; showAlert = true
            }
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                // Attach any guideline link / uploaded PDF to the case before saving.
                if !guidelineLinks.isEmpty {
                    text = try SimBlueprintConverter.applyGuidelines(to: text, links: guidelineLinks)
                }
                // Write the chosen specialty into intro.specialty (or clear it on "Auto").
                text = Self.applySpecialty(to: text, specialty: specialty)
                let n = try await sb.upsertSimulatorCases(json: text)
                didSucceed = true
                alertTitle = "Saved"
                alertMessage = "\(n) simulator case\(n == 1 ? "" : "s") saved to the server."
            } catch {
                didSucceed = false
                alertTitle = "Save failed"
                alertMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            showAlert = true
        }
    }

    /// Write the chosen specialty into `intro.specialty` on the case JSON (a single
    /// object or an array of them). "Auto" removes the key so the app infers it.
    /// Returns the JSON unchanged when nothing needs to change (so raw-JSON edits
    /// aren't gratuitously reformatted).
    static func applySpecialty(to json: String, specialty: String) -> String {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else { return json }
        let setAuto = (specialty == SimAdminSpecialty.auto)
        var changed = false
        func patch(_ obj: [String: Any]) -> [String: Any] {
            var o = obj
            var intro = o["intro"] as? [String: Any] ?? [:]
            let cur = intro["specialty"] as? String
            if setAuto {
                if cur != nil { intro.removeValue(forKey: "specialty"); changed = true }
            } else if cur != specialty {
                intro["specialty"] = specialty; changed = true
            }
            if o["intro"] != nil || !setAuto { o["intro"] = intro }
            return o
        }
        let result: Any
        if let obj = root as? [String: Any] { result = patch(obj) }
        else if let arr = root as? [[String: Any]] { result = arr.map(patch) }
        else { return json }
        guard changed else { return json }
        if let out = try? JSONSerialization.data(withJSONObject: result,
                                                 options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           let s = String(data: out, encoding: .utf8) { return s }
        return json
    }

    private func handleFile(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8) {
            text = s
        } else {
            alertTitle = "Couldn't read file"; alertMessage = "The file couldn't be read as text."
            didSucceed = false; showAlert = true
        }
    }
}

// MARK: - Generate a case from a plain-language brief (AI)

private struct SimCaseGeneratorView: View {
    @EnvironmentObject var sb: SupabaseService
    let reload: () -> Void

    @State private var link = ""
    @State private var details = ""
    @State private var pdfText = ""
    @State private var pdfName = ""
    @State private var showPDFImporter = false
    @State private var generating = false
    @State private var error: String?
    @State private var generated: String?          // set → push the editor for review

    var body: some View {
        Form {
            if !sb.isAdminSignedIn {
                Section { Text("Sign in under Cloud sync to generate cases.").foregroundStyle(.secondary) }
            }
            if let error {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }

            Section {
                TextField("https://…", text: $link)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Guideline link")
            } footer: {
                Text("Paste a clinical guideline / article link. The server reads the page and fills in anything your case details leave out. (Sites that block bots — e.g. many journals — can't be read; attach a PDF instead.)")
            }

            Section {
                if pdfName.isEmpty {
                    Button { showPDFImporter = true } label: {
                        Label("Attach guideline PDF", systemImage: "doc.badge.plus")
                    }
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.fill").foregroundStyle(CX.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pdfName).font(.subheadline).lineLimit(1)
                            Text("\(pdfText.count) characters read").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { pdfName = ""; pdfText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Guideline PDF (optional)")
            } footer: {
                Text("Attach a text-based guideline PDF — its text is read on your device and used to build the case. Scanned / image-only PDFs can't be read.")
            }

            Section {
                TextEditor(text: $details)
                    .frame(minHeight: 300)
                    .autocorrectionDisabled()
            } header: {
                Text("Case details")
            } footer: {
                Text("Write or paste the case in plain language — a one-line idea or a full spec (demographics, vitals, investigations with results, correct diagnosis, correct vs contraindicated management, scoring, etc.). The model reads all of it and builds the case, faithfully using every specific you give and the guideline for the rest.")
            }

            Section {
                Button { generate() } label: {
                    HStack {
                        if generating { ProgressView() }
                        Label(generating ? "Writing the case…" : "Generate case", systemImage: "sparkles")
                            .fontWeight(.semibold)
                    }.frame(maxWidth: .infinity)
                }
                .disabled(!canGenerate || generating)
                .listRowBackground(canGenerate ? CX.teal : Color.gray.opacity(0.3))
                .foregroundStyle(.white)
            } footer: {
                Text("The model combines your case details with the guideline and writes the full case. You review it next and tap Save — nothing goes live until you publish it.")
            }
        }
        .navigationTitle("Generate Case")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showPDFImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: false) { handlePDF($0) }
        .navigationDestination(isPresented: Binding(get: { generated != nil },
                                                    set: { if !$0 { generated = nil } })) {
            if let g = generated { SimCaseEditor(initialJSON: g, reload: reload) }
        }
    }

    private var canGenerate: Bool {
        sb.isAdminSignedIn && !(link.trimmed.isEmpty && details.trimmed.isEmpty && pdfText.isEmpty)
    }

    private func generate() {
        generating = true; error = nil
        Task {
            defer { generating = false }
            do {
                generated = try await sb.generateSimulatorCase(
                    brief: details.trimmed, url: link.trimmed, sourceText: pdfText, difficulty: nil)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// Extract text from a picked PDF on-device (PDFKit). Text-based PDFs only.
    private func handlePDF(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let doc = PDFDocument(url: url) else {
            error = "Couldn't open that PDF."; return
        }
        var text = ""
        for i in 0..<doc.pageCount {
            if let s = doc.page(at: i)?.string { text += s + "\n" }
            if text.count > 40_000 { break }   // cap (the server also caps to 40k)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 100 else {
            error = "That PDF has no readable text (it may be scanned images). Try a text-based PDF, or paste the text into Case details."
            pdfText = ""; pdfName = ""; return
        }
        pdfText = String(trimmed.prefix(40_000))
        pdfName = url.lastPathComponent
        error = nil
    }
}

// MARK: - Template

enum SimJSONTemplate {
    /// A complete, ready-to-edit simulator case (mirrors the seeded SIM_001). The
    /// menus in `intro` carry NO correctness — correctness lives in truth/rubric.
    static let blank = """
    {
      "slug": "SIM_002",
      "title": "New Simulator Case",
      "difficulty": "Resident",
      "est_minutes": 12,
      "is_published": false,
      "intro": {
        "patient": { "name": "Sarah Wilson", "age": 45, "sex": "female", "avatar": "case-img-1" },
        "chief_complaint": "I've been having chest pain.",
        "personality": { "anxiety": "moderate", "cooperation": "high", "talkativeness": "low", "health_literacy": "low", "language": "english" },
        "menus": {
          "exam": ["General", "Cardiovascular", "Respiratory", "Abdominal", "Neurological"],
          "investigations": ["ECG", "Troponin", "CBC", "Chest X-ray", "Echocardiogram", "D-dimer"],
          "diagnosis": ["Acute Coronary Syndrome", "Pericarditis", "Gastro-oesophageal reflux", "Musculoskeletal chest pain"],
          "treatment": ["Aspirin + urgent PCI activation", "Observation only", "Antibiotics", "Proton-pump inhibitor alone"]
        }
      },
      "truth": {
        "history": {
          "onset": "It started this morning, about three hours ago.",
          "location": "It's right in the middle of my chest.",
          "character": "A heavy, pressing feeling.",
          "radiation": "Sometimes it goes into my left arm.",
          "severity": "About seven out of ten.",
          "timing": "It's been there pretty constantly since it started.",
          "aggravating": "It felt worse when I walked to the kitchen.",
          "relieving": "Sitting still helps a little, but it doesn't go away."
        },
        "associated_symptoms": "I've been sweating a lot and feel a bit sick.",
        "past_medical_history": "I have high blood pressure and high cholesterol.",
        "medications": "I take a little white tablet for my blood pressure, doctor — I don't know the name.",
        "allergies": "No allergies that I know of.",
        "family_history": "My father had a heart attack at 52.",
        "social_history": { "smoking": "I smoke about ten cigarettes a day.", "alcohol": "Just socially.", "occupation": "I'm a school teacher." },
        "vital_signs": { "HR": "104 bpm", "BP": "148/92 mmHg", "RR": "18", "SpO2": "96% RA", "Temp": "37.0°C" },
        "physical_exam": {
          "General": "Anxious, diaphoretic, alert and oriented.",
          "Cardiovascular": "HR 104 regular, BP 148/92, S4 present, no murmur, no raised JVP.",
          "Respiratory": "Chest clear, no crackles, normal expansion.",
          "Abdominal": "Soft, non-tender, no organomegaly.",
          "Neurological": "Grossly intact, no focal deficit."
        },
        "investigations": {
          "ECG": "ST-segment elevation in leads II, III and aVF with reciprocal changes.",
          "Troponin": "Troponin I: 2.4 ng/mL (markedly elevated).",
          "CBC": "Haemoglobin, white cells and platelets within normal limits.",
          "Chest X-ray": "Clear lung fields, normal cardiac silhouette, no widened mediastinum.",
          "Echocardiogram": "Regional wall-motion abnormality of the inferior wall.",
          "D-dimer": "Within normal limits."
        },
        "diagnosis": "Acute Coronary Syndrome",
        "differentials": ["Pericarditis", "Gastro-oesophageal reflux", "Musculoskeletal chest pain", "Pulmonary embolism"]
      },
      "rubric": {
        "history": { "required": ["onset", "location", "character", "radiation", "severity", "associated_symptoms", "past_medical_history", "medications", "family_history", "social_history"] },
        "exam": { "indicated": ["General", "Cardiovascular"] },
        "investigations": { "indicated": ["ECG", "Troponin"], "critical": ["ECG"], "unnecessary": ["D-dimer", "Echocardiogram"] },
        "treatment": { "appropriate": ["Aspirin + urgent PCI activation"], "harmful": ["Antibiotics", "Observation only"] }
      }
    }
    """

    /// The same complete example, twice, wrapped in an array — to show the shape
    /// for bulk insert. Each entry gets its own slug; edit the contents per case.
    static var bulk: String {
        let a = blank.replacingOccurrences(of: "\"SIM_002\"", with: "\"SIM_101\"")
        let b = blank
            .replacingOccurrences(of: "\"SIM_002\"", with: "\"SIM_102\"")
            .replacingOccurrences(of: "\"New Simulator Case\"", with: "\"Second Example Case\"")
        return "[\n\(a),\n\(b)\n]"
    }
}
