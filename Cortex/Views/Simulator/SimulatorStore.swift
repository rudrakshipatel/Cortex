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
    /// Ordered test → what the case calls that result ("12-lead ECG" → "12-Lead Electrocardiogram").
    @Published var resultNames: [String: String] = [:]
    /// Scans show only the picture until the player asks for the written finding.
    @Published var revealedFindings: Set<String> = []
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
    /// A message about a request the server refused for good (rate limit, input
    /// too long, feature switched off). Shown as an alert by the encounter.
    @Published var notice: String?
    /// True while the rest of a partial debrief is being fetched.
    @Published var debriefCompleting = false
    /// The case's lecture video, shown in the debrief. nil = nothing about it is shown.
    @Published var lecture: CaseVideo?
    /// The server said this case has ended (`encounter_completed`) → no more turns.
    private var encounterEnded = false
    /// A debrief request/poll is running (prevents double-triggering).
    private var debriefInFlight = false
    /// The last `debrief_status` the server reported (drives Retry).
    private var lastDebriefStatus: DebriefStatus?
    /// The structured error of the last failed turn (nil after a success).
    private var lastServerError: SimServerError?
    /// When this encounter was started / resumed (for `simulation_completed`).
    private var encounterStartedAt: Date?
    private var completionReported = false
    /// DEBUG marketing demo (MarketingDemo.swift): no server calls at all.
    var demoMode = false

    /// The latest line the patient said (drives the immersive caption).
    var latestPatientLine: String? {
        transcript.last(where: { $0.speaker == .patient })?.text ?? monitor?.latestPatientLine
    }

    // Cascade voice states: tap to record → send (thinking) → patient speaks.
    enum VoiceState: Equatable { case idle, recording, thinking, speaking, unavailable(String) }

    /// Voice failed for this question (API_CONTRACT.md, "Voice fallback"): the
    /// encounter switches to the typed input and pre-fills `text` (what was
    /// heard, when known). Never sent automatically — the player taps send.
    struct VoiceFallback: Equatable {
        let id = UUID()
        let text: String
    }
    @Published var voiceFallback: VoiceFallback?
    static let voiceFallbackMessage = "Voice isn't working right now — you can type your question instead"
    /// The live transcription's latest partial text (pre-fills the typed input
    /// if recognition fails mid-question).
    private var lastPartial = ""

    /// Voice failed: keep the case, turn the mic off, say so, hand over to the
    /// typed input (pre-filled with `transcript`), and log `voice_failed`.
    /// `message` = a server-provided explanation (rate limit, 503, …) to show
    /// instead of the generic one.
    private func voiceFailed(stage: String, errorType: String, requestId: String? = nil,
                             transcript: String? = nil, message: String? = nil) {
        micOn = false
        stt.stop()
        lastPartial = ""
        var p: [String: Any] = ["stage": stage, "error_type": errorType]
        if let requestId { p["request_id"] = requestId }
        if let id = encounterId, let c = activeCase {
            p = Self.simEventProps(id, c, p)
        }
        Telemetry.event("voice_failed", p)
        voiceState = .unavailable(message ?? Self.voiceFallbackMessage)
        voiceFallback = VoiceFallback(text: (transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `error_type` for a failed voice request.
    private static func voiceErrorType(_ out: VoiceOutcome) -> String {
        if let w = out.serverError?.wire { return w }
        if out.timedOut { return "timeout" }
        if out.netError { return "network" }
        if let s = out.status, s > 0 { return "http_\(s)" }
        return "stream_error"
    }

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
        // A reply clip that can't be played: its text is already on screen, so
        // the conversation carries on — just log it.
        cascade.onPlaybackError = { [weak self] in
            guard let self else { return }
            var p: [String: Any] = ["stage": "playback", "error_type": "decode_failed"]
            if let id = self.encounterId, let c = self.activeCase { p = Self.simEventProps(id, c, p) }
            Telemetry.event("voice_failed", p)
        }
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

    // MARK: Analytics (PostHog) — parity with the Android app
    // Every simulation event carries encounter_id, case_slug and specialty.

    static func simEventProps(_ encounterId: String, _ c: SimCase, _ extra: [String: Any] = [:]) -> [String: Any] {
        var p: [String: Any] = ["encounter_id": encounterId, "case_slug": c.slug, "specialty": c.specialty]
        for (k, v) in extra { p[k] = v }
        return p
    }

    private func simEvent(_ event: String, _ extra: [String: Any] = [:]) {
        guard let id = encounterId, let c = activeCase else { return }
        Analytics.capture(event, Self.simEventProps(id, c, extra))
    }

    /// A saved, unfinished case the player set aside (Cancel on the resume
    /// prompt, or Start over) — no store state needed.
    static func reportSetAside(encounterId: String, case c: SimCase, reason: String, phase: String?) {
        var extra: [String: Any] = ["reason": reason]
        if let phase { extra["phase"] = phase }
        Analytics.capture("simulation_abandoned", simEventProps(encounterId, c, extra))
    }

    /// `simulation_error` from any simulator request (turn or voice).
    private func reportSimError(kind: SimFailureKind?, serverError: SimServerError?, source: String,
                                action: String?, status: Int, requestId: String, endpoint: String, latencyMs: Int) {
        var p: [String: Any] = [
            "error_type": serverError?.wire ?? kind?.rawValue ?? SimFailureKind.invalidResponse.rawValue,
            "source": source, "phase": phase.rawValue,
            "status": status, "http_status": status,
            "request_id": requestId, "endpoint": endpoint, "latency_ms": latencyMs,
        ]
        if let action { p["action"] = action }
        simEvent("simulation_error", p)
    }

    /// The action name of a turn input (for analytics): "text", "command", an
    /// action type, or "audio".
    private static func actionName(_ input: [String: Any]) -> String {
        if let a = input["action"] as? [String: Any], let t = a["type"] as? String { return t }
        if input["text"] != nil { return "text" }
        if input["command"] != nil { return "command" }
        return input["audio_base64"] != nil ? "audio" : (input.keys.first ?? "unknown")
    }

    /// Actions that still make sense once the case has ended.
    private static let debriefActions: Set<String> = ["end", "complete_debrief", "debrief_status", "monitor"]

    private func resetRequestState() {
        notice = nil; debriefCompleting = false; encounterEnded = false; debriefInFlight = false
        lastDebriefStatus = nil; lastServerError = nil; completionReported = false
        lecture = nil
    }

    /// Ask for this case's lecture video. A case without one, or a server that can't be
    /// reached, leaves the debrief exactly as it is.
    func loadLecture() async {
        guard !demoMode, let enc = encounterId, let caseId = activeCase?.id else { return }
        for wait in [0, 3, 10] {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000) }
            guard encounterId == enc else { return }
            if case .success(let video) = await sb.caseLecture(caseId: caseId) {
                if encounterId == enc { lecture = video }
                return
            }
        }
    }

    // MARK: Encounter lifecycle
    /// A Start is in flight (single-flight: a second tap never starts a second encounter).
    @Published private(set) var starting = false

    /// Start a new encounter for `c`. One request id per tap (API_CONTRACT.md,
    /// final pass): the automatic retry inside `simStart` reuses it, so a
    /// timed-out start that actually landed returns the same encounter.
    /// Returns false (doing nothing) if a start is already running.
    @discardableResult
    func start(_ c: SimCase) async -> Bool {
        guard !starting else { return false }
        starting = true; busy = true
        defer { starting = false; busy = false }
        let r = await sb.simStart(caseId: c.id, requestId: UUID().uuidString.lowercased())
        if r.proRequired { needsPro = true; return true }
        if r.error == "insufficient_credits" { return true }   // top-up sheet shows
        guard let id = r.encounterId else { loadError = r.error; return true }
        encounterId = id
        activeCase = r.intro.map {
            SimCase(id: c.id, intro: $0, title: c.title, difficulty: c.difficulty,
                    estMinutes: c.estMinutes, slug: c.slug, isFree: c.isFree)
        } ?? c
        transcript = []; examResults = [:]; investigationResults = [:]
        resultNames = [:]; revealedFindings = []
        // Pictures too: scan names repeat between cases.
        investigationImages = [:]; imageLoading = []; imageFailed = []
        diagnosisChoice = nil; diagnosisCorrect = nil; treatmentChoice = nil
        referredSpecialties = []; transferDestination = nil
        score = nil; debriefText = nil; debrief = nil; xpAwarded = false; mentorChat = []
        phase = .history
        resetRequestState()
        encounterStartedAt = Date()
        simEvent("simulation_started")
        return true
    }

    func endEncounter() {
        stopVoice()
        // Left before the debrief (✕ / back) = abandoned. A Pro case stays saved
        // and can still be resumed (that then logs simulation_resumed).
        if phase != .debrief, activeCase != nil {
            simEvent("simulation_abandoned", ["reason": "closed", "phase": phase.rawValue])
        }
        activeCase = nil; encounterId = nil; phase = .intro
        resetRequestState()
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
        resultNames = [:]; revealedFindings = []
        // Pictures too: scan names repeat between cases.
        investigationImages = [:]; imageLoading = []; imageFailed = []
        resetRequestState()
        encounterStartedAt = Date()
        simEvent("simulation_resumed", ["phase": phase.rawValue])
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
            voiceFailed(stage: "permission", errorType: "mic_denied")
            return
        }
        voiceFallback = nil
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
            voiceFailed(stage: "recognition", errorType: "stt_token")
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
                    #if DEBUG
                    print("🔴[stt] giving up: \(m)")
                    #endif
                    self.voiceFailed(stage: "recognition", errorType: "stt_failed", transcript: self.lastPartial)
                }
            }
        }
        stt.onPartial = { [weak self] text in
            guard let self, self.micOn else { return }
            self.lastPartial = text
        }
        // ElevenLabs VAD commits a transcript after ~425ms of silence → one question.
        stt.onCommitted = { [weak self] text in
            guard let self, self.micOn else { return }
            self.lastPartial = ""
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
        // Voice and typed turns share `busy`, so they never overlap: let a typed
        // question / order already in flight finish first.
        guard await waitUntilIdle(), micOn, encounterId == id, !encounterEnded,
              voiceState != .thinking, voiceState != .speaking else { return }
        stt.setMuted(true)   // don't transcribe the patient's own reply
        transcript.append(SimTranscriptLine(speaker: .doctor, text: text))
        voiceState = .thinking
        busy = true
        let flags = VoiceFlags()
        // Resume listening once the reply finishes playing.
        cascade.onPlaybackFinished = { [weak self] in
            guard let self else { return }
            self.stt.setMuted(false)
            self.voiceState = self.micOn ? .recording : .idle
        }
        cascade.startQueue()
        let out = await streamVoiceTurn(encounterId: id, caseId: c.id, text: text,
                                        sttSeconds: stt.takeStreamedSeconds(), flags: flags, tStop: Date())
        cascade.endQueue()   // drains → onPlaybackFinished (even with no audio) → unmute
        busy = false
        if sb.outOfCredits { micOn = false; stt.stop(); voiceState = .idle; return }
        guard flags.sawError, !flags.gotReply, encounterId == id else { return }
        // The question didn't get through (upload / server error): take its line
        // back out of the transcript and hand it to the typed input instead.
        if transcript.last?.speaker == .doctor, transcript.last?.text == text { transcript.removeLast() }
        if let se = out.serverError, handleFinalVoiceError(se, transcript: text, requestId: out.requestId) { return }
        voiceFailed(stage: out.netError || out.status == 0 ? "upload" : "server",
                    errorType: Self.voiceErrorType(out), requestId: out.requestId, transcript: text)
    }

    /// Outcome of one streamed voice request (after its same-id retries).
    private struct VoiceOutcome {
        var requestId = ""
        var status: Int?
        var serverError: SimServerError?
        var netError = false
        var timedOut = false
    }

    /// Stream one voice turn with a single request_id, retrying the SAME id on
    /// `request_in_progress` / `state_conflict` (contract §3) while nothing has
    /// streamed yet. Reports `simulation_error` for a failure.
    private func streamVoiceTurn(encounterId id: String, caseId: String, text: String? = nil,
                                 audioB64: String = "", sttSeconds: Double = 0,
                                 flags: VoiceFlags, tStop: Date,
                                 requestId: String = UUID().uuidString) async -> VoiceOutcome {
        var out = VoiceOutcome()
        out.requestId = requestId
        var retry = SimRetryState()
        let t0 = Date()
        while true {
            do {
                if let text {
                    try await sb.simVoiceStream(encounterId: id, caseId: caseId, text: text,
                                                sttSeconds: sttSeconds, requestId: requestId) { [weak self] frame in
                        self?.handleVoiceFrame(frame, flags: flags, tStop: tStop)
                    }
                } else {
                    try await sb.simVoiceStream(encounterId: id, caseId: caseId, audioBase64: audioB64,
                                                mime: "audio/mp4", requestId: requestId) { [weak self] frame in
                        self?.handleVoiceFrame(frame, flags: flags, tStop: tStop)
                    }
                }
                out.status = nil; out.serverError = nil
            } catch SupabaseService.SBError.http(let code, let body) {
                out.status = code
                let se = SimServerError.classify(status: code, body: body)
                out.serverError = se
                if !flags.gotAudio, flags.heard.isEmpty, encounterId == id,
                   case .retrySameId(let delay) = retry.next(after: se) {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                flags.sawError = true
            } catch {
                flags.sawError = true
                out.netError = Self.isNetworkError(error)
                out.timedOut = Telemetry.reason(error) == "timeout"
                out.status = 0
            }
            break
        }
        if flags.sawError {
            let kind: SimFailureKind = out.status == 0
                ? (out.timedOut ? .timeout : (out.netError ? .network : .invalidResponse))
                : SimFailureKind.classify(status: out.status ?? 200, body: nil)
            reportSimError(kind: kind, serverError: out.serverError, source: "voice", action: "voice",
                           status: out.status ?? 200, requestId: requestId, endpoint: "simulator-voice",
                           latencyMs: Int(Date().timeIntervalSince(t0) * 1000))
        }
        return out
    }

    /// A contract error with a message on a voice turn (rate limited, too long,
    /// switched off, 503 temporarily unavailable after its one same-id retry):
    /// stop the mic, show the server's message, and hand the question to the
    /// typed input. The case has ended → go to the debrief. True when handled.
    private func handleFinalVoiceError(_ se: SimServerError, transcript: String? = nil,
                                       requestId: String? = nil) -> Bool {
        if case .encounterCompleted = se { handleFinal(se, endpoint: "simulator-voice"); return true }
        guard let msg = se.userMessage else { return false }
        if case .rateLimited = se { Analytics.capture("rate_limited", ["endpoint": "simulator-voice"]) }
        if case .temporarilyUnavailable = se { Analytics.capture("temporarily_unavailable", ["endpoint": "simulator-voice"]) }
        voiceFailed(stage: "server", errorType: se.wire ?? "server_error", requestId: requestId,
                    transcript: transcript, message: msg)
        return true
    }

    /// Wait (up to a turn's timeout) until no other request is in flight.
    /// Returns false if something is still busy after that.
    private func waitUntilIdle() async -> Bool {
        guard busy else { return true }
        let deadline = Date().addingTimeInterval(SimTimeouts.turn + 5)
        while busy, Date() < deadline {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return !busy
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
            voiceFailed(stage: "permission", errorType: "mic_denied")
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
        catch { voiceFailed(stage: "recognition", errorType: "recorder_failed") }
    }

    /// Holder for streaming flags (mutated from the frame callback).
    private final class VoiceFlags { var gotAudio = false; var sawError = false; var heard = ""; var gotReply = false }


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
        // Voice and typed turns share `busy`, so they never overlap.
        guard await waitUntilIdle(), encounterId == id, !encounterEnded else { resumeOrIdle(); return }

        // ---- Low-latency streaming path: play the patient sentence-by-sentence as
        // the reply generates + synthesizes. Falls back to the batch turn on error —
        // with the SAME request_id, so a request the server already ran is replayed.
        busy = true
        let requestId = UUID().uuidString
        let flags = VoiceFlags()
        cascade.onPlaybackFinished = { [weak self] in self?.resumeOrIdle() }
        cascade.startQueue()
        let out = await streamVoiceTurn(encounterId: id, caseId: c.id, audioB64: audioB64,
                                        flags: flags, tStop: tStop, requestId: requestId)
        cascade.endQueue()
        busy = false

        // Out of AI credits → stop voice; the encounter view shows the top-up sheet.
        if sb.outOfCredits { micOn = false; voiceState = .idle; return }
        // Weak/absent connection → hand over to the typed input instead of
        // silently looping on "Listening".
        if out.netError {
            voiceFailed(stage: "upload", errorType: Self.voiceErrorType(out), requestId: requestId,
                        transcript: flags.heard)
            return
        }
        // 400 / 402 / 409 / 429 / 503 are final for this request — never fall back.
        if let se = out.serverError, handleFinalVoiceError(se, transcript: flags.heard, requestId: requestId) { return }
        if flags.sawError {
            if SimVoicePolicy.shouldFallBackToBatch(status: out.status, serverError: out.serverError,
                                                    isNetworkError: out.netError, inStreamError: true) {
                await fallbackBatchTurn(audioB64: audioB64, requestId: requestId)
            } else {
                voiceFailed(stage: out.status == 0 ? "upload" : "server", errorType: Self.voiceErrorType(out),
                            requestId: requestId, transcript: flags.heard)
            }
            return
        }
        // No speech recognised → don't show "didn't catch that", just keep listening.
        if flags.heard.isEmpty { resumeOrIdle(); return }
        // A real question was heard but streaming produced no reply → try the batch turn.
        if !flags.gotReply { await fallbackBatchTurn(audioB64: audioB64, requestId: requestId); return }
        if !flags.gotAudio { resumeOrIdle() }   // reply text arrived, but no audio → keep listening
    }

    /// The previous one-shot voice path — used when streaming is unavailable
    /// (e.g. `simulator-voice` not deployed) so voice always works. Reuses the
    /// voice request's `requestId` (contract §2).
    private func fallbackBatchTurn(audioB64: String, requestId: String) async {
        guard !busy else { resumeOrIdle(); return }
        voiceState = .thinking; busy = true
        let resp = await turn(["audio_base64": audioB64, "mime": "audio/mp4"], requestId: requestId)
        busy = false
        // Hard failure → stop + hand over to the typed input, don't loop silently.
        guard let resp else {
            if encounterEnded { return }                       // going to the debrief
            if sb.outOfCredits { micOn = false; voiceState = .idle; return }
            voiceFailed(stage: lastServerError == nil ? "upload" : "server",
                        errorType: lastServerError?.wire ?? "batch_failed", requestId: requestId,
                        message: lastServerError?.userMessage)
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
            #if DEBUG
            print("🔴 sim voice error: \(ve)")
            #endif
            voiceFailed(stage: "server", errorType: "voice_error", requestId: requestId)
        } else {
            resumeOrIdle()   // text arrived, no audio → keep listening
        }
    }

    // MARK: Turn-based engine (everything routes through the Orchestrator)

    /// One Orchestrator turn. Returns the structured `response` object, or nil.
    ///
    /// `requestId` identifies ONE user-initiated request (contract §1): a new tap
    /// gets a new id (the default); a retry of the same request passes the same
    /// id. `request_in_progress` / `state_conflict` are retried here with that
    /// id (contract §3); other failures are final for this call.
    private func turn(_ input: [String: Any], requestId: String = UUID().uuidString,
                      debriefMode: String? = nil, timeout: TimeInterval = SimTimeouts.turn) async -> [String: Any]? {
        guard !demoMode, let id = encounterId, let c = activeCase else { return nil }
        let action = Self.actionName(input)
        // The case has ended → stop sending turns (only the debrief remains).
        if encounterEnded, !Self.debriefActions.contains(action) { return nil }
        var retry = SimRetryState()
        var r = SimTurnResult()
        while true {
            r = await sb.simTurn(encounterId: id, caseId: c.id, input: input,
                                 requestId: requestId, debriefMode: debriefMode, timeout: timeout)
            guard r.response == nil, encounterId == id,
                  case .retrySameId(let delay) = retry.next(after: r.serverError) else { break }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard encounterId == id else { return nil }
        }
        guard encounterId == id else { return nil }   // the player left this case meanwhile
        lastServerError = r.serverError
        if r.failure != nil {
            reportSimError(kind: r.failure, serverError: r.serverError, source: "turn", action: action,
                           status: r.status, requestId: requestId, endpoint: "simulator-turn",
                           latencyMs: r.latencyMs)
        }
        if r.proRequired { needsPro = true; return nil }
        if r.error == "insufficient_credits" { return nil }   // top-up sheet shows
        if let resp = r.response {
            if let m = resp["monitor"] as? [String: Any], let mon = SimMonitor(m) { monitor = mon }
            return resp
        }
        if let se = r.serverError { handleFinal(se, endpoint: "simulator-turn", action: action) }
        // A tapped exam, test or order must never fail silently.
        if notice == nil, r.serverError?.userMessage == nil, !encounterEnded {
            switch action {
            case "examine", "investigate", "investigate_many":
                notice = "Couldn't get that result. Check your connection and try again."
            case "treat", "command", "refer", "escalate":
                notice = "That didn't go through. Check your connection and try again."
            default: break
            }
        }
        loadError = r.error
        return nil
    }

    /// Act on a final contract error (§3): rate limit / too long / switched off
    /// → tell the player (no automatic retry); case ended → go to the debrief.
    private func handleFinal(_ se: SimServerError, endpoint: String, action: String = "") {
        switch se {
        case .encounterCompleted:
            guard !encounterEnded else { return }
            encounterEnded = true
            stopVoice()
            // The debrief requests themselves never trigger another debrief.
            guard !Self.debriefActions.contains(action) || action == "monitor" else { return }
            Task { [weak self] in
                guard let self, await self.waitUntilIdle(), self.phase != .debrief else { return }
                await self.finish()
            }
        case .rateLimited(let msg, _):
            Analytics.capture("rate_limited", ["endpoint": endpoint])
            notice = msg
        case .inputTooLong(let msg), .featureDisabled(let msg):
            notice = msg
        case .temporarilyUnavailable(let msg, _):
            // The one same-id auto-retry already ran (SimRetryState). The case
            // state is untouched; the player can simply try again. A debrief
            // request shows the message on the debrief screen (with Try again).
            Analytics.capture("temporarily_unavailable", ["endpoint": endpoint])
            if !Self.debriefActions.contains(action) { notice = msg }
        default:
            break
        }
    }

    /// True when the last failed turn was refused for good with a message for
    /// the player (so callers shouldn't retry or invent a reply).
    private var lastErrorWasFinal: Bool { lastServerError?.isFinal == true }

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
        if SimInputLimits.exceeds(t, max: SimInputLimits.command) {
            notice = "Please keep the order under \(SimInputLimits.command) characters."
            return
        }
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
        guard await turn(["action": action]) != nil else { return }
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

    // MARK: Dr. Vix by voice (push-to-talk, same cascade as the patient)

    /// Ask Dr. Vix (the mentor) a question mid-case — a Socratic tutor turn.
    /// The exchange is kept in `mentorChat`. Using the mentor costs points.
    func askDrVix(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        if SimInputLimits.exceeds(q, max: SimInputLimits.question) {
            notice = "Please keep your question under 1,000 characters."
            return
        }
        mentorChat.append(SimMentorLine(fromMentor: false, text: q))
        busy = true; defer { busy = false }
        if let resp = await turn(["action": ["type": "mentor", "text": q]]) {
            let tutor = resp["tutor"] as? [String: Any]
            let msg = (tutor?["message"] as? String) ?? (resp["reply"] as? String) ?? "Let's think it through together."
            mentorChat.append(SimMentorLine(fromMentor: true, text: msg))
            if let err = resp["tutorError"] as? String, !err.isEmpty {
                mentorChat.append(SimMentorLine(fromMentor: true, text: "⚙︎ mentor AI unavailable — \(err)"))
            }
        } else if lastServerError?.userMessage == nil {   // a refused request shows its own notice
            mentorChat.append(SimMentorLine(fromMentor: true, text: "I couldn't reach the server just now — please try again."))
        }
    }

    /// History: ask the AI patient a question (Patient Agent, via the engine).
    func ask(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        if SimInputLimits.exceeds(t, max: SimInputLimits.question) {
            notice = "Please keep your question under 1,000 characters."
            return
        }
        transcript.append(SimTranscriptLine(speaker: .doctor, text: t))
        busy = true; defer { busy = false }
        // Every question must get a visible answer. A turn can fail transiently
        // (a model rate blip); retry once before falling back so the patient never
        // appears to ignore the doctor. The retry is the SAME request (same id),
        // so a question the server already answered is replayed, not re-asked.
        let requestId = UUID().uuidString
        let eid = encounterId
        var reply = replyText(await turn(["text": t], requestId: requestId))
        // Never on top of an error the server explained (e.g. 503 temporarily
        // unavailable, which `turn` already retried once after retry_after_seconds).
        if reply == nil, !lastErrorWasFinal, lastServerError?.userMessage == nil, !encounterEnded, encounterId == eid {
            try? await Task.sleep(nanoseconds: 700_000_000)
            reply = replyText(await turn(["text": t], requestId: requestId))
        }
        // Refused with a message (rate limit etc.) or the case ended → the notice /
        // debrief explains it; don't put words in the patient's mouth.
        if reply == nil, encounterEnded || lastServerError?.userMessage != nil { return }
        guard encounterId == eid else { return }
        transcript.append(SimTranscriptLine(speaker: .patient,
            text: reply ?? "Sorry, I didn't catch that — could you ask that again?"))
    }

    private func replyText(_ resp: [String: Any]?) -> String? {
        if let look = SimPictureFinding.reply(resp) { return look }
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
            resultNames[key] = SimPictureFinding.resultName(resp)
        }
    }

    /// The result of an ordered scan, which is read from its picture.
    func pictureResult(for key: String) -> SimMonitorRow? {
        guard investigationResults[key] != nil else { return nil }
        let name = resultNames[key] ?? key
        return monitor?.investigations.first { $0.name == name && $0.pictureType != nil }
    }

    /// Scans whose written finding the player hasn't asked for yet.
    var hiddenFindings: Set<String> {
        Set((monitor?.investigations ?? []).filter { $0.pictureType != nil }.map(\.name)).subtracting(revealedFindings)
    }

    /// Fetch (once, cached) an illustration of a scan that has no stored picture. Normal
    /// scans get one too: a missing picture would give the answer away. Uses the engine's
    /// own drawing instructions when it sent some.
    func imageFor(_ row: SimMonitorRow) async {
        let name = row.name
        guard investigationImages[name] == nil, !imageLoading.contains(name), !imageFailed.contains(name) else { return }
        imageLoading.insert(name)
        // Its own task: leaving the screen must not cancel a picture that is being made.
        let forEncounter = encounterId
        let data = await Task { [sb, caseId = activeCase?.id, encounterId] in
            await sb.simInvestigationImage(name: name, result: row.value,
                                           prompt: row.motion.map { SimFilm.prompt(name: name, result: row.value, motion: $0) }
                                               ?? row.imagePrompt ?? SimPictureFinding.prompt(name: name, result: row.value),
                                           caseId: caseId, encounterId: encounterId)
        }.value
        guard encounterId == forEncounter else { return }   // the player is in another case now
        if let data, !data.isEmpty {
            investigationImages[name] = data
        } else {
            imageFailed.insert(name)
        }
        imageLoading.remove(name)
    }

    /// Order several tests at once ("Send N to the lab"). One `investigate_many`
    /// request (≤ 12 keys each, ordered sequentially server-side); an OLD server
    /// answers it without `results` → the original one-by-one loop.
    func orderMany(_ keys: [String]) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        let todo = keys.filter { investigationResults[$0] == nil }.uniqued()
        for batch in InvestigateManyParser.batches(todo) {
            let resp = await turn(["action": ["type": "investigate_many", "keys": batch]])
            if let results = InvestigateManyParser.results(resp) {
                for r in results where batch.contains(r.key) {
                    investigationResults[r.key] = r.reply ?? "Result pending."
                }
                resultNames.merge(SimPictureFinding.resultNames(resp)) { $1 }
                continue
            }
            // The request failed → stop (re-ordering blind could order twice).
            guard resp != nil else { return }
            // Old server ("Unknown action", no `results`) → sequential fallback.
            for k in batch where investigationResults[k] == nil {
                if let resp = await turn(["action": ["type": "investigate", "key": k]]) {
                    investigationResults[k] = (resp["reply"] as? String) ?? "Result pending."
                    resultNames[k] = SimPictureFinding.resultName(resp)
                } else if lastErrorWasFinal || encounterEnded || lastServerError?.userMessage != nil {
                    return
                }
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

    /// Record a differential diagnosis the student considered (deduped server-side).
    /// Used by the Discharge diagnosis step — feeds the d_differentials marking.
    func addDifferential(_ name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !busy else { return }
        busy = true; defer { busy = false }
        _ = await turn(["action": ["type": "differential", "name": n]])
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

    /// End the case and get the scored debrief (contract §1): `end` with
    /// `debrief_mode: "async"`, then poll `debrief_status` every 2.5 s for up to
    /// 120 s. An OLD server ignores the mode and returns the report at once.
    func finish() async {
        guard !busy, !debriefInFlight else { return }
        // Discharging the patient ends the conversation — kill the mic immediately
        // so it never keeps listening on the debrief screen.
        stopVoice()
        busy = true; debriefInFlight = true
        phase = .debrief
        debriefText = nil; debrief = nil   // a retry shows the loading state again
        let outcome = await requestDebrief("end")
        busy = false; debriefInFlight = false
        await handleDebrief(outcome)
    }

    /// Debrief "Try again". After the server reported the generation `failed`,
    /// retry with `complete_debrief` (async); otherwise (the end request never
    /// got through, or an old server) send `end` again — idempotent on the new
    /// server, which returns the stored report.
    func retryDebrief() async {
        guard lastDebriefStatus == .failed else { await finish(); return }
        guard !busy, !debriefInFlight else { return }
        busy = true; debriefInFlight = true
        debriefText = nil; debrief = nil
        let outcome = await requestDebrief("complete_debrief")
        busy = false; debriefInFlight = false
        await handleDebrief(outcome)
    }

    private enum DebriefOutcome {
        case report([String: Any], partial: Bool)
        case failed(reason: String)
        case left        // the player closed the case meanwhile
    }

    /// Send `action` (end / complete_debrief) in async mode and poll until the
    /// report is ready, fails, or 120 s pass.
    private func requestDebrief(_ action: String) async -> DebriefOutcome {
        let enc = encounterId
        var resp = await turn(["action": ["type": action]], debriefMode: "async",
                              timeout: SimTimeouts.syncDebrief)
        guard encounterId == enc else { return .left }
        guard resp != nil else { return .failed(reason: "request_failed") }
        let started = Date()
        while true {
            if let resp {
                let report = resp["report"] as? [String: Any]
                let status = resp["debrief_status"] as? String
                lastDebriefStatus = status.flatMap(DebriefStatus.init(rawValue:))
                switch DebriefPlanner.step(status: status, hasReport: report != nil,
                                           pendingCount: Self.pendingOf(report).count) {
                case .show(let partial): return .report(report ?? [:], partial: partial)
                case .failed: return .failed(reason: status ?? "no_report")
                case .poll: break
                }
            }
            // Still processing (or a poll blip) → wait and ask again, up to 120 s.
            if DebriefPlanner.timedOut(started: started, now: Date()) { return .failed(reason: "poll_timeout") }
            try? await Task.sleep(nanoseconds: UInt64(DebriefPlanner.pollInterval * 1_000_000_000))
            guard encounterId == enc else { return .left }
            resp = await turn(["action": ["type": "debrief_status"]], timeout: SimTimeouts.debriefStatus)
            guard encounterId == enc else { return .left }
        }
    }

    private func handleDebrief(_ outcome: DebriefOutcome) async {
        switch outcome {
        case .left:
            return
        case .failed(let reason):
            debriefText = loadError ?? "Couldn't generate the debrief."
            simEvent("debrief_failed", ["reason": reason])
        case .report(let report, let partial):
            applyReport(report)
            Task { await loadLecture() }
            reportCompleted(debriefStatus: partial ? "partial" : "complete")
            // The server saved the debrief PARTIAL (its clinical-reasoning step
            // timed out): show it now, and fetch the rest in the background.
            if partial {
                simEvent("debrief_partial", ["pending": Self.pendingOf(report).joined(separator: ",")])
                await completeDebrief()
            }
        }
    }

    /// Ask the server to finish a partial debrief (`complete_debrief`, async).
    /// The partial one stays on screen if this fails; it is kept server-side too.
    func completeDebrief() async {
        guard !debriefCompleting, !debriefInFlight else { return }
        let enc = encounterId
        debriefCompleting = true; debriefInFlight = true
        let outcome = await requestDebrief("complete_debrief")
        debriefCompleting = false; debriefInFlight = false
        guard encounterId == enc, case .report(let report, _) = outcome else { return }
        applyReport(report)
    }

    private func applyReport(_ report: [String: Any]) {
        score = (report["evaluation"] as? [String: Any]).flatMap(SimScore.init(evaluation:))
        debriefText = Self.debriefString(report)
        debrief = Self.buildDebrief(report)
    }

    /// `simulation_completed`, once per encounter, when its debrief first lands.
    private func reportCompleted(debriefStatus: String) {
        guard !completionReported else { return }
        completionReported = true
        var extra: [String: Any] = ["debrief_status": debriefStatus]
        if let t = encounterStartedAt { extra["duration_s"] = Int(Date().timeIntervalSince(t)) }
        simEvent("simulation_completed", extra)
    }

    static func pendingOf(_ report: [String: Any]?) -> [String] {
        (report?["pending"] as? [Any] ?? []).map { "\($0)" }.filter { !$0.isEmpty }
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
