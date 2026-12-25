import SwiftUI
import UIKit

/// A scan result: the picture alone first, so the player reads it themselves.
/// "Reveal findings", at the bottom right under it, then shows the written finding.
struct SimPictureResult: View {
    @ObservedObject var store: SimulatorStore
    let row: SimMonitorRow

    private var revealed: Bool { store.revealedFindings.contains(row.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            picture
            HStack(alignment: .center, spacing: 12) {
                if row.imageURL != nil || store.investigationImages[row.name] != nil {
                    Text("AI illustration, not a real scan")
                        .font(Sim.mono(9)).foregroundStyle(Sim.faint)
                }
                Spacer(minLength: 0)
                if !revealed { revealButton }
            }
            if revealed {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.abnormal || row.critical ? "ABNORMAL" : "NORMAL").font(Sim.mono(9, .bold))
                        .foregroundStyle(row.critical ? Sim.danger : (row.abnormal ? Sim.warn : Sim.ok))
                    Text(row.value).font(Sim.title(14)).foregroundStyle(row.critical ? Sim.danger : (row.abnormal ? Sim.warn : Sim.dim))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var picture: some View {
        if let url = row.imageURL {
            SimStoredPicture(url: url, name: row.name)
        } else if let image = store.investigationImages[row.name].flatMap(UIImage.init(data:)) {
            SimPicture(image: image, name: row.name, motion: row.motion)
        } else if store.imageFailed.contains(row.name) {
            Button { store.imageFailed.remove(row.name) } label: {
                SimPictureBox { Label("Couldn't make the picture. Tap to try again.", systemImage: "arrow.clockwise") }
            }.buttonStyle(.plain)
        } else {
            SimPictureBox { ProgressView(); Text("Getting the picture…") }
                .task { await store.imageFor(row) }
        }
    }

    private var revealButton: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { _ = store.revealedFindings.insert(row.name) } } label: {
            Label("Reveal findings", systemImage: "eye").font(.system(size: 14, weight: .semibold)).foregroundStyle(Sim.text)
                .fixedSize()
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background(Sim.card, in: Capsule())
                .overlay(Capsule().stroke(Sim.text.opacity(0.35), lineWidth: 1.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the written findings of \(row.name)")
    }
}

/// Holds the picture's place while there is none to show.
private struct SimPictureBox<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 10) { content }
            .font(Sim.title(13, .semibold)).foregroundStyle(Sim.dim).multilineTextAlignment(.center)
            .padding(16).frame(maxWidth: .infinity, minHeight: 150)
            .background(Sim.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1))
    }
}

/// A still, or a moving scan playing on a loop. Tap to open it full screen and zoom.
private struct SimPicture: View {
    let image: UIImage
    let name: String
    let motion: SimFilm.Motion?
    @State private var frames: [UIImage]?
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { open = true } label: {
            Group {
                if let motion, let frames { SimFilmView(frames: frames, motion: motion, playing: !reduceMotion && !open) }
                else { Image(uiImage: image).resizable().scaledToFit() }
            }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 30, height: 30).background(.black.opacity(0.45), in: Circle()).padding(8)
                }
                .frame(maxWidth: .infinity, maxHeight: 380)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(motion == nil ? "Picture" : "Video") of \(name). Opens full screen.")
        .onAppear { if motion != nil, frames == nil { frames = SimFilm.frames(image) } }
        .fullScreenCover(isPresented: $open) {
            SimPictureViewer(image: image, name: name, motion: motion, frames: frames, playing: !reduceMotion)
        }
    }
}

/// The case's own stored picture of a result.
private struct SimStoredPicture: View {
    let url: URL
    let name: String
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let image {
                SimPicture(image: image, name: name, motion: SimFilm.motion(of: url))
            } else if failed {
                Button { failed = false; attempt += 1 } label: {
                    SimPictureBox { Label("Couldn't load the picture. Tap to try again.", systemImage: "arrow.clockwise") }
                }.buttonStyle(.plain)
            } else {
                SimPictureBox { ProgressView(); Text("Getting the picture…") }
            }
        }
        .task(id: attempt) { await load() }
    }

    private func load() async {
        guard image == nil else { return }
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30))
            guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, let ui = UIImage(data: data) else { failed = true; return }
            image = ui
        } catch { if !Task.isCancelled { failed = true } }
    }
}

private struct SimPictureViewer: View {
    let image: UIImage
    let name: String
    let motion: SimFilm.Motion?
    let frames: [UIImage]?
    @State var playing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            ZoomingImage(image: motion.flatMap { frames?[$0.still] } ?? image,
                         film: motion.flatMap { m in frames.map { f in m.order.map { f[$0] } } } ?? [],
                         step: motion?.step ?? 1, playing: playing).ignoresSafeArea()
            HStack {
                Text(name).font(Sim.title(15, .semibold)).foregroundStyle(.white).lineLimit(2)
                Spacer()
                if frames != nil {
                    Button { playing.toggle() } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.white.opacity(0.18), in: Circle())
                    }.accessibilityLabel(playing ? "Pause" : "Play")
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(.white.opacity(0.18), in: Circle())
                }.accessibilityLabel("Close")
            }.padding(.horizontal, 16).padding(.top, 8)
        }
        .statusBarHidden()
    }
}

/// Pinch or double-tap to zoom, drag to move.
private struct ZoomingImage: UIViewRepresentable {
    let image: UIImage
    let film: [UIImage]      // in playing order; empty for a still
    let step: Double         // how long each frame stays
    let playing: Bool

    func makeUIView(context: Context) -> ZoomView { ZoomView(image) }
    func updateUIView(_ view: ZoomView, context: Context) { view.play(film, step: step, playing: playing) }
    static func dismantleUIView(_ view: ZoomView, coordinator: ()) { view.play([], step: 1, playing: false) }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        private let picture: UIImageView
        private var fitted = CGSize.zero

        init(_ image: UIImage) {
            picture = UIImageView(image: image)
            super.init(frame: .zero)
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
            delegate = self
            maximumZoomScale = 6
            showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            let twice = UITapGestureRecognizer(target: self, action: #selector(toggle(_:)))
            twice.numberOfTapsRequired = 2
            addGestureRecognizer(twice)
        }
        required init?(coder: NSCoder) { nil }

        private var timer: Timer?
        private var at = 0

        /// Pausing keeps the frame on screen, and playing carries on from it.
        func play(_ film: [UIImage], step: Double, playing: Bool) {
            guard playing != (timer != nil) else { return }
            timer?.invalidate(); timer = nil
            guard playing, !film.isEmpty else { return }
            timer = Timer.scheduledTimer(withTimeInterval: step, repeats: true) { [weak self] _ in
                guard let self else { return }
                at = (at + 1) % film.count
                picture.image = film[at]
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != fitted, let size = picture.image?.size, size.width > 0, bounds.width > 0 {
                fitted = bounds.size
                zoomScale = 1
                let k = min(bounds.width / size.width, bounds.height / size.height)
                picture.frame = CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k)
                contentSize = picture.frame.size
            }
            centre()
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

        private func centre() {
            contentInset = UIEdgeInsets(top: max(0, (bounds.height - picture.frame.height) / 2),
                                        left: max(0, (bounds.width - picture.frame.width) / 2), bottom: 0, right: 0)
        }
        @objc private func toggle(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 { return setZoomScale(1, animated: true) }
            let p = tap.location(in: picture), w = bounds.width / 3, h = bounds.height / 3
            zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
        }
    }
}
