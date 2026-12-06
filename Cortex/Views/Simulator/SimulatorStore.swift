import Foundation
import SwiftUI

private extension Array where Element == String {
    /// Order-preserving de-duplication.
    func uniqued() -> [String] { var seen = Set<String>(); return filter { seen.insert($0).inserted } }
}

/// One line in the Dr. Vix mentor chat. `fromMentor` = Dr. Vix, else the student.
struct SimMentorLine: Identifiable {
    let id = UUID()
    let fromMentor: Bool
    let text: String
}

/// Structured end-of-case debrief: overall score, Dr. Vix's narrative, the four competencies,
/// and the analysis lists.
struct SimDebrief {
    /// Overall score out of 100 (simulator cases are graded, not XP-scored).
    let overall: Int
    let narrative: String
    // The five independent competencies (−1 = not assessed for this case).
    let history: Int
    let communication: Int
    let patientSafety: Int
    let management: Int
    let diagnosis: Int
    let strengths: [String]
    // Where you went wrong / what you should have done — grouped by clinical category
    // (label, points) in a fixed display order, so each section reads structured.
    let mistakesByCategory: [(category: String, items: [String])]
    let missedByCategory: [(category: String, items: [String])]
    let guidelines: [String]        // evidence / recommended focus
    let idealManagement: [String]   // model answer: how to ideally manage this case
    let learningPoints: [String]
    /// Rubric criteria graded per competency (achievement 0–4) — feeds Me → Insights.
    var criteria: [(competency: Competency, id: String, label: String, level: Int)] = []
    /// Flattened views (for the spoken debrief + text export).
    var mistakes: [String] { mistakesByCategory.flatMap(\.items) }
    var missed: [String] { missedByCategory.flatMap(\.items) }
}

// MARK: - Encounter store

@MainActor
final class SimulatorStore: ObservableObject {
    // Case list
    @Published var cases: [SimCase] = []
    @Published var loading = false
    @Published var loadError: String?
    @Published var needsPro = false

    // Active encounter
    /// The case the Home tab's "See My Patient" card is showing. The Simulator
    /// tab's random case avoids it (and any case with the same character), so
    /// the two screens never feature the same patient at once.
    @Published var homeFeaturedId: String?

    @Published var activeCase: SimCase?
    @Published var encounterId: String?
    @Published var phase: SimPhase = .intro
    @Published var transcript: [SimTranscriptLine] = []
    @Published var voiceState: VoiceState = .idle
    /// Continuous conversation: once the mic is turned on it stays on — after the
    /// patient answers it listens again automatically — until the doctor taps it off.
    @Published var micOn = false
    @Published var examResults: [String: String] = [:]        // system → findings
    @Published var investigationResults: [String: String] = [:] // key → result
    @Published var diagnosisChoice: String?
    @Published var diagnosisCorrect: Bool?
    @Published var treatmentChoice: String?
    /// Specialty teams the player has referred the patient to this encounter (so
    /// the Refer screen can show what's already been sent).
    @Published var referredSpecialties: [String] = []
    /// The unit the patient was transferred to (if any). Transfer substitutes for
    /// discharge — a case ends with one or the other.
    @Published var transferDestination: String?
    @Published var score: SimScore?
    @Published var debriefText: String?
    @Published var debrief: SimDebrief?
    @Published var xpAwarded = false
    @Published var monitor: SimMonitor?          // live vitals + chart (immersive UI)
    @Published var busy = false
    @Published var investigationImages: [String: Data] = [:]   // imaging name → AI illustration (cached)
    @Published var imageFailed: Set<String> = []               // names whose image gen failed (don't retry)
    private var imageLoading: Set<String> = []

    @Published var mentorChat: [SimMentorLine] = []   // Q&A with Dr. Vix, the mentor
    @Published var mentorVoice: VoiceState = .idle    // push-to-talk state for Dr. Vix
    /// DEBUG marketing demo (MarketingDemo.swift): no server calls at all.
    var demoMode = false

    /// The latest line the patient said (drives the immersive caption).
    var latestPatientLine: String? {
        transcript.last(where: { $0.speaker == .patient })?.text ?? monitor?.latestPatientLine
    }

    // Cascade voice states: tap to record → send (thinking) → patient speaks.
    enum VoiceState: Equatable { case idle, recording, thinking, speaking, unavailable(String) }

    private let sb = SupabaseService.shared
    // Patient voice: mic → ElevenLabs Scribe v2 Realtime STT (streaming, client-side) →
    // committed text → simulator-voice (Gemini 2.5 Flash → ElevenLabs TTS, streamed) →
    // cascade plays the reply. The cascade also handles Dr. Vix push-to-talk + playback.
    private let cascade = SimCascadeVoice()
    private let stt = SimRealtimeSttEngine()

    /// One unified waveform controller fed by BOTH the mic (doctor) and the TTS
    /// playback (patient). The view observes it directly.
    let waveform = SimWaveformEngine()

    init() {
        // Route every audio source's live level into the shared waveform. The STT
        // mic callback fires on the audio thread (ingest is thread-safe); the cascade
        // callbacks fire on the main actor. Seamless source switching is automatic —
        // both feed the same controller.
        let wave = waveform
        stt.onInputLevel = { wave.ingest($0) }
        cascade.onInputLevel = { wave.ingest($0) }
        cascade.onOutputLevel = { wave.ingest($0) }
    }

