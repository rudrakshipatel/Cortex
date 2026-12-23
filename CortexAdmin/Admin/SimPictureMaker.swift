import SwiftUI
import UIKit

/// Makes the pictures for simulator results (ECG, X-ray, CT, MRI…) and puts each one on
/// its investigation. Runs by itself for every case that describes its pictures (see
/// SimResultImages), one picture at a time, and carries on while the admin moves around.
@MainActor
final class SimPictureMaker: ObservableObject {
    static let shared = SimPictureMaker()

    private struct Job { let caseId: String; let image: SimResultImage; let redo: Bool }

    /// "caseId|investigation" of pictures waiting or being made, and why others failed.
    @Published private(set) var working: Set<String> = []
    @Published private(set) var failed: [String: String] = [:]
    /// Goes up each time a picture is saved, so open screens reload.
    @Published private(set) var made = 0
    /// Set when the server can't make pictures at all; nothing more is tried until asked.
    @Published private(set) var stopped: String?

    private var queue: [Job] = []
    private var running = false
    private var checking = false

    static func key(_ caseId: String, _ investigation: String) -> String { "\(caseId)|\(investigation)" }

    func isWorking(on caseId: String) -> Int { working.filter { $0.hasPrefix(caseId + "|") }.count }
    func failures(on caseId: String) -> Int { failed.keys.filter { $0.hasPrefix(caseId + "|") }.count }

    /// Looks for cases with pictures still to make (when Curion Admin opens or comes back).
    func check() async {
        guard SupabaseService.shared.isAdminSignedIn, !checking else { return }
        checking = true; defer { checking = false }
        if let rows = try? await SupabaseService.shared.fetchSimulatorCasesAdmin() { start(rows) }
    }

