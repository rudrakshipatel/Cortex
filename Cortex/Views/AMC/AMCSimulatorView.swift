import SwiftUI

// =============================================================================
// AMC exam mode — the Simulator tab. Same layout as the normal tab (random case
// on top, section title, buckets, list page, detail page) but AMC stations only,
// grouped into the five AMC disciplines, then into specialties.
// =============================================================================

struct AMCSimulatorView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @ObservedObject var amc: AMCStore
    var coach: CoachTour? = nil
    /// A station to open straight away (Home's "See My Patient").
    var deepLink: Binding<AMCStation?> = .constant(nil)
    @State private var resumePrompt: AMCInProgress?
    @State private var resumeChecked = false

    var body: some View {
        NavigationStack {
            AppBackground {
                VStack(spacing: 0) {
                    TopBar()
                    content
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .environment(\.cxAnimationsLive, amc.session == nil)
            .navigationDestination(isPresented: Binding(
                get: { deepLink.wrappedValue != nil },
                set: { if !$0 { deepLink.wrappedValue = nil } })) {
                if let s = deepLink.wrappedValue { AMCStationDetail(station: s, amc: amc) }
            }
            .fullScreenCover(isPresented: Binding(
                get: { amc.session != nil },
                set: { if !$0 { amc.close() } })) {
                if let s = amc.session {
                    AMCStationView(session: s, onClose: { amc.close() })
                        .environmentObject(app).environmentObject(sb)
                        .trackScreen("AMC Station")
                }
            }
            .alert("Continue your station?", isPresented: Binding(
                get: { resumePrompt != nil }, set: { if !$0 { resumePrompt = nil } })) {
                Button("Continue") {
                    if let p = resumePrompt { Task { await amc.resume(p, typingOnly: !app.isPro) } }
                    resumePrompt = nil
                }
                Button("Cancel", role: .cancel) {
                    // Like simulator cases: Cancel sets the station aside for good.
                    if let p = resumePrompt { amc.discard(p) }
                    resumePrompt = nil
                }
            } message: {
                Text(resumeMessage)
            }
        }
        .task {
            if amc.stations.isEmpty { await amc.load() }
            checkResume()
        }
        .onChange(of: amc.stations.count) { _, _ in checkResume() }
        .onChange(of: amc.session == nil) { _, closed in if closed { resumeChecked = false } }
    }

    private var resumeMessage: String {
        guard let p = resumePrompt else { return "" }
        let s = amc.stations.first { $0.id == p.stationId }
        let where_ = p.reading ? "reading time" : (s?.tasks.indices.contains(p.taskIndex) == true ? s!.tasks[p.taskIndex].label : "the station")
        return "You paused “\(p.title)” at \(where_), \(p.remaining / 60):\(String(format: "%02d", p.remaining % 60)) left. Continue where you left off, or Cancel to set it aside — you won’t be asked about it again."
    }

    private func checkResume() {
        guard !resumeChecked, amc.session == nil, !amc.stations.isEmpty, let p = AMCInProgress.load() else { return }
        // Never on top of the app tour: ask once it's finished.
        if coach?.isActive == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { checkResume() }
            return
        }
        resumeChecked = true
        if amc.stations.contains(where: { $0.id == p.stationId }) { resumePrompt = p } else { AMCInProgress.clear() }
    }

    @ViewBuilder private var content: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AMCRandomStationCard(amc: amc).coachScrollID(.simFeatured)
                    SectionTitle(text: "AMC Stations")
                    Text("Real AMC-style stations: 2 minutes' reading, then 8 minutes of timed tasks. Marked like the AMC — domains, key steps and a global rating.")
                        .font(CX.body(14)).foregroundStyle(CX.navySoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if amc.loading && amc.stations.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                    } else if let err = amc.loadError, amc.stations.isEmpty {
                        EmptyStateCard(title: "Couldn't load", body: err)
                    } else {
                        ForEach(Array(AMCDiscipline.allCases.enumerated()), id: \.element) { idx, d in
                            AMCDisciplineCard(discipline: d, amc: amc, tone: idx)
                                .cxEntrance(delay: 0.05 * Double(idx))
                                .coachTargetIf(idx == 0, .simFirstBucket)
                                .coachScrollID(idx == 0 ? .simFirstBucket : nil)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 24)
            }
            .background {
                if let coach { CoachScrollProxy(tour: coach, proxy: proxy, owns: [.simFeatured, .simFirstBucket]) }
            }
        }
    }
}