    // MARK: Case list
    func loadCases() async {
        loading = true; loadError = nil; needsPro = false
        let r = await sb.simulatorCases()
        loading = false
        if r.proRequired { needsPro = true; return }
        if let raw = r.cases { cases = raw.compactMap(SimCase.init) }
        else { loadError = r.error ?? "Couldn't load simulator cases." }
    }

    // MARK: Encounter lifecycle
    func start(_ c: SimCase) async {
        busy = true; defer { busy = false }
        let r = await sb.simStart(caseId: c.id)
        if r.proRequired { needsPro = true; return }
        if r.error == "insufficient_credits" { return }   // top-up sheet shows
        guard let id = r.encounterId else { loadError = r.error; return }
        encounterId = id
        activeCase = r.intro.map {
            SimCase(id: c.id, intro: $0, title: c.title, difficulty: c.difficulty,
                    estMinutes: c.estMinutes, slug: c.slug)
        } ?? c
        transcript = []; examResults = [:]; investigationResults = [:]
        diagnosisChoice = nil; diagnosisCorrect = nil; treatmentChoice = nil
        referredSpecialties = []; transferDestination = nil
        score = nil; debriefText = nil; debrief = nil; xpAwarded = false; mentorChat = []
        phase = .history
    }

    func endEncounter() {
        stopVoice()
        activeCase = nil; encounterId = nil; phase = .intro
    }

    /// Re-attach to an encounter the player left unfinished — WITHOUT creating a
    /// fresh one (`sim_start_encounter` always inserts, so we never call it here).
    /// The backend still holds the full patient state, so we pull the live chart
    /// and seed the Perform tabs with what was already done. The case was charged
    /// when it first started, so resuming costs nothing more.
    func resume(_ c: SimCase, encounterId eid: String, phase p: SimPhase) async {
        encounterId = eid
        activeCase = c
        phase = (p == .intro || p == .debrief) ? .history : p
        transcript = []
        diagnosisChoice = nil; diagnosisCorrect = nil; treatmentChoice = nil
        referredSpecialties = []; transferDestination = nil
        score = nil; debriefText = nil; debrief = nil; xpAwarded = false; mentorChat = []
        examResults = [:]; investigationResults = [:]
        // Restore the live chart (vitals + everything gathered so far) from the backend.
        await refreshMonitor()
        if let m = monitor {
            // Bring back the conversation so far so the history doesn't disappear.
            if !m.conversation.isEmpty { transcript = m.conversation }
            for row in m.examFindings { examResults[row.name] = row.value }
            for row in m.investigations where !row.pending { investigationResults[row.name] = row.value }
        }
    }

    /// Whether the mic is paused because a sheet (Chart / Perform / Ask Dr. Vix) is open.
    private var micPausedForSheet = false

    /// Temporarily switch the mic OFF while a sheet is open — ONLY the mic input is
    /// muted; the audio session and the patient's current reply keep playing. Idempotent.
    func pauseMicForSheet() {
        guard micOn, !micPausedForSheet else { return }
        micPausedForSheet = true
        stt.setSheetMuted(true)
    }

    /// Resume the mic once all sheets close (if it was on). The patient was never
    /// interrupted, so this just re-enables transcription.
    func resumeMicForSheet() {
        guard micPausedForSheet else { return }
        micPausedForSheet = false
        stt.setSheetMuted(false)
    }

    /// Fully silence the mic + any patient playback (idempotent). Called when the
    /// case is discharged so recording never leaks into the debrief.
    func stopVoice() {
        micOn = false
        stt.stop()
        cascade.stop()
        voiceState = .idle
    }

    func setPhase(_ p: SimPhase) async {
        phase = p
        guard let id = encounterId else { return }
        await sb.simSetPhase(encounterId: id, phase: p.rawValue)
        if p != .history { micOn = false; stt.stop(); cascade.stop(); voiceState = .idle }
    }

    // MARK: Cascade voice (continuous, hands-free)

    /// Tap the orb to turn the mic ON (start a flowing conversation) or OFF. While
    /// on, the loop is automatic: listen → auto-send on pause → patient answers →
    /// listen again — no more taps needed until the doctor taps it off.
    func toggleVoice() async {
        // Mic on (or mid-conversation) → turn the whole loop off.
        if micOn {
            micOn = false
            stt.stop()
            cascade.stop()
            voiceState = .idle
            return
        }
        guard activeCase != nil, encounterId != nil else { return }
        guard await cascade.requestPermission() else {
            voiceState = .unavailable("Microphone access is off. Turn it on in Settings ▸ Curion to talk to the patient — or use the text box.")
            return
        }
        micOn = true
        voiceState = .thinking   // connecting
        sttRetries = 0
        await connectStt()
    }

    private var sttRetries = 0
    private static let maxSttRetries = 3

