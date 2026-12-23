import SwiftUI

/// Simulator Cases tab root. Pro-gated: non-Pro users see the feature-gate
/// screen; Pro users see the case list. An active encounter takes over the tab.
struct SimulatorView: View {
    @EnvironmentObject var app: AppState
    /// Owned by MainTabView and shared with the Home tab, so Home's patient and
    /// this tab show the same case list and the same encounter.
    @ObservedObject var store: SimulatorStore
    /// The guided tour (from MainTabView) — used to auto-scroll spotlight targets
    /// into view. Optional so the view still builds in isolation / previews.
    var coach: CoachTour? = nil
    /// A case to open straight away (set by Home's "See My Patient"): pushes that
    /// case's existing detail page on this tab's stack.
    var deepLink: Binding<SimCase?> = .constant(nil)
    /// Make Your Own Cases: the player's own cases, and a request (from Home or a
    /// "Your case is ready" notification) to open that page on a given tab.
    var myCases: MakeCasesStore? = nil
    var makeCasesLink: Binding<MakeCasesTab?> = .constant(nil)
    @State private var showPro = false
    /// The case each specialty bucket is currently offering (specialty → case id),
    /// held in state so a card doesn't re-roll as the list redraws.
    @State private var picks: [String: String] = [:]
    /// A left-unfinished case to offer resuming (set once per appearance).
    @State private var resumePrompt: AppState.InProgressSim?
    @State private var resumeChecked = false

