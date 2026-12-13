import SwiftUI
import UIKit
import AudioToolbox
import CoreHaptics
#if DEBUG
import os
#endif

// MARK: - Feedback (haptics + sound) — the ONE place app feedback is produced.
//
// Call sites never touch UIKit feedback generators or audio directly; they say
// WHAT happened (`Feedback.play(.correctAnswer)`) and this file decides HOW,
// based on the user's single Feedback setting (Me tab → Feedback):
//
//   • Sound    → sounds only, never haptics
//   • Haptics  → haptics only, never sounds   (default)
//   • Off      → nothing at all
//
// Nothing else in the app may vibrate or click on its own. System controls that
// do (UISwitch, wheel date pickers) are replaced by Curion's own controls
// (`CurionSwitchStyle`, `CurionTimePicker`), which report through here.
//
// Sounds were made with ElevenLabs sound effects and picked by the team
// (2026-12-13, see SOUND_CREDITS.md). To replace one: drop a new file into
// Cortex/Sounds and change the file name in `FeedbackEvent.soundFile`. A missing
// file is skipped silently (logged once in DEBUG).
//
// Case results: a wrong answer never makes a sound, and the correct-answer sound
// only plays for a finished case that scored above `Feedback.correctSoundAbove`
// (call `Feedback.playResult`). Haptics still follow pass / fail as before.

/// Things that happened in the app that deserve feedback.
enum FeedbackEvent: Equatable {
    case correctAnswer
    case wrongAnswer
    case tabChanged
    case toggleChanged(on: Bool)
    case buttonTapped
    case subscriptionPurchased
    case creditsPurchased

    /// Sound file (in the app bundle, without extension), or nil for no sound.
    /// See SOUND_CREDITS.md.
    var soundFile: String? {
        switch self {
        case .correctAnswer:         return nil   // new chime not chosen yet → "fb_correct"
        case .wrongAnswer:           return nil   // wrong answers never make a sound
        case .tabChanged:            return "fb_tab"
        case .toggleChanged:         return "fb_toggle"   // same sound for on and off
        case .buttonTapped:          return "fb_button"
        case .subscriptionPurchased: return "fb_subscription"
        case .creditsPurchased:      return "fb_credits"
        }
    }

    /// Higher-priority events swallow lower-priority ones fired right after them
    /// (e.g. the button tap that also produced a "correct" result).
    fileprivate var priority: Int {
        switch self {
        case .tabChanged, .buttonTapped:                 return 0
        case .toggleChanged:                             return 1
        case .correctAnswer, .wrongAnswer:               return 2
        case .subscriptionPurchased, .creditsPurchased:  return 3
        }
    }
}

/// The user's feedback preference. Exactly one is active at a time.
enum FeedbackMode: String, CaseIterable, Identifiable {
    // `haptics` keeps the stored value "vibration" so the choice people already
    // made survives the rename.
    case sound, haptics = "vibration", off

    /// The single persisted source of truth (UserDefaults / @AppStorage).
    static let storageKey = "cx.feedbackMode"
    static let defaultMode: FeedbackMode = .haptics

    var id: String { rawValue }
    var label: String {
        switch self {
        case .sound: return "Sound"
        case .haptics: return "Vibration"
        case .off: return "Off"
        }
    }
}

/// Decorative haptic accents used by onboarding animations (a "stamp" landing,
/// dots popping in). These are not app events, so they never play a sound —
/// they only fire in Haptics mode. Also used for the gentle ticks of Curion's
/// own time picker.
enum FeedbackAccent {
    case selection, soft, light, medium, rigid
}

@MainActor
enum Feedback {
    /// Off until the player app switches it on at launch, so the admin app
    /// (which shares these components) keeps behaving exactly as before.
    static var isEnabled = false

    /// True while a Simulator encounter (patient voice / Dr. Vix) is on screen.
    /// UI sounds stay silent then, so they never talk over the patient or get
    /// picked up by the microphone. Haptics are unaffected.
    static var voiceConversationActive = false

    /// Current mode, read from the single stored preference.
    static var mode: FeedbackMode {
        UserDefaults.standard.string(forKey: FeedbackMode.storageKey)
            .flatMap(FeedbackMode.init(rawValue:)) ?? FeedbackMode.defaultMode
    }

    /// The correct-answer sound plays only for a case scored ABOVE this (out of 100).
    static let correctSoundAbove = 70

    static func play(_ event: FeedbackEvent) { play(event, resultScore: nil) }

    /// A finished case's result. Haptics: pass / fail as before. Sound: the
    /// correct-answer sound only when `score` > `correctSoundAbove`; nothing
    /// otherwise (there is no wrong-answer sound).
    static func playResult(passed: Bool, score: Int) {
        play(passed ? .correctAnswer : .wrongAnswer, resultScore: score)
    }

