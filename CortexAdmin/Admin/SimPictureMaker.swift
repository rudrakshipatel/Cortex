import SwiftUI
import UIKit

/// Makes the pictures for simulator results (X-ray…) and the short films of moving scans
/// (CT, MRI, echo…; see SimFilm), and puts each one on
/// its investigation. Runs by itself for every case that describes its pictures (see
/// SimResultImages), a few at a time, and carries on while the admin moves around.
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
    /// Cases being worked on. One picture at a time per case: saving one rewrites the case.
    private var busyCases: Set<String> = []
    private static let atOnce = 3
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

    /// Stills of moving scans (CT, MRI, echo…) made before films existed, not being remade now.
    func oldStills(_ rows: [SupabaseService.AdminSimCaseRow]) -> [(caseId: String, image: SimResultImage)] {
        rows.flatMap { row -> [(caseId: String, image: SimResultImage)] in
            guard let object = (try? JSONSerialization.jsonObject(with: Data(row.json.utf8))) as? [String: Any] else { return [] }
            return SimResultImages.images(in: object)
                .filter { SimResultImages.isOldStill(slug: row.slug, $0) && !working.contains(Self.key(row.id, $0.investigation)) }
                .map { (row.id, $0) }
        }
    }

    private func add(_ job: Job) {
        guard working.insert(Self.key(job.caseId, job.image.investigation)).inserted else { return }
        queue.append(job)
        next()
    }

    private func next() {
        while busyCases.count < Self.atOnce, let at = queue.firstIndex(where: { !busyCases.contains($0.caseId) }) {
            let job = queue.remove(at: at), key = Self.key(job.caseId, job.image.investigation)
            busyCases.insert(job.caseId)
            Task {
                do {
                    try await run(job)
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
                busyCases.remove(job.caseId)
                next()
            }
        }
        // A sleeping iPad would stop the work halfway.
        var awake = !busyCases.isEmpty
#if DEBUG
        awake = awake || Self.asked != nil
#endif
        UIApplication.shared.isIdleTimerDisabled = awake
    }

#if DEBUG
    private static let asked = ProcessInfo.processInfo.environment["CX_MAKE_SCANS"]
    private static let openedAt = Int(Date().timeIntervalSince1970)
    private var launchDone = false

    /// Test builds, started from the Mac with CX_MAKE_SCANS = "all" or case ids. While open they
    /// also take two signals from the Mac (devicectl device notification post): "….makescans.all"
    /// does every case, "….makescans.stop" drops what hasn't been started yet.
    func makeAskedAtLaunch() async {
        guard let asked = Self.asked, !launchDone else { return }
        launchDone = true
        _ = Self.openedAt
        UIApplication.shared.isIdleTimerDisabled = true
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, nil, { _, _, _, _, _ in
            Task { @MainActor in await SimPictureMaker.shared.makeScans("all") }
        }, "com.docriddles.cortexadmin.makescans.all" as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, nil, { _, _, _, _, _ in
            Task { @MainActor in SimPictureMaker.shared.dropWaiting() }
        }, "com.docriddles.cortexadmin.makescans.stop" as CFString, nil, .deliverImmediately)
        await listenForRedo()
        await makeScans(asked)
    }

    /// "….makescans.redo.<first 8 letters of the stored name>" makes that one picture again.
    private func listenForRedo() async {
        guard let rows = try? await SupabaseService.shared.fetchSimulatorCasesAdmin() else { return }
        for row in rows {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(row.json.utf8))) as? [String: Any] else { continue }
            for i in SimResultImages.images(in: object) {
                let id = SimResultImages.storageName(slug: row.slug, i).components(separatedBy: "/").last?.prefix(8) ?? ""
                CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
                    let id = (name?.rawValue as String?)?.components(separatedBy: ".").last ?? ""
                    Task { @MainActor in await SimPictureMaker.shared.redo(id) }
                }, "com.docriddles.cortexadmin.makescans.redo.\(id)" as CFString, nil, .deliverImmediately)
            }
        }
    }

    private func redo(_ id: String) async {
        guard id.count == 8, let rows = try? await SupabaseService.shared.fetchSimulatorCasesAdmin() else { return }
        for row in rows {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(row.json.utf8))) as? [String: Any] else { continue }
            for i in SimResultImages.images(in: object) where SimResultImages.storageName(slug: row.slug, i).contains(id) { make(i, caseId: row.id, redo: true) }
        }
    }

    /// Makes every scan that has no picture, turns older stills into films, and remakes films from
    /// before CX_REMAKE_BEFORE (Unix time). Asked again, it only does what is still missing.
    private func makeScans(_ asked: String) async {
        guard let rows = try? await SupabaseService.shared.fetchSimulatorCasesAdmin() else { return }
        let env = ProcessInfo.processInfo.environment
        let before = env["CX_REMAKE_BEFORE"].flatMap(Int.init) ?? 0
        let faulty = (env["CX_REMAKE"] ?? "").split(separator: ",").map(String.init)   // stored names of films to redo
        for row in rows where asked == "all" || asked.contains(row.id) {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(row.json.utf8))) as? [String: Any] else { continue }
            for i in SimResultImages.images(in: object) {
                let madeAt = (i.url ?? "").components(separatedBy: "?v=").last.flatMap(Int.init) ?? .max
                if SimResultImages.needsPicture(slug: row.slug, i) || SimResultImages.isOldStill(slug: row.slug, i) { make(i, caseId: row.id) }
                else if (i.motion != nil && madeAt < before) || (madeAt < Self.openedAt && faulty.contains { (i.url ?? "").contains($0) }) { make(i, caseId: row.id, redo: true) }
            }
            for i in SimResultImages.fromResults(in: object) { make(i, caseId: row.id) }
        }
    }

    private func dropWaiting() {
        for job in queue { working.remove(Self.key(job.caseId, job.image.investigation)) }
        queue = []
    }