    /// Simulator cases grouped into specialty buckets, sorted alphabetically so the
    /// cards sit in a fixed order regardless of load order (mirrors Practice).
    private var specialties: [(name: String, cases: [SimCase])] {
        var byName: [String: [SimCase]] = [:]
        for c in store.cases { byName[c.specialty, default: []].append(c) }
        return byName.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (name: $0, cases: byName[$0] ?? []) }
    }

    /// The case a specialty currently shows: its stable random pick, else the first.
    /// For free players, a specialty that contains the one free case always shows
    /// that case, so it's reachable (everything else is Pro-locked).
    private func offered(_ sp: (name: String, cases: [SimCase])) -> SimCase? {
        if !app.isPro, let free = sp.cases.first(where: { $0.isFree }) { return free }
        if let id = picks[sp.name], let c = sp.cases.first(where: { $0.id == id }) { return c }
        return sp.cases.first
    }

    /// Give each specialty a random case, keeping any pick that's still valid.
    private func roll() {
        for sp in specialties {
            if let id = picks[sp.name], sp.cases.contains(where: { $0.id == id }) { continue }
            picks[sp.name] = sp.cases.randomElement()?.id
        }
    }

    /// TEMP (testing): Simulator Cases are open to ALL users, not just Pro.
    /// Flip back to `true` to restore Pro gating — and also re-enable the two
    /// `pro_required` checks in `supabase/simulator.sql` (get_simulator_cases /
    /// sim_start_encounter) so the backend re-gates too.
    private static let proGated = false

    var body: some View {
        // A NavigationStack so the case-list rows (NavigationLink → SimCaseDetail)
        // can push. The bar is hidden on the root because we show our own TopBar.
        NavigationStack {
            AppBackground {
                VStack(spacing: 0) {
                    TopBar()
                    content
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            // Under the encounter's full-screen cover nothing here is visible.
            .environment(\.cxAnimationsLive, store.activeCase == nil)
            .navigationDestination(isPresented: Binding(
                get: { deepLink.wrappedValue != nil },
                set: { if !$0 { deepLink.wrappedValue = nil } })) {
                if let c = deepLink.wrappedValue { SimCaseDetail(caseItem: c, store: store) }
            }
            .navigationDestination(isPresented: Binding(
                get: { makeCasesLink.wrappedValue != nil },
                set: { if !$0 { makeCasesLink.wrappedValue = nil } })) {
                if let myCases {
                    MakeCasesView(myCases: myCases, store: store, initialTab: makeCasesLink.wrappedValue ?? .develop)
                }
            }
            .sheet(isPresented: $showPro) { GoProSheet() }
            .fullScreenCover(isPresented: Binding(
                get: { store.activeCase != nil },
                set: { if !$0 { store.endEncounter() } })) {
                SimEncounterView(store: store).environmentObject(app).trackScreen("Simulator Encounter")
            }
            .alert("Continue your last case?", isPresented: Binding(
                get: { resumePrompt != nil },
                set: { if !$0 { resumePrompt = nil } })) {
                Button("Continue") {
                    if let p = resumePrompt, let c = resumableCase(p.caseId) {
                        Task { await store.resume(c, encounterId: p.encounterId,
                                                  phase: SimPhase(rawValue: p.phase) ?? .history) }
                    }
                    resumePrompt = nil
                }
                Button("Cancel", role: .cancel) {
                    // Set the case aside: forget it AND remember (device-local, so it's
                    // immune to any cloud re-sync) that this encounter was dismissed, so
                    // we never prompt for it again. It was already counted against the
                    // credits it already used — no refund.
                    if let p = resumePrompt, let c = resumableCase(p.caseId) {
                        SimulatorStore.reportSetAside(encounterId: p.encounterId, case: c,
                                                      reason: "set_aside", phase: p.phase)
                    }
                    app.setSimInProgressAside()
                    resumePrompt = nil
                }
            } message: {
                Text("You left “\(resumePrompt?.title ?? "a case")” unfinished. Continue where you left off, or Cancel to set it aside — you won’t be asked about it again.")
            }
        }
        .task {
            if !Self.proGated || app.isPro { await store.loadCases() }
            // The player's own cases too, so an unfinished one can be resumed.
            if FeatureFlags.makeCasesEnabled, app.isPro, let myCases, !myCases.loaded { await myCases.load() }
            checkResume()
        }
        .onChange(of: store.cases.count) { _, _ in checkResume() }
        // NOTE: we deliberately do NOT re-offer to resume the moment an encounter
        // closes. Tapping the ✕ means "stop this case" — re-prompting "Continue your
        // last case?" right after made it feel like ✕ didn't work. Opening that
        // case again offers Continue / Start over (SimCaseDetail), as does the next launch.
        .onChange(of: app.isPro) { _, _ in Task { await store.loadCases() } }
    }

    /// Offer to resume a left-unfinished case, once per appearance and only when
    /// the saved case is still in the published list (otherwise forget it).
    /// Device-local key: the encounterId the user last chose to Cancel, so it's
    /// never offered again even if the saved record is restored from the cloud.
    private static let resumeDismissedKey = AppState.simResumeDismissedKey

    private func checkResume() {
        guard !resumeChecked, store.activeCase == nil, let p = app.inProgressSim,
              !store.cases.isEmpty else { return }
        #if DEBUG
        // Screenshot runs: skip the prompt without touching the saved case.
        if ProcessInfo.processInfo.environment["CX_NO_RESUME"] != nil { return }
        #endif
        resumeChecked = true
        // Free players can't resume: their one free case was used up when it opened.
        if !app.isPro { app.clearSimInProgress(); return }
        // The user already dismissed this exact encounter — never ask again.
        if UserDefaults.standard.string(forKey: Self.resumeDismissedKey) == p.encounterId {
            app.clearSimInProgress(); return
        }
        if resumableCase(p.caseId) != nil { resumePrompt = p }
        else { app.clearSimInProgress() }
    }

    /// An official case, or one of the player's own (Make Your Own Cases).
    private func resumableCase(_ id: String) -> SimCase? {
        store.cases.first(where: { $0.id == id }) ?? myCases?.readyCases.first(where: { $0.id == id })
    }

    @ViewBuilder private var content: some View {
        // Free players see the SAME Simulator screen as Pro (featured card +
        // specialty buckets) — never an upsell takeover. Every case is Pro-locked
        // EXCEPT the one free case, which stays unlocked and playable.
        if (Self.proGated && !app.isPro) || store.needsPro {
            SimProGate(onUnlock: { showPro = true })
        } else {
            ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    SimRandomCaseCard(store: store)
                        .coachScrollID(.simFeatured)
                    if FeatureFlags.makeCasesEnabled, myCases != nil {
                        MakeCasesEntryCard(locked: !app.isPro && !MakeCasesEntryCard.demoUnlocked,
                                           writing: myCases?.anyWriting ?? false,
                                           count: myCases?.items.count ?? 0) {
                            if !app.isPro && !MakeCasesEntryCard.demoUnlocked { showPro = true }
                            else { makeCasesLink.wrappedValue = .develop }
                        }
                        .cxEntrance(delay: 0.04)
                    }
                    SectionTitle(text: "Simulator Cases")
                    Text("Talk to an AI patient, take a history, examine, investigate, then diagnose and treat. Scored like a real clinical encounter.")
                        .font(CX.body(14)).foregroundStyle(CX.navySoft)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if store.loading {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                    } else if let err = store.loadError {
                        EmptyStateCard(title: "Couldn't load", body: err)
                    } else if store.cases.isEmpty {
                        EmptyStateCard(title: "No simulator cases yet",
                                       body: "Published simulator cases will appear here.")
                    } else {
                        ForEach(Array(specialties.enumerated()), id: \.element.name) { idx, sp in
                            if let next = offered(sp) {
                                SimDepartmentCard(
                                    emoji: specialtyEmoji(sp.name), name: sp.name,
                                    teaser: "\(next.patientName), \(next.patientAgeText) · \(next.chiefComplaint)",
                                    caseItem: next, store: store,
                                    locked: !app.isSimCaseUnlocked(isFree: next.isFree),
                                    allSolved: !sp.cases.isEmpty && sp.cases.allSatisfy { app.isSimCaseSolved($0.id) },
                                    onLocked: { showPro = true }, tone: idx)
                                    .cxEntrance(delay: 0.05 * Double(min(idx, 6)))
                                    .coachTargetIf(idx == 0, .simFirstBucket)
                                    .coachScrollID(idx == 0 ? .simFirstBucket : nil)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 24)
            }
            .onAppear { roll() }
            .onChange(of: store.cases.count) { _, _ in roll() }
            .background {
                if let coach { CoachScrollProxy(tour: coach, proxy: proxy, owns: [.simFeatured, .simFirstBucket]) }
            }
            }
        }
    }
}

// MARK: - Specialty bucket card (mirrors Practice's DepartmentCard)
private struct SimDepartmentCard: View {
    let emoji: String
    let name: String
    let teaser: String
    let caseItem: SimCase
    @ObservedObject var store: SimulatorStore
    /// Pro-locked for this (free) player — tap shows the paywall instead of playing.
    var locked: Bool = false
    /// Every case in this specialty has been solved → show a green tick on the bucket.
    var allSolved: Bool = false
    var onLocked: () -> Void = {}

    /// Position in the list — picks the card's colour/pattern and tilt.
    var tone: Int? = nil

    private var card: some View {
        let i = tone ?? CXTone.index(for: name)
        let t = CXTone.at(i)
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("SIMULATOR").cxKicker(t.sub, size: 10)
                    if allSolved {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 12)).foregroundStyle(t.text)
                    }
                    if locked {
                        Label("PRO", systemImage: "lock.fill").font(CX.label(10))
                            .foregroundStyle(CX.inkFixed)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(CX.cream, in: Capsule())
                    }
                }
                Text(name).font(CX.title(26)).foregroundStyle(t.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                // Always reserve two lines so every specialty card is the same height.
                Text(teaser).font(CX.body(14)).foregroundStyle(t.sub)
                    .lineLimit(2, reservesSpace: true)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 4)
            CXBadge(actionIcon: locked ? "lock.fill" : "play.fill", tone: t, disc: false) {
                SpecialtySticker(specialty: name)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(t.fill, pattern: t.pattern, corner: 26)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 6)
        .rotationEffect(.degrees(CXTone.tilt(i)))
        .opacity(locked ? 0.93 : 1)
        .padding(.vertical, 2)
    }

    var body: some View {
        if locked {
            Button(action: onLocked) { card }.buttonStyle(PressStyle())
        } else {
            // Tapping a specialty opens its own page listing EVERY case in that
            // specialty (keeps the main Simulator screen uncluttered).
            NavigationLink { SimSpecialtyListView(specialty: name, store: store) } label: { card }
                .buttonStyle(PressStyle())
        }
    }
}

