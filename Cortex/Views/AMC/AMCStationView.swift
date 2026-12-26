import SwiftUI

// =============================================================================
// AMC exam mode — one live station, full screen.
//   Reading (2 min): stem + task list + main focus, timer, voice tip.
//   Tasks: fixed timers; a bell + the paper roller blind (AMCRollerBlind) at each switch.
//     History / counselling → the patient on screen (answers).
//     Ask examiner → Dr. Vix as examiner (gives only the finding asked about).
//     Explain investigation → the uploaded image (nobody answers).
//     Diagnosis / describe exam → examiner silent.
//   No Mentor, Chart, Perform, monitor or walkthrough. Leaving the app pauses.
// =============================================================================

struct AMCStationView: View {
    @ObservedObject var session: AMCSession
    var onClose: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var confirmLeave = false
    @State private var showStem = false
    @State private var confirmFinish = false
    @FocusState private var typing: Bool
    /// Lines already present when the station opened (shown in full, not re-animated).
    @State private var preexisting: Set<UUID>?

    var body: some View {
        ZStack {
            Sim.background
            // Warm up the patient's animated figure during reading time, so it's
            // already drawn when the first task opens (the simulator's case page
            // does the same by showing the patient before the encounter).
            if session.phase == .reading {
                SimAvatarWebView(htmlName: session.station.avatarName, speaking: false)
                    .frame(width: 40, height: 40).opacity(0.02)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            switch session.phase {
            case .reading: reading
            case .task: taskScreen
            case .marking: AMCMarkingView(station: session.station, lines: session.lines)
            case .result:
                if let r = session.result { AMCResultView(result: r, attemptId: AMCPreview.on ? nil : session.attemptId, onDone: onClose) }
            case .markFailed(let msg):
                failed(msg)
            }
            // Between parts: the paper blind (bell → unroll → next part → roll up).
            if let b = session.blindTask {
                AMCRollerBlind(task: b,
                               number: (session.station.tasks.firstIndex { $0.key == b.key } ?? 0) + 1,
                               count: session.station.tasks.count,
                               patientName: session.station.patientName,
                               lifting: session.blindLifting)
                    .id(b.key)
                    .zIndex(1)
            }
            if session.paused, session.phase == .reading || session.phase == .task { pausedOverlay }
        }
        .onChange(of: scenePhase) { _, p in if p != .active { session.pause() } }
        .onChange(of: session.blindTask?.key) { _, k in if k != nil { typing = false } }
        .onChange(of: draft) { _, d in session.noteDraft(d) }   // when typing a line began (debrief timing)
        .rateUsHold()   // the rate-us banner waits until the station is closed
        .onAppear { Feedback.voiceConversationActive = true }
        .onDisappear { Feedback.voiceConversationActive = false }
        .alert("Leave this station?", isPresented: $confirmLeave) {
            Button("Pause and leave") { session.pause(); onClose() }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("Your station is paused at this task and second. You can continue it from the Simulator tab.")
        }
        .alert("Finish the station now?", isPresented: $confirmFinish) {
            Button("Finish and mark") { session.skipToNext() }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("The rest of the time is skipped and your station is marked now.")
        }
        .alert("Note", isPresented: Binding(get: { session.notice != nil }, set: { if !$0 { session.notice = nil } })) {
            Button("OK") {}
        } message: { Text(session.notice ?? "") }
    }

    // MARK: Header (same as the simulator encounter: ✕ · centred title + live clock · pause)

    private func header(title: String, sub: String) -> some View {
        let r = session.remaining
        let low = r <= 30 && !session.paused
        return HStack {
            // While typing, ✕ only closes the keyboard (a stray tap never leaves the station).
            circleButton("xmark", label: typing ? "Close keyboard" : "Leave station") {
                if typing { typing = false } else { confirmLeave = true }
            }
            Spacer(minLength: 8)
            VStack(spacing: 2) {
                Text(title.uppercased()).font(Sim.mono(13, .semibold)).foregroundStyle(Sim.text).tracking(1.5)
                    .lineLimit(1).minimumScaleFactor(0.6)
                HStack(spacing: 6) {
                    // Mustard while the clock is held for the patient's / examiner's answer.
                    Circle().fill(session.waitingForReply ? CX.mustard : low ? Sim.red : Sim.green).frame(width: 6, height: 6)
                    Text("\(sub) · \(fmt(r))").font(Sim.mono(11)).foregroundStyle(low ? Sim.red : Sim.dim)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.default, value: r)
                }
            }
            Spacer(minLength: 8)
            circleButton("pause.fill", label: "Pause") { session.pause() }
        }
        .padding(.horizontal, 14).padding(.top, 8)
    }