    /// Queues every described picture that isn't made yet. A failed one waits for a tap,
    /// so a problem never pays for the same picture again and again.
    func start(_ rows: [SupabaseService.AdminSimCaseRow]) {
        guard stopped == nil else { return }
        for row in rows {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(row.json.utf8))) as? [String: Any] else { continue }
            for image in SimResultImages.images(in: object)
            where SimResultImages.needsPicture(slug: row.slug, image) && failed[Self.key(row.id, image.investigation)] == nil {
                add(Job(caseId: row.id, image: image, redo: false))
            }
        }
    }

    /// Asked for by the admin: a first picture, another try, or (redo) a new version.
    func make(_ image: SimResultImage, caseId: String, redo: Bool = false) {
        stopped = nil
        failed[Self.key(caseId, image.investigation)] = nil
        add(Job(caseId: caseId, image: image, redo: redo))
    }

    private func add(_ job: Job) {
        guard working.insert(Self.key(job.caseId, job.image.investigation)).inserted else { return }
        queue.append(job)
        guard !running else { return }
        running = true
        Task {
            while !queue.isEmpty {
                let next = queue.removeFirst(), key = Self.key(next.caseId, next.image.investigation)
                do {
                    try await run(next)
                    made += 1
                } catch {
                    failed[key] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    if case SupabaseService.SBError.http(404, _) = error {
                        // Not deployed: every other picture would fail the same way.
                        stopped = "The picture maker isn't switched on on the server yet."
                        failed = [:]; queue = []; working = []
                    }
                }
                working.remove(key)
            }
            running = false
        }
    }

    private func run(_ job: Job) async throws {
        let sb = SupabaseService.shared
        guard let row = try await sb.fetchSimulatorCaseAdmin(id: job.caseId), let slug = row["slug"] as? String else { return }
        var image = job.image
        let name = SimResultImages.storageName(slug: slug, image)
        if !job.redo, let url = await sb.existingCaseImage(named: name) {
            image.url = url                      // made before: the case was only sent or saved again
        } else {
            let patient = (row["intro"] as? [String: Any])?["patient"] as? [String: Any]
            let made = try await sb.makeResultPicture(image, age: patient?["age"], sex: patient?["sex"] as? String)
            guard let picture = try Self.jpeg(made, note: &image.note) else {
                throw SupabaseService.SBError.badRequest("The picture couldn't be read. Try again.")
            }
            image.url = try await sb.uploadCaseImage(picture, named: name) + "?v=\(Int(Date().timeIntervalSince1970))"
        }
        // Making it takes a while: put it on the case as it is now, changing nothing else.
        guard let now = try await sb.fetchSimulatorCaseAdmin(id: job.caseId), let truth = now["truth"] as? [String: Any] else { return }
        let updated = SimResultImages.assign(image, to: truth)
        guard !NSDictionary(dictionary: updated).isEqual(to: truth) else { return }
        try await sb.saveSimulatorCaseTruth(id: job.caseId, truth: updated)
    }

    /// The server sends a painted scan, or measurements for an ECG that is drawn here.
    private static func jpeg(_ made: [String: Any], note: inout String?) throws -> Data? {
        if let ecg = made["ecg"] as? [String: Any] {
            guard let spec = ECG12Spec(ecg), let sheet = ECG12LeadSheet.image(spec) else { return nil }
            note = spec.notDrawn.isEmpty ? nil : "Not shown on the drawing: " + spec.notDrawn.joined(separator: "; ")
            return UIImage(cgImage: sheet).jpegData(compressionQuality: 0.9)
        }
        note = nil
        return (made["image_base64"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(UIImage.init(data:))?.jpegData(compressionQuality: 0.88)
    }
}

/// The pictures of one saved case, in its editor.
struct SimPicturesSection: View {
    @ObservedObject private var maker = SimPictureMaker.shared
    let caseId: String
    @State private var row: [String: Any] = [:]
    @State private var loadError: String?

    private var slug: String { row["slug"] as? String ?? "" }
    private var images: [SimResultImage] { SimResultImages.images(in: row) }
    private var fromResults: [SimResultImage] { SimResultImages.fromResults(in: row) }

    var body: some View {
        Section {
            if let stopped = maker.stopped { Text(stopped).font(.footnote).foregroundStyle(.red) }
            if let loadError { Text(loadError).font(.footnote).foregroundStyle(.red) }
            ForEach(images) { picture($0) }
            if !fromResults.isEmpty {
                let busy = fromResults.contains { maker.working.contains(SimPictureMaker.key(caseId, $0.investigation)) }
                Button { fromResults.forEach { maker.make($0, caseId: caseId) } } label: {
                    HStack {
                        if busy { ProgressView() }
                        Label("Make pictures from the results (\(fromResults.count))", systemImage: "photo.badge.plus")
                    }
                }.disabled(busy)
                ForEach(fromResults) { i in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i.investigation).font(.footnote)
                        if let why = maker.failed[SimPictureMaker.key(caseId, i.investigation)] { Text(why).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
            if images.isEmpty && fromResults.isEmpty && loadError == nil {
                Text(row.isEmpty ? "Loading…" : "This case has no ECG or scan results.").font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Result pictures")
        } footer: {
            Text("Each ECG and scan is pictured from its description and shown to the player with that result. To correct a picture, edit its description under truth → investigation_images and Save: a new one is made. ECGs are drawn to scale, scans are painted by AI. Check every picture before going live.")
        }
        .task(id: maker.made) { await load() }
    }

    @ViewBuilder private func picture(_ i: SimResultImage) -> some View {
        let key = SimPictureMaker.key(caseId, i.investigation), busy = maker.working.contains(key)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(i.investigation).font(.subheadline.weight(.semibold))
                Spacer()
                Text(SimResultImages.labels[i.type] ?? "").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            if let url = i.url.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() }
                    else if phase.error != nil { Text("Couldn't load the picture.").font(.caption).foregroundStyle(.secondary) }
                    else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            if let note = i.note { Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            DisclosureGroup("Description") { Text(i.description).font(.footnote).textSelection(.enabled) }.font(.footnote)
            if let why = maker.failed[key] { Text(why).font(.caption).foregroundStyle(.red) }
            if busy {
                HStack(spacing: 8) { ProgressView(); Text("Making the picture…").font(.footnote).foregroundStyle(.secondary) }
            } else {
                let current = !SimResultImages.needsPicture(slug: slug, i)
                Button(current ? "Make a new version" : maker.failed[key] == nil ? "Make picture" : "Try again") {
                    maker.make(i, caseId: caseId, redo: current)
                }.font(.footnote.weight(.semibold)).buttonStyle(.borderless)
            }
        }.padding(.vertical, 4)
    }

    private func load() async {
        do {
            row = try await SupabaseService.shared.fetchSimulatorCaseAdmin(id: caseId) ?? [:]
            loadError = nil
        } catch { loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
    }
}