// MARK: - Specialty case list (its own page)
/// Pushed when a specialty bucket is tapped: lists all simulator cases in that
/// specialty. Each row opens the case's detail (or the paywall if it's Pro-locked
/// for a free player).
private struct SimSpecialtyListView: View {
    let specialty: String
    @ObservedObject var store: SimulatorStore
    @EnvironmentObject var app: AppState
    @State private var showPro = false

    private var cases: [SimCase] {
        store.cases.filter { $0.specialty == specialty }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(cases.count) case\(cases.count == 1 ? "" : "s") in \(specialty)")
                        .font(CX.label(12)).foregroundStyle(CX.navySoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Array(cases.enumerated()), id: \.element.id) { idx, c in
                        let locked = !app.isSimCaseUnlocked(isFree: c.isFree)
                        let solved = app.isSimCaseSolved(c.id)
                        Group {
                            if locked {
                                Button { showPro = true } label: { SimSpecialtyCaseRow(caseItem: c, locked: true, solved: solved, tone: idx) }
                                    .buttonStyle(PressStyle())
                            } else {
                                NavigationLink { SimCaseDetail(caseItem: c, store: store) } label: {
                                    SimSpecialtyCaseRow(caseItem: c, locked: false, solved: solved, tone: idx)
                                }.buttonStyle(PressStyle())
                            }
                        }
                        .cxEntrance(delay: 0.05 * Double(min(idx, 6)))
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
        }
        .navigationTitle(specialty).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPro) { GoProSheet() }
    }
}