#endif

    private func run(_ job: Job) async throws {
        let sb = SupabaseService.shared
        guard let row = try await sb.fetchSimulatorCaseAdmin(id: job.caseId), let slug = row["slug"] as? String else { return }
        var image = job.image
        let name = SimResultImages.storageName(slug: slug, image)
        if !job.redo, let url = await sb.existingCaseImage(named: name) {
            image.url = url                      // made before: the case was only sent or saved again
        } else {
            let patient = (row["intro"] as? [String: Any])?["patient"] as? [String: Any]
            let made = try await sb.makeResultPicture(image, age: patient?["age"], ageMonths: patient?["age_months"], sex: patient?["sex"] as? String)
            guard made["film"] as? String == image.motion?.rawValue else {
                throw SupabaseService.SBError.badRequest("The picture maker on the server can't make moving scans yet.")
            }
            guard let picture = Self.jpeg(made) else {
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

    private static func jpeg(_ made: [String: Any]) -> Data? {
        (made["image_base64"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(UIImage.init(data:))?.jpegData(compressionQuality: 0.88)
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
                Text(row.isEmpty ? "Loading…" : "This case has no scan results.").font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Result pictures")
        } footer: {
            Text("Each scan is pictured from its description (an X-ray as a still; a CT, MRI, ultrasound, echo or angiogram as a short looping video) and shown to the player with that result. To correct a picture, edit its description under truth → investigation_images and Save: a new one is made. Pictures are painted by AI. Check every picture before going live.")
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
            if let url = i.url.flatMap(URL.init(string:)), let motion = SimFilm.motion(of: url) {
                SimFilmFromLink(url: url, motion: motion).clipShape(RoundedRectangle(cornerRadius: 10))
            } else if let url = i.url.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() }
                    else if phase.error != nil { Text("Couldn't load the picture.").font(.caption).foregroundStyle(.secondary) }
                    else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            DisclosureGroup("Description") { Text(i.description).font(.footnote).textSelection(.enabled) }.font(.footnote)
            if let why = maker.failed[key] { Text(why).font(.caption).foregroundStyle(.red) }
            if busy {
                HStack(spacing: 8) { ProgressView(); Text(i.motion == nil ? "Making the picture…" : "Making the video…").font(.footnote).foregroundStyle(.secondary) }
            } else {
                let current = !SimResultImages.needsPicture(slug: slug, i)
                let old = SimResultImages.isOldStill(slug: slug, i)
                Button(old ? "Turn into a video" : current ? "Make a new version" : maker.failed[key] == nil ? (i.motion == nil ? "Make picture" : "Make video") : "Try again") {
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
