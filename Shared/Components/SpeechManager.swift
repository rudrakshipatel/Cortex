import SwiftUI
import AVFoundation

/// Reads case content aloud via the system text-to-speech engine. Main-actor
/// isolated: `speaking` drives SwiftUI, and the synthesiser is only touched from
/// there. AVFoundation's delegate callbacks arrive off the main actor, so they
/// stay nonisolated and hop back.
@MainActor
final class SpeechManager: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = SpeechManager()

    /// The narrator also reads Dr. Vix's hints, so it's a man's voice: the best
    /// male English voice on this device (American first, then British/Australian).
    /// Joke voices and Eloquence robots ("Eddy", "Grandpa"…) are left out.
    private static let maleVoice: AVSpeechSynthesisVoice? = {
        let langs = ["en-US", "en-GB", "en-AU"]
        let men = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.gender == .male && langs.contains($0.language)
                && !$0.voiceTraits.contains(.isNoveltyVoice)
                && !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis")
        }
        return men.max { a, b in
            a.quality.rawValue != b.quality.rawValue ? a.quality.rawValue < b.quality.rawValue
                : (langs.firstIndex(of: a.language) ?? 9) > (langs.firstIndex(of: b.language) ?? 9)
        }
    }()

    private let synth = AVSpeechSynthesizer()
    @Published private(set) var speaking = false

    private override init() {
        super.init()
        synth.delegate = self
    }

    /// Toggles: speaks the text, or stops if already speaking.
    func toggle(_ text: String) {
        if synth.isSpeaking { stop() } else { speak(text) }
    }

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        synth.stopSpeaking(at: .immediate)

        // Play even when the ringer is on silent.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = Self.maleVoice ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.prefersAssistiveTechnologySettings = false
        speaking = true
        synth.speak(utterance)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        speaking = false
    }

    // MARK: AVSpeechSynthesizerDelegate
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false }
    }
}