/// One case row inside a specialty's list page — a coloured print tile.
private struct SimSpecialtyCaseRow: View {
    let caseItem: SimCase
    var locked: Bool = false
    var solved: Bool = false
    var tone: Int = 0
    var body: some View {
        let t = CXTone.at(tone)
        HStack(spacing: 14) {
            SpecialtySticker(specialty: caseItem.specialty, size: 54)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("SIMULATOR · \(caseItem.difficulty.uppercased()) · ~\(caseItem.countdownMinutes) MIN")
                        .cxKicker(t.sub, size: 9).lineLimit(1)
                    if solved {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 13)).foregroundStyle(t.text)
                    }
                    if locked {
                        Label("PRO", systemImage: "lock.fill").font(CX.label(9)).foregroundStyle(CX.inkFixed)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(CX.cream, in: Capsule())
                    }
                }
                Text(caseItem.title).font(CX.title(19)).foregroundStyle(t.text).lineLimit(2)
                Text("\(caseItem.patientName), \(caseItem.patientAgeText) · \(caseItem.chiefComplaint)")
                    .font(CX.body(13)).foregroundStyle(t.sub).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: locked ? "lock.fill" : "play.fill").font(.system(size: locked ? 14 : 15, weight: .bold))
                .foregroundStyle(t.discIcon)
                .frame(width: 42, height: 42)
                .background(Circle().fill(t.disc))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(t.fill, pattern: t.pattern, corner: 22)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 5)
        .rotationEffect(.degrees(CXTone.tilt(tone) * 0.6))
        .opacity(locked ? 0.93 : 1)
    }
}

// MARK: - Case card

