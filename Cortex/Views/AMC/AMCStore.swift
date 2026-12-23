import SwiftUI
import AudioToolbox
import AVFoundation
import QuartzCore

// =============================================================================
// AMC exam mode — the station list (shared by Home + Simulator in exam mode) and
// one live station (2-minute reading, then fixed timed tasks with a bell at each
// switch). Separate from SimulatorStore: its own server functions, its own
// progress (amc_attempts), and a stricter patient / examiner.
// =============================================================================

@MainActor
final class AMCStore: ObservableObject {
    @Published var stations: [AMCStation] = []
    @Published var loading = false
    @Published var loadError: String?
    @Published var attempts: [AMCAttempt] = []
    @Published var attemptsLoaded = false
    /// The live station (full-screen cover on the Simulator tab).
    @Published var session: AMCSession?
    @Published var starting = false
    @Published var startError: String?
    /// The station Home is featuring (the Simulator tab's random card avoids it).
    @Published var homeFeaturedId: String?

    private let sb = SupabaseService.shared

    func load() async {
        guard !loading else { return }
        loading = true; loadError = nil
        #if DEBUG
        if AMCDemo.on { stations = AMCDemo.stations; attempts = AMCDemo.attempts; attemptsLoaded = true; loading = false; return }
        #endif
        let r = await sb.amcStations()
        if let s = r.stations { stations = s } else { loadError = r.error }
        loading = false
        await loadAttempts()
    }

    func loadAttempts() async {
        #if DEBUG
        if AMCDemo.on { return }
        #endif
        if let a = await sb.amcMyAttempts() { attempts = a; attemptsLoaded = true }
    }

    // MARK: Progress (exam mode only — normal-mode progress is untouched)

    /// Exam mode is Pro, except the free station: a free player's one free case
    /// in the whole app (the free simulator case OR the free AMC station, whichever
    /// they open first — `freeCaseUsed` is shared with the simulator).
    func isUnlocked(_ s: AMCStation, isPro: Bool, freeCaseUsed: Bool) -> Bool {
        #if DEBUG
        if AMCDemo.on && !AMCDemo.gating { return true }
        #endif
        return isPro || (s.isFree && !freeCaseUsed)
    }
    func isSolved(_ id: String) -> Bool { attempts.contains { $0.stationId == id && $0.isMarked } }
    func bestRating(_ id: String) -> Int? { attempts.filter { $0.stationId == id }.compactMap(\.globalRating).max() }
    var marked: [AMCAttempt] { attempts.filter(\.isMarked) }

    // MARK: Start / resume

    /// Start a fresh attempt. Returns false on a Pro gate (caller shows the paywall).
    /// `typingOnly`: a free player on the free station (no mic).
    func start(_ s: AMCStation, typingOnly: Bool = false) async -> Bool {
        guard !starting, session == nil else { return true }
        starting = true; startError = nil
        defer { starting = false }
        #if DEBUG
        if AMCDemo.on { session = AMCSession(station: s, attemptId: "demo-\(UUID().uuidString)", store: self, typingOnly: typingOnly); return true }
        #endif
        let r = await sb.amcStart(stationId: s.id, requestId: UUID().uuidString)
        if r.proRequired { return false }
        guard let id = r.attemptId else {
            if r.error != "insufficient_credits" { startError = r.error }
            return true
        }
        Analytics.capture("amc_station_started", ["station_id": s.id, "discipline": s.discipline.rawValue])
        session = AMCSession(station: s, attemptId: id, store: self, typingOnly: typingOnly)
        return true
    }

    /// Continue a station left part-way, at the same task and second.
    func resume(_ saved: AMCInProgress, typingOnly: Bool = false) async {
        guard session == nil, let s = stations.first(where: { $0.id == saved.stationId }) else { return }
        let sess = AMCSession(station: s, attemptId: saved.attemptId, store: self, resumeFrom: saved, typingOnly: typingOnly)
        session = sess
        await sess.restoreLines()
    }

