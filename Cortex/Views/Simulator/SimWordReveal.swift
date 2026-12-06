import SwiftUI

/// Conversation text that writes itself on screen one word at a time — each word
/// rises, un-blurs and fades in while the bubble grows smoothly line by line,
/// like a live caption.
///
/// Built to be jitter-free:
/// • The full sentence is laid out ONCE at its final width, so words never jump
///   or re-wrap as more arrive (only their visibility animates).
/// • The reveal is one continuous animation (an animatable `TextRenderer`), not a
///   timer stepping word by word, so several words overlap mid-fade and it flows.
/// • The bubble's height follows with a soft spring, opening each new line just
///   before its first word appears.
///
/// Used for both sides of the history-taking chat: the doctor's question (brisk)
/// and the patient's reply (at speaking pace while the voice plays). Lines that
/// were already on screen when the encounter opened pass `animate: false`.
struct SimWordReveal: View {
    let text: String
    let font: Font
    let color: Color
    /// Seconds between the starts of consecutive words.
    var interval: Double = 0.1
    var animate: Bool = true
    /// Called when the bubble grows by a line, so the chat can keep it in view.
    var onGrow: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Continuous reveal position, in words (0 = nothing shown).
    @State private var progress: Double = 0
    /// Words whose lines the bubble has opened up for (drives the height).
    @State private var heightWords = 1
    @State private var started = false

    private var words: [String] { text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) }
    /// Each word takes ~0.32s to fade in, expressed in words so it overlaps the next ones.
    private var spread: Double { max(1, 0.32 / max(interval, 0.01)) }
    private var finished: Double { Double(words.count) + spread }

    var body: some View {
        if !animate || reduceMotion || words.count <= 1 {
            Text(text).font(font).foregroundStyle(color)
        } else {
            ZStack(alignment: .topLeading) {
                // Sets the bubble's WIDTH to the finished sentence from the start…
                Text(text).font(font).frame(height: 0).opacity(0)
                // …and its HEIGHT to the lines opened so far (animated).
                Text(words.prefix(heightWords).joined(separator: " ")).font(font).opacity(0)
            }
            .overlay(alignment: .topLeading) {
                revealingText
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(text)
            }
            .clipped()
            .onAppear(perform: start)
        }
    }

    @ViewBuilder private var revealingText: some View {
        if #available(iOS 18.0, *) {
            wordText.font(font).foregroundStyle(color)
                .textRenderer(SimWordFadeRenderer(progress: progress, spread: spread))
        } else {
            // iOS 17: same timing, opacity-only.
            TimelineView(.animation(paused: progress >= finished)) { _ in
                opacityText(progress: progress).font(font)
            }
        }
    }

    /// The sentence as one Text, each word tagged with its index for the renderer.
    private var wordText: Text {
        let ws = words
        return ws.indices.reduce(Text("")) { acc, i in
            acc + Text(ws[i] + (i < ws.count - 1 ? " " : "")).customAttribute(SimWordIndex(index: i))
        }
    }

    private func opacityText(progress: Double) -> Text {
        let ws = words
        return ws.indices.reduce(Text("")) { acc, i in
            let t = SimWordFade.amount(progress: progress, index: i, spread: spread)
            return acc + Text(ws[i] + (i < ws.count - 1 ? " " : "")).foregroundColor(color.opacity(t))
        }
    }

    private func start() {
        guard !started else { return }
        started = true
        // One continuous, linear sweep through every word.
        withAnimation(.linear(duration: finished * interval)) { progress = finished }
        // Open each line just ahead of its first word (one word of look-ahead).
        let ws = words
        Task { @MainActor in
            var lastHeight = heightWords
            for i in 1..<ws.count {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                let target = min(ws.count, i + 2)
                guard target != lastHeight else { continue }
                lastHeight = target
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { heightWords = target }
                onGrow()
            }
            heightWords = ws.count
            onGrow()
        }
    }
}

/// Which word of the sentence a run of text belongs to.
struct SimWordIndex: TextAttribute { let index: Int }

enum SimWordFade {
    /// 0 → hidden, 1 → fully shown, eased so the arrival settles softly.
    static func amount(progress: Double, index: Int, spread: Double) -> Double {
        let t = min(1, max(0, (progress - Double(index)) / spread))
        return 1 - pow(1 - t, 3)
    }
}

/// Draws each word with its own fade, blur and small rise, driven by an
/// animatable `progress` so the whole reveal is a single smooth animation.
@available(iOS 18.0, *)
struct SimWordFadeRenderer: TextRenderer, Animatable {
    var progress: Double
    var spread: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            for run in line {
                let idx = run[SimWordIndex.self]?.index ?? 0
                let e = SimWordFade.amount(progress: progress, index: idx, spread: spread)
                guard e > 0.001 else { continue }
                var c = ctx
                if e < 1 {
                    c.opacity = e
                    c.addFilter(.blur(radius: (1 - e) * 3.5))
                    c.translateBy(x: 0, y: (1 - e) * 6)
                }
                c.draw(run)
            }
        }
    }
}