    private static func play(_ event: FeedbackEvent, resultScore: Int?) {
        guard isEnabled else { return }
        let mode = mode
        guard mode != .off, shouldPlay(event) else {
            debugLog("\(event) → skipped (mode=\(mode.rawValue))")
            return
        }
        switch mode {
        case .haptics:
            debugLog("\(event) → haptic")
            Haptics.play(event)
        case .sound:
            guard !voiceConversationActive else {
                debugLog("\(event) → sound muted (Simulator voice on screen)")
                return
            }
            // Answer sounds only come from a scored case result above the bar
            // (an MCQ tap or a low score stays silent).
            if event == .correctAnswer, (resultScore ?? 0) <= correctSoundAbove {
                debugLog("\(event) → no sound (score \(resultScore.map(String.init) ?? "none"))")
                return
            }
            guard let file = event.soundFile else {
                debugLog("\(event) → no sound for this event")
                return
            }
            debugLog("\(event) → sound \(file)")
            Sounds.play(file)
        case .off:
            break
        }
    }

    static func accent(_ accent: FeedbackAccent) {
        guard isEnabled, mode == .haptics else { return }
        debugLog("accent \(accent) → haptic")
        Haptics.accent(accent)
    }

    /// One step of a scrolling wheel (the reminder time picker). Haptics: a
    /// selection tick. Sound: the iOS picker-wheel click (what the system time
    /// picker played). Off: nothing.
    static func wheelTick() {
        guard isEnabled else { return }
        debugLog("wheel tick (mode=\(mode.rawValue))")
        switch mode {
        case .haptics:
            Haptics.accent(.selection)
        case .sound:
            guard !voiceConversationActive else { return }
            Sounds.playWheelClick()
        case .off:
            return
        }
    }

    #if DEBUG
    private static let log = Logger(subsystem: "com.docriddles.cortex", category: "Feedback")
    #endif
    fileprivate static func debugLog(_ message: String) {
        #if DEBUG
        log.info("\(message, privacy: .public)")
        #endif
    }

    // MARK: Duplicate / overlap guard

    private static var lastEvent: FeedbackEvent?
    private static var lastTime: CFTimeInterval = 0

    /// Drops the exact same event repeated within 80 ms (double-fired callbacks)
    /// and any lower-priority event within 350 ms of a higher-priority one, so
    /// two sounds never stack on top of each other.
    private static func shouldPlay(_ event: FeedbackEvent) -> Bool {
        let now = CACurrentMediaTime()
        if let last = lastEvent {
            let dt = now - lastTime
            if last == event && dt < 0.08 { return false }
            if event.priority < last.priority && dt < 0.35 { return false }
        }
        lastEvent = event
        lastTime = now
        return true
    }
}

// MARK: - Haptics (Haptics mode)