// MARK: - Random simulator case (hero card with the animated patient)
/// The "RANDOM CASE" card at the top of the Simulator tab. Mirrors the Practice
/// hero card, but picks a random SIMULATOR case and — instead of a photo — shows
/// that case's animated talking character. Tapping it starts the simulation.
private struct SimRandomCaseCard: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var store: SimulatorStore
    @State private var randomCase: SimCase?
    @State private var showPro = false

    var body: some View {
        Group {
            if let c = randomCase {
                let locked = !app.isSimCaseUnlocked(isFree: c.isFree)
                CXCard(padding: 0) {
                    VStack(spacing: 0) {
                        // The case's animated character stands in for the hero photo.
                        // Anchored to the top and scaled up so the headroom above is
                        // kept while the gap below the character is roughly halved —
                        // making the character read a little larger.
                        ZStack(alignment: .top) {
                            CXTileBackground(color: CX.mustard, pattern: .hatch, corner: 0)
                            SimAvatarWebView(htmlName: c.avatarName, speaking: false)
                                .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                                .scaleEffect(1.18, anchor: .top)
                                .padding(.top, 8)
                                .allowsHitTesting(false)
                        }
                        .frame(height: 216).frame(maxWidth: .infinity).clipped()
                        .overlay(alignment: .topLeading) {
                            Text("RANDOM CASE").cxKicker(CX.cream, size: 10)
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .background(CX.inkFill, in: Capsule())
                                .padding(12)
                        }
                        VStack(spacing: 14) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Skill Level").font(CX.label(12)).foregroundStyle(CX.navySoft)
                                    HStack(spacing: 6) {
                                        Image(systemName: app.skill.icon).font(.system(size: 22)).foregroundStyle(app.skill.color)
                                        Text(app.skill.name).font(CX.heading(18)).foregroundStyle(CX.navy)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 6) {
                                    Text("Difficulty Level").font(CX.label(12)).foregroundStyle(CX.navySoft)
                                    Text(c.difficulty.uppercased()).font(CX.label(11)).foregroundStyle(CX.navy)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(CX.gold.opacity(0.25), in: Capsule())
                                }
                            }
                            VStack(spacing: 6) {
                                Text("SIMULATOR · ~\(c.countdownMinutes) MIN").cxKicker(CX.orange, size: 12)
                                    .multilineTextAlignment(.center)
                                Text(c.title).font(CX.title(24)).foregroundStyle(CX.navy)
                                    .multilineTextAlignment(.center)
                            }
                            // Open the chief-complaint page first (like tapping any
                            // case from the list), rather than starting immediately.
                            // Locked (free player, free case already used) → paywall.
                            if locked {
                                Button { showPro = true } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "lock.fill")
                                        Text("Unlock with Pro")
                                    }.font(CX.heading(18)).foregroundStyle(.white)
                                }
                                .buttonStyle(PushButtonStyle(face: CX.inkSoft, lip: CX.inkFill))
                                .coachTarget(.simFeatured)
                            } else {
                                NavigationLink { SimCaseDetail(caseItem: c, store: store) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "play.fill")
                                        Text("See My Patient")
                                    }.font(CX.heading(18)).foregroundStyle(CX.onCta)
                                }
                                .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
                                .coachTarget(.simFeatured)
                            }
                        }
                        .padding(18)
                    }
                }
            } else {
                CXCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("RANDOM CASE", systemImage: "shuffle").cxKicker(CX.orange, size: 12)
                        Text("Published simulator cases will appear here.")
                            .font(CX.body(15)).foregroundStyle(CX.navySoft).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { ensureRandom() }
        .onChange(of: store.cases.count) { _, _ in ensureRandom() }
        .onChange(of: store.homeFeaturedId) { _, _ in ensureRandom() }
        .sheet(isPresented: $showPro) { GoProSheet() }
    }

    /// Hold a random simulator case, stable until the case list changes. Free
    /// players get the one free case here when Home isn't already showing it.
    /// Never the case Home is featuring — nor any case with the same character.
    private func ensureRandom() {
        let home = store.cases.first(where: { $0.id == store.homeFeaturedId })
        func clashes(_ c: SimCase) -> Bool {
            guard let h = home else { return false }
            return c.id == h.id || c.avatarName == h.avatarName
        }
        if !app.isPro, let free = store.cases.first(where: { $0.isFree }), !clashes(free) {
            randomCase = free
            return
        }
        if let c = randomCase, store.cases.contains(where: { $0.id == c.id }), !clashes(c) { return }
        randomCase = store.cases.filter { !clashes($0) }.randomElement()
            ?? store.cases.filter { $0.id != home?.id }.randomElement()   // too few characters: at least a different case
            ?? store.cases.first
    }
}