    /// Throw away a left-part-way station (never asked about again).
    func discard(_ saved: AMCInProgress) {
        AMCInProgress.clear()
        Task { await sb.amcAbandon(attemptId: saved.attemptId) }
    }

    func close() { session?.teardown(); session = nil }
}

/// A station left part-way, saved on the device every second so it resumes at the
/// same task and second (e.g. "examiner task, 1:12 left").
struct AMCInProgress: Codable, Equatable {
    var attemptId: String
    var stationId: String
    var title: String
    var reading: Bool
    var taskIndex: Int
    var remaining: Int

    private static let key = "cx.amcInProgress"
    static func load() -> AMCInProgress? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(AMCInProgress.self, from: $0) }
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

struct AMCLine: Identifiable, Equatable {
    let id = UUID()
    enum Speaker: String { case candidate, patient, examiner }
    let speaker: Speaker
    var text: String
    let taskIndex: Int
    /// Loaded back on resume — shown in full, not written in word by word.
    var restored = false
}

// MARK: - One live station

@MainActor
final class AMCSession: ObservableObject, Identifiable {
    let id = UUID()
    let station: AMCStation
    let attemptId: String
    /// A free player on the free station: typing only, the mic is never offered.
    let typingOnly: Bool
    private weak var store: AMCStore?

    enum Phase: Equatable { case reading, task, marking, result, markFailed(String) }
    enum VoiceState: Equatable { case idle, listening, thinking, speaking }

    @Published var phase: Phase = .reading
    @Published var taskIndex = 0
    /// Whole seconds shown on the clock (the clock itself is kept to the
    /// millisecond in `clock`). Never goes up within a part.
    @Published var remaining: Int
    /// The clock is held while the patient / examiner is about to answer
    /// (the AI lag is not charged to the candidate).
    @Published var waitingForReply = false
    @Published var paused = false
    @Published var lines: [AMCLine] = []
    @Published var micOn = false
    @Published var voiceState: VoiceState = .idle
    @Published var partial = ""
    /// A typed line is waiting for the patient's / examiner's reply (shows
    /// "… is replying", like the simulator). Voice has its own states.
    @Published var awaitingReply = false
    /// The paper blind shown between parts (reading → task 1, task → task):
    /// the part that's next, or nil when no blind is down.
    @Published var blindTask: AMCTask?
    /// The blind is rolling back up (the next part's screen is underneath).
    @Published var blindLifting = false
    private var blindGen = 0
    @Published var result: AMCResult?
    @Published var notice: String?

    private let sb = SupabaseService.shared
    private let cascade = SimCascadeVoice()
    private let stt = SimRealtimeSttEngine()
    let waveform = SimWaveformEngine()
    /// The part's clock, to the millisecond, on a monotonic time source.
    private var clock: AMCClock
    /// Wakes the session exactly when the shown second changes or time is up.
    private var wake: Timer?
    /// Questions still waiting for their answer to start (each holds the clock).
    private var waits: Set<UUID> = []
    /// When the candidate last spoke, from the live mic level.
    private let speechEnd = AMCSpeechEndBox()
    /// Timings for the debrief's Time Management & Fluency (never the marks).
    private var telemetry: AMCTelemetry
    /// When the candidate started typing the line in the composer.
    private var typingStartedAt: Double?
    /// The speech engine's silence window before it confirms a question.
    private let sttSilence = 0.6
    nonisolated static var now: Double { CACurrentMediaTime() }
    private var inFlight = 0
    private var sttRetries = 0
    /// A voice token fetched ahead of time (when the station opens, and again
    /// after each use), so tapping the mic never waits on the server.
    private var spareToken: (token: String, at: Double)?
    private var fetchingToken = false
    /// ElevenLabs single-use tokens last 15 min; use a spare only while well inside that.
    private let tokenFreshFor: Double = 10 * 60