    private func circleButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(CX.ink)
                .frame(width: 36, height: 36)
                .background(Sim.glass, in: Circle())
                .overlay(Circle().stroke(CX.ink, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// The station's task strip: done / now / to come.
    private var taskStrip: some View {
        let tasks = session.station.tasks
        let total = max(1, tasks.reduce(0) { $0 + $1.seconds })
        return GeometryReader { geo in
            let gap: CGFloat = 4
            let usable = geo.size.width - gap * CGFloat(max(0, tasks.count - 1))
            HStack(spacing: gap) {
                ForEach(Array(tasks.enumerated()), id: \.element.id) { i, t in
                    let now = session.phase == .task && i == session.taskIndex
                    let done = session.phase == .task && i < session.taskIndex
                    VStack(spacing: 4) {
                        Capsule().fill(now ? Sim.accent : done ? CX.ink.opacity(0.55) : Sim.hair).frame(height: 5)
                        Text(t.label.uppercased()).font(Sim.mono(8, now ? .bold : .semibold)).tracking(0.6)
                            .foregroundStyle(now ? Sim.accent : Sim.dim).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .frame(width: usable * CGFloat(t.seconds) / CGFloat(total))
                }
            }
        }
        .frame(height: 20)
        .padding(.horizontal, 16)
    }

    // MARK: Reading time

    private var reading: some View {
        VStack(spacing: 10) {
            header(title: "Reading time", sub: "STARTS IN")
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(session.station.title).font(Sim.title(22, .bold)).foregroundStyle(Sim.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                    stemCard
                    CXToneCard(tone: .mustard) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("MAIN FOCUS").cxKicker(CX.inkFixed.opacity(0.65), size: 10)
                            Text(session.station.focus.label).font(CX.title(22)).foregroundStyle(CX.inkFixed)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    timeline
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "mic.fill").foregroundStyle(Sim.accent)
                        Text(session.typingOnly
                             ? "Tip: type your questions in this free station. Speaking to the patient is part of Curion Pro."
                             : "Tip: speaking is recommended — it's how the real exam works. You can also type, but there's no extra time for typing.")
                            .font(CX.body(14)).foregroundStyle(CX.navySoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("The station starts by itself when reading time ends, and each task ends when its time is up — the bell moves you on. Finished early? Tap Next.")
                        .font(Sim.mono(10)).foregroundStyle(Sim.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16).padding(.bottom, 30)
            }
            nextButton.padding(.horizontal, 14).padding(.bottom, 6)
        }
    }

    // MARK: Next (move on before the time is up) — the simulator's bottom-bar button

    private var nextButton: some View {
        let next = session.nextTask
        let reading = session.phase == .reading
        let primary = reading || next == nil
        return Button {
            if next == nil { confirmFinish = true } else { session.skipToNext() }
        } label: {
            HStack(spacing: 8) {
                Text((next.map { "Next: \($0.label)" } ?? "Finish station").uppercased())
                    .font(Sim.mono(12, .bold)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName: next == nil ? "checkmark" : "arrow.right").font(.system(size: 15, weight: .bold))
            }
            .foregroundStyle(primary ? CX.onCta : Sim.text)
            .frame(maxWidth: .infinity).padding(.vertical, 15).padding(.horizontal, 14)
            .background(primary ? Sim.primary : Sim.card, in: Capsule(style: .continuous))
            .overlay(Capsule(style: .continuous).stroke(primary ? .clear : CX.ink, lineWidth: 1.5))
        }
        .buttonStyle(PressStyle())
        .accessibilityHint(next == nil ? "Ends the station and marks it" : "Moves on before the time is up")
    }

    private var stemCard: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("CANDIDATE INFORMATION").cxKicker(CX.orangeDark, size: 10)
                // A long scenario scrolls inside the card, so the tasks stay in view.
                ViewThatFits(in: .vertical) {
                    stemText
                    ScrollView(showsIndicators: true) { stemText.padding(.bottom, 18) }
                        .scrollIndicatorsFlash(onAppear: true)
                        .mask(VStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 22)
                        })
                }
                .frame(maxHeight: 300)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var stemText: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.station.setting.isEmpty {
                Text(session.station.setting).font(CX.label(13)).foregroundStyle(CX.navySoft)
            }
            Text(session.station.stem).font(CX.body(16)).foregroundStyle(CX.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("YOUR TASKS").cxKicker(CX.ink.opacity(0.65), size: 10)
            ForEach(Array(session.station.tasks.enumerated()), id: \.element.id) { i, t in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(i + 1)").font(CX.label(13)).foregroundStyle(CX.cream)
                        .frame(width: 24, height: 24).background(Circle().fill(CX.inkFill))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.instruction.isEmpty ? t.label : t.instruction).font(CX.body(15)).foregroundStyle(CX.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(t.minutesText) · \(t.label)").font(CX.label(12)).foregroundStyle(CX.muted)
                    }
                }
            }
        }
    }

    // MARK: Task — laid out like the simulator encounter

    private var taskLines: [AMCLine] { session.lines.filter { $0.taskIndex == session.taskIndex } }

    private var taskScreen: some View {
        VStack(spacing: 0) {
            header(title: session.task?.label ?? "",
                   sub: "TASK \(session.taskIndex + 1) OF \(session.station.tasks.count)")
            if let t = session.task {
                if typing {
                    // Keyboard up: drop the big figure so the conversation and the
                    // text box fill the space above the keyboard.
                    compactStrip(t)
                } else {
                    taskStrip.padding(.top, 10)
                    // The task instruction sits in the big mustard card until the
                    // first line is said, then moves up here (tap to expand).
                    if !taskLines.isEmpty { instructionCard(t).padding(.top, 10) }
                    stage(t).padding(.top, 12)
                }
                scriptView(t)
                bottomBar(t).padding(.horizontal, 14).padding(.bottom, 6)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: typing)
        // Lines already on screen when the station opens show in full; only lines
        // added from now on write themselves in word by word.
        .onAppear { if preexisting == nil { preexisting = Set(session.lines.map(\.id)) } }
        .onChange(of: session.taskIndex) { _, _ in typing = false; showStem = false }
    }

    private func instructionCard(_ t: AMCTask) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { showStem.toggle() } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text").font(.system(size: 12, weight: .bold)).foregroundStyle(Sim.accent)
                    Text(t.instruction.isEmpty ? t.label : t.instruction).font(CX.body(14)).foregroundStyle(Sim.text)
                        .lineLimit(showStem ? nil : 1).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: showStem ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Sim.dim)
                }
                if showStem {
                    Rectangle().fill(Sim.hair).frame(height: 1)
                    Text(session.station.stem).font(CX.body(13)).foregroundStyle(CX.navySoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Sim.glass, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Sim.hair, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .accessibilityHint(showStem ? "Hides the candidate information" : "Shows the candidate information")
    }

    private var speaking: Bool { session.voiceState == .speaking }

    /// Who's on screen and replying: the patient, or Dr. Vix as the examiner.
    private func responderName(_ t: AMCTask) -> String {
        if t.onScreen == .examiner || t.whoAnswers == .examiner { return "The examiner" }
        return session.station.patientName.isEmpty ? "The patient" : session.station.patientName
    }

    /// Who (or what) is on screen for this task — the simulator's speaking figure.
    @ViewBuilder private func stage(_ t: AMCTask) -> some View {
        switch t.onScreen {
        case .patient:
            VStack(spacing: 10) {
                VStack(spacing: 6) {
                    SimAvatarWebView(htmlName: session.station.avatarName, speaking: speaking)
                        .frame(width: 230, height: 230 * 1166.0 / 1349.0)
                        .background { SimBubble(size: 200) }
                        .allowsHitTesting(false)
                    liveBadge
                }
                nameBlock(session.station.patientName.isEmpty ? "Patient" : session.station.patientName, role: "PATIENT")
                voiceStatus(t)
            }
        case .examiner:
            VStack(spacing: 10) {
                VStack(spacing: 6) {
                    // Framed exactly like the patient: same canvas, same size, so his
                    // head rises out of the mustard disc and the portrait's own curved
                    // base sits on it.
                    Image("vix-bust").resizable().scaledToFit()
                        .frame(width: 230, height: 230 * 1166.0 / 1349.0)
                        .background { SimBubble(size: 200) }
                        .allowsHitTesting(false)
                    liveBadge
                }
                nameBlock("Dr. Vix", role: "EXAMINER")
                voiceStatus(t)
            }
        case .image:
            Group {
                if let s = t.imageURL, let url = URL(string: s) {
                    AsyncImage(url: url) { img in
                        img.resizable().scaledToFit()
                    } placeholder: { ProgressView().tint(CX.ink) }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Sim.hair, lineWidth: 1.5))
                } else {
                    Text("No image for this task.").font(CX.body(14)).foregroundStyle(Sim.dim)
                }
            }
            .frame(maxHeight: 250)
            .padding(.horizontal, 16)
        }
    }

    private var liveBadge: some View {
        Text("LIVE").font(Sim.mono(9, .bold)).foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Sim.red.opacity(0.9), in: Capsule())
    }

    private func nameBlock(_ name: String, role: String) -> some View {
        VStack(spacing: 1) {
            Text(name).font(Sim.title(18, .bold)).foregroundStyle(Sim.text)
            Text(role).font(Sim.mono(9, .bold)).tracking(2).foregroundStyle(Sim.faint)
        }
    }

    @ViewBuilder private func voiceStatus(_ t: AMCTask) -> some View {
        switch session.voiceState {
        case .listening: Text("● Listening — speak normally").font(Sim.mono(11)).foregroundStyle(Sim.red)
        case .speaking:  Text("● \(responderName(t)) is speaking").font(Sim.mono(11)).foregroundStyle(Sim.green)
        default: EmptyView()
        }
    }

    /// Compact context shown while typing (small figure + name).
    private func compactStrip(_ t: AMCTask) -> some View {
        HStack(spacing: 10) {
            switch t.onScreen {
            case .patient:
                SimAvatarWebView(htmlName: session.station.avatarName, speaking: speaking)
                    .frame(width: 40, height: 40 * 1166.0 / 1349.0)
                    .allowsHitTesting(false)
            case .examiner:
                DoctorFigure("Doctor_Thinking", height: 36).frame(width: 40).allowsHitTesting(false)
            case .image:
                Image(systemName: "photo").font(.system(size: 16, weight: .bold)).foregroundStyle(Sim.dim).frame(width: 40)
            }
            Text(t.onScreen == .image ? t.label : responderName(t).replacingOccurrences(of: "The examiner", with: "Dr. Vix · Examiner"))
                .font(Sim.title(15, .bold)).foregroundStyle(Sim.text).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 4)
    }

    private func hint(_ t: AMCTask) -> String {
        let typing = session.typingOnly   // free station: no microphone
        if t.patientListensOnly { return "Explain to the patient — they'll listen, but won't reply." }
        switch t.whoAnswers {
        case .patient, .patientScripted: return typing ? "Type below to talk to the patient."
                                                     : "Talk to the patient to begin — speak, or type below."
        case .examiner: return typing ? "Ask the examiner for the findings you want — type below."
                                      : "Ask the examiner for the findings you want — speak, or type below."
        case .nobody: return t.talksTo == .examiner ? "Tell the examiner — they listen, but won't reply."
                                                    : "\(typing ? "Type" : "Speak") — nobody will reply in this task."
        }
    }

    // The conversation, playing live below the figure (auto-scrolls to the newest
    // line). Before the first line it shows the task in the big mustard card.
    private func scriptView(_ t: AMCTask) -> some View {
        let lines = taskLines
        return Group {
            if lines.isEmpty && session.partial.isEmpty {
                VStack(spacing: 8) {
                    Text(t.instruction.isEmpty ? t.label : t.instruction)
                        .font(Sim.title(17)).foregroundStyle(CX.inkFixed)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .cxTile(CX.mustard, pattern: .hatch, corner: 22)
                        .padding(.horizontal, 20)
                        .cxEntrance()
                        .id(t.key)
                    Text(hint(t))
                        .font(Sim.mono(10)).foregroundStyle(Sim.faint)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(lines) { scriptLine($0, proxy: proxy) }
                            // What the mic is hearing right now (before it's sent).
                            if !session.partial.isEmpty { partialBubble }
                            // A typed line is waiting for the reply (often 3–6 s):
                            // show that they're answering, so it never looks frozen.
                            if session.awaitingReply {
                                replyingBubble(t)
                                    .transition(.opacity)
                                    .onAppear { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("SCRIPT_END", anchor: .bottom) } }
                            }
                            Color.clear.frame(height: 1).id("SCRIPT_END")
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: lines.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("SCRIPT_END", anchor: .bottom) }
                    }
                    .onChange(of: session.partial) { _, _ in proxy.scrollTo("SCRIPT_END", anchor: .bottom) }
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
    }

    private func replyingBubble(_ t: AMCTask) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(CX.inkFixed)
                Text("\(responderName(t)) is replying…").font(CX.serif(15, .medium)).foregroundStyle(CX.inkFixed.opacity(0.75))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(CX.mustard.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .combine)
            Spacer(minLength: 48)
        }
    }

    private var partialBubble: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 48)
            Text(session.partial).font(CX.body(15)).italic().foregroundStyle(CX.onCtaCream.opacity(0.85))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(CX.cta.opacity(0.45), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func scriptLine(_ l: AMCLine, proxy: ScrollViewProxy) -> some View {
        let mine = l.speaker == .candidate
        // Word-by-word pace: your own line plays back briskly; the reply runs at
        // speaking pace while the voice is on (quicker when typing).
        let interval = mine ? 0.085 : (session.micOn ? 0.27 : 0.12)
        let animate = !l.restored && (preexisting.map { !$0.contains(l.id) } ?? false)
        let who = l.speaker == .examiner ? "EXAMINER"
            : (session.station.patientName.isEmpty ? "PATIENT" : session.station.patientName.uppercased())
        // Chat bubbles: the patient / examiner speak in mustard (serif), you in ink.
        return HStack(spacing: 0) {
            if mine { Spacer(minLength: 48) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                Text(mine ? "YOU" : who)
                    .cxKicker(mine ? CX.muted : CX.orangeDark, size: 9)
                SimWordReveal(text: l.text,
                              font: mine ? CX.body(15) : CX.serif(16, .medium),
                              color: mine ? CX.onCtaCream : CX.inkFixed,
                              interval: interval, animate: animate,
                              onGrow: { withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { proxy.scrollTo("SCRIPT_END", anchor: .bottom) } })
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(mine ? CX.cta : CX.mustard,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if !mine { Spacer(minLength: 48) }
        }
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
    }

    // MARK: Bottom bar — text box (send + mic), then Next

    private func prompt(_ t: AMCTask) -> String {
        if t.patientListensOnly { return "Talk to the patient…" }
        switch t.whoAnswers {
        case .patient, .patientScripted: return t.type == "history" ? "Ask the patient…" : "Talk to the patient…"
        case .examiner: return "Ask the examiner…"
        case .nobody: return t.talksTo == .examiner ? "Tell the examiner…" : "Type your answer…"
        }
    }

    private func bottomBar(_ t: AMCTask) -> some View {
        VStack(spacing: 10) {
            composer(t)
            // While typing, hide Next so the box sits right above the keyboard.
            if !typing { nextButton }
        }
    }

    private func composer(_ t: AMCTask) -> some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.awaitingReply
        return HStack(spacing: 10) {
            TextField("", text: $draft, prompt: Text(prompt(t)).foregroundColor(Sim.faint), axis: .vertical)
                .font(CX.body(15)).foregroundStyle(Sim.text).tint(CX.ink)
                .textFieldStyle(.plain).padding(.horizontal, 16).padding(.vertical, 12)
                .background(Sim.glass2, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.ink, lineWidth: 1.5))
                .lineLimit(1...4)
                .focused($typing)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                    .foregroundStyle(CX.onCta)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(CX.cta.opacity(empty ? 0.35 : 1)))
                    .animation(.easeOut(duration: 0.15), value: empty)
            }
            .buttonStyle(.plain).disabled(empty)
            .accessibilityLabel("Send")
            // The free station is typing only (voice is part of Pro).
            if !session.typingOnly { micButton }
        }
    }

    // Compact mic beside the text bar — tap once to turn the mic ON (lit), again OFF.
    private var micButton: some View {
        let on = session.micOn
        return Button { Task { await session.toggleMic() } } label: {
            ZStack {
                Circle().fill(on ? CX.tomato : CX.card)
                    .frame(width: 46, height: 46)
                    .overlay(Circle().stroke(on ? Color.clear : CX.ink, lineWidth: 1.5))
                    .shadow(color: on ? CX.tomato.opacity(0.45) : .clear, radius: 8)
                if session.voiceState == .thinking {
                    ProgressView().tint(on ? .white : CX.ink)
                } else {
                    Image(systemName: on ? "mic.fill" : "mic")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(on ? .white : CX.ink)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Turn microphone off" : "Turn microphone on")
    }

    private func send() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !session.awaitingReply else { return }
        draft = ""
        Task { await session.say(t, typed: true) }
    }

    // MARK: Overlays


    private var pausedOverlay: some View {
        ZStack {
            CX.inkFixed.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "pause.circle.fill").font(.system(size: 46)).foregroundStyle(CX.ink)
                Text("Station paused").font(CX.title(24)).foregroundStyle(CX.ink)
                Text(session.phase == .reading ? "Reading time · \(fmt(session.remaining)) left"
                     : "\(session.task?.label ?? "Task") · \(fmt(session.remaining)) left")
                    .font(CX.body(15)).foregroundStyle(CX.navySoft)
                Button { session.resumeClock() } label: {
                    HStack { Image(systemName: "play.fill"); Text("Continue") }
                        .font(CX.heading(18)).foregroundStyle(CX.onCta).frame(maxWidth: .infinity)
                }
                .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
                Button("Leave (stays paused)") { onClose() }
                    .font(CX.label(14)).foregroundStyle(CX.muted)
            }
            .padding(22)
            .background(RoundedRectangle(cornerRadius: 24).fill(CX.card))
            .padding(.horizontal, 30)
        }
    }

    private func failed(_ msg: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundStyle(CX.orange)
            Text("Marking didn't finish").font(CX.title(24)).foregroundStyle(CX.ink)
            Text(msg).font(CX.body(15)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
            Button { Task { await session.mark() } } label: {
                Text("Try again").font(CX.heading(18)).foregroundStyle(CX.onCta).frame(maxWidth: .infinity)
            }
            .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
            Button("Close", action: onClose).font(CX.label(14)).foregroundStyle(CX.muted)
            Spacer()
        }
        .padding(.horizontal, 30)
    }

    private func fmt(_ s: Int) -> String { "\(s / 60):\(String(format: "%02d", s % 60))" }
}

