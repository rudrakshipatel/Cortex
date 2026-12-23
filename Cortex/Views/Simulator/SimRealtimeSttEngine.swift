import Foundation
import AVFoundation

// =============================================================================
// ElevenLabs Scribe v2 Realtime — client-side streaming speech-to-text.
//
// Streams mic PCM16@16kHz live to ElevenLabs over a WebSocket; ElevenLabs' own VAD
// commits a transcript ~after `silenceSecs` of silence, delivered via `onCommitted`.
// The committed text is sent to simulator-voice (text path), skipping server STT —
// so transcription overlaps with speaking and the patient replies sooner.
//
// The permanent API key never ships: the client connects with a single-use token
// minted by the `elevenlabs-stt-token` edge function (passed as the `token` query
// param). All engine/WS work is funneled onto one serial queue (AVAudioEngine is
// not thread-safe); UI callbacks are delivered on the main actor.
//
// Protocol (from the ElevenLabs SDK source):
//   WS:   wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v2_realtime
//         &audio_format=pcm_16000&commit_strategy=vad&vad_silence_threshold_secs=…
//         &language_code=en&token=…
//   up:   { message_type:"input_audio_chunk", audio_base_64, commit:false, sample_rate:16000 }
//   down: { message_type:"session_started"|"partial_transcript"|"committed_transcript", text }
// =============================================================================

enum SttState: Equatable { case connecting, listening, ended, failed(String) }

final class SimRealtimeSttEngine: NSObject, @unchecked Sendable {
    // Callbacks (set before start). Always invoked on the MAIN actor.
    @MainActor var onCommitted: ((String) -> Void)?
    @MainActor var onPartial: ((String) -> Void)?
    @MainActor var onState: ((SttState) -> Void)?
    /// Live mic level (0…1) for the waveform. Invoked from the audio thread (its
    /// target is thread-safe); fired only while the doctor is actually being heard.
    var onInputLevel: ((Double) -> Void)?

    private let urlSession = URLSession(configuration: .default)
    private var ws: URLSessionWebSocketTask?
    private let engine = AVAudioEngine()
    private var upConverter: AVAudioConverter?          // mic hardware format → PCM16 16k
    private let sendFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    // One serial queue owns ALL engine/session work (AVAudioEngine isn't thread-safe).
    private let audioQ = DispatchQueue(label: "app.cortex.sim.stt.audio")
    private let lock = NSLock()
    private var running = false
    private var muted = false                           // drop mic while the patient speaks (no echo loop)
    private var sheetMuted = false                      // drop mic while a sheet (Chart/Perform/Dr.Vix) is open
    private var audioStarted = false                    // (audioQ only)
    private var loggedMic = false
    private var streamedFrames = 0                      // 16 kHz frames sent since the last take (credit metering)
    // Early mic (opt-in, AMC only): the mic starts on the tap, before the socket is
    // ready; what's said meanwhile is held here and sent the moment it opens.
    private var earlyMic = false
    private var sessionReady = true
    private var pending: [Data] = []
    private let maxPendingChunks = 400                  // ~25 s of audio

    /// Seconds of audio streamed to ElevenLabs since the last call (silence while
    /// muted included — the realtime session bills for it too). Resets the counter.
    func takeStreamedSeconds() -> Double {
        lock.lock(); defer { lock.unlock() }
        let s = Double(streamedFrames) / 16000
        streamedFrames = 0
        return s
    }

    private let wsBase = "wss://api.elevenlabs.io/v1/speech-to-text/realtime"
    private let model = "scribe_v2_realtime"

    private func setState(_ s: SttState) { Task { @MainActor in self.onState?(s) } }
    private func emitCommitted(_ t: String) { Task { @MainActor in self.onCommitted?(t) } }
    private func emitPartial(_ t: String) { Task { @MainActor in self.onPartial?(t) } }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    // Effective mute = muted for the patient's reply OR muted because a sheet is open.
    private var isMuted: Bool { lock.lock(); defer { lock.unlock() }; return muted || sheetMuted }

