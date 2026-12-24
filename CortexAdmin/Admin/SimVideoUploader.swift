import SwiftUI
import AVKit
import PhotosUI
import UniformTypeIdentifiers

/// Uploads the lecture videos of simulator cases, one at a time, and carries on while
/// the admin moves around the app. Also knows which cases have one (the red/green dot).
@MainActor
final class SimVideoUploader: ObservableObject {
    static let shared = SimVideoUploader()

    enum Job: Equatable {
        case waiting, preparing, uploading(Double), failed(String)
        var text: String {
            switch self {
            case .waiting: return "Video waiting…"
            case .preparing: return "Preparing the video…"
            case .uploading(let p): return p >= 1 ? "Finishing…" : "Uploading the video… \(Int(p * 100))%"
            case .failed(let why): return why
            }
        }
        var isFailed: Bool { if case .failed = self { return true }; return false }
    }

    /// Cases that have a video. nil until known (or when the server doesn't have videos yet).
    @Published private(set) var cases: [String: SupabaseService.CaseVideoInfo]?
    @Published private(set) var jobs: [String: Job] = [:]

    private var queue: [(caseId: String, file: URL)] = []
    private var running = false

    func isBusy(_ caseId: String) -> Bool { jobs[caseId].map { !$0.isFailed } ?? false }

    func refresh() async {
        if let now = try? await SupabaseService.shared.caseVideosAdmin() { cases = now }
    }

