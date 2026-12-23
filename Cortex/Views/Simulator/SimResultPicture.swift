import SwiftUI
import UIKit

/// A result with a picture: the picture alone first, so the player reads it themselves;
/// "Reveal finding" then shows the written finding.
struct SimPictureResult: View {
    @ObservedObject var store: SimulatorStore
    let row: SimMonitorRow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let url = row.imageURL { SimResultPicture(url: url, name: row.name, isECG: row.imageType == "ecg") }
            if store.revealedFindings.contains(row.name) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.abnormal || row.critical ? "ABNORMAL" : "NORMAL").font(Sim.mono(9, .bold))
                        .foregroundStyle(row.critical ? Sim.danger : (row.abnormal ? Sim.warn : Sim.ok))
                    Text(row.value).font(Sim.title(14)).foregroundStyle(row.critical ? Sim.danger : (row.abnormal ? Sim.warn : Sim.dim))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            } else {
                Button { withAnimation(.easeOut(duration: 0.2)) { _ = store.revealedFindings.insert(row.name) } } label: {
                    Label("Reveal finding", systemImage: "eye").font(.system(size: 14, weight: .semibold)).foregroundStyle(Sim.text)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Sim.card, in: Capsule())
                        .overlay(Capsule().stroke(Sim.text.opacity(0.35), lineWidth: 1.5))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the written finding for \(row.name)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The stored picture of a result (an ECG or a scan). Tap to open it full screen and zoom.
struct SimResultPicture: View {
    let url: URL
    let name: String
    let isECG: Bool
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image {
                Button { open = true } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sim.hair, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Picture of \(name). Opens full screen.")
                Text((isECG ? "Illustration, not a real tracing" : "AI illustration, not a real scan") + " · tap to zoom")
                    .font(Sim.mono(9)).foregroundStyle(Sim.faint)
            } else if failed {
                Button { failed = false; attempt += 1 } label: {
                    Label("Couldn't load the picture. Tap to try again.", systemImage: "arrow.clockwise")
                        .font(Sim.mono(10)).foregroundStyle(Sim.dim)
                }.buttonStyle(.plain)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading picture…").font(Sim.mono(10)).foregroundStyle(Sim.faint)
                }
            }
        }
        .task(id: attempt) { await load() }
        .fullScreenCover(isPresented: $open) {
            if let image { SimPictureViewer(image: image, name: name) }
        }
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            ZoomingImage(image: image).ignoresSafeArea()
            HStack {
                Text(name).font(Sim.title(15, .semibold)).foregroundStyle(.white).lineLimit(2)
                Spacer()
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

    func makeUIView(context: Context) -> ZoomView { ZoomView(image) }
    func updateUIView(_ view: ZoomView, context: Context) {}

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