// MARK: - Discipline bucket

private struct AMCDisciplineCard: View {
    let discipline: AMCDiscipline
    @ObservedObject var amc: AMCStore
    var tone: Int

    var body: some View {
        let stations = amc.stations.filter { $0.discipline == discipline }
        let card = AMCBucketCard(kicker: "AMC", title: discipline.label, stations: stations, amc: amc,
                                 sticker: discipline.stickerSpecialty, tone: tone)
        if stations.isEmpty {
            card
        } else {
            NavigationLink { AMCDisciplineList(discipline: discipline, amc: amc) } label: { card }
                .buttonStyle(PressStyle())
        }
    }
}

/// The coloured bucket: a discipline on the tab, a specialty inside it.
private struct AMCBucketCard: View {
    let kicker: String
    let title: String
    let stations: [AMCStation]
    @ObservedObject var amc: AMCStore
    let sticker: String
    var tone: Int

    var body: some View {
        let t = CXTone.at(tone)
        let count = stations.count
        let solved = stations.filter { amc.isSolved($0.id) }.count
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(kicker).cxKicker(t.sub, size: 10)
                    if count > 0 && solved == count {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 12)).foregroundStyle(t.text)
                    }
                }
                Text(title).font(CX.title(26)).foregroundStyle(t.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(count == 0 ? "Stations coming soon" : "\(count) station\(count == 1 ? "" : "s") · \(solved) practised")
                    .font(CX.body(14)).foregroundStyle(t.sub)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 4)
            CXBadge(actionIcon: count == 0 ? "clock" : "play.fill", tone: t, disc: false) {
                SpecialtySticker(specialty: sticker)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(t.fill, pattern: t.pattern, corner: 26)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 6)
        .rotationEffect(.degrees(CXTone.tilt(tone)))
        .opacity(count == 0 ? 0.75 : 1)
        .padding(.vertical, 2)
    }
}

/// One discipline (e.g. Medicine): "Random Case" on top, then its specialty
/// buckets in alphabetical order.
private struct AMCDisciplineList: View {
    let discipline: AMCDiscipline
    @ObservedObject var amc: AMCStore
    @EnvironmentObject var app: AppState
    @State private var showPro = false
    @State private var random: AMCStation?
    @State private var openRandom = false

    private var stations: [AMCStation] { amc.stations.filter { $0.discipline == discipline } }

    var body: some View {
        let stations = stations
        let open = stations.filter { amc.isUnlocked($0, isPro: app.isPro, freeCaseUsed: app.freeSimCaseUsed) }
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AMCRandomCaseCard(discipline: discipline, locked: open.isEmpty && !stations.isEmpty) {
                        if let id = AMCSpecialties.randomPick(open: open.map(\.id),
                                                              practised: Set(open.map(\.id).filter(amc.isSolved)),
                                                              last: random?.id) {
                            random = open.first { $0.id == id }
                            openRandom = true
                        } else if !stations.isEmpty {   // an empty discipline has nothing to unlock
                            showPro = true
                        }
                    }
                    .cxEntrance()
                    ForEach(Array(AMCSpecialties.buckets(discipline.rawValue, stationSpecialties: stations.map(\.specialty)).enumerated()),
                            id: \.element) { idx, name in
                        AMCSpecialtyCard(discipline: discipline, name: name,
                                         stations: stations.filter { $0.specialty == name }, amc: amc, tone: idx)
                            .cxEntrance(delay: 0.05 * Double(min(idx + 1, 6)))
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
        }
        .navigationTitle(discipline.label).navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.light, for: .navigationBar)
        .navigationDestination(isPresented: $openRandom) {
            if let random { AMCStationDetail(station: random, amc: amc) }
        }
        .sheet(isPresented: $showPro) { GoProSheet() }
    }
}

