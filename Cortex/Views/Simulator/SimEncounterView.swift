import SwiftUI

// =============================================================================
// Simulator — immersive live encounter (Curovana-style). One continuous screen:
// persistent vitals strip, the patient you talk to (voice orb + text), and an
// ACT menu that opens structured sheets (examine / order / treat / diagnose).
// A CHART sheet shows everything gathered. Ending runs the debrief. All dark,
// self-contained (Sim.* palette) — the rest of the app's theme is untouched.
// =============================================================================

struct SimEncounterView: View {
    @ObservedObject var store: SimulatorStore
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var showProGate = false

    /// Countdown clock, ticking backwards: 15:00 for every case.
    /// Seeded in `.onAppear`, once the active case is known.
    @State private var remaining = 15 * 60
    @State private var showChart = false
    @State private var showMonitor = false
    @State private var showTranscript = false
    @State private var showAct = false
    @State private var showDrVix = false
    @State private var draft = ""
    /// Transcript lines already present when the encounter opened (shown in full, not re-animated).
    @State private var preexistingLines: Set<UUID>?
    @State private var confirmEnd = false
    /// True while the "Ask the patient" field is focused (keyboard up). When typing
    /// we collapse the avatar + action buttons so the conversation and the text box
    /// stay fully visible above the keyboard.
    @FocusState private var typing: Bool
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Device-local keys for the resumable countdown (which encounter, how many
    /// seconds were left). Kept out of @Published state so saving every second
    /// causes no re-render.
    private static let remainEncKey = "cx.simRemainEnc"
    private static let remainSecsKey = "cx.simRemainSecs"

    /// The first-case Simulator walkthrough (separate from the main app tour).
    @StateObject private var walkthrough = SimWalkthrough()
    /// True while the walkthrough (not the user) is holding the Perform sheet open.
    @State private var tourOpenedPerform = false
    /// DEBUG marketing demo: open one sheet on appear ("chart", "act", "drvix").
    var demoSheet: String? = nil

    var body: some View {
        ZStack {
            Sim.background
            if store.phase == .debrief {
                SimDebriefView(store: store) { store.endEncounter(); dismiss() }
            } else {
                encounter
            }
        }
        .rateUsHold()   // rate-us banner waits until the case + debrief are closed
        .task { await store.refreshMonitor() }
        .onAppear {
            // Seed the countdown: a RESUMED case picks up from where it was left
            // (the per-second saved value for this exact encounter); a fresh case
            // starts at the full time.
            let total = (store.activeCase?.countdownMinutes ?? 15) * 60
            if let eid = store.encounterId,
               UserDefaults.standard.string(forKey: Self.remainEncKey) == eid {
                let saved = UserDefaults.standard.integer(forKey: Self.remainSecsKey)
                remaining = (saved > 0 && saved <= total) ? saved : total
            } else {
                remaining = total
            }
            // (The waveform engine's display link is no longer started here: no
            // view draws its bars, so it ran at the full display rate for nothing.)
            syncVoiceMute()
            if let sheet = demoSheet {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    showChart = sheet == "chart"; showAct = sheet == "act"; showDrVix = sheet == "drvix"; showMonitor = sheet == "monitor"
                }
            }
            // First-case walkthrough: start once the encounter has laid out. The mic
            // copy depends on the voice lock, so compute it at start time, by which
            // point the active case is definitely set.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                walkthrough.micLocked = (!app.isPro && store.activeCase?.isFree == true)
                if !store.demoMode { walkthrough.startIfNeeded() }
            }
        }
        .onDisappear {
            store.waveform.stop()
            Feedback.voiceConversationActive = false
        }
        .onReceive(clock) { _ in
            guard store.phase != .debrief else { return }
            if remaining > 0 { remaining -= 1 }
            // Persist the remaining time (device-local, per encounter) every second so
            // resuming this case picks up at the exact point it was left — no SwiftUI
            // re-render, survives force-quit.
            if let eid = store.encounterId {
                UserDefaults.standard.set(eid, forKey: Self.remainEncKey)
                UserDefaults.standard.set(remaining, forKey: Self.remainSecsKey)
            }
            // Time's up → auto-end the case and run the scored debrief. If a voice
            // turn is still processing, retry next tick (finish() guards on !busy).
            if remaining == 0 && !store.busy { Task { await store.finish() } }
        }
        // Opening Chart / Perform / Ask Dr. Vix temporarily mutes the doctor's mic
        // (so it isn't listening while the sheet is open) — the patient's current
        // reply keeps playing. Closing all sheets re-enables the mic.
        .onChange(of: showChart || showAct || showDrVix) { _, anyOpen in
            if anyOpen { store.pauseMicForSheet() } else { store.resumeMicForSheet() }
        }
        // When the case is discharged/ended, drop any open sheet so the debrief shows.
        // UI sounds never talk over a voice: muted while the patient conversation
        // is live. The debrief's own pass/fail result sound still plays (the
        // conversation has ended by then).
        .onChange(of: store.phase) { _, p in
            syncVoiceMute()
            if p == .debrief {
                showAct = false; showChart = false; showMonitor = false; showTranscript = false; showDrVix = false
                // Solving the free case consumes it — it's Pro-locked from now on.
                if store.activeCase?.isFree == true { app.markFreeSimCaseUsed() }
                // Show the balance the case left behind (it may have run down to 0).
                Task { await SupabaseService.shared.refreshCredits() }
                // The case reached its debrief — it's finished, so there's nothing to resume.
                app.clearSimInProgress()
                UserDefaults.standard.removeObject(forKey: Self.remainEncKey)
                UserDefaults.standard.removeObject(forKey: Self.remainSecsKey)
            } else {
                // Keep the saved resume point at the player's current phase.
                app.updateSimInProgressPhase(p.rawValue)
            }
        }
        // The walkthrough drives the Perform sheet (open for steps 7–8, closed for
        // step 9). Never a real control tap, so no clinical action is executed.
        // Voice failed (mic denied, recognition / upload / server error): switch to
        // the typed input with whatever was heard pre-filled. Never sent for the
        // player — they review it and tap send.
        .onChange(of: store.voiceFallback) { _, fallback in
            guard let fallback else { return }
            if !fallback.text.isEmpty, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft = fallback.text
            }
            if !showChart, !showAct, !showDrVix, !walkthrough.isActive { typing = true }
            store.voiceFallback = nil
        }
        .onChange(of: walkthrough.index) { _, _ in syncTourSheet() }
        .onChange(of: walkthrough.isActive) { _, active in
            if active { syncTourSheet() }
            else if tourOpenedPerform { tourOpenedPerform = false; showAct = false }
        }
        .sheet(isPresented: $showChart) { SimChartSheet(store: store).outOfCreditsSheet().simNotice(store) }
        .sheet(isPresented: $showMonitor) { SimMonitorSheet(store: store) }
        .sheet(isPresented: $showTranscript) { SimTranscriptSheet(store: store) }
        .sheet(isPresented: $showAct) { SimActSheet(store: store, walkthrough: walkthrough).outOfCreditsSheet().simNotice(store) }
        .sheet(isPresented: $showDrVix) { SimDrVixSheet(store: store).outOfCreditsSheet().simNotice(store) }
        // AI credits ran out mid-case → offer a top-up (sheets above present their own).
        .outOfCreditsSheet()
        // A request the server refused for good (rate limit, too long, switched off).
        .simNotice(store)
        .sheet(isPresented: $showProGate) { GoProSheet().environmentObject(app) }
        .alert("End this case?", isPresented: $confirmEnd) {
            Button("Keep going", role: .cancel) {}
            Button("End & get debrief") { Task { await store.finish() } }
        } message: { Text("You'll get your scored debrief for this encounter.") }
        // The in-encounter walkthrough spotlight (steps 1–6, 9 + completion).
        .simWalkthroughHost(walkthrough, host: .encounter)
    }

    /// Sound mode stays quiet while a voice is playing or listening.
    private func syncVoiceMute() {
        Feedback.voiceConversationActive = store.phase != .debrief
    }

    /// Keep the Perform sheet in step with the walkthrough: open it for the
    /// Perform steps (7–8), close it otherwise. Only touches the sheet the tour
    /// itself opened, never a user-opened one.
    private func syncTourSheet() {
        guard walkthrough.isActive else { return }
        let wantPerform = (walkthrough.current?.host == .perform)
        if wantPerform && !showAct { showAct = true; tourOpenedPerform = true }
        else if !wantPerform && tourOpenedPerform { showAct = false; tourOpenedPerform = false }
    }

    // MARK: Encounter layout
    private var encounter: some View {
        VStack(spacing: 0) {
            header
            if typing {
                // Keyboard up: drop the big avatar/vitals so the conversation + input
                // box fill the space above the keyboard. A slim strip keeps context.
                compactPatientStrip
            } else {
                Button { showMonitor = true } label: {
                    VStack(spacing: 3) {
                        vitalsStrip
                        HStack(spacing: 4) {
                            Image(systemName: "waveform.path.ecg").font(.system(size: 9, weight: .bold))
                            Text("TAP FOR LIVE MONITOR").font(Sim.mono(8, .bold)).tracking(1)
                        }.foregroundStyle(Sim.accent)
                    }
                }.buttonStyle(.plain).padding(.horizontal, 14).padding(.top, 4)
                .simTourTarget(.vitals)
                patientHeader.padding(.top, 14)          // speaking avatar + name + status
            }
            scriptView                                   // live conversation script, fills the middle
            if !typing { drVixButton.padding(.vertical, 8) }
            bottomBar.padding(.horizontal, 14).padding(.bottom, 6)
        }
        .animation(.easeInOut(duration: 0.22), value: typing)
    }

    /// Compact patient context shown while typing (small avatar + name), so the conversation gets maximum room above the keyboard.
    private var compactPatientStrip: some View {
        HStack(spacing: 10) {
            SimAvatarWebView(htmlName: store.activeCase?.avatarName ?? "patient-1", speaking: patientSpeaking)
                // The page keeps a fixed margin around the face, which leaves almost
                // nothing at 40 pt: draw it at its normal size and scale that down.
                .frame(width: 230, height: 230 * 1166.0 / 1349.0)
                .scaleEffect(40.0 / 230.0)
                .frame(width: 40, height: 40 * 1166.0 / 1349.0)
                .allowsHitTesting(false)
            Text(patientName).font(Sim.title(15, .bold)).foregroundStyle(Sim.text).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 4)
    }

    private var patientName: String { store.monitor?.patientName ?? store.activeCase?.patientName ?? "Patient" }

    private var header: some View {
        HStack {
            // While typing, ✕ only closes the keyboard and returns to the case
            // screen (so a stray tap never ends the case); ✕ there closes the case.
            Button {
                if typing { typing = false } else { store.endEncounter(); dismiss() }
            } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(CX.ink)
                    .frame(width: 36, height: 36)
                    .background(Sim.glass, in: Circle())
                    .overlay(Circle().stroke(CX.ink, lineWidth: 1.5))
            }.buttonStyle(.plain)
            Spacer()
            VStack(spacing: 2) {
                Text(patientName.uppercased()).font(Sim.mono(13, .semibold)).foregroundStyle(Sim.text).tracking(1.5)
                HStack(spacing: 6) {
                    Circle().fill(Sim.green).frame(width: 6, height: 6)
                    Text(timeString).font(Sim.mono(11)).foregroundStyle(Sim.dim)
                }
            }
            Spacer()
            Color.clear.frame(width: 36, height: 36)
        }
        .padding(.horizontal, 14).padding(.top, 8)
    }

    private var timeString: String { String(format: "%02d:%02d", remaining / 60, remaining % 60) }

    private var vitalsStrip: some View {
        let v = store.monitor?.vitals
        return HStack(spacing: 0) {
            SimVitalChip(label: "HR", value: v?.hr.map(String.init), status: SimVitalRules.hr(v?.hr))
            divider
            SimVitalChip(label: "BP", value: v?.bp, status: SimVitalRules.sbp(v?.sbp))
            divider
            SimVitalChip(label: "SPO₂", value: v?.spo2.map { "\($0)" }, status: SimVitalRules.spo2(v?.spo2))
            divider
            SimVitalChip(label: "RR", value: v?.rr.map(String.init), status: SimVitalRules.rr(v?.rr))
            divider
            SimVitalChip(label: "T°", value: v?.tempC.map { String(format: "%.1f", $0) }, status: SimVitalRules.temp(v?.tempC))
        }
        .background(Sim.glass, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Sim.hair, lineWidth: 1.5))
    }
    private var divider: some View { Rectangle().fill(Sim.hair).frame(width: 1, height: 26) }

    /// Whether the patient is currently speaking aloud (drives the talking animation).
    private var patientSpeaking: Bool { if case .speaking = store.voiceState { return true }; return false }

    // The speaking patient: avatar (animates while talking) + name + live status.
    private var patientHeader: some View {
        VStack(spacing: 10) {
            speakingAvatar
            VStack(spacing: 1) {
                Text(patientName).font(Sim.title(18, .bold)).foregroundStyle(Sim.text)
                Text("PATIENT").font(Sim.mono(9, .bold)).tracking(2).foregroundStyle(Sim.faint)
            }
            voiceStatus
        }
    }


    private var speakingAvatar: some View {
        // Animated patient avatar — one of 12 characters picked by the patient's age
        // band + sex, stable per case. Blinks, and the mouth moves while speaking.
        let avatar = store.activeCase?.avatarName ?? "patient-1"
        return VStack(spacing: 6) {
            SimAvatarWebView(htmlName: avatar,
                             speaking: patientSpeaking)
                .frame(width: 230, height: 230 * 1166.0 / 1349.0)
                // Same animated disc (ripples, orbiting ring, dots) as the case page.
                .background { SimBubble(size: 200) }
                .allowsHitTesting(false)
                .simTourTarget(.avatar)
            Text("LIVE").font(Sim.mono(9, .bold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Sim.red.opacity(0.9), in: Capsule())
        }
    }

    // The conversation script, playing live below the patient (auto-scrolls to the
    // newest line). Before the first exchange it shows the chief complaint.
    private var scriptView: some View {
        Group {
            if store.transcript.isEmpty {
                VStack(spacing: 8) {
                    Text("“\(store.activeCase?.chiefComplaint ?? "")”")
                        .font(Sim.title(17)).foregroundStyle(CX.inkFixed)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .cxTile(CX.mustard, pattern: .hatch, corner: 22)
                        .padding(.horizontal, 20)
                        .cxEntrance()
                    Text(!app.isPro && store.activeCase?.isFree == true
                         ? "Ask the patient to begin — type your question below."
                         : "Ask the patient to begin — speak, or type below.")
                        .font(Sim.mono(10)).foregroundStyle(Sim.faint)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(store.transcript) { scriptLine($0, proxy: proxy) }
                            // A typed question is waiting for the patient's reply
                            // (often 3–6 s): show that the patient is answering, so
                            // the screen never looks frozen. Voice has its own state.
                            if awaitingReply {
                                replyingBubble
                                    .transition(.opacity)
                                    .onAppear { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("SCRIPT_END", anchor: .bottom) } }
                            }
                            Color.clear.frame(height: 1).id("SCRIPT_END")
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: store.transcript.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("SCRIPT_END", anchor: .bottom) }
                    }
                    // Keep the newest line in view when the keyboard opens/closes.
                    .onChange(of: typing) { _, _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("SCRIPT_END", anchor: .bottom) }
                        }
                    }
                    .onAppear { proxy.scrollTo("SCRIPT_END", anchor: .bottom) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Lines already on screen when the encounter opens show in full; only
        // lines added from now on write themselves in word by word.
        .onAppear { if preexistingLines == nil { preexistingLines = Set(store.transcript.map(\.id)) } }
    }

    /// The last line is the doctor's and a turn is in flight (not a voice turn,
    /// which shows its own listening / speaking state).
    private var awaitingReply: Bool {
        guard store.busy, !store.micOn, let last = store.transcript.last,
              case .doctor = last.speaker else { return false }
        return true
    }

    private var replyingBubble: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(CX.inkFixed)
                Text("\(patientName) is replying…").font(CX.serif(15, .medium)).foregroundStyle(CX.inkFixed.opacity(0.75))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(CX.mustard.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .combine)
            Spacer(minLength: 48)
        }
    }

    private func scriptLine(_ line: SimTranscriptLine, proxy: ScrollViewProxy) -> some View {
        let isDoctor: Bool = { if case .doctor = line.speaker { return true }; return false }()
        // Word-by-word pace: the doctor's own question plays back briskly; the
        // patient's reply runs at speaking pace while the voice is on (quicker
        // when the history is being typed).
        let interval = isDoctor ? 0.085 : (store.micOn ? 0.27 : 0.12)
        let animate = preexistingLines.map { !$0.contains(line.id) } ?? false
        // Chat bubbles: the patient speaks in mustard (serif), the doctor in ink.
        return HStack(spacing: 0) {
            if isDoctor { Spacer(minLength: 48) }
            VStack(alignment: isDoctor ? .trailing : .leading, spacing: 4) {
                Text(isDoctor ? "YOU" : patientName.uppercased())
                    .cxKicker(isDoctor ? CX.muted : CX.orangeDark, size: 9)
                SimWordReveal(text: line.text,
                              font: isDoctor ? CX.body(15) : CX.serif(16, .medium),
                              color: isDoctor ? CX.onCtaCream : CX.inkFixed,
                              interval: interval, animate: animate,
                              onGrow: { withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { proxy.scrollTo("SCRIPT_END", anchor: .bottom) } })
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(isDoctor ? CX.cta : CX.mustard,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if !isDoctor { Spacer(minLength: 48) }
        }
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
    }

    // Dr. Vix — the mentor. Sits on the main screen so the player can ask for help
    // mid-case without opening Perform.
    private var drVixButton: some View {
        // The AI tutor is Pro — but it's also unlocked on the one free case so free
        // players get the full experience there. Everyone else is sent to the paywall.
        let unlocked = app.isPro || (store.activeCase?.isFree == true)
        return Button { if unlocked { showDrVix = true } else { showProGate = true } } label: {
            HStack(spacing: 8) {
                Image(systemName: unlocked ? "stethoscope" : "lock.fill").font(.system(size: 14, weight: .bold))
                Text("Ask Dr. Vix").font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(Sim.accent)
            .padding(.horizontal, 20).padding(.vertical, 11)
            .background(Sim.card, in: Capsule())
            .overlay(Capsule().stroke(Sim.accent.opacity(0.4), lineWidth: 1.5))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var voiceStatus: some View {
        switch store.voiceState {
        case .recording: Text("● Listening — speak normally").font(Sim.mono(11)).foregroundStyle(Sim.red)
        // .thinking (buffering) shows no indicator — the live waveform conveys activity.
        case .speaking:  Text("● \(patientName) is speaking").font(Sim.mono(11)).foregroundStyle(Sim.green)
        case .unavailable(let m): Text(m).font(Sim.mono(10)).foregroundStyle(Sim.amber)
                .multilineTextAlignment(.center).lineLimit(3).padding(.horizontal, 28)
        default: EmptyView()
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            // The text input + send — one walkthrough target (step 3).
            HStack(spacing: 10) {
                TextField("", text: $draft, prompt: Text("Ask the patient…").foregroundColor(Sim.faint), axis: .vertical)
                    .font(CX.body(15)).foregroundStyle(Sim.text).tint(CX.ink)
                    .textFieldStyle(.plain).padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Sim.glass2, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.ink, lineWidth: 1.5))
                    .lineLimit(1...4)
                    .focused($typing)
                    .onSubmit(send)
                    // No keyboard "Done" bar: the ✕ (top-left) closes the keyboard.
                Button(action: send) {
                    let empty = draft.trimmingCharacters(in: .whitespaces).isEmpty || store.busy
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                        .foregroundStyle(CX.onCta)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(CX.cta.opacity(empty ? 0.35 : 1)))
                        .animation(.easeOut(duration: 0.15), value: empty)
                }.buttonStyle(.plain).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || store.busy)
            }
            .simTourTarget(.composer)
            micButton.simTourTarget(.mic)
        }
    }

    // Compact mic beside the text bar — tap once to turn the continuous mic ON
    // (lit teal), tap again to turn it OFF.
    private var micButton: some View {
        // Voice history-taking is a Pro perk: Pro users get the mic on every case;
        // free users (on their free case) see it LOCKED and routed to the paywall.
        let locked = !app.isPro && store.activeCase?.isFree == true
        return Button {
            if locked { showProGate = true } else { Task { await store.toggleVoice() } }
        } label: {
            ZStack {
                Circle().fill(store.micOn && !locked ? CX.tomato : CX.card)
                    .frame(width: 46, height: 46)
                    .overlay(Circle().stroke(store.micOn && !locked ? Color.clear : CX.ink, lineWidth: 1.5))
                    .shadow(color: store.micOn && !locked ? CX.tomato.opacity(0.45) : .clear, radius: 8)
                if locked {
                    Image(systemName: "mic")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Sim.faint)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                .padding(3).background(Sim.accent, in: Circle())
                                .overlay(Circle().stroke(Sim.card, lineWidth: 1.5))
                                .offset(x: 7, y: 7)
                        }
                } else if store.voiceState == .thinking {
                    ProgressView().tint(store.micOn ? .white : CX.ink)
                } else {
                    Image(systemName: store.micOn ? "mic.fill" : "mic")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(store.micOn ? .white : CX.ink)
                }
            }
        }.buttonStyle(.plain)
    }

    private func send() {
        let t = draft; draft = ""
        Task { await store.ask(t) }
    }

    // Bottom bar: text box (with send + mic) on top, then rectangular CHART · PERFORM,
    // then End case at the very bottom.
    private var bottomBar: some View {
        VStack(spacing: 10) {
            // The avatar (and its voice status line) is hidden while typing:
            // keep a voice failure's explanation visible above the text box.
            if typing, case .unavailable(let m) = store.voiceState {
                Text(m).font(Sim.mono(10)).foregroundStyle(Sim.amber)
                    .multilineTextAlignment(.center).lineLimit(3)
                    .frame(maxWidth: .infinity)
            }
            composer
            // While typing, hide CHART/PERFORM + End case so the input box sits
            // right above the keyboard and the conversation keeps its space.
            if !typing {
                HStack(spacing: 10) {
                    rectBarButton(icon: "waveform.path.ecg", label: "CHART",
                                  tint: Sim.text, fill: Sim.card, bordered: true) { showChart = true }
                        .simTourTarget(.chart)
                    rectBarButton(icon: "bolt.fill", label: "PERFORM",
                                  tint: CX.onCta, fill: Sim.primary, bordered: false) { showAct = true }
                        .simTourTarget(.perform)
                }
                Button { confirmEnd = true } label: {
                    Text("End case").font(Sim.mono(11, .semibold)).foregroundStyle(Sim.faint)
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
            }
        }
    }

    /// Full-width rectangular bottom-bar button (icon + label), for CHART / PERFORM.
    private func rectBarButton(icon: String, label: String, tint: Color, fill: Color,
                               bordered: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 16, weight: .bold))
                Text(label).font(Sim.mono(12, .bold)).tracking(0.5)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(fill, in: Capsule(style: .continuous))
            .overlay(Capsule(style: .continuous)
                .stroke(bordered ? CX.ink : .clear, lineWidth: 1.5))
        }.buttonStyle(PressStyle())
    }
}

/// Shows `SimulatorStore.notice` — the server's message for a request it
/// refused (rate limited, input too long, feature switched off) — as an alert.
private struct SimNoticeAlert: ViewModifier {
    @ObservedObject var store: SimulatorStore
    func body(content: Content) -> some View {
        content.alert("Couldn't send that", isPresented: Binding(
            get: { store.notice != nil },
            set: { if !$0 { store.notice = nil } })) {
            Button("OK", role: .cancel) { store.notice = nil }
        } message: {
            Text(store.notice ?? "")
        }
    }
}

extension View {
    func simNotice(_ store: SimulatorStore) -> some View { modifier(SimNoticeAlert(store: store)) }
}