    var task: AMCTask? { phase == .task && station.tasks.indices.contains(taskIndex) ? station.tasks[taskIndex] : nil }
    var nextTask: AMCTask? {
        phase == .reading ? station.tasks.first
            : station.tasks.indices.contains(taskIndex + 1) ? station.tasks[taskIndex + 1] : nil
    }
    /// Seconds into the current task.
    var elapsedInTask: Int { Int(clock.elapsed(at: Self.now)) }
    /// Seconds used in this part, to the microsecond (debug self-test only).
    var clockElapsed: Double { clock.elapsed(at: Self.now) }
    var canSpeak: Bool { phase == .task && !paused && blindTask == nil }

    init(station: AMCStation, attemptId: String, store: AMCStore, resumeFrom saved: AMCInProgress? = nil,
         typingOnly: Bool = false) {
        self.station = station
        self.attemptId = attemptId
        self.typingOnly = typingOnly
        self.store = store
        remaining = station.readingSeconds
        clock = AMCClock(limit: Double(station.readingSeconds))
        telemetry = AMCTelemetry.load(attemptId) ?? AMCTelemetry()
        if let saved {
            if saved.reading {
                phase = .reading
                remaining = max(1, min(saved.remaining, station.readingSeconds))
                clock = AMCClock(limit: Double(station.readingSeconds), used: Double(station.readingSeconds - remaining))
            } else if station.tasks.indices.contains(saved.taskIndex) {
                phase = .task; taskIndex = saved.taskIndex
                let secs = station.tasks[saved.taskIndex].seconds
                remaining = max(1, min(saved.remaining, secs))
                clock = AMCClock(limit: Double(secs), used: Double(secs - remaining))
            }
            paused = true   // resumes on the player's tap
        }
        let wave = waveform, ends = speechEnd
        stt.onInputLevel = { wave.ingest($0); ends.feed($0) }
        cascade.onOutputLevel = { wave.ingest($0) }
        if saved == nil { refreshClock() }
        persist()
        prefetchToken()
    }