/// "Random Case" at the top of a discipline: the same look as the "Make Your Own
/// Cases" card on the normal Simulator tab.
private struct AMCRandomCaseCard: View {
    let discipline: AMCDiscipline
    var locked: Bool
    var action: () -> Void

    var body: some View {
        let t = CXTone.ink
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("ANY SPECIALTY").cxKicker(t.sub, size: 10)
                        if locked {
                            Label("PRO", systemImage: "lock.fill").font(CX.label(10))
                                .foregroundStyle(CX.inkFixed)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(CX.cream, in: Capsule())
                        }
                    }
                    Text("Random Case").font(CX.title(24)).foregroundStyle(t.text)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text("A surprise patient from any \(discipline.label) specialty.")
                        .font(CX.body(14)).foregroundStyle(t.sub)
                        .lineLimit(2, reservesSpace: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 4)
                CXBadge(actionIcon: locked ? "lock.fill" : "play.fill", tone: t, disc: true) {
                    Image(systemName: "shuffle").font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(CX.inkFixed)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cxTile(t.fill, pattern: t.pattern, corner: 26)
            .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 6)
            .rotationEffect(.degrees(0.8))
            .opacity(locked ? 0.93 : 1)
            .padding(.vertical, 2)
        }
        .buttonStyle(PressStyle())
    }
}

/// One specialty bucket inside a discipline.
private struct AMCSpecialtyCard: View {
    let discipline: AMCDiscipline
    let name: String
    let stations: [AMCStation]
    @ObservedObject var amc: AMCStore
    var tone: Int

    var body: some View {
        let card = AMCBucketCard(kicker: discipline.label.uppercased(), title: name, stations: stations, amc: amc,
                                 sticker: discipline.sticker(for: name), tone: tone)
        if stations.isEmpty {
            card
        } else {
            NavigationLink { AMCSpecialtyList(discipline: discipline, specialty: name, amc: amc) } label: { card }
                .buttonStyle(PressStyle())
        }
    }
}

/// The cases inside one specialty bucket.
private struct AMCSpecialtyList: View {
    let discipline: AMCDiscipline
    let specialty: String
    @ObservedObject var amc: AMCStore
    @EnvironmentObject var app: AppState
    @State private var showPro = false