    /// Mint a fresh single-use token and open the ElevenLabs Scribe Realtime stream.
    /// A dropped socket auto-reconnects (fresh token each time) a few times before
    /// surfacing the error, so the conversation survives a transient blip.
    private func connectStt() async {
        guard micOn else { return }
        let r = await sb.simSttToken(caseId: activeCase?.id)
        guard micOn else { stt.stop(); return }
        guard let token = r.token else {
            micOn = false
            if r.error == "insufficient_credits" { voiceState = .idle; return }   // top-up sheet shows
            voiceState = .unavailable(r.error ?? "Couldn't start live transcription.")
            return
        }
        stt.onState = { [weak self] st in
            guard let self, self.micOn else { return }
            switch st {
            case .connecting: self.voiceState = .thinking
            case .listening:  if self.voiceState == .thinking { self.voiceState = .recording }; self.sttRetries = 0
            case .ended:      break
            case .failed(let m):
                if self.sttRetries < Self.maxSttRetries {
                    self.sttRetries += 1
                    print("🎙️[stt] connection dropped — reconnect attempt \(self.sttRetries)")
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        await self?.connectStt()
                    }
                } else {
                    self.micOn = false; self.stt.stop(); self.voiceState = .unavailable(m)
                }
            }
        }
        // ElevenLabs VAD commits a transcript after ~425ms of silence → one question.
        stt.onCommitted = { [weak self] text in
            guard let self, self.micOn else { return }
            Task { await self.handleCommittedQuestion(text) }
        }
        stt.start(token: token, silenceSecs: 0.425)
    }

    /// A committed transcript (one spoken question). Mute the mic, stream the patient's
    /// reply (text path → Gemini 2.5 Flash → ElevenLabs TTS), play it, then resume
    /// listening. Clinical logic is unchanged — only STT delivery differs.
    private func handleCommittedQuestion(_ text: String) async {
        guard micOn, let c = activeCase, let id = encounterId else { return }
        // Ignore a commit that lands while we're already answering (mic should be muted,
        // but guard anyway so overlapping commits don't double-fire a turn).
        guard voiceState != .thinking, voiceState != .speaking else { return }
        stt.setMuted(true)   // don't transcribe the patient's own reply
        transcript.append(SimTranscriptLine(speaker: .doctor, text: text))
        voiceState = .thinking
        busy = true
        let flags = VoiceFlags()
        var netError = false
        // Resume listening once the reply finishes playing.
        cascade.onPlaybackFinished = { [weak self] in
            guard let self else { return }
            self.stt.setMuted(false)
            self.voiceState = self.micOn ? .recording : .idle
        }
        cascade.startQueue()
        do {
            try await sb.simVoiceStream(encounterId: id, caseId: c.id, text: text,
                                        sttSeconds: stt.takeStreamedSeconds()) { [weak self] frame in
                self?.handleVoiceFrame(frame, flags: flags, tStop: Date())
            }
        } catch {
            flags.sawError = true
            netError = Self.isNetworkError(error)
        }
        cascade.endQueue()   // drains → onPlaybackFinished (even with no audio) → unmute
        busy = false
        if sb.outOfCredits { micOn = false; stt.stop(); voiceState = .idle; return }
        if netError { micOn = false; stt.stop(); voiceState = .unavailable(Self.connectivityMessage) }
    }

    private func startListening() async {
        guard encounterId != nil else { return }
        // Record-the-whole-question-then-upload (server-side STT). We use this over the
        // client-side streaming STT because the direct Deepgram WebSocket drops audio
        // mid-stream on flaky networks → half-captured, garbled questions ("can you…").
        // Recording the full utterance locally and uploading it means the ENTIRE
        // question is always captured and transcribed — higher latency, but reliable.
        await startRecording()
    }

    /// Shared NDJSON frame handler for the streamed voice reply.
    private func handleVoiceFrame(_ frame: [String: Any], flags: VoiceFlags, tStop: Date) {
        switch frame["type"] as? String {
        case "audio":
            if let b64 = frame["b64"] as? String, let d = Data(base64Encoded: b64) {
                if !flags.gotAudio {
                    flags.gotAudio = true
                    voiceState = .speaking
                    #if DEBUG
                    print("⏱ sim voice(stream): stop→first audio \(Int(Date().timeIntervalSince(tStop) * 1000))ms")
                    #endif
                }
                cascade.enqueue(d)
            }
        case "meta":
            let heard = (frame["heardText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            flags.heard = heard
            if !heard.isEmpty {
                // The committed-question handler already shows the doctor's line; only
                // append here if it isn't already the latest line (audio-path turns).
                if transcript.last?.text != heard {
                    transcript.append(SimTranscriptLine(speaker: .doctor, text: heard))
                }
                if let reply = (frame["reply"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
                    transcript.append(SimTranscriptLine(speaker: .patient, text: reply))
                    flags.gotReply = true
                }
            }
            if let m = frame["monitor"] as? [String: Any], let mon = SimMonitor(m) { monitor = mon }
            #if DEBUG
            if let dbg = frame["intentDebug"] as? String { print("🎙️ \(dbg)   | heard=\"\(flags.heard)\"") }
            #endif
        case "error":
            flags.sawError = true
        case "credits":
            if let total = frame["total"] as? Double { sb.applyCreditTotal(total) }
        case "timings":
            #if DEBUG
            print("⏱ sim voice server timings: \(frame)")
            #endif
        default:
            break
        }
    }

    /// After the patient finishes speaking (or a turn yields no speech), keep the
    /// conversation going: listen again if the mic is still on, else go idle. A short
    /// settle delay lets the speaker/echo die down before the mic re-opens.
    private func resumeOrIdle() {
        guard micOn else { voiceState = .idle; return }
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if micOn, voiceState != .recording { await startRecording() }
        }
    }

    private func startRecording() async {
        guard encounterId != nil else { return }
        guard await cascade.requestPermission() else {
            voiceState = .unavailable("Microphone access is off. Turn it on in Settings ▸ Curion to talk to the patient — or use the text box.")
            return
        }
        // Auto end-of-speech: when the doctor stops talking, send automatically
        // (no manual "tap to send"). No speech at all → cancel quietly.
        cascade.onEndpoint = { [weak self] heardSpeech in
            guard let self else { return }
            Task { @MainActor in
                guard self.voiceState == .recording else { return }
                if heardSpeech {
                    await self.stopAndSend()
                } else {
                    // Nothing said — keep listening if the mic is still on.
                    _ = self.cascade.stopRecording()
                    self.resumeOrIdle()
                }
            }
        }
        do { try cascade.startRecording(); voiceState = .recording }
        catch { voiceState = .unavailable((error as NSError).localizedDescription) }
    }

    /// Holder for streaming flags (mutated from the frame callback).
    private final class VoiceFlags { var gotAudio = false; var sawError = false; var heard = ""; var gotReply = false }

    /// Shown when a voice turn can't go through because the connection is weak/down —
    /// so the patient going silent is explained rather than leaving a stuck "Listening".
    static let connectivityMessage = "Weak or no connection — the patient's reply couldn't come through. Check your network, then tap the mic to try again."

    /// True when an error is a connectivity failure (timeout / no internet / lost
    /// connection / DNS / TLS) rather than a server or app error.
    static func isNetworkError(_ error: Error) -> Bool {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain else { return error is URLError }
        switch e.code {
        case NSURLErrorTimedOut, NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
             NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
             NSURLErrorSecureConnectionFailed, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            return true
        default: return false
        }
    }

    private func stopAndSend() async {
        guard let data = cascade.stopRecording(), !data.isEmpty else { voiceState = .idle; return }
        let audioB64 = data.base64EncodedString()
        let tStop = Date()   // user stopped speaking (SIM_DEBUG_TIMING)
        voiceState = .thinking
        guard let c = activeCase, let id = encounterId else { voiceState = .idle; return }

        // ---- Low-latency streaming path: play the patient sentence-by-sentence as
        // the reply generates + synthesizes. Falls back to the batch turn on error.
        busy = true
        let flags = VoiceFlags()
        var netError = false
        cascade.onPlaybackFinished = { [weak self] in self?.resumeOrIdle() }
        cascade.startQueue()
        do {
            try await sb.simVoiceStream(encounterId: id, caseId: c.id, audioBase64: audioB64, mime: "audio/mp4") { [weak self] frame in
                self?.handleVoiceFrame(frame, flags: flags, tStop: tStop)
            }
        } catch {
            flags.sawError = true
            netError = Self.isNetworkError(error)
        }
        cascade.endQueue()
        busy = false

        // Out of AI credits → stop voice; the encounter view shows the top-up sheet.
        if sb.outOfCredits { micOn = false; voiceState = .idle; return }
        // Weak/absent connection → say so instead of silently looping on "Listening".
        if netError { micOn = false; voiceState = .unavailable(Self.connectivityMessage); return }
        if flags.sawError { await fallbackBatchTurn(audioB64: audioB64); return }
        // No speech recognised → don't show "didn't catch that", just keep listening.
        if flags.heard.isEmpty { resumeOrIdle(); return }
        // A real question was heard but streaming produced no reply → try the batch turn.
        if !flags.gotReply { await fallbackBatchTurn(audioB64: audioB64); return }
        if !flags.gotAudio { resumeOrIdle() }   // reply text arrived, but no audio → keep listening
    }

    /// The previous one-shot voice path — used when streaming is unavailable
    /// (e.g. `simulator-voice` not deployed) so voice always works.
    private func fallbackBatchTurn(audioB64: String) async {
        voiceState = .thinking; busy = true
        let resp = await turn(["audio_base64": audioB64, "mime": "audio/mp4"])
        busy = false
        // Hard failure (almost always connectivity) → stop + explain, don't loop silently.
        guard let resp else {
            micOn = false
            voiceState = sb.outOfCredits ? .idle : .unavailable(Self.connectivityMessage)
            return
        }
        let heard = (resp["heardText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // No speech recognised → keep listening quietly (no "didn't catch that").
        if heard.isEmpty { resumeOrIdle(); return }
        if transcript.last?.text != heard {
            transcript.append(SimTranscriptLine(speaker: .doctor, text: heard))
        }
        if let reply = replyText(resp) { transcript.append(SimTranscriptLine(speaker: .patient, text: reply)) }
        if let audio = resp["audio"] as? [String: Any],
           let b64 = audio["base64"] as? String, let audioData = Data(base64Encoded: b64) {
            voiceState = .speaking
            cascade.onPlaybackFinished = { [weak self] in self?.resumeOrIdle() }
            cascade.play(audioData)
        } else if let ve = resp["voiceError"] as? String {
            micOn = false
            voiceState = .unavailable("Voice — \(ve)")
        } else {
            resumeOrIdle()   // text arrived, no audio → keep listening
        }
    }

    // MARK: Turn-based engine (everything routes through the Orchestrator)

    /// One Orchestrator turn. Returns the structured `response` object, or nil.
    private func turn(_ input: [String: Any]) async -> [String: Any]? {
        guard !demoMode, let id = encounterId, let c = activeCase else { return nil }
        let r = await sb.simTurn(encounterId: id, caseId: c.id, input: input)
        if r.proRequired { needsPro = true; return nil }
        if r.error == "insufficient_credits" { return nil }   // top-up sheet shows
        if let resp = r.response {
            if let m = resp["monitor"] as? [String: Any], let mon = SimMonitor(m) { monitor = mon }
            return resp
        }
        loadError = r.error
        return nil
    }

    /// Pull the current monitor (vitals + chart) without any side effect — used
    /// when the immersive encounter first opens.
    func refreshMonitor() async {
        guard !busy else { return }
        _ = await turn(["action": ["type": "monitor"]])
    }

    /// Rich treatment order from the immersive ACT sheet (drug · dose · route ·
    /// frequency · duration). The backend parses the free text for dose/route.
    func treat(drug: String, dose: String?, route: String?, frequency: String?, duration: String?) async {
        let d = drug.trimmingCharacters(in: .whitespaces)
        guard !d.isEmpty, !busy else { return }
        busy = true; defer { busy = false }
        treatmentChoice = d
        let freeText = [d, dose, route, frequency, duration]
            .compactMap { ($0?.isEmpty == false) ? $0 : nil }.joined(separator: " ")
        var order: [String: Any] = ["rawDrug": d, "freeText": freeText]
        if let route, !route.isEmpty { order["route"] = route }
        _ = await turn(["action": ["type": "treat", "order": order]])
    }

    /// ACT "order anything" free-text command (routed as an order, not a question).
    func command(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !busy else { return }
        busy = true; defer { busy = false }
        _ = await turn(["command": t])
    }

    /// Escalate (senior review / admission / emergency call).
    func escalate(_ value: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        _ = await turn(["action": ["type": "escalate", "value": value]])
    }

    /// Refer the patient to one or more specialty teams, with an optional referral
    /// note. Recorded server-side so it feeds the management/disposition scoring.
    func refer(specialties: [String], note: String?) async {
        let clean = specialties.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !clean.isEmpty, !busy else { return }
        busy = true; defer { busy = false }
        var action: [String: Any] = ["type": "refer", "specialties": clean]
        if let note, !note.trimmingCharacters(in: .whitespaces).isEmpty { action["note"] = note }
        _ = await turn(["action": action])
        // Mark them referred (order-preserving union) so the UI reflects what's sent.
        for sp in clean where !referredSpecialties.contains(where: { $0.caseInsensitiveCompare(sp) == .orderedSame }) {
            referredSpecialties.append(sp)
        }
    }

    /// Transfer a critical patient to a higher-care unit with an ISBAR handover —
    /// the terminal disposition that substitutes for discharge. Records the transfer
    /// (destination + handover), then ends the case and runs the scored debrief.
    func transfer(destination: String, handover: String) async {
        let dest = destination.trimmingCharacters(in: .whitespaces)
        let note = handover.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dest.isEmpty, !note.isEmpty, !busy else { return }
        busy = true
        _ = await turn(["action": ["type": "transfer", "destination": dest, "handover": note]])
        transferDestination = dest
        busy = false
        // End the encounter → scored debrief (same terminal path as discharge).
        await finish()
    }

    /// Let time pass — advances the deterministic physiology by `minutes`.
    func advanceTime(_ minutes: Int) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        _ = await turn(["action": ["type": "advance_time", "minutes": minutes]])
    }

    // MARK: Dr. Vix by voice (push-to-talk, same cascade as the patient)

    func toggleDrVixVoice() async {
        switch mentorVoice {
        case .recording:          await stopAndSendMentor()
        case .idle, .unavailable: await startMentorRecording()
        case .speaking:           cascade.stop(); await startMentorRecording()
        case .thinking:           break
        }
    }

    private func startMentorRecording() async {
        guard encounterId != nil else { return }
        guard await cascade.requestPermission() else {
            mentorVoice = .unavailable("Microphone access is off. Turn it on in Settings ▸ Curion, or type your question.")
            return
        }
        do { try cascade.startRecording(); mentorVoice = .recording }
        catch { mentorVoice = .unavailable((error as NSError).localizedDescription) }
    }

    private func stopAndSendMentor() async {
        guard let data = cascade.stopRecording(), !data.isEmpty else { mentorVoice = .idle; return }
        mentorVoice = .thinking
        busy = true
        let resp = await turn(["mentor": true, "audio_base64": data.base64EncodedString(), "mime": "audio/mp4"])
        busy = false
        guard let resp else {
            mentorVoice = sb.outOfCredits ? .idle : .unavailable(loadError ?? "Voice failed — please try again.")
            return
        }
        if let heard = (resp["heardText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !heard.isEmpty {
            mentorChat.append(SimMentorLine(fromMentor: false, text: heard))
        }
        let tutor = resp["tutor"] as? [String: Any]
        let msg = (tutor?["message"] as? String) ?? (resp["reply"] as? String) ?? "Let's think it through together."
        mentorChat.append(SimMentorLine(fromMentor: true, text: msg))
        if let audio = resp["audio"] as? [String: Any],
           let b64 = audio["base64"] as? String, let audioData = Data(base64Encoded: b64) {
            mentorVoice = .speaking
            cascade.onPlaybackFinished = { [weak self] in self?.mentorVoice = .idle }
            cascade.play(audioData)
        } else {
            mentorVoice = .idle
        }
    }

    /// Ask Dr. Vix (the mentor) a question mid-case — a Socratic tutor turn.
    /// The exchange is kept in `mentorChat`. Using the mentor costs points.
    func askDrVix(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        mentorChat.append(SimMentorLine(fromMentor: false, text: q))
        busy = true; defer { busy = false }
        if let resp = await turn(["action": ["type": "mentor", "text": q]]) {
            let tutor = resp["tutor"] as? [String: Any]
            let msg = (tutor?["message"] as? String) ?? (resp["reply"] as? String) ?? "Let's think it through together."
            mentorChat.append(SimMentorLine(fromMentor: true, text: msg))
            if let err = resp["tutorError"] as? String, !err.isEmpty {
                mentorChat.append(SimMentorLine(fromMentor: true, text: "⚙︎ mentor AI unavailable — \(err)"))
            }
        } else {
            mentorChat.append(SimMentorLine(fromMentor: true, text: "I couldn't reach the server just now — please try again."))
        }
    }

    /// History: ask the AI patient a question (Patient Agent, via the engine).
    func ask(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        transcript.append(SimTranscriptLine(speaker: .doctor, text: t))
        busy = true; defer { busy = false }
        // Every question must get a visible answer. A turn can fail transiently
        // (a model rate blip); retry once before falling back so the patient never
        // appears to ignore the doctor.
        var reply = replyText(await turn(["text": t]))
        if reply == nil {
            try? await Task.sleep(nanoseconds: 700_000_000)
            reply = replyText(await turn(["text": t]))
        }
        transcript.append(SimTranscriptLine(speaker: .patient,
            text: reply ?? "Sorry, I didn't catch that — could you ask that again?"))
    }

    private func replyText(_ resp: [String: Any]?) -> String? {
        guard let r = (resp?["reply"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !r.isEmpty else { return nil }
        return r
    }

    func examine(_ system: String) async {
        guard examResults[system] == nil, !busy else { return }
        busy = true; defer { busy = false }
        if let resp = await turn(["action": ["type": "examine", "system": system]]) {
            examResults[system] = (resp["reply"] as? String) ?? Self.stringify(resp["examFindings"]) ?? "No abnormality detected."
        }
    }

    /// Examine a specific system with an optional technique and/or named manoeuvre
    /// (special test, e.g. Ortolani, Murphy's, Kernig). Results are stored under
    /// `resultKey` so each move's finding shows separately.
    func examine(system backend: String, technique: String?, resultKey: String, maneuver: String? = nil) async {
        guard examResults[resultKey] == nil, !busy else { return }
        busy = true; defer { busy = false }
        var action: [String: Any] = ["type": "examine", "system": backend]
        if let technique, !technique.isEmpty { action["technique"] = technique }
        if let maneuver, !maneuver.isEmpty { action["maneuver"] = maneuver }
        if let resp = await turn(["action": action]) {
            examResults[resultKey] = (resp["reply"] as? String) ?? Self.stringify(resp["examFindings"]) ?? "No abnormality detected."
        }
    }

    func order(_ key: String) async {
        guard investigationResults[key] == nil, !busy else { return }
        busy = true; defer { busy = false }
        if let resp = await turn(["action": ["type": "investigate", "key": key]]) {
            investigationResults[key] = (resp["reply"] as? String) ?? "Result pending."
        }
    }

    /// Fetch (once, cached) an illustrative image for an imaging result. `prompt`
    /// is the Investigation Result Engine's structured imageGenerationPrompt (for
    /// an abnormal scan) — used verbatim by the server for an accurate picture;
    /// nil falls back to a generic illustration built from the result text.
    func imageFor(_ name: String, result: String, prompt: String? = nil) async {
        guard investigationImages[name] == nil, !imageLoading.contains(name), !imageFailed.contains(name) else { return }
        imageLoading.insert(name)
        if let data = await sb.simInvestigationImage(name: name, result: result, prompt: prompt,
                                                     caseId: activeCase?.id, encounterId: encounterId), !data.isEmpty {
            investigationImages[name] = data
        } else {
            imageFailed.insert(name)
        }
        imageLoading.remove(name)
    }

    /// Order several tests at once ("Send N to the lab").
    func orderMany(_ keys: [String]) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        for k in keys where investigationResults[k] == nil {
            if let resp = await turn(["action": ["type": "investigate", "key": k]]) {
                investigationResults[k] = (resp["reply"] as? String) ?? "Result pending."
            }
        }
    }

    func submitDiagnosis(_ choice: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        diagnosisChoice = choice
        if let resp = await turn(["action": ["type": "diagnose", "name": choice]]) {
            diagnosisCorrect = (resp["diagnosis"] as? [String: Any])?["correct"] as? Bool
        }
    }

    func submitTreatment(_ choice: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        treatmentChoice = choice
        _ = await turn(["action": ["type": "treat", "order": ["rawDrug": choice, "drugId": choice, "freeText": choice]]])
    }

    /// Record a differential diagnosis the student considered (deduped server-side).
    /// Used by the Discharge diagnosis step — feeds the d_differentials marking.
    func addDifferential(_ name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !busy else { return }
        busy = true; defer { busy = false }
        _ = await turn(["action": ["type": "differential", "name": n]])
    }

    @Published var debriefSpeaking = false

    /// The spoken version of the debrief for Dr. Vix to read aloud — the narrative
    /// followed by EVERY point from What you did well, Clinical decisions, and Missed.
    private var spokenDebrief: String {
        guard let d = debrief else { return "" }
        func speakList(_ label: String, _ items: [String]) -> String? {
            let clean = items.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !clean.isEmpty else { return nil }
            let sentences = clean.map { $0.hasSuffix(".") || $0.hasSuffix("!") || $0.hasSuffix("?") ? $0 : $0 + "." }
            return label + " " + sentences.joined(separator: " ")
        }
        let parts: [String?] = [
            d.narrative,
            speakList("Here's what you did well:", d.strengths),
            speakList("Now, the clinical decisions to review:", d.mistakes),
            speakList("And here's what you missed:", d.missed),
        ]
        return Self.dedupeSentences(parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
    }

    /// Collapse consecutive duplicate sentences (case-insensitive) — guards against
    /// the tutor model echoing its opening line so the debrief never repeats itself.
    static func dedupeSentences(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return t }
        // Split into sentences, keeping their trailing punctuation.
        var sentences: [String] = []
        var current = ""
        for ch in t {
            current.append(ch)
            if ch == "." || ch == "!" || ch == "?" {
                sentences.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { sentences.append(tail) }

        func norm(_ s: String) -> String {
            s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,;:")).trimmingCharacters(in: .whitespaces)
        }
        var out: [String] = []
        var seenAdjacent = ""
        for s in sentences where !s.isEmpty {
            let n = norm(s)
            if n.isEmpty { continue }
            if n == seenAdjacent { continue }   // drop an immediate repeat
            out.append(s); seenAdjacent = n
        }
        return out.joined(separator: " ")
    }

    /// Play (or stop) Dr. Vix reading the debrief aloud, on demand.
    func toggleDebriefAudio() async {
        if debriefSpeaking { cascade.stop(); debriefSpeaking = false; return }
        let text = spokenDebrief
        guard !text.isEmpty else { return }
        debriefSpeaking = true
        if let resp = await turn(["action": ["type": "speak", "text": text]]),
           let audio = resp["audio"] as? [String: Any],
           let b64 = audio["base64"] as? String, let data = Data(base64Encoded: b64) {
            cascade.onPlaybackFinished = { [weak self] in self?.debriefSpeaking = false }
            cascade.playStandalone(data)
        } else {
            debriefSpeaking = false
        }
    }

    func finish() async {
        guard !busy else { return }
        // Discharging the patient ends the conversation — kill the mic immediately
        // so it never keeps listening on the debrief screen.
        stopVoice()
        busy = true; defer { busy = false }
        phase = .debrief
        if let resp = await turn(["action": ["type": "end"]]),
           let report = resp["report"] as? [String: Any] {
            score = (report["evaluation"] as? [String: Any]).flatMap(SimScore.init(evaluation:))
            debriefText = Self.debriefString(report)
            debrief = Self.buildDebrief(report)
        } else {
            debriefText = loadError ?? "Couldn't generate the debrief."
        }
    }

    /// Build the structured debrief (score, competencies, analysis lists) from the report.
    static func buildDebrief(_ report: [String: Any]) -> SimDebrief {
        let ev = report["evaluation"] as? [String: Any] ?? [:]
        let tutor = report["tutorDebrief"] as? [String: Any] ?? [:]
        let cats = ev["categoryScores"] as? [String: Any] ?? [:]
        // −1 (or a missing key) means the category could not be assessed for this case.
        func c(_ k: String) -> Int { (cats[k] as? Int) ?? Int((cats[k] as? Double) ?? -1) }
        // Average only the categories that were actually assessed; all unassessed → −1.
        func avgAssessed(_ keys: [String]) -> Int {
            let vals = keys.map(c).filter { $0 >= 0 }
            guard !vals.isEmpty else { return -1 }
            return vals.reduce(0, +) / vals.count
        }
        func arr(_ k: String, _ src: [String: Any]) -> [String] { (src[k] as? [String] ?? []).filter { !$0.isEmpty } }
        let overall = (ev["overallScore"] as? Int) ?? Int((ev["overallScore"] as? Double) ?? 0)
        let strengths = arr("strengths", tutor).isEmpty ? arr("strengths", ev) : arr("strengths", tutor)
        // The five independent competencies. Communication comes straight from the
        // evaluator's conversation judgement — NEVER inflated by question count.
        let history = c("historyTaking")
        let communication = c("communication")
        let patientSafety = c("patientSafety")
        let management = avgAssessed(["management", "investigationSelection", "investigationInterpretation"])
        let diagnosis = avgAssessed(["diagnosis", "differentialDiagnosis"])
        // Structured "where you went wrong" / "should have done" — the tutor groups
        // them by clinical category; we present the categories in a fixed clinical order,
        // folding in the evaluator's extra items under the right heading.
        let mistakesByCat = Self.categorized(tutor["mistakesByCategory"],
            extra: ["patientSafety": arr("criticalErrors", ev)])
        let missedByCat = Self.categorized(tutor["missedByCategory"],
            extra: ["management": arr("missedOpportunities", ev)])
        let narrativeRaw = (tutor["narrative"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (ev["finalDebrief"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.fallbackNarrative(overall: overall, history: history, diagnosis: diagnosis, management: management, patientSafety: patientSafety, communication: communication)
        // The tutor model sometimes echoes its opening sentence — collapse any
        // consecutive duplicate sentences so the debrief never repeats itself.
        let narrative = Self.dedupeSentences(narrativeRaw)
        return SimDebrief(
            overall: min(100, max(0, overall)),
            narrative: narrative,
            history: history, communication: communication, patientSafety: patientSafety,
            management: management, diagnosis: diagnosis,
            strengths: strengths,
            mistakesByCategory: mistakesByCat,
            missedByCategory: missedByCat,
            guidelines: (arr("recommendedLearningAreas", ev) + arr("keyLearningPoints", tutor)).uniqued(),
            idealManagement: arr("idealManagement", tutor),
            learningPoints: arr("keyLearningPoints", tutor),
            criteria: Self.criteria(ev["scorecard"])
        )
    }

    /// The evaluator's per-criterion scorecard → (competency, id, label, level 0–4).
    /// Criteria marked "na"/"insufficient" are skipped.
    static func criteria(_ raw: Any?) -> [(competency: Competency, id: String, label: String, level: Int)] {
        guard let cats = (raw as? [String: Any])?["categories"] as? [String: Any] else { return [] }
        let map: [String: Competency] = ["historyTaking": .history, "communication": .communication,
                                         "management": .management, "diagnosis": .diagnosis,
                                         "patientSafety": .patientSafety]
        var out: [(competency: Competency, id: String, label: String, level: Int)] = []
        for (key, comp) in map {
            let list = (cats[key] as? [String: Any])?["criteria"] as? [[String: Any]] ?? []
            for c in list {
                guard let id = c["id"] as? String, let label = c["label"] as? String else { continue }
                let level = (c["achievement"] as? Int) ?? (c["achievement"] as? Double).map(Int.init)
                if let level { out.append((comp, id, label, level)) }
            }
        }
        return out
    }

    /// Canonical category order + human labels for the structured debrief sections.
    private static let debriefCategoryOrder: [(key: String, label: String)] = [
        ("history", "History"), ("examination", "Examination"), ("investigations", "Investigations"),
        ("diagnosis", "Diagnosis"), ("management", "Management"),
        ("communication", "Communication"), ("patientSafety", "Patient Safety"),
    ]

    /// Turn a {category: [points]} JSON object into an ordered (label, items) list,
    /// appending any `extra` items under their category. Empty categories are dropped.
    static func categorized(_ raw: Any?, extra: [String: [String]] = [:]) -> [(category: String, items: [String])] {
        let src = raw as? [String: Any]
        var out: [(category: String, items: [String])] = []
        for (key, label) in debriefCategoryOrder {
            var items = (src?[key] as? [String] ?? []).filter { !$0.isEmpty }
            if let e = extra[key] { items += e.filter { !$0.isEmpty } }
            let uniq = items.uniqued()
            if !uniq.isEmpty { out.append((category: label, items: uniq)) }
        }
        return out
    }

    /// A plain-language summary Dr. Vix falls back to when the LLM debrief is unavailable.
    static func fallbackNarrative(overall: Int, history: Int, diagnosis: Int, management: Int, patientSafety: Int, communication: Int) -> String {
        // Only compare the competencies that were actually assessed (−1 = not assessed).
        let comps = [("history taking", history), ("diagnosis", diagnosis), ("management", management),
                     ("patient safety", patientSafety), ("communication", communication)].filter { $0.1 >= 0 }
        let grade = overall >= 70 ? "a solid job" : overall >= 45 ? "a fair attempt" : "a tough run"
        guard let best = comps.max(by: { $0.1 < $1.1 })?.0, let worst = comps.min(by: { $0.1 < $1.1 })?.0 else {
            return "You finished with \(grade) — \(overall)/100. Review the points below and try the case again."
        }
        return "You finished with \(grade) — \(overall)/100. Your strongest area was \(best); \(worst) is where you lost the most ground. Look at the points below and try the case again focusing there."
    }

    /// Compose the debrief text from the deterministic evaluation + the tutor's
    /// structured post-case teaching.
    static func debriefString(_ report: [String: Any]) -> String {
        let ev = report["evaluation"] as? [String: Any] ?? [:]
        let tutor = report["tutorDebrief"] as? [String: Any] ?? [:]
        var parts: [String] = []
        if let d = ev["finalDebrief"] as? String, !d.isEmpty { parts.append(d) }
        func section(_ title: String, _ arr: [String]?) {
            if let a = arr?.filter({ !$0.isEmpty }), !a.isEmpty {
                parts.append("\(title)\n" + a.map { "• \($0)" }.joined(separator: "\n"))
            }
        }
        // A category-grouped section: each category becomes a sub-heading with bullets.
        func catSection(_ title: String, _ raw: Any?) {
            let groups = categorized(raw)
            guard !groups.isEmpty else { return }
            let body = groups.map { g in "\(g.category):\n" + g.items.map { "• \($0)" }.joined(separator: "\n") }
                .joined(separator: "\n")
            parts.append("\(title)\n\(body)")
        }
        section("Strengths", (tutor["strengths"] as? [String]) ?? (ev["strengths"] as? [String]))
        catSection("Where you went wrong", tutor["mistakesByCategory"])
        catSection("Missed — should have done", tutor["missedByCategory"])
        section("Cognitive biases", ev["cognitiveBiases"] as? [String])
        section("Key learning points", tutor["keyLearningPoints"] as? [String])
        section("How to ideally manage this patient", tutor["idealManagement"] as? [String])
        section("Recommended focus", ev["recommendedLearningAreas"] as? [String])
        return parts.isEmpty ? "Debrief complete." : parts.joined(separator: "\n\n")
    }

    /// Findings/results may be a plain string or an object of label→value.
    static func stringify(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let d = v as? [String: Any] {
            return d.map { "\($0.key): \(Self.stringify($0.value) ?? "")" }.sorted().joined(separator: "\n")
        }
        if let a = v as? [Any] { return a.compactMap { Self.stringify($0) }.joined(separator: "\n") }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
}