/// Intensity is matched to importance: tabs are a whisper, buttons and toggles a
/// clear tap, answers a short pattern, purchases the strongest (but still soft-
/// edged) confirmation. Patterns use Core Haptics where the device supports it
/// and fall back to UIKit feedback generators otherwise. The engine runs in
/// haptics-only mode, so it never touches the app's audio session.
@MainActor
private enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)

    static func play(_ event: FeedbackEvent) {
        switch event {
        case .tabChanged:
            light.impactOccurred(intensity: 0.75)                 // subtle
        case .buttonTapped:
            medium.impactOccurred(intensity: 0.8)                 // short, noticeable
        case .toggleChanged(let on):
            on ? rigid.impactOccurred(intensity: 0.9)             // short, clear
               : medium.impactOccurred(intensity: 0.75)
        case .correctAnswer:
            if !Engine.play(.correct) { notification.notificationOccurred(.success) }
        case .wrongAnswer:
            if !Engine.play(.wrong) { notification.notificationOccurred(.error) }
        case .subscriptionPurchased:
            if !Engine.play(.subscription) {
                notification.notificationOccurred(.success)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { medium.impactOccurred(intensity: 1) }
            }
        case .creditsPurchased:
            if !Engine.play(.credits) {
                medium.impactOccurred(intensity: 1)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { rigid.impactOccurred(intensity: 0.8) }
            }
        }
    }

    static func accent(_ accent: FeedbackAccent) {
        switch accent {
        case .selection: selection.selectionChanged()
        case .soft:      soft.impactOccurred(intensity: 0.85)
        case .light:     light.impactOccurred(intensity: 0.85)
        case .medium:    medium.impactOccurred(intensity: 0.85)
        case .rigid:     rigid.impactOccurred(intensity: 0.85)
        }
    }

    // MARK: Core Haptics patterns

    enum Pattern {
        case correct, wrong, subscription, credits

        /// Transient = a tap; continuous = a short soft "swell".
        /// Low sharpness feels round and warm; high sharpness feels crisp.
        var events: [CHHapticEvent] {
            switch self {
            case .correct:        // two rising taps + a soft tail: "yes!"
                return [tap(0, 0.55, 0.35), tap(0.085, 0.95, 0.5), swell(0.10, 0.16, 0.35, 0.2)]
            case .wrong:          // two equal, rounded thuds: noticeable, never harsh
                return [tap(0, 0.8, 0.12), tap(0.14, 0.8, 0.12)]
            case .subscription:   // three rising taps + a longer warm swell
                return [tap(0, 0.5, 0.3), tap(0.09, 0.75, 0.4), tap(0.18, 1.0, 0.55),
                        swell(0.20, 0.28, 0.45, 0.25)]
            case .credits:        // two crisp taps + a short tail
                return [tap(0, 0.8, 0.5), tap(0.1, 1.0, 0.6), swell(0.12, 0.14, 0.35, 0.3)]
            }
        }

        private func tap(_ t: TimeInterval, _ intensity: Float, _ sharpness: Float) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)], relativeTime: t)
        }
        private func swell(_ t: TimeInterval, _ duration: TimeInterval, _ intensity: Float, _ sharpness: Float) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                CHHapticEventParameter(parameterID: .decayTime, value: Float(duration)),
                CHHapticEventParameter(parameterID: .sustained, value: 0)], relativeTime: t, duration: duration)
        }
    }

    @MainActor
    private enum Engine {
        private static var engine: CHHapticEngine?
        private static let unavailable = !CHHapticEngine.capabilitiesForHardware().supportsHaptics

        /// Plays a pattern; returns false if Core Haptics isn't usable (the
        /// caller then uses a UIKit fallback instead).
        static func play(_ pattern: Pattern) -> Bool {
            guard !unavailable else { return false }
            do {
                let engine = try running()
                let player = try engine.makePlayer(with: CHHapticPattern(events: pattern.events, parameters: []))
                try player.start(atTime: CHHapticTimeImmediate)
                return true
            } catch {
                Feedback.debugLog("core haptics failed: \(error.localizedDescription) — using fallback")
                engine = nil
                return false
            }
        }

        private static func running() throws -> CHHapticEngine {
            if let engine {
                try engine.start()           // no-op if already running; restarts after auto-shutdown
                return engine
            }
            let e = try CHHapticEngine()
            e.playsHapticsOnly = true            // never touches the audio session
            e.isAutoShutdownEnabled = true       // sleeps when idle (battery)
            e.resetHandler = { Task { @MainActor in engine = nil } }
            e.stoppedHandler = { _ in }          // restarted on next use
            try e.start()
            engine = e
            return e
        }
    }
}

// MARK: - Sounds (Sound mode)

/// Short UI sounds through System Sound Services: they don't touch the app's
/// AVAudioSession (so they can't interrupt the Simulator's voice or the user's
/// music), and they honour the silent switch like other iOS UI sounds.
@MainActor
private enum Sounds {
    private static var cache: [String: SystemSoundID] = [:]
    private static var missing: Set<String> = []

    static func play(_ name: String) {
        guard let id = soundID(name) else { return }
        AudioServicesPlaySystemSound(id)
    }

    /// The iOS picker-wheel click, read from iOS's own sound folder (nothing is
    /// bundled). Like every system sound it honours the silent switch.
    private static var wheelClick: SystemSoundID?
    static func playWheelClick() {
        if wheelClick == nil {
            let url = URL(fileURLWithPath: "/System/Library/Audio/UISounds/wheels_of_time.caf")
            var id: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError {
                wheelClick = id
            } else {
                wheelClick = 1157   // the same sound's system ID
            }
            Feedback.debugLog("wheel click sound id \(wheelClick ?? 0)")
        }
        if let wheelClick { AudioServicesPlaySystemSound(wheelClick) }
    }

    private static func soundID(_ name: String) -> SystemSoundID? {
        if let id = cache[name] { return id }
        guard !missing.contains(name) else { return nil }
        guard let url = Bundle.main.url(forResource: name, withExtension: "caf") else {
            missing.insert(name)
            Feedback.debugLog("sound file missing: \(name).caf — skipping")
            return nil
        }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else {
            missing.insert(name)
            Feedback.debugLog("sound file unreadable: \(name).caf — skipping")
            return nil
        }
        Feedback.debugLog("loaded sound \(name).caf")
        cache[name] = id
        return id
    }
}

// MARK: - Toggle helper

extension Binding where Value == Bool {
    /// Wrap a Toggle's binding so `.toggleChanged` plays only when the USER
    /// flips the switch — not when code syncs the value (e.g. on appear, or when
    /// a permission is refused and the switch slides back).
    func withToggleFeedback() -> Binding<Bool> {
        Binding(
            get: { wrappedValue },
            set: { new, transaction in
                if new != wrappedValue {
                    MainActor.assumeIsolated { Feedback.play(.toggleChanged(on: new)) }
                }
                self.transaction(transaction).wrappedValue = new
            })
    }
}