    /// Get a voice token in the background, so the mic is ready the moment it's tapped.
    func prefetchToken() {
        #if DEBUG
        if AMCDemo.on { return }
        #endif
        if typingOnly { return }
        if let s = spareToken, Self.now - s.at < tokenFreshFor { return }
        guard !fetchingToken, phase == .reading || phase == .task else { return }
        fetchingToken = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let r = await self.sb.amcSttToken(stationId: self.station.id)
            self.fetchingToken = false
            if let t = r.token { self.spareToken = (t, Self.now) }
        }
    }

    private var hasFreshToken: Bool { spareToken.map { Self.now - $0.at < tokenFreshFor } ?? false }

    /// The spare token if it's still fresh (each token works once).
    private func takeSpareToken() -> String? {
        defer { spareToken = nil }
        return hasFreshToken ? spareToken?.token : nil
    }

    func restoreLines() async {
        let raw = await sb.amcLines(attemptId: attemptId)
        lines = raw.compactMap { d in
            guard let s = AMCLine.Speaker(rawValue: d["speaker"] as? String ?? ""), let t = d["text"] as? String else { return nil }
            return AMCLine(speaker: s, text: t, taskIndex: d["task_index"] as? Int ?? 0, restored: true)
        }
    }

    // MARK: Clock

    /// Run the clock unless something holds it: paused, the blind is down, or
    /// a question is waiting for its answer to start. `t` may be a moment in
    /// the past (the end of the candidate's question) or the near future (the
    /// patient's voice is about to be heard).
    private func refreshClock(at t: Double = AMCSession.now) {
        let run = !paused && blindTask == nil && waits.isEmpty && (phase == .reading || phase == .task)
        if run { clock.start(at: t) } else { clock.stop(at: t) }
        publishClock()
        scheduleWake()
    }

    /// New part: a full clock (it starts once the blind is up).
    fileprivate func beginPart(seconds: Int) {
        clock = AMCClock(limit: Double(seconds))
        remaining = seconds
    }

    private func publishClock() {
        // The shown second never ticks back up within a part: when a lag is cut
        // out after the fact, the display waits for the exact clock to catch up.
        let s = min(remaining, clock.displaySeconds(at: Self.now))
        if s != remaining { remaining = s }
    }

    private func scheduleWake() {
        wake?.invalidate(); wake = nil
        let n = Self.now
        guard let next = clock.nextChange(at: n) else { return }
        let w = Timer(timeInterval: max(0, next - n) + 0.0005, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clockWoke() }
        }
        w.tolerance = 0
        RunLoop.main.add(w, forMode: .common)
        wake = w
    }

    private func clockWoke() {
        guard phase == .reading || phase == .task else { return }
        publishClock()
        persist()
        if clock.isUp(at: Self.now) && !paused && blindTask == nil && waits.isEmpty { advance(endedBy: "time") }
        else { scheduleWake() }
    }

    // MARK: AI lag (not charged to the candidate)

    /// Hold the clock from `t` (when the question ended) until the answer starts.
    private func beginWait(from t: Double) -> UUID {
        let id = UUID()
        waits.insert(id)
        waitingForReply = true
        if waits.count == 1 { refreshClock(at: t) }
        // Safety net: a reply that never arrives doesn't freeze the clock for good.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.endWait(id)
        }
        return id
    }

    /// The answer has started (or the question failed): run again from `t`.
    private func endWait(_ id: UUID, at t: Double = AMCSession.now) {
        guard waits.remove(id) != nil else { return }
        if waits.isEmpty { waitingForReply = false; refreshClock(at: t) }
    }

    /// "Next" button: move on before the time is up (reading → task 1, task →
    /// next task, last task → finish and mark). Same bell as when time runs out.
    func skipToNext() {
        guard !paused, blindTask == nil, phase == .reading || phase == .task else { return }
        advance(endedBy: "next")
    }

    /// Each part ends when its time is up — the bell — or early with Next.
    private func advance(endedBy: String) {
        if phase == .task, let t = task {
            telemetry.endPart(taskIndex, allotted: t.seconds, used: clock.elapsed(at: Self.now), ended: endedBy)
            telemetry.save(attemptId)
        }
        if phase == .reading {
            guard let first = station.tasks.first else { finish(); return }
            switchPart(to: first) { $0.phase = .task; $0.taskIndex = 0; $0.beginPart(seconds: first.seconds) }
        } else if station.tasks.indices.contains(taskIndex + 1) {
            let i = taskIndex + 1, next = station.tasks[i]
            switchPart(to: next) { $0.taskIndex = i; $0.beginPart(seconds: next.seconds) }
        } else {
            finish()
        }
        persist()
    }

    /// The bell, then the paper blind (AMCRollerBlind): it unrolls over the
    /// screen, the next part is swapped in underneath while it's fully down,
    /// and it rolls back up. The clock waits for the whole blind, and nothing
    /// said meanwhile is transcribed or sent.
    private func switchPart(to t: AMCTask, apply: @escaping (AMCSession) -> Void) {
        // The previous responder stops. Playback only: `cascade.stop()` would
        // deactivate the audio session and silently kill the live mic.
        cascade.onPlaybackFinished = nil
        cascade.stopPlayback()
        awaitingReply = false
        partial = ""
        stt.setMuted(true)
        if micOn { voiceState = .listening }
        AudioServicesPlaySystemSound(1007)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        blindGen += 1
        let gen = blindGen
        blindLifting = false
        blindTask = t
        waits.removeAll(); waitingForReply = false   // answers to the last part no longer hold the clock
        refreshClock()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(AMCBlind.unroll))
            guard let self, self.blindGen == gen else { return }
            apply(self)
            self.prefetchToken()   // keep a fresh one for the new part
            self.speechEnd.startUtterance()
            self.typingStartedAt = nil
            self.persist()
            try? await Task.sleep(for: .seconds(AMCBlind.hold))
            guard self.blindGen == gen else { return }
            self.blindLifting = true
            try? await Task.sleep(for: .seconds(AMCBlind.rollUp))
            guard self.blindGen == gen else { return }
            self.blindTask = nil
            self.blindLifting = false
            self.refreshClock()
            self.stt.setMuted(false)
            if self.micOn { self.voiceState = .listening; self.stt.ensureMicRunning() }
        }
    }

    private func persist() {
        guard phase == .reading || phase == .task else { return }
        AMCInProgress(attemptId: attemptId, stationId: station.id, title: station.title,
                      reading: phase == .reading, taskIndex: taskIndex, remaining: remaining).save()
    }

    // MARK: Pause (leaving the app pauses the station)

    func pause() {
        guard phase == .reading || phase == .task, !paused else { return }
        paused = true
        refreshClock()
        stopMic()
        persist()
    }

    func resumeClock() {
        guard paused, phase == .reading || phase == .task else { return }
        paused = false
        refreshClock()
    }

    // MARK: Voice + typing

    func toggleMic() async {
        if micOn { stopMic(); return }
        guard canSpeak, !typingOnly else { return }
        guard await cascade.requestPermission() else { notice = "Allow the microphone in Settings to talk, or type instead."; return }
        micOn = true; sttRetries = 0
        // With a token in hand the mic is live at once (the audio is held until
        // the connection opens); otherwise show the spinner while one is fetched.
        voiceState = hasFreshToken ? .listening : .thinking
        await connectStt()
    }

    func stopMic() {
        micOn = false
        stt.stop(); cascade.stop()
        voiceState = .idle; partial = ""
    }

    private func connectStt() async {
        guard micOn else { return }
        #if DEBUG
        if AMCDemo.on { stopMic(); notice = "Voice needs the AMC server (not deployed yet). Type instead in this preview."; return }
        #endif
        let token: String?
        var error: String?
        if let spare = takeSpareToken() {
            token = spare
        } else {
            let r = await sb.amcSttToken(stationId: station.id)
            token = r.token; error = r.error
        }
        guard micOn else { stt.stop(); if let token { spareToken = (token, Self.now) }; return }
        guard let token else {
            micOn = false; voiceState = .idle
            if error != "insufficient_credits" { notice = "Voice isn't available right now — type instead." }
            return
        }
        stt.onState = { [weak self] st in
            guard let self, self.micOn else { return }
            switch st {
            case .connecting: break   // the mic is already live (early mic); no spinner
            case .listening: if self.voiceState == .thinking { self.voiceState = .listening }; self.sttRetries = 0
            case .ended: break
            case .failed:
                if self.sttRetries < 3 {
                    self.sttRetries += 1
                    Task { [weak self] in try? await Task.sleep(nanoseconds: 400_000_000); await self?.connectStt() }
                } else { self.stopMic(); self.notice = "Voice dropped — tap the mic again or type." }
            }
        }
        stt.onPartial = { [weak self] t in self?.partial = t }
        stt.onCommitted = { [weak self] t in
            guard let self, self.micOn else { return }
            self.partial = ""
            // The engine confirms a question only after `sttSilence` of quiet;
            // the lag is counted from when the candidate actually stopped talking.
            let ended = AMCSpeechEndTracker.questionEnded(lastVoiceAt: self.speechEnd.lastVoiceAt,
                                                         committedAt: Self.now, silence: self.sttSilence)
            let started = self.speechEnd.takeUtteranceStart()
            Task { await self.say(t, typed: false, endedAt: ended, startedAt: started) }
        }
        stt.start(token: token, silenceSecs: sttSilence, earlyMic: true)
        prefetchToken()   // ready for a retry or the next tap
    }

    /// Send one utterance (spoken or typed) under the current task. Typing gets no
    /// extra time — the clock runs while you type. When someone will answer, the
    /// clock is held from the end of the question (`endedAt`, or now for a typed
    /// one) until their voice starts, so the AI's lag is never charged.
    /// The composer's text changed: remember when typing of this line began.
    func noteDraft(_ text: String) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { typingStartedAt = nil }
        else if typingStartedAt == nil { typingStartedAt = Self.now }
    }

    func say(_ raw: String, typed: Bool, endedAt: Double? = nil, startedAt: Double? = nil) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canSpeak, let t = task else { return }
        let idx = taskIndex
        let answers = t.getsReply
        // Debrief timing, read off the running clock before it's held: when this
        // line started (first voiced moment / first keystroke) and ended.
        let endT = endedAt ?? Self.now
        let startT = typed ? typingStartedAt : startedAt
        if typed { typingStartedAt = nil }
        let cEnd = clock.elapsed(at: endT)
        let cStart = startT.flatMap { $0 <= endT && endT - $0 < 90 ? clock.elapsed(at: $0) : nil }
        telemetry.candidate(part: idx, allotted: t.seconds, start: cStart, end: cEnd, typed: typed)
        telemetry.save(attemptId)
        let wait = answers ? beginWait(from: endedAt ?? Self.now) : nil
        defer { if let wait { endWait(wait) } }
        let at = Int(clock.elapsed(at: endedAt ?? Self.now))
        lines.append(AMCLine(speaker: .candidate, text: text, taskIndex: idx))
        if answers && !micOn { awaitingReply = true }
        defer { awaitingReply = false }
        #if DEBUG
        if AMCDemo.on {
            if let (sp, reply) = AMCDemo.reply(task: t, text: text) {
                try? await Task.sleep(nanoseconds: 3_500_000_000)   // about as long as a real reply
                if taskIndex == idx {
                    appendReply(AMCLine(speaker: sp, text: reply, taskIndex: idx))
                    telemetry.replyStarted(part: idx, allotted: t.seconds, at: clock.elapsed(at: Self.now), audio: false)
                }
            }
            return
        }
        #endif
        if answers { stt.setMuted(true); voiceState = .thinking }
        inFlight += 1
        defer { inFlight -= 1 }
        var gotAudio = false
        var gotReplyText = false
        var replyId: Int?
        if answers {
            cascade.onPlaybackFinished = { [weak self] in
                guard let self else { return }
                if let replyId {
                    self.telemetry.replyEnded(part: idx, id: replyId, at: self.clock.elapsed(at: Self.now))
                    self.telemetry.save(self.attemptId)
                }
                self.speechEnd.startUtterance()
                self.stt.setMuted(false)
                self.voiceState = self.micOn ? .listening : .idle
            }
            cascade.startQueue()
        }
        var body: [String: Any] = ["action": "turn", "attempt_id": attemptId, "task_index": idx,
                                   "at_second": at, "text": text, "typed": typed,
                                   "request_id": UUID().uuidString]
        if !typed { let s = stt.takeStreamedSeconds(); if s > 0 { body["stt_seconds"] = (s * 10).rounded() / 10 } }
        do {
            try await sb.amcTurnStream(body: body) { [weak self] frame in
                guard let self else { return }
                switch frame["type"] as? String {
                case "audio":
                    guard self.taskIndex == idx, let b = frame["b64"] as? String, let d = Data(base64Encoded: b) else { return }
                    let first = !gotAudio
                    if first { gotAudio = true; self.voiceState = .speaking }
                    self.cascade.enqueue(d)
                    // The answer is starting: run the clock from the moment the
                    // voice is actually heard (after the speaker's output latency).
                    if first, let wait {
                        let heard = Self.now + AVAudioSession.sharedInstance().outputLatency
                        self.endWait(wait, at: heard)
                        replyId = self.telemetry.replyStarted(part: idx, allotted: t.seconds, at: self.clock.elapsed(at: heard))
                    }
                case "meta":
                    if let reply = (frame["reply"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty,
                       let sp = AMCLine.Speaker(rawValue: frame["speaker"] as? String ?? "") {
                        self.appendReply(AMCLine(speaker: sp, text: reply, taskIndex: idx))
                        gotReplyText = true
                    }
                case "credits":
                    if let total = frame["total"] as? Double { self.sb.applyCreditTotal(total) }
                case "error":
                    self.notice = frame["message"] as? String ?? "That didn't go through. Please say it again."
                default: break
                }
            }
        } catch SupabaseService.SBError.http(let code, let msg) {
            if code == 402 { stopMic() }
            else if code == 409 { notice = "This station has already finished." }
            else { notice = Self.message(from: msg) ?? "That didn't go through. Please say it again." }
            if lines.last?.text == text { lines.removeLast() }
            telemetry.dropCandidate(part: idx, end: cEnd)
        } catch {
            notice = "Couldn't reach the server. Check your connection."
            if lines.last?.text == text { lines.removeLast() }
            telemetry.dropCandidate(part: idx, end: cEnd)
        }
        // The part moved on while this was in flight: the new part owns the
        // player and the mic now (the switch unmutes after the blind).
        if answers && taskIndex == idx && blindTask == nil {
            cascade.endQueue()
            if !gotAudio { stt.setMuted(false); voiceState = micOn ? .listening : .idle }
            // A reply that came as text only (no voice): its moment, no duration.
            if !gotAudio && gotReplyText {
                telemetry.replyStarted(part: idx, allotted: t.seconds, at: clock.elapsed(at: Self.now), audio: false)
            }
            telemetry.save(attemptId)
        }
    }

    private func appendReply(_ l: AMCLine) {
        awaitingReply = false
        lines.append(l)
    }

    private static func message(from body: String) -> String? {
        guard let d = body.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return (o["message"] as? String) ?? (o["error"] as? String)
    }

    // MARK: Finish + marking

    private func finish() {
        wake?.invalidate(); wake = nil
        stopMic()
        phase = .marking
        AMCInProgress.clear()
        Task { await mark() }
    }

    func mark() async {
        phase = .marking
        // Let a last utterance still in flight reach the server first.
        for _ in 0..<40 where inFlight > 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
        #if DEBUG
        if AMCDemo.on {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            result = AMCDemo.result; phase = .result
            Feedback.playResult(passed: AMCDemo.result.passed, score: AMCDemo.result.globalRating * 14)
            return
        }
        #endif
        for attempt in 0..<45 {
            let r = await sb.amcMark(attemptId: attemptId, telemetry: telemetry.payload)
            if let res = r.result {
                result = res
                AMCTelemetry.clear(attemptId)
                phase = .result
                Feedback.playResult(passed: res.passed, score: res.globalRating * 14)
                Analytics.capture("amc_station_marked", ["station_id": station.id, "global": res.globalRating, "passed": res.passed])
                await store?.loadAttempts()
                return
            }
            if !r.pending {
                if attempt < 1, r.error != "insufficient_credits" { try? await Task.sleep(nanoseconds: 2_000_000_000); continue }
                phase = .markFailed(r.error ?? "Marking didn't finish.")
                return
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
        phase = .markFailed("Marking is taking longer than usual. Try again in a minute.")
    }

    func teardown() {
        blindGen += 1   // a blind still on its way stops here
        wake?.invalidate(); wake = nil
        stopMic()
        waveform.stop()
    }
}

/// The candidate's last voiced moment, fed from the mic's audio thread.
final class AMCSpeechEndBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tracker = AMCSpeechEndTracker()
    func feed(_ level: Double) {
        let t = CACurrentMediaTime()
        lock.lock(); tracker.feed(level: level, at: t); lock.unlock()
    }
    var lastVoiceAt: Double? { lock.lock(); defer { lock.unlock() }; return tracker.lastVoiceAt }
    /// When the utterance just committed began, then listen for the next one.
    func takeUtteranceStart() -> Double? {
        lock.lock(); defer { lock.unlock() }
        let s = tracker.utteranceStartAt
        tracker.startUtterance()
        return s
    }
    func startUtterance() { lock.lock(); tracker.startUtterance(); lock.unlock() }
}
