import Foundation
import AVFoundation

// =============================================================================
// Simulator — cascade voice I/O (client side).
//
// Push-to-talk: record the student's speech to a 16 kHz mono WAV, hand the bytes
// to the store (which POSTs them to simulator-turn → Deepgram STT → engine text →
// ElevenLabs TTS), then play the MP3 the server returns. No realtime model — this
// is the client half of the STT→LLM→TTS cascade.
// =============================================================================

@MainActor
final class SimCascadeVoice: NSObject, AVAudioPlayerDelegate {
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var fileURL: URL?

    /// Called on the main actor when a played reply finishes (or fails to play).
    var onPlaybackFinished: (() -> Void)?
    /// A reply clip couldn't be decoded / played (logged as `voice_failed`
    /// stage "playback"; playback carries on with the next clip).
    var onPlaybackError: (() -> Void)?

    /// Live audio levels (0…1) for the waveform, both fired on the main actor:
    /// `onInputLevel` while the doctor records (fallback mic path), `onOutputLevel`
    /// while the patient's TTS reply plays.
    var onInputLevel: ((Double) -> Void)?
    var onOutputLevel: ((Double) -> Void)?

    // MARK: Voice-activity detection (auto end-of-speech)
    //
    // Instead of a manual "tap to send", we watch the mic's audio level and fire
    // `onEndpoint` when the doctor has clearly stopped talking. The silence window
    // is adaptive: a complete-sounding (longer) utterance is answered sooner
    // (~200 ms); a short/hesitant one waits a touch longer (~300 ms) in case they
    // continue. `onEndpoint(true)` = speech captured → send; `onEndpoint(false)` =
    // no speech was ever heard → cancel quietly. Tuned conservatively; the exact
    // thresholds may want on-device calibration.

    /// Fired when end-of-speech (or a no-speech timeout) is detected while recording.
    var onEndpoint: ((_ heardSpeech: Bool) -> Void)?

    private var meterTimer: Timer?
    private var recStartAt: Date?
    private var lastVoiceAt: Date?
    private var hasSpoken = false
    private var speechAccumMs: Double = 0       // how much actual speech we've heard
    // Noise-floor estimate (dBFS) = the running MINIMUM of mic power over the whole
    // turn. The quietest moments are the real room floor — the pre-speech ambient
    // (before the doctor talks) and the gaps between words. A running min:
    //   • captures the TRUE floor (noisy hotspot ~-20), not the quietest speech syllable,
    //   • can NEVER creep up (only drops to a quieter sample), so continuous speech can't
    //     push the threshold into the voice and commit mid-sentence,
    //   • needs no window/seed, so it doesn't fail on a high floor the way a frozen seed did.
    private var floorEstimate = Double.greatestFiniteMagnitude

    private let pollMs: Double = 40             // metering cadence
    private let speechMarginDB: Double = 10     // speech = floor + this margin
    private let minSpeechMs: Double = 300       // need this much real speech before auto-send
    private let completeUtteranceMs: Double = 1200  // speech this long "sounds finished"
    // Adaptive end-of-speech. After a full-length question (≥ completeUtteranceMs of
    // speech) we commit quickly (~300ms silence) — the snappy "start thinking right
    // after I stop" the doctor wants. After only a short fragment ("can you…") we wait
    // much longer, so a natural mid-question pause (between clauses / to think) is NOT
    // mistaken for the end. Full audio is captured either way, so nothing is garbled.
    private let hangoverCompleteMs: Double = 500     // after a full-length question — 500ms pause = done
    private let hangoverShortMs: Double = 750         // after only a short phrase (likely still mid-question)
    private let noSpeechTimeoutMs: Double = 4000      // tapped but never spoke → cancel
    private let maxUtteranceMs: Double = 25_000       // hard safety cap