    private var stations: [AMCStation] {
        amc.stations.filter { $0.discipline == discipline && $0.specialty == specialty }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(stations.count) station\(stations.count == 1 ? "" : "s") in \(specialty)")
                        .font(CX.label(12)).foregroundStyle(CX.navySoft)
                    ForEach(Array(stations.enumerated()), id: \.element.id) { idx, s in
                        let locked = !amc.isUnlocked(s, isPro: app.isPro, freeCaseUsed: app.freeSimCaseUsed)
                        Group {
                            if locked {
                                Button { showPro = true } label: { AMCStationRow(station: s, amc: amc, locked: true, tone: idx) }
                                    .buttonStyle(PressStyle())
                            } else {
                                NavigationLink { AMCStationDetail(station: s, amc: amc) } label: {
                                    AMCStationRow(station: s, amc: amc, locked: false, tone: idx)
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
        .toolbarColorScheme(.light, for: .navigationBar)
        .sheet(isPresented: $showPro) { GoProSheet() }
    }
}

private struct AMCStationRow: View {
    let station: AMCStation
    @ObservedObject var amc: AMCStore
    var locked: Bool
    var tone: Int

    var body: some View {
        let t = CXTone.at(tone)
        HStack(spacing: 14) {
            SpecialtySticker(specialty: station.discipline.sticker(for: station.specialty), size: 54)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("AMC STATION · \(station.timingLabel)").cxKicker(t.sub, size: 9).lineLimit(1)
                    if let best = amc.bestRating(station.id) {
                        Text("\(best)/7").font(CX.label(10)).foregroundStyle(t.text)
                    }
                    if locked {
                        Label("PRO", systemImage: "lock.fill").font(CX.label(9)).foregroundStyle(CX.inkFixed)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(CX.cream, in: Capsule())
                    }
                }
                Text(station.title).font(CX.title(19)).foregroundStyle(t.text).lineLimit(2)
                Text(station.focus.label).font(CX.body(13)).foregroundStyle(t.sub).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: locked ? "lock.fill" : "play.fill").font(.system(size: 15, weight: .bold))
                .foregroundStyle(t.discIcon).frame(width: 42, height: 42).background(Circle().fill(t.disc))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(t.fill, pattern: t.pattern, corner: 22)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 5)
        .rotationEffect(.degrees(CXTone.tilt(tone) * 0.6))
        .opacity(locked ? 0.93 : 1)
    }
}

// MARK: - Random station (hero card)

private struct AMCRandomStationCard: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var amc: AMCStore
    @State private var pick: AMCStation?
    @State private var showPro = false

    var body: some View {
        Group {
            if let s = pick {
                let locked = !amc.isUnlocked(s, isPro: app.isPro, freeCaseUsed: app.freeSimCaseUsed)
                CXCard(padding: 0) {
                    VStack(spacing: 0) {
                        ZStack(alignment: .top) {
                            CXTileBackground(color: CX.mustard, pattern: .hatch, corner: 0)
                            SimAvatarWebView(htmlName: s.avatarName, speaking: false)
                                .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                                .scaleEffect(1.18, anchor: .top).padding(.top, 8)
                                .allowsHitTesting(false)
                        }
                        .frame(height: 216).frame(maxWidth: .infinity).clipped()
                        .overlay(alignment: .topLeading) {
                            Text("RANDOM STATION").cxKicker(CX.cream, size: 10)
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .background(CX.inkFill, in: Capsule()).padding(12)
                        }
                        VStack(spacing: 14) {
                            AMCStationMeta(station: s)
                            VStack(spacing: 6) {
                                Text("AMC STATION · \(s.timingLabel)").cxKicker(CX.orange, size: 12)
                                Text(s.title).font(CX.title(24)).foregroundStyle(CX.navy).multilineTextAlignment(.center)
                            }
                            if locked {
                                Button { showPro = true } label: {
                                    HStack(spacing: 10) { Image(systemName: "lock.fill"); Text("Unlock with Pro") }
                                        .font(CX.heading(18)).foregroundStyle(.white)
                                }
                                .buttonStyle(PushButtonStyle(face: CX.inkSoft, lip: CX.inkFill))
                                .coachTarget(.simFeatured)
                            } else {
                                NavigationLink { AMCStationDetail(station: s, amc: amc) } label: {
                                    HStack(spacing: 10) { Image(systemName: "play.fill"); Text("See My Patient") }
                                        .font(CX.heading(18)).foregroundStyle(CX.onCta)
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
                        Label("RANDOM STATION", systemImage: "shuffle").cxKicker(CX.orange, size: 12)
                        Text(amc.loading ? "Loading stations…" : "Published AMC stations will appear here.")
                            .font(CX.body(15)).foregroundStyle(CX.navySoft)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .coachTarget(.simFeatured)
            }
        }
        .onAppear { roll() }
        .onChange(of: amc.stations.count) { _, _ in roll() }
        .onChange(of: amc.homeFeaturedId) { _, _ in roll() }
        .sheet(isPresented: $showPro) { GoProSheet() }
    }

    private func roll() {
        if let p = pick, amc.stations.contains(where: { $0.id == p.id }), p.id != amc.homeFeaturedId { return }
        pick = amc.stations.filter { $0.id != amc.homeFeaturedId }.randomElement() ?? amc.stations.first
    }
}

/// Discipline + main focus row used on the station cards.
struct AMCStationMeta: View {
    let station: AMCStation
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Discipline").font(CX.label(12)).foregroundStyle(CX.navySoft)
                Text(station.discipline.label).font(CX.heading(18)).foregroundStyle(CX.navy)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text("Main focus").font(CX.label(12)).foregroundStyle(CX.navySoft)
                Text(station.focus.label.uppercased()).font(CX.label(11)).foregroundStyle(CX.navy)
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(CX.gold.opacity(0.25), in: Capsule())
            }
        }
    }
}

// MARK: - Station detail

struct AMCStationDetail: View {
    let station: AMCStation
    @ObservedObject var amc: AMCStore
    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @Environment(\.dismiss) private var dismiss
    @State private var showPro = false
    @State private var showWeekLimit = false
    @State private var launching = false

    private func startStation() {
        guard !launching, !amc.starting else { return }
        // Exam mode is Pro, except the free station (a free player's one free
        // case in the app, typing only). Pro players use credits like the simulator.
        let freeRun = !app.isPro && station.isFree
        #if DEBUG
        let demo = AMCDemo.on
        #else
        let demo = false
        #endif
        if demo {
            // Local preview: no Pro / credit / weekly checks.
        } else if !app.isPro {
            guard freeRun, !app.freeSimCaseUsed else { showPro = true; return }
        } else if sb.creditsActive {
            guard sb.canStartSimCase else { sb.outOfCredits = true; return }
        } else {
            guard app.canStartSimulatorThisWeek else { showWeekLimit = true; return }
        }
        launching = true
        Task {
            defer { launching = false }
            let ok = await amc.start(station, typingOnly: freeRun)
            if !ok { showPro = true; return }
            if amc.session != nil {
                // Opening the free station uses up the one free case (simulator too).
                if freeRun && !demo { app.markFreeSimCaseUsed() }
                if !demo && app.isPro && !sb.creditsActive { app.recordSimulatorStart() }
                await amc.loadAttempts()
                dismiss()
            }
        }
    }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        SimBubble(size: 200)
                        SimAvatarWebView(htmlName: station.avatarName, speaking: false)
                            .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                            .padding(.vertical, 8).allowsHitTesting(false)
                    }
                    .frame(height: 216).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Text("AMC STATION · \(station.discipline.label.uppercased())").cxKicker(CX.orange, size: 11)
                    Text(station.title).font(CX.title(26)).foregroundStyle(CX.navy)

                    CXToneCard(tone: .mustard) {
                        VStack(alignment: .leading, spacing: 12) {
                            row("Main focus", station.focus.label)
                            row("Reading time", "\(station.readingSeconds / 60) minutes")
                            row("Station", "\(station.totalSeconds / 60) minutes · \(station.tasks.count) task\(station.tasks.count == 1 ? "" : "s")")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("YOUR TASKS").cxKicker(CX.ink.opacity(0.65), size: 11)
                        ForEach(Array(station.tasks.enumerated()), id: \.element.id) { i, t in
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(i + 1)").font(CX.label(13)).foregroundStyle(CX.cream)
                                    .frame(width: 24, height: 24).background(Circle().fill(CX.inkFill))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.instruction.isEmpty ? t.label : t.instruction)
                                        .font(CX.body(15)).foregroundStyle(CX.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("\(t.minutesText) · \(t.talksTo == .patient ? "to the patient" : "to the examiner")")
                                        .font(CX.label(12)).foregroundStyle(CX.muted)
                                }
                            }
                        }
                    }

                    Text(!app.isPro && station.isFree
                         ? "You'll get 2 minutes' reading time first. Each task has a set time — the bell moves you on, or tap Next when you're done. This free station is typed: type your questions and answers (talking to the patient is part of Curion Pro). It's your one free case — once you open it, it's used up."
                         : "You'll get 2 minutes' reading time first. Each task has a set time — the bell moves you on, or tap Next when you're done. Speaking is recommended; you can also type (no extra time).")
                        .font(CX.body(14)).foregroundStyle(CX.navySoft)
                        .fixedSize(horizontal: false, vertical: true)

                    if let err = amc.startError {
                        Text(err).font(CX.label(13)).foregroundStyle(CX.red)
                    }

                    Button { startStation() } label: {
                        HStack(spacing: 8) {
                            if amc.starting || launching { ProgressView().tint(CX.onCta) }
                            Text(amc.starting || launching ? "Preparing…" : "Start Station").font(CX.heading(18)).foregroundStyle(CX.onCta)
                            if !(amc.starting || launching) { Image(systemName: "arrow.right").foregroundStyle(CX.onCta) }
                        }.frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
                    .disabled(amc.starting || launching)
                }
                .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 30)
            }
        }
        .navigationTitle("Station").navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.light, for: .navigationBar)
        .hidesCortexTabBar()
        .sheet(isPresented: $showPro) { GoProSheet() }
        .outOfCreditsSheet()
        .alert("Weekly limit reached", isPresented: $showWeekLimit) { Button("OK") {} } message: {
            Text("You've reached this week's limit of \(AppState.maxSimulatorPerWeek) cases. It resets at the start of next week.")
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(k.uppercased()).cxKicker(CX.ink.opacity(0.65), size: 10).frame(width: 120, alignment: .leading).padding(.top, 3)
            Text(v).font(CX.body(15)).foregroundStyle(CX.ink)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Home card (exam mode)

/// Home's patient card in exam mode: a random AMC station.
struct AMCHomePatientCard: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var amc: AMCStore
    var onSeePatient: (AMCStation) -> Void
    @State private var pick: AMCStation?
    @State private var showPro = false

    var body: some View {
        Group {
            if let s = pick {
                let locked = !amc.isUnlocked(s, isPro: app.isPro, freeCaseUsed: app.freeSimCaseUsed)
                CXCard(padding: 0) {
                    VStack(spacing: 0) {
                        CX.bgTop
                            .frame(height: 236).frame(maxWidth: .infinity)
                            .overlay { SimBubble(size: 200) }
                            .overlay {
                                SimAvatarWebView(htmlName: s.avatarName, speaking: false)
                                    .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                                    .padding(.vertical, 18).allowsHitTesting(false)
                            }
                            .clipped()
                        VStack(spacing: 14) {
                            AMCStationMeta(station: s)
                            VStack(spacing: 6) {
                                Text("AMC STATION · \(s.timingLabel)").cxKicker(CX.orange, size: 12)
                                Text(s.title).font(CX.title(24)).foregroundStyle(CX.navy).multilineTextAlignment(.center)
                            }
                            Button { if locked { showPro = true } else { onSeePatient(s) } } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: locked ? "lock.fill" : "stethoscope")
                                    Text("See My Patient")
                                    Image(systemName: "arrow.right")
                                }.font(CX.heading(18)).foregroundStyle(CX.onCta)
                            }
                            .buttonStyle(PushButtonStyle(face: CX.inkFill, lip: CX.inkFill))
                        }
                        .padding(18)
                        .coachTarget(.homePatient)
                        .coachScrollID(.homePatient)
                    }
                }
            } else if amc.loading || (amc.stations.isEmpty && amc.loadError == nil) {
                CXCard { ProgressView().tint(CX.ink).frame(maxWidth: .infinity).frame(height: 300) }
                    .coachTarget(.homePatient)
            } else {
                EmptyStateCard(title: "No AMC stations yet", body: amc.loadError ?? "Published AMC stations will appear here.")
                    .coachTarget(.homePatient)
            }
        }
        .task { if amc.stations.isEmpty && !amc.loading { await amc.load() }; choose() }
        .onChange(of: amc.stations.count) { _, _ in choose() }
        .onChange(of: app.isPro) { _, _ in pick = nil; choose() }
        .sheet(isPresented: $showPro) { GoProSheet() }
    }

    private func choose() {
        defer { amc.homeFeaturedId = pick?.id }
        if let p = pick, amc.stations.contains(where: { $0.id == p.id }) { return }
        pick = amc.stations.randomElement()
    }
}
