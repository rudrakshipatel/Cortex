import SwiftUI
import UIKit

extension SimFilm {
    /// The nine frames of a stored sheet, cut apart; nil when it can't be read.
    static func frames(_ sheet: UIImage) -> [UIImage]? {
        // Decoded once here, so playing never decodes the whole sheet again.
        guard let cg = (sheet.preparingForDisplay() ?? sheet).cgImage, cg.width >= side, cg.height >= side else { return nil }
        let cut = (0..<frameCount).compactMap { cg.cropping(to: rect($0, width: cg.width, height: cg.height)).map { UIImage(cgImage: $0) } }
        return cut.count == frameCount ? cut : nil
    }
}

/// Plays a moving scan on a loop. With Reduce Motion on it stands still on its best frame.
struct SimFilmView: View {
    let frames: [UIImage]
    let motion: SimFilm.Motion
    var playing = true

    var body: some View {
        TimelineView(.animation(minimumInterval: motion.step, paused: !playing)) { context in
            Image(uiImage: frames[index(context.date)]).resizable().scaledToFit()
        }
    }

    private func index(_ now: Date) -> Int {
        guard playing else { return motion.still }
        let order = motion.order
        return order[Int(now.timeIntervalSinceReferenceDate / motion.step) % order.count]
    }
}

/// A stored film, loaded from its link (Curion Admin's preview).
struct SimFilmFromLink: View {
    let url: URL
    let motion: SimFilm.Motion
    @State private var frames: [UIImage]?
    @State private var failed = false

    var body: some View {
        Group {
            if let frames { SimFilmView(frames: frames, motion: motion) }
            else if failed { Text("Couldn't load the video.").font(.caption).foregroundStyle(.secondary) }
            else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
        }
        .task(id: url) {
            frames = nil; failed = false
            let data = try? await URLSession.shared.data(from: url).0
            frames = data.flatMap(UIImage.init(data:)).flatMap(SimFilm.frames)
            failed = frames == nil && !Task.isCancelled
        }
    }
}