// MARK: - Case detail
/// Also opened from My cases (Make Your Own Cases) to play a player-made case.
struct SimCaseDetail: View {
    let caseItem: SimCase
    @ObservedObject var store: SimulatorStore
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var showPro = false
    @State private var showWeekLimit = false
    /// Set when the player opens a case they left part-way (Continue / Start over).
    @State private var resumeOffer: AppState.InProgressSim?
    /// Set synchronously on the Start tap (before any await), so a double tap
    /// can't count or start a second encounter while the first is starting.
    @State private var launching = false
    @EnvironmentObject var sb: SupabaseService

    /// Begin the encounter, enforcing the Free/Pro rules:
    /// • Free players may only play the one free case (no credits needed).
    /// • Pro players need Credits once Credits are switched on (the server
    ///   re-checks in sim_start_encounter); until then, the 30-a-week limit.
    private func startCase() {
        guard !launching, !store.starting else { return }   // single-flight Start
        // The player left THIS case part-way: offer to continue it rather than
        // silently starting a new encounter (the launch-time prompt only runs once
        // per Simulator tab, so after ✕ this is where they come back). Continuing
        // re-uses the encounter, so it spends no new start / weekly slot.
        if let p = app.resumableSim(forCase: caseItem.id) {
            resumeOffer = p
            return
        }
        if !app.isPro {
            // The one free case is playable once: opening it uses it up, and
            // after that it re-locks like every other case.
            guard caseItem.isFree, !app.freeSimCaseUsed else { showPro = true; return }
            beginAndTrack()
            return
        }
        if sb.creditsActive {
            // A case can only be STARTED with more than 10 credits.
            guard sb.canStartSimCase else { sb.outOfCredits = true; return }
        } else {
            guard app.canStartSimulatorThisWeek else { showWeekLimit = true; return }
            app.recordSimulatorStart()
        }
        beginAndTrack()
    }

