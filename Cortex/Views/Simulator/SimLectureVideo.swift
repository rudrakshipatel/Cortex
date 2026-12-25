import SwiftUI
import AVKit

/// The case's lecture video in the debrief, with the playback speeds under it.
/// Only shown when the case has a video (see `SimulatorStore.lecture`).
struct SimLectureVideo: View {
    let video: CaseVideo
    /// Asks for a fresh link (the old one stops working after a few hours).
    var onReload: () -> Void
    @StateObject private var playback = LecturePlayback()

    static let speeds: [Float] = [0.5, 0.75, 1, 1.5, 2]
    static func label(_ s: Float) -> String { "\(s.formatted(.number.precision(.fractionLength(0...2))))x" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                LecturePlayerView(playback: playback)
                    .accessibilityHidden(!playback.started)
                if playback.failed {
                    Button(action: onReload) {
                        Label("Couldn't play the video. Tap to try again.", systemImage: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).padding(16)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
                    }.buttonStyle(.plain)
                } else if !playback.started {
                    // Apple's controls stay hidden until the first tap: show where to press.
                    Button { playback.start() } label: {
                        Image(systemName: "play.fill").font(.system(size: 26)).foregroundStyle(.white)
                            .frame(width: 68, height: 68).background(.black.opacity(0.6), in: Circle())
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play the lecture")
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(CX.ink, lineWidth: 1.5))

            HStack(spacing: 8) {
                ForEach(Self.speeds, id: \.self) { speed in
                    let on = playback.speed == speed
                    Button { playback.setSpeed(speed) } label: {
                        Text(Self.label(speed)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(on ? CX.onCta : CX.ink)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(on ? CX.cta : .clear, in: Capsule())
                            .overlay(Capsule().stroke(on ? .clear : CX.hairline, lineWidth: 1.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Speed \(Self.label(speed))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .onAppear { playback.load(video) }
        .onChange(of: video) { _, new in playback.load(new) }
    }
}

/// Owns the player: the chosen speed, and whether the video can be played.
@MainActor
final class LecturePlayback: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var speed: Float = 1
    @Published private(set) var failed = false
    /// Play has been pressed at least once.
    @Published private(set) var started = false
    private var url: URL?
    private var watching: [NSKeyValueObservation] = []

    init() {
        watching.append(player.observe(\.timeControlStatus) { [weak self] p, _ in
            let playing = p.timeControlStatus != .paused, rate = p.rate
            Task { @MainActor in self?.playingChanged(playing, rate: rate) }
        })
    }

    func load(_ video: CaseVideo) {
        guard video.url != url else { return }
        // Before the first Play: the still picture with the patient's details.
        // A fresh link after a failure carries on where the video stopped.
        let at = started ? player.currentTime() : CMTime(seconds: video.poster, preferredTimescale: 600)
        url = video.url; failed = false
        let item = AVPlayerItem(url: video.url)
        item.audioTimePitchAlgorithm = .timeDomain      // keeps the voice natural at other speeds
        if watching.count > 1 { watching.removeLast() }
        watching.append(item.observe(\.status) { [weak self] i, _ in
            let failed = i.status == .failed
            Task { @MainActor in if failed { self?.failed = true } }
        })
        player.replaceCurrentItem(with: item)
        if at.isNumeric, at > .zero { player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    /// The first Play: from the beginning, not from the still picture.
    func start() {
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.player.playImmediately(atRate: self.speed)
            }
        }
    }

    func setSpeed(_ s: Float) {
        speed = s
        player.defaultRate = s                          // used by the next Play
        if player.rate != 0 { player.rate = s }
    }

    /// The speed can also be changed in the video's own menu.
    private func playingChanged(_ playing: Bool, rate: Float) {
        guard playing else { return }
        if !started { started = true }
        if SimLectureVideo.speeds.contains(rate), rate != speed { speed = rate }
        // Heard even with the phone on silent, like any video.
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playback || session.mode != .moviePlayback else { return }
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil); url = nil
        if AVAudioSession.sharedInstance().mode == .moviePlayback {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }
}

/// Apple's own player: play, scrub, AirPlay and full screen.
private struct LecturePlayerView: UIViewControllerRepresentable {
    let playback: LecturePlayback

    func makeCoordinator() -> Coordinator { Coordinator(playback) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = playback.player
        vc.speeds = SimLectureVideo.speeds.map { AVPlaybackSpeed(rate: $0, localizedName: SimLectureVideo.label($0)) }
        vc.allowsPictureInPicturePlayback = false
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.playback.stop()
        AppOrientation.sideways(false, in: vc.view.window?.windowScene)
    }

    /// The app stays upright on iPhone; only a full-screen lecture turns sideways.
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let playback: LecturePlayback
        init(_ playback: LecturePlayback) { self.playback = playback }

        func playerViewController(_ vc: AVPlayerViewController,
                                  willBeginFullScreenPresentationWithAnimationCoordinator c: any UIViewControllerTransitionCoordinator) {
            let size = vc.player?.currentItem?.presentationSize ?? .zero
            guard size.width > size.height else { return }
            let scene = vc.view.window?.windowScene
            c.animate(alongsideTransition: nil) { if !$0.isCancelled { AppOrientation.sideways(true, in: scene) } }
        }

        func playerViewController(_ vc: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator c: any UIViewControllerTransitionCoordinator) {
            let scene = vc.view.window?.windowScene, wasPlaying = playback.player.rate != 0
            c.animate(alongsideTransition: nil) { [playback] in
                guard !$0.isCancelled else { return }
                AppOrientation.sideways(false, in: scene)
                if wasPlaying { playback.player.play() }   // closing full screen pauses it
            }
        }
    }
}