    /// Ask for microphone permission (iOS 17+ API).
    func requestPermission() async -> Bool {
        if AVAudioApplication.shared.recordPermission == .granted { return true }
        return await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in cont.resume(returning: granted) }
        }
    }

    /// Begin recording to a temp WAV. Throws if the session/recorder can't start.
    func startRecording() throws {
        let session = AVAudioSession.sharedInstance()
        // Re-arm the session for EVERY turn: stop the just-finished playback, deactivate,
        // then reconfigure + reactivate. The deactivate→reactivate cycle is what forces
        // the mic input to re-engage after the patient's reply played — without it the
        // input stays disengaged and the next utterance isn't captured (stuck "Listening").
        // `.default` mode (not `.voiceChat`) keeps playback on the loud speaker.
        player?.stop(); player = nil
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetooth, .duckOthers])
        try session.setActive(true)
        try? session.overrideOutputAudioPort(.speaker)   // loud speaker, not the earpiece

        // Record compressed AAC (.m4a) instead of raw WAV — ~8–10× smaller, so the
        // upload is far faster on a slow/flaky connection. Deepgram STT accepts m4a.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sim_\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            AVEncoderBitRateKey: 24_000,   // 24 kbps is plenty for speech
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.isMeteringEnabled = true
        rec.prepareToRecord()
        let ok = rec.record()
        // DIAGNOSTIC: show the live mic/route state at the start of each turn so we can
        // see — on the turn it goes deaf — whether the input is gone (no mic port /
        // inputAvailable=false) or the recorder just won't capture.
        let route = session.currentRoute
        print("🎙️[startRecording] record()=\(ok) inputAvailable=\(session.isInputAvailable) " +
              "inputs=\(route.inputs.map { $0.portType.rawValue }) outputs=\(route.outputs.map { $0.portType.rawValue })")
        guard ok else { throw NSError(domain: "SimVoice", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Couldn't start the microphone."]) }
        recorder = rec
        fileURL = url
        startVAD()
    }

    // MARK: VAD loop

    private func startVAD() {
        recStartAt = Date(); lastVoiceAt = nil
        hasSpoken = false; speechAccumMs = 0
        floorEstimate = .greatestFiniteMagnitude   // set from the first real sample
        meterTimer?.invalidate()
        // .common mode so the timer keeps firing during scroll/UI interaction.
        let t = Timer(timeInterval: pollMs / 1000, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollMeter() }
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }

    private func stopVAD() { meterTimer?.invalidate(); meterTimer = nil }

    private func pollMeter() {
        guard let rec = recorder, let start = recStartAt else { return }
        rec.updateMeters()
        let power = Double(rec.averagePower(forChannel: 0))   // dBFS (~ -160 … 0)
        let now = Date()
        let elapsedMs = now.timeIntervalSince(start) * 1000

        // Running minimum = the real room floor (captured from the pre-speech ambient
        // and word gaps). It only ever drops, so loud continuous speech can't push it up
        // into the voice. Ignore absurd dropouts (< -55) so one glitchy sample can't
        // poison the floor.
        if power > -55 { floorEstimate = Swift.min(floorEstimate, power) }
        let ambient = floorEstimate == .greatestFiniteMagnitude ? power : floorEstimate
        let speechThreshold = ambient + speechMarginDB

        // Drive the waveform with the live mic amplitude (fallback record path).
        onInputLevel?(simAudioLevel(fromDB: power))

        // DIAGNOSTIC: ~once a second. Healthy turn: power rises to ~ -20 while speaking
        // and sits clearly ABOVE thr; a dead mic stays flat near -120 no matter what.
        if Int(elapsedMs) % 1000 < Int(pollMs) {
            print(String(format: "🎙️[level] power=%.0f ambient=%.0f thr=%.0f spoke=%@ accumMs=%.0f",
                         power, ambient, speechThreshold, hasSpoken ? "Y" : "N", speechAccumMs))
        }

        if power > speechThreshold {
            if hasSpoken { speechAccumMs += pollMs } else { hasSpoken = true }
            lastVoiceAt = now
        }

        // Hard safety cap.
        if elapsedMs > maxUtteranceMs { endpoint(heardSpeech: hasSpoken); return }

        // Tapped but never actually spoke → cancel quietly.
        if !hasSpoken {
            if elapsedMs > noSpeechTimeoutMs { endpoint(heardSpeech: false) }
            return
        }

        // Need a real amount of speech before we'll auto-send.
        guard speechAccumMs >= minSpeechMs, let last = lastVoiceAt else { return }
        let silenceMs = now.timeIntervalSince(last) * 1000
        // Complete-sounding utterance → answer sooner; short one → wait a touch longer.
        let hangover = speechAccumMs >= completeUtteranceMs ? hangoverCompleteMs : hangoverShortMs
        if silenceMs >= hangover { endpoint(heardSpeech: true) }
    }

    private func endpoint(heardSpeech: Bool) {
        print("🎙️[endpoint] heardSpeech=\(heardSpeech)")   // DIAGNOSTIC
        stopVAD()
        onEndpoint?(heardSpeech)
    }

    /// Stop recording and return the captured WAV bytes (nil if nothing usable).
    func stopRecording() -> Data? {
        stopVAD()
        recorder?.stop()
        recorder = nil
        defer { fileURL = nil }
        guard let url = fileURL else { return nil }
        let data = try? Data(contentsOf: url)
        try? FileManager.default.removeItem(at: url)
        return data
    }

    // MARK: TTS playback metering (drives the waveform while the patient speaks)

    private var outMeterTimer: Timer?

    /// Poll the active player's output level ~every 40 ms and push it to the waveform.
    private func startOutputMetering() {
        outMeterTimer?.invalidate()
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.player, p.isPlaying else { return }
                p.updateMeters()
                self.onOutputLevel?(simAudioLevel(fromDB: Double(p.averagePower(forChannel: 0))))
            }
        }
        RunLoop.main.add(t, forMode: .common)
        outMeterTimer = t
    }
    private func stopOutputMetering() { outMeterTimer?.invalidate(); outMeterTimer = nil }

    /// Prepare a player with output metering enabled (so the waveform can read it).
    private func makePlayer(_ data: Data) throws -> AVAudioPlayer {
        let p = try AVAudioPlayer(data: data)
        p.delegate = self
        p.isMeteringEnabled = true
        return p
    }

    /// Play a single complete audio reply (MP3). Calls `onPlaybackFinished` when done.
    func play(_ data: Data) {
        queueActive = false
        do {
            let p = try makePlayer(data)
            guard p.play() else { onPlaybackError?(); onPlaybackFinished?(); return }
            player = p
            startOutputMetering()
        } catch {
            onPlaybackError?()
            onPlaybackFinished?()
        }
    }

    // MARK: Streamed clip queue (play sentence-by-sentence as audio arrives)

    private var playQueue: [Data] = []
    private var queueActive = false
    private var queueEnded = false

    /// Begin a streamed reply: clips enqueued via `enqueue` play back-to-back.
    func startQueue() {
        player?.stop(); player = nil
        playQueue.removeAll()
        queueActive = true
        queueEnded = false
    }

    /// Add the next audio clip; starts playback if nothing is currently playing.
    func enqueue(_ data: Data) {
        guard queueActive else { return }
        playQueue.append(data)
        if player?.isPlaying != true { advanceQueue() }
    }

    /// Signal that no more clips will arrive; finishes once the queue drains.
    func endQueue() {
        queueEnded = true
        if playQueue.isEmpty && player?.isPlaying != true { finishQueue() }
    }

    private func advanceQueue() {
        guard queueActive else { return }
        guard !playQueue.isEmpty else {
            if queueEnded { finishQueue() }
            return
        }
        let data = playQueue.removeFirst()
        do {
            let p = try makePlayer(data)
            if p.play() { player = p; startOutputMetering() } else { onPlaybackError?(); advanceQueue() }
        } catch { onPlaybackError?(); advanceQueue() }
    }

    private func finishQueue() {
        queueActive = false
        stopOutputMetering()
        onPlaybackFinished?()
    }

    /// Delegate hook: advance the streamed queue, or signal a single clip finished.
    private func playbackDidFinish() {
        if queueActive { advanceQueue() } else { stopOutputMetering(); onPlaybackFinished?() }
    }

    /// Stop the reply being played (and any queued clips) but keep the audio
    /// session active, so a live mic on the same session keeps streaming.
    /// (AMC uses this between parts; `stop()` would silence the mic too.)
    func stopPlayback() {
        stopOutputMetering()
        playQueue.removeAll(); queueActive = false; queueEnded = false
        player?.stop(); player = nil
    }

    /// Stop any recording and playback and release the audio session.
    func stop() {
        stopVAD()
        stopOutputMetering()
        playQueue.removeAll(); queueActive = false; queueEnded = false
        recorder?.stop(); recorder = nil
        player?.stop(); player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playbackDidFinish() }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.onPlaybackError?(); self.playbackDidFinish() }
    }
}