    /// `file` must be a copy this uploader may delete.
    func upload(_ file: URL, caseId: String) {
        guard !isBusy(caseId) else { return Self.discard(file) }
        jobs[caseId] = .waiting
        queue.append((caseId, file))
        guard !running else { return }
        running = true
        Task {
            UIApplication.shared.isIdleTimerDisabled = true       // a locked phone would stop the upload
            while !queue.isEmpty {
                let next = queue.removeFirst()
                do {
                    try await run(next.file, next.caseId)
                    jobs[next.caseId] = nil
                } catch {
                    jobs[next.caseId] = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
                Self.discard(next.file)
            }
            UIApplication.shared.isIdleTimerDisabled = false
            running = false
        }
    }

    func fail(_ caseId: String, _ why: String) { if !isBusy(caseId) { jobs[caseId] = .failed(why) } }

    func remove(_ caseId: String) async {
        jobs[caseId] = .waiting
        do { try await SupabaseService.shared.removeCaseVideo(caseId: caseId); jobs[caseId] = nil }
        catch { jobs[caseId] = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        await refresh()
    }

    private func run(_ picked: URL, _ caseId: String) async throws {
        jobs[caseId] = .preparing
        let (file, seconds) = try await Self.prepare(picked)
        defer { if file != picked { Self.discard(file) } }
        let bytes = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let link = try await SupabaseService.shared.caseVideoUploadLink(caseId: caseId, bytes: bytes)
        jobs[caseId] = .uploading(0)
        try await Self.send(file, to: link.url) { [weak self] part in
            Task { @MainActor in
                guard let self, case .uploading(let shown) = self.jobs[caseId], part >= shown + 0.01 || part >= 1 else { return }
                self.jobs[caseId] = .uploading(part)
            }
        }
        jobs[caseId] = .uploading(1)
        try await SupabaseService.shared.saveCaseVideo(caseId: caseId, key: link.key, seconds: seconds)
        await refresh()
    }

    /// An MP4 that starts playing before it has fully loaded: the same picture and sound
    /// (nothing is re-encoded), with the file's index moved to the front.
    static func prepare(_ picked: URL) async throws -> (file: URL, seconds: Int) {
        let asset = AVURLAsset(url: picked)
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0,
              let video = try? await asset.loadTracks(withMediaType: .video), !video.isEmpty else {
            throw SupabaseService.SBError.badRequest("This file isn't a video that can be played.")
        }
        let out = folder().appendingPathComponent("lecture.mp4")
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(.mp4) else {
            throw SupabaseService.SBError.badRequest("This video can't be saved as MP4. Export it as MP4 (H.264) and try again.")
        }
        export.outputURL = out; export.outputFileType = .mp4; export.shouldOptimizeForNetworkUse = true
        await export.export()
        guard export.status == .completed else {
            throw SupabaseService.SBError.badRequest("This video can't be saved as MP4. Export it as MP4 (H.264) and try again.")
        }
        return (out, max(1, Int(duration.seconds.rounded())))
    }

    private static func send(_ file: URL, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120; config.timeoutIntervalForResource = 2 * 3600
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let answer: URLResponse
        do { (_, answer) = try await session.upload(for: req, fromFile: file, delegate: Progress(progress)) }
        catch { throw SupabaseService.SBError.badRequest("The upload stopped. Check your connection, keep Curion Admin open and try again.") }
        guard let code = (answer as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else {
            throw SupabaseService.SBError.badRequest("The video storage refused the upload (\((answer as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
    }

    private final class Progress: NSObject, URLSessionTaskDelegate {
        let report: @Sendable (Double) -> Void
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData: Int64, totalBytesSent sent: Int64, totalBytesExpectedToSend all: Int64) {
            if all > 0 { report(Double(sent) / Double(all)) }
        }
    }

    // MARK: Working copies (each in its own temporary folder)

    nonisolated static func folder() -> URL {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("lecture-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }
    nonisolated static func copy(_ file: URL) throws -> URL {
        let to = folder().appendingPathComponent("picked." + (file.pathExtension.isEmpty ? "mp4" : file.pathExtension))
        try FileManager.default.copyItem(at: file, to: to)
        return to
    }
    nonisolated private static func discard(_ file: URL) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
}

/// A video chosen from Photos.
private struct PickedMovie: Transferable {
    let file: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { PickedMovie(file: try SimVideoUploader.copy($0.file)) }
    }
}

/// The lecture video of one case, in its editor.
struct SimVideoSection: View {
    let caseId: String?
    @ObservedObject private var videos = SimVideoUploader.shared
    @State private var fromPhotos: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var opening = false
    @State private var confirmRemove = false
    @State private var preview: AVPlayer?
    @State private var previewError: String?

    var body: some View {
        Section {
            if let caseId { content(caseId) } else {
                Text("Save the case first. Then open it from the list to add its video.").font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Lecture video (optional)")
        } footer: {
            Text("Players see it in the debrief after finishing this case. Without a video, nothing about it is shown. MP4 works best. Keep Curion Admin open until the upload finishes.")
        }
    }

    @ViewBuilder private func content(_ caseId: String) -> some View {
        let info = videos.cases?[caseId], busy = videos.isBusy(caseId) || opening
        HStack(spacing: 10) {
            Circle().fill(info != nil ? Color.green : Color.red).frame(width: 10, height: 10).accessibilityHidden(true)
            Text(info != nil ? "Video uploaded" : "No video yet").font(.subheadline.weight(.semibold))
            Spacer()
            if let info { Text(Self.detail(info)).font(.caption).foregroundStyle(.secondary) }
        }
        .task { if videos.cases == nil { await videos.refresh() } }

        if let preview, info != nil {
            VideoPlayer(player: preview).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
                .onDisappear { preview.pause() }
        }
        if let previewError { Text(previewError).font(.footnote).foregroundStyle(.red) }

        switch videos.jobs[caseId] {
        case .failed(let why): Text(why).font(.footnote).foregroundStyle(.red)
        case .uploading(let p)?:
            VStack(alignment: .leading, spacing: 6) { ProgressView(value: p); Text(Job.uploading(p).text).font(.footnote).foregroundStyle(.secondary) }
        case .some(let job): HStack(spacing: 8) { ProgressView(); Text(job.text).font(.footnote).foregroundStyle(.secondary) }
        case nil: if opening { HStack(spacing: 8) { ProgressView(); Text("Opening the video…").font(.footnote).foregroundStyle(.secondary) } }
        }

        if !busy {
            Button { choosingFile = true } label: {
                Label(info == nil ? "Upload from Files" : "Replace from Files", systemImage: "folder")
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.mpeg4Movie, .quickTimeMovie]) { picked($0, caseId) }
            PhotosPicker(selection: $fromPhotos, matching: .videos, preferredItemEncoding: .current) {
                Label(info == nil ? "Upload from Photos" : "Replace from Photos", systemImage: "photo.on.rectangle")
            }
            .onChange(of: fromPhotos) { _, item in if let item { picked(item, caseId) } }
            if info != nil {
                if preview == nil { Button { watch(caseId) } label: { Label("Watch it", systemImage: "play.circle") } }
                Button(role: .destructive) { confirmRemove = true } label: { Label("Remove the video", systemImage: "trash") }
                    .confirmationDialog("Remove this case's video?", isPresented: $confirmRemove, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) { preview = nil; Task { await videos.remove(caseId) } }
                    } message: { Text("It is deleted from the storage. Players no longer see it.") }
            }
        }
    }

    private typealias Job = SimVideoUploader.Job

    private static func detail(_ i: SupabaseService.CaseVideoInfo) -> String {
        let size = ByteCountFormatter.string(fromByteCount: i.bytes, countStyle: .file)
        return i.seconds.map { "\(Duration.seconds($0).formatted(.time(pattern: $0 >= 3600 ? .hourMinuteSecond : .minuteSecond))) · \(size)" } ?? size
    }

    private func picked(_ result: Result<URL, Error>, _ caseId: String) {
        guard case .success(let url) = result else { return }
        start(caseId) {
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            return try SimVideoUploader.copy(url)
        }
    }

    private func picked(_ item: PhotosPickerItem, _ caseId: String) {
        fromPhotos = nil
        start(caseId) { try await item.loadTransferable(type: PickedMovie.self)?.file }
    }

    /// Takes a copy of the chosen video (in the background: it can be large), then uploads it.
    private func start(_ caseId: String, _ copy: @escaping @Sendable () async throws -> URL?) {
        opening = true; preview = nil; previewError = nil
        Task {
            let file = try? await Task.detached(operation: copy).value
            opening = false
            if let file { videos.upload(file, caseId: caseId) }
            else { videos.fail(caseId, "Couldn't open this video. If it's in iCloud, download it to this device first.") }
        }
    }

    private func watch(_ caseId: String) {
        previewError = nil
        Task {
            do {
                guard let v = try await SupabaseService.shared.previewCaseVideo(caseId: caseId) else { return }
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                let p = AVPlayer(url: v.url); preview = p; p.play()
            } catch { previewError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }
}