/// Shown while both marking passes run (can take ~30–60 s): the Simulator's
/// "reviewing your case" constellation, with one point per domain THIS station is
/// marked on (e.g. approach & communication, history, diagnosis) — whatever its
/// mark sheet scores — each lit with what the candidate actually said for it.
struct AMCMarkingView: View {
    let station: AMCStation
    let lines: [AMCLine]
    @State private var map: EncounterMap

    init(station: AMCStation, lines: [AMCLine]) {
        self.station = station
        self.lines = lines
        _map = State(initialValue: Self.map(station: station, lines: lines))
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                EncounterConstellationView(map: map, kicker: "DR. VIX IS MARKING YOUR STATION",
                                           footnote: "Two independent markings · usually about a minute")
                    .padding(.horizontal, 20).padding(.vertical, 18)
                    .frame(minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// How a marked domain is shown, and which parts of the station feed it.
    private struct Look {
        let title, short: String
        let color, ink: Color
        let one, many, empty: String
        /// Task types whose lines count for this domain (nil = parts spoken to the patient).
        let types: Set<String>?
    }

    private static func look(_ key: String) -> Look {
        let purple = Color.dyn(0x6A4C93, 0xB9A2DC)
        let teal = Color.dyn(0x2E7D73, 0x6FC2B6)
        let exam: Set<String> = ["ask_examiner", "describe_exam"]
        let said = ("thing said", "things said")
        switch key {
        case "approach":
            return Look(title: "Approach & communication", short: "Approach", color: purple, ink: purple,
                        one: "thing said to the patient", many: "things said to the patient",
                        empty: "Nothing was said to the patient.", types: nil)
        case "history":
            return Look(title: "History", short: "History", color: CX.blue, ink: CXTone.blue.deep,
                        one: "question asked", many: "questions asked", empty: "No history was taken.", types: ["history"])
        case "exam_choice":
            return Look(title: "Choice of examination", short: "Exam", color: CX.olive, ink: CXTone.olive.deep,
                        one: "examination step", many: "examination steps", empty: "No examination was discussed.", types: exam)
        case "exam_accuracy":
            return Look(title: "Examination accuracy", short: "Accuracy", color: CX.olive, ink: CXTone.olive.deep,
                        one: "examination step", many: "examination steps", empty: "No examination was discussed.", types: exam)
        case "commentary":
            return Look(title: "Commentary", short: "Commentary", color: CX.mustard, ink: CXTone.mustard.deep,
                        one: said.0, many: said.1, empty: "No commentary was given.", types: exam)
        case "equipment", "procedure", "explain_procedure":
            let t = key == "equipment" ? "Use of equipment" : key == "procedure" ? "Procedure" : "Explanation of the procedure"
            return Look(title: t, short: key == "explain_procedure" ? "Explaining" : t.components(separatedBy: " ").last!.capitalized,
                        color: CX.olive, ink: CXTone.olive.deep, one: said.0, many: said.1,
                        empty: "Nothing was said for this.", types: exam)
        case "investigations_choice", "investigations_interpretation":
            return Look(title: key == "investigations_choice" ? "Choice of tests" : "Interpretation",
                        short: key == "investigations_choice" ? "Tests" : "Interpreting",
                        color: CX.mustard, ink: CXTone.mustard.deep, one: "point made", many: "points made",
                        empty: "No investigation was discussed.", types: ["explain_investigation", "ask_examiner"])
        case "diagnosis":
            return Look(title: "Diagnosis", short: "Diagnosis", color: CX.tomato, ink: CXTone.tomato.deep,
                        one: "point made", many: "points made", empty: "No diagnosis was given.", types: ["diagnosis"])
        case "management":
            return Look(title: "Management plan", short: "Plan", color: teal, ink: teal,
                        one: "point made", many: "points made", empty: "No plan was given.", types: ["management"])
        case "counselling":
            return Look(title: "Counselling", short: "Counselling", color: teal, ink: teal,
                        one: "point explained", many: "points explained", empty: "No counselling was given.", types: ["counselling"])
        default:
            let name = AMCDomains.name(key)
            return Look(title: name, short: String(name.split(separator: " ").first ?? "Domain"),
                        color: CX.blue, ink: CXTone.blue.deep, one: said.0, many: said.1,
                        empty: "Nothing was said for this.", types: [])
        }
    }

    static func map(station: AMCStation, lines: [AMCLine]) -> EncounterMap {
        func clip(_ s: String, _ n: Int = 86) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            return t.count > n ? String(t.prefix(n - 1)).trimmingCharacters(in: .whitespaces) + "…" : t
        }
        let said = lines.filter { $0.speaker == .candidate && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        func items(for look: Look) -> [EncounterItem] {
            let parts: Set<Int>
            if let types = look.types {
                let matched = Set(station.tasks.indices.filter { types.contains(station.tasks[$0].type) })
                // A domain no part feeds directly is judged on the whole station.
                parts = matched.isEmpty ? Set(station.tasks.indices) : matched
            } else {
                let toPatient = Set(station.tasks.indices.filter { station.tasks[$0].talksTo == .patient })
                parts = toPatient.isEmpty ? Set(station.tasks.indices) : toPatient
            }
            return said.filter { parts.contains($0.taskIndex) }.map { EncounterItem(text: "“\(clip($0.text))”", flag: .normal) }
        }
        let specs: [EncounterMap.Spec] = station.markedDomains.map { key in
            let l = look(key)
            let its = items(for: l)
            return (l.title, l.short, l.color, l.ink, its,
                    its.isEmpty ? String(l.empty.dropLast()) : "\(its.count) \(its.count == 1 ? l.one : l.many)",
                    l.empty)
        }
        return EncounterMap(specs: specs)
    }
}