    /// Mute/unmute the mic stream. Mute while the patient's reply plays so the
    /// patient's own audio isn't transcribed and fed back as the next question.
    func setMuted(_ m: Bool) { lock.lock(); muted = m; lock.unlock() }

    /// Mute the mic while a sheet (Chart / Perform / Ask Dr. Vix) is open — the socket
    /// and audio session stay alive, so the patient's current reply keeps playing; the
    /// mic simply stops transcribing. Separate from `muted` so the reply-finished
    /// unmute can't accidentally reopen the mic while a sheet is still up.
    func setSheetMuted(_ m: Bool) { lock.lock(); sheetMuted = m; lock.unlock() }

    // ---- Lifecycle ----------------------------------------------------------

    /// Connect with the single-use `token` and start streaming the mic. `silenceSecs`
    /// is the VAD silence that ends a turn (0.3–3.0).
    /// `earlyMic`: start the mic now instead of after the socket opens, holding the
    /// audio until it does (no wait after the tap). Off by default — the simulator
    /// keeps its existing behaviour.
    func start(token: String, silenceSecs: Double = 0.5, earlyMic: Bool = false) {
        var comps = URLComponents(string: wsBase)
        comps?.queryItems = [
            .init(name: "model_id", value: model),
            .init(name: "audio_format", value: "pcm_16000"),
            .init(name: "commit_strategy", value: "vad"),
            .init(name: "vad_silence_threshold_secs", value: String(format: "%.3f", max(0.3, min(3.0, silenceSecs)))),
            .init(name: "language_code", value: "en"),
            .init(name: "token", value: token),
        ]
        guard let url = comps?.url else { setState(.failed("Live transcription URL was invalid.")); return }
        teardown()
        lock.lock(); running = true; muted = false
        self.earlyMic = earlyMic; sessionReady = !earlyMic; pending.removeAll()
        lock.unlock()
        setState(.connecting)
        let task = urlSession.webSocketTask(with: url)
        ws = task
        task.resume()
        receiveLoop()
        if earlyMic { startAudio() }
        print("🎙️[stt] connecting \(model)\(earlyMic ? " (mic already on)" : "")")
    }

    /// The socket is open: send what was said while it connected, in order.
    private func flushPending() {
        lock.lock(); defer { lock.unlock() }
        guard !sessionReady else { return }
        sessionReady = true
        if !pending.isEmpty { print("🎙️[stt] sending \(pending.count) held chunks") }
        for d in pending { sendChunk(d) }
        pending.removeAll()
    }