    /// Open the encounter and remember it as "in progress" so it can be resumed
    /// if the player leaves before the debrief. The energy + weekly slot were
    /// already spent above, so the saved case never re-charges on resume.
    private func beginAndTrack() {
        guard !launching else { return }
        launching = true
        Task {
            defer { launching = false }
            guard await store.start(caseItem) else { return }   // a start was already running
            // Free players get ONE free case, ONE time: it's used up the moment the
            // encounter opens (even if they leave a second later). No resume either.
            if !app.isPro, store.encounterId != nil {
                app.markFreeSimCaseUsed()
                dismiss()
                return
            }
            if let eid = store.encounterId {
                app.setSimInProgress(encounterId: eid, caseId: caseItem.id,
                                     title: caseItem.title, phase: store.phase.rawValue)
            }
            // Out of credits → stay here so the top-up sheet can show.
            if store.encounterId == nil && sb.outOfCredits { return }
            dismiss()
        }
    }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    // The case's animated character, not a static illustration.
                    ZStack {
                        // A breathing print disc behind the character.
                        SimBubble(size: 200)
                        // Fit the whole character within the frame (no crop) so it's fully visible.
                        SimAvatarWebView(htmlName: caseItem.avatarName, speaking: false)
                            .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                    .frame(height: 216).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Text(caseItem.userMade ? "YOUR CASE" : "SIMULATOR CASE").cxKicker(CX.orange, size: 11)
                    Text(caseItem.title).font(CX.title(26)).foregroundStyle(CX.navy)

                    CXToneCard(tone: .mustard) {
                        VStack(alignment: .leading, spacing: 12) {
                            row("Patient", "\(caseItem.patientName), \(caseItem.patientAgeText), \(caseItem.patientSex)")
                            row("Chief complaint", "“\(caseItem.chiefComplaint)”")
                            row("Difficulty", caseItem.difficulty)
                            row(caseItem.userMade ? "Case time" : "Estimated time",
                                caseItem.userMade ? "\(caseItem.countdownMinutes) minutes" : "~\(caseItem.countdownMinutes) minutes")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text("You need to take history, examine the patient, do appropriate investigations, diagnose and treat the patient.")
                        .font(CX.body(14)).foregroundStyle(CX.navySoft)

                    if app.isPro && !sb.creditsActive {
                        Text("\(app.simulatorWeeklyRemaining) of \(AppState.maxSimulatorPerWeek) left this week")
                            .font(CX.label(12)).foregroundStyle(CX.navySoft)
                    } else if sb.creditsActive && (app.isPro || (!caseItem.isFree && (sb.credits?.paid ?? 0) > 0)) {
                        Label("Uses Credits as you play · \(sb.credits.map { creditString($0.total) } ?? "0") left",
                              systemImage: "sparkles")
                            .font(CX.label(12)).foregroundStyle(CX.navySoft)
                    }

                    Button {
                        startCase()
                    } label: {
                        HStack(spacing: 8) {
                            if store.busy { ProgressView().tint(CX.onCta) }
                            Text(store.busy ? "Preparing…" : "Start Simulation").font(CX.heading(18)).foregroundStyle(CX.onCta)
                            if !store.busy { Image(systemName: "arrow.right").foregroundStyle(CX.onCta) }
                        }.frame(maxWidth: .infinity).padding(.vertical, 4)
                    }.buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark)).disabled(store.busy || launching)
                }
                .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 30)
            }
        }
        .navigationTitle("Case").navigationBarTitleDisplayMode(.inline)
        // The tab bar would cover the Start Simulation button — hide it here.
        .hidesCortexTabBar()
        .sheet(isPresented: $showPro) { GoProSheet() }
        .outOfCreditsSheet()
        .alert("Weekly limit reached", isPresented: $showWeekLimit) { Button("OK") {} } message: {
            Text("You've reached this week's limit of \(AppState.maxSimulatorPerWeek) simulator cases. It resets at the start of next week.")
        }
        .alert("Continue this case?", isPresented: Binding(
            get: { resumeOffer != nil },
            set: { if !$0 { resumeOffer = nil } })) {
            Button("Continue") {
                if let p = resumeOffer {
                    Task {
                        await store.resume(caseItem, encounterId: p.encounterId,
                                           phase: SimPhase(rawValue: p.phase) ?? .history)
                        dismiss()
                    }
                }
                resumeOffer = nil
            }
            Button("Start over") {
                if let p = resumeOffer {
                    SimulatorStore.reportSetAside(encounterId: p.encounterId, case: caseItem,
                                                  reason: "start_over", phase: p.phase)
                }
                app.setSimInProgressAside()
                resumeOffer = nil
                startCase()   // nothing saved now → a normal new start
            }
            Button("Not now", role: .cancel) { resumeOffer = nil }
        } message: {
            Text("You left “\(caseItem.title)” part-way. Continue where you left off, or start over from the beginning.")
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(k.uppercased()).cxKicker(CX.ink.opacity(0.65), size: 10).frame(width: 120, alignment: .leading)
                .padding(.top, 3)
            Text(v).font(CX.body(15)).foregroundStyle(CX.ink)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Pro feature gate
private struct SimProGate: View {
    var onUnlock: () -> Void
    private let perks = [
        ("waveform", "Real-time AI patient conversations"),
        ("mic.fill", "Voice-based history taking"),
        ("stethoscope", "Clinical examination"),
        ("cross.case.fill", "Investigation ordering"),
        ("list.bullet.clipboard", "Diagnosis & treatment decisions"),
        ("chart.bar.fill", "Clinical performance scoring"),
        ("text.bubble.fill", "Post-case debriefing"),
    ]
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                VixClip(anim: .writing, size: 120, fallback: .idea).padding(.top, 8)
                Text("Simulator Cases").font(CX.title(28)).foregroundStyle(CX.navy)
                Text("A Curion Pro feature")
                    .font(CX.label(13)).foregroundStyle(CX.teal)
                Text("Practise a full clinical encounter with an AI patient you actually talk to — then get scored and debriefed.")
                    .font(CX.body(15)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                CXCard {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(perks, id: \.1) { icon, text in
                            HStack(spacing: 12) {
                                Image(systemName: icon).font(.system(size: 16)).foregroundStyle(CX.teal).frame(width: 24)
                                Text(text).font(CX.body(15)).foregroundStyle(CX.navy)
                                Spacer(minLength: 0)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { onUnlock() } label: {
                    Text("Unlock with Curion Pro").font(CX.heading(18)).foregroundStyle(CX.onCta)
                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                }.buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
            }
            .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 30)
        }
    }
}
