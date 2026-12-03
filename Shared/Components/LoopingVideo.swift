import SwiftUI
import AVFoundation

// A generic looping, muted, aspect-fill video view. Used for the onboarding
// walkthrough clips. (The Dr. Vix mascot moved to Rive — see VixClip.swift.)

struct LoopingVideo: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> LoopingPlayerView { LoopingPlayerView(url: url) }
    func updateUIView(_ uiView: LoopingPlayerView, context: Context) {}
    static func dismantleUIView(_ uiView: LoopingPlayerView, coordinator: ()) { uiView.stop() }
}

final class LoopingPlayerView: UIView {
    private let playerLayer = AVPlayerLayer()
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init(url: URL) {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        player.isMuted = true
        player.actionAtItemEnd = .advance
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspectFill        // fills the frame; transparent margins cropped
        playerLayer.backgroundColor = UIColor.clear.cgColor
        playerLayer.isOpaque = false
        // Composite the clip's alpha channel onto whatever is behind it.
        playerLayer.pixelBufferAttributes = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        layer.addSublayer(playerLayer)
        player.play()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
    func stop() { player.pause() }
    deinit { player.pause() }
}