    func stop() {
        lock.lock(); running = false; pending.removeAll(); lock.unlock()
        teardown()
        audioQ.async { try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation]) }
        setState(.ended)
    }

    private func teardown() {
        ws?.cancel(with: .goingAway, reason: nil); ws = nil
        audioQ.async { [weak self] in self?.teardownAudio() }
    }

    /// (audioQ only)
    private func teardownAudio() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        audioStarted = false
        loggedMic = false
    }

    /// If the session is live but the mic has stopped feeding it (e.g. the audio
    /// session was deactivated underneath it), restart the mic. Safe to call any time.
    func ensureMicRunning() {
        audioQ.async { [weak self] in
            guard let self, self.isRunning, self.audioStarted, !self.engine.isRunning else { return }
            print("🎙️[stt] mic had stopped — restarting")
            self.teardownAudio()
            self.startAudioOnQ()
        }
    }

    // ---- WebSocket I/O ------------------------------------------------------

    private func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8) else { return }
        ws?.send(.string(str)) { err in if let err { print("🔴[stt] send error: \(err)") } }
    }

    private func receiveLoop() {
        ws?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let err):
                if self.isRunning { self.setState(.failed("Transcription connection lost: \(err.localizedDescription)")) }
            case .success(let msg):
                let data: Data? = {
                    switch msg { case .string(let s): return s.data(using: .utf8); case .data(let d): return d; @unknown default: return nil }
                }()
                if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { self.handle(obj) }
                if self.isRunning { self.receiveLoop() }
            }
        }
    }

    private func handle(_ obj: [String: Any]) {
        switch obj["message_type"] as? String {
        case "session_started":
            print("🎙️[stt] session_started → starting mic")
            flushPending()
            startAudio()
            setState(.listening)
        case "partial_transcript":
            if let t = obj["text"] as? String { emitPartial(t) }
        case "committed_transcript":
            if let t = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                print("🎙️[stt] committed: \(t.prefix(60))")
                emitCommitted(t)
            }
        case "error":
            let m = (obj["error"] as? String) ?? (obj["message"] as? String) ?? "transcription error"
            print("🔴[stt] server error: \(m)")
            if isRunning { setState(.failed(m)) }
        default:
            break
        }
    }

    // ---- Audio: capture (mic → PCM16 16k up) --------------------------------

    private func startAudio() { audioQ.async { [weak self] in self?.startAudioOnQ() } }

    /// (audioQ only)
    private func startAudioOnQ() {
        guard !audioStarted else { return }
        let s = AVAudioSession.sharedInstance()
        // .playAndRecord + speaker so the patient's reply (played by the cascade on the
        // same session) is audible while the mic streams.
        try? s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .duckOthers])
        try? s.setActive(true, options: [])
        try? s.overrideOutputAudioPort(.speaker)

        let hw = engine.inputNode.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0 else {
            print("🔴[stt] invalid mic format (\(hw.sampleRate)Hz ch=\(hw.channelCount))")
            setState(.failed("The microphone isn't available right now. Please try again."))
            return
        }
        audioStarted = true
        upConverter = AVAudioConverter(from: hw, to: sendFormat)
        engine.inputNode.removeTap(onBus: 0)   // defensive: never double-install
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: hw) { [weak self] buf, _ in
            self?.sendMic(buf)
        }
        engine.prepare()
        do {
            try engine.start()
            lock.lock(); let early = earlyMic && !sessionReady; lock.unlock()
            if early { setState(.listening) }
        }
        catch { setState(.failed("Audio engine couldn't start: \(error.localizedDescription)")) }
        print("🎙️[stt] mic @\(hw.sampleRate)Hz ch=\(hw.channelCount)")
    }

    private func sendMic(_ buffer: AVAudioPCMBuffer) {
        guard isRunning, let conv = upConverter else { return }
        // Feed the live mic amplitude to the waveform — only while the mic is open
        // (not muted during the patient's reply, so the patient's own echo never
        // drives the "doctor" waveform).
        if !isMuted, let onLevel = onInputLevel, let fch = buffer.floatChannelData {
            let n = Int(buffer.frameLength)
            if n > 0 {
                var sum = 0.0
                let p = fch[0]
                for i in 0..<n { let v = Double(p[i]); sum += v * v }
                onLevel(simAudioLevel(fromRMS: (sum / Double(n)).squareRoot()))
            }
        }
        let ratio = sendFormat.sampleRate / buffer.format.sampleRate
        let outCap = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 256
        guard let out = AVAudioPCMBuffer(pcmFormat: sendFormat, frameCapacity: outCap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        if err != nil || out.frameLength == 0 { return }
        guard let ch = out.int16ChannelData else { return }
        if !loggedMic { loggedMic = true; print("🎙️[stt] streaming audio (\(out.frameLength) frames@16k)") }
        let count = Int(out.frameLength) * 2
        lock.lock(); streamedFrames += Int(out.frameLength); lock.unlock()
        // While the patient's reply plays we send SILENCE (zeros), not the live mic —
        // this keeps the ElevenLabs socket alive (it closes on prolonged no-audio) yet
        // never transcribes the patient's own voice echoing from the speaker.
        let data = isMuted ? Data(count: count) : Data(bytes: ch[0], count: count)
        lock.lock()
        if !sessionReady {
            // Early mic: the socket isn't open yet — hold this chunk.
            if pending.count < maxPendingChunks { pending.append(data) }
            lock.unlock(); return
        }
        lock.unlock()
        sendChunk(data)
    }

    private func sendChunk(_ data: Data) {
        send(["message_type": "input_audio_chunk",
              "audio_base_64": data.base64EncodedString(),
              "commit": false,
              "sample_rate": 16000])
    }
}
