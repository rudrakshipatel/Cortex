import SwiftUI

// MARK: - Random case card (surprise unsolved case)
/// A single "RANDOM CASE" card: a surprise unsolved clinical case that costs
/// Self-contained — it picks its own case, presents it through
/// its own cover, and re-rolls once the case is dismissed. Sits at the top of
/// the Practice and Simulator tabs.
struct RandomCaseCard: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ContentStore
    @State private var randomCase: ClinicalCase?
    @State private var active: ClinicalCase?

    var body: some View {
        Group {
            if let c = randomCase {
                CaseHeroCard(clinicalCase: c, skill: app.skill,
                             costsEnergy: true, kicker: "RANDOM CASE", solveTitle: "Solve the case",
                             showTeaser: false) {
                    active = c
                }
            } else {
                CXCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("RANDOM CASE", systemImage: "shuffle").cxKicker(CX.orange, size: 12)
                        Text(store.clinicalCases.isEmpty ? "Add practice cases to enable this."
                                        : "You've solved every practice case! 🎉 New ones will appear here.")
                            .font(CX.body(15)).foregroundStyle(CX.navySoft).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { ensureRandom() }
        // Re-roll on the way back so a case that was just solved isn't offered again.
        .fullScreenCover(item: $active, onDismiss: { app.surfaceQueuedSetback(); ensureRandom() }) { c in
            CaseFlow(clinicalCase: c)
        }
    }

    /// Keeps `randomCase` holding a valid unsolved case to preview & play, stable
    /// until it's solved. Only ever picks cases the user hasn't already solved;
    /// solved cases never reappear.
    private func ensureRandom() {
        let available = store.clinicalCases.filter { app.availableForRandom($0.id) }
        if let c = randomCase, available.contains(where: { $0.id == c.id }) { return }
        randomCase = available.randomElement()
    }
}

// MARK: - Practice Cases tab (Clinical)
struct PracticeView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ContentStore
    /// The guided tour (from MainTabView) — used to auto-scroll the spotlight
    /// target into view. Optional so the view still builds in isolation.
    var coach: CoachTour? = nil
    @State private var active: ClinicalCase?
    /// The case each specialty is currently offering: a random one the player
    /// hasn't solved. Held in state so the card doesn't re-roll as it redraws;
    /// re-rolled once the offered case is solved.
    @State private var picks: [String: UUID] = [:]

    /// The case collection as specialty buckets, sorted alphabetically by name so
    /// the cards always sit in the same fixed order regardless of load order.
    private var specialties: [(name: String, cases: [ClinicalCase])] {
        var byName: [String: [ClinicalCase]] = [:]
        for c in store.clinicalCases {
            byName[c.specialty, default: []].append(c)
        }
        return byName.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (name: $0, cases: byName[$0] ?? []) }
    }

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                TopBar()
                ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        RandomCaseCard()
                        SectionTitle(text: "Clinical Cases")
                        Text("Your permanent collection - browse and solve anytime.")
                            .font(CX.body(14)).foregroundStyle(CX.navySoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if store.clinicalCases.isEmpty {
                            EmptyStateCard(title: "No clinical cases yet",
                                           body: "The permanent case collection appears here to browse and solve anytime.")
                        } else {
                            ForEach(Array(specialties.enumerated()), id: \.element.name) { idx, sp in
                                if let next = offered(sp) {
                                    DepartmentCard(dept: caseDept(next, specialtyEmoji(next.specialty)),
                                                   allSolved: allSolved(sp), tone: idx) { launch(next) }
                                        .cxEntrance(delay: 0.05 * Double(min(idx, 6)))
                                        .coachTargetIf(idx == 0, .practiceFirstBucket)
                                        .coachScrollID(idx == 0 ? .practiceFirstBucket : nil)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 24)
                }
                .background {
                    if let coach { CoachScrollProxy(tour: coach, proxy: proxy, owns: [.practiceFirstBucket]) }
                }
                }
            }
        }
        // Re-roll on the way back so a case that was just solved isn't offered again.
        .fullScreenCover(item: $active, onDismiss: { app.surfaceQueuedSetback(); roll() }) { c in CaseFlow(clinicalCase: c) }
        .onAppear { app.refreshForNewDay(); roll() }
    }

    private func allSolved(_ sp: (name: String, cases: [ClinicalCase])) -> Bool {
        !sp.cases.isEmpty && sp.cases.allSatisfy { app.isCaseSolved($0.id) }
    }

    /// What a specialty can offer: the cases still unsolved, or — once they're
    /// all solved — any of them, to practise again.
    private func pool(_ sp: (name: String, cases: [ClinicalCase])) -> [ClinicalCase] {
        let unsolved = sp.cases.filter { !app.isCaseSolved($0.id) }
        return unsolved.isEmpty ? sp.cases : unsolved
    }

    /// The case a specialty is showing: whatever was rolled for it, else the
    /// first of its pool until `roll()` runs.
    private func offered(_ sp: (name: String, cases: [ClinicalCase])) -> ClinicalCase? {
        if let id = picks[sp.name], let c = sp.cases.first(where: { $0.id == id }), pool(sp).contains(where: { $0.id == id }) {
            return c
        }
        return pool(sp).first
    }

    /// Give each specialty a random case from its pool, keeping any pick that's
    /// still valid so cards don't shuffle underfoot.
    private func roll() {
        for sp in specialties {
            let p = pool(sp)
            if let id = picks[sp.name], p.contains(where: { $0.id == id }) { continue }
            picks[sp.name] = p.randomElement()?.id
        }
    }

    private func launch(_ c: ClinicalCase) {
        active = c
    }
}

/// Wraps a clinical case as a card model.
func caseDept(_ c: ClinicalCase, _ emoji: String) -> Department {
    Department(name: c.specialty, emoji: emoji,
               teaser: "\(c.patientName), \(c.age), \(c.chiefComplaint)", caseRef: c)
}

/// A specialty-appropriate emoji for a Practice department card (heart for
/// cardiology, eye for ophthalmology, …). Falls back to the stethoscope when
/// the specialty isn't recognised.
func specialtyEmoji(_ specialty: String) -> String {
    let s = specialty.lowercased()
    func any(_ keys: [String]) -> Bool { keys.contains { s.contains($0) } }
    if any(["cardio", "heart", "cardiac"])                                 { return "🫀" }
    if any(["neuro", "nervous", "stroke"])                                 { return "🧠" }
    if any(["psychiat", "mental", "psych"])                                { return "💭" }
    if any(["ophthal", "eye", "optic", "vision", "retina"])                { return "👁️" }
    if any(["pulmon", "respir", "lung", "chest"])                          { return "🫁" }
    if any(["nephro", "renal", "kidney"])                                  { return "🫘" }
    if any(["gastro", "hepat", "liver", "digest", "bowel", "stomach", "gi"]) { return "🩺" }
    if any(["ortho", "bone", "fracture", "joint", "musculo", "spine"])     { return "🦴" }
    if any(["rheumat", "arthrit", "autoimmun"])                            { return "🦵" }
    if any(["derm", "skin"])                                               { return "🧪" }
    if any(["endocrin", "diabet", "thyroid", "hormone"])                   { return "🧬" }
    if any(["hematol", "haematol", "blood"])                               { return "🩸" }
    if any(["oncol", "cancer", "tumor", "tumour"])                         { return "🧬" }
    if any(["infect", "microb", "viral", "bacter", "trop"])                { return "🦠" }
    if any(["ent", "otolar", "otorhino", "ear", "nose", "throat"])         { return "👂" }
    if any(["urol", "bladder", "urinary", "prostate"])                     { return "💧" }
    if any(["obstet", "gynec", "gynaec", "pregnan", "maternal"])           { return "🤰🏻" }
    if any(["pediatr", "paediatr", "child", "neonat"])                     { return "👶🏻" }
    if any(["emergen", "trauma", "critical", "icu", "resus"])              { return "🚑" }
    if any(["immun", "allerg"])                                            { return "🤧" }
    if any(["dental", "dent", "oral"])                                     { return "🦷" }
    return "🩺"
}

// MARK: - Shared empty state
struct EmptyStateCard: View {
    let title: String
    let body_: String
    init(title: String, body: String) { self.title = title; self.body_ = body }
    var body: some View {
        CXCard {
            VStack(spacing: 8) {
                VixClip(anim: .wave, size: 96, fallback: .idle)
                Text(title).font(CX.heading(18)).foregroundStyle(CX.navy)
                Text(body_).font(CX.body(14)).foregroundStyle(CX.navySoft)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
        }
    }
}

// MARK: - Case card (mystery patient)
/// A coloured print card: kicker, serif specialty, teaser, and the specialty
/// illustration in a white disc with a play button tucked in. Cards rotate
/// through the Curion tones and sit at a slight hand-placed tilt.
struct DepartmentCard: View {
    let dept: Department
    var solved: Bool = false
    /// Every case in this specialty is solved: the card says so, and playing it
    /// replays one for practice.
    var allSolved: Bool = false
    /// Position in the list — picks the card's colour/pattern and tilt.
    var tone: Int? = nil
    var onPlay: () -> Void

    var body: some View {
        let i = tone ?? CXTone.index(for: dept.name)
        let t = CXTone.at(i)
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(allSolved ? "ALL SOLVED · TAP TO PRACTISE AGAIN" : "CLINICAL CASE")
                        .cxKicker(t.sub, size: 10)
                    if solved || allSolved {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 12)).foregroundStyle(t.text)
                    }
                }
                Text(dept.name).font(CX.title(26)).foregroundStyle(t.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(dept.teaser).font(CX.body(14)).foregroundStyle(t.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: onPlay) {
                CXBadge(tone: t) { Text(dept.emoji).font(.system(size: 30)) }
            }
            .buttonStyle(PressStyle())
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(t.fill, pattern: t.pattern, corner: 26)
        .shadow(color: CX.ink.opacity(0.12), radius: 10, y: 6)
        .rotationEffect(.degrees(CXTone.tilt(i)))
        .opacity(allSolved ? 0.92 : 1)
        .padding(.vertical, 2)
    }
}

// MARK: - Leagues tab (XP ranking among individuals)

// MARK: - Leagues tab (weekly XP leaderboard)

struct LeaguesView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ContentStore
    @State private var active: ClinicalCase?
    @State private var randomCase: ClinicalCase?
    @State private var showLearnMore = false

    private var tierColor: Color { app.league.color }

    /// The real players in the user's weekly league room (≤30), loaded from the
    /// server and ranked by XP earned this week.
    @State private var board: [LeagueEntry] = []
    @State private var loadingLeague = false
    @State private var promotion: LeagueReward?
    private var myEntry: LeagueEntry? { board.first { $0.isYou } }

    /// Promote based on last week's finish (if the week rolled over), then join /
    /// refresh this week's league room and pull its real members.
    private func refreshLeague() async {
        await processLeagueRollover()
        let week = AppState.gmtWeek()
        if app.qualifiedForLeague {
            await SupabaseService.shared.reportLeague(
                week: week, kind: app.league.name, weeklyXP: app.weeklyXP,
                totalXP: app.lifetimeXP, trophies: app.gold, username: app.displayName)
        }
        let members = await SupabaseService.shared.fetchLeague(week: week)
        var entries = Seed.leagueEntries(from: members, youId: SupabaseService.shared.userId)
        // Always surface the leaderboard for a qualified player, even with just a
        // handful of people in the room (or before the server room has propagated):
        // if our own row isn't in the fetched members yet, add it so the board is
        // never blank just because fewer than a full room of 30 have joined.
        if app.qualifiedForLeague, !entries.contains(where: { $0.isYou }) {
            entries.append(makeSelfEntry(rank: entries.count + 1))
        }
        board = entries
        loadingLeague = false
    }

    /// A leaderboard row for the current player, built from local state — used as
    /// a fallback so the league always shows the user when the server room is
    /// empty or hasn't included them yet.
    /// How this week's room splits at the reset — a third up, a third down,
    /// taken from the number of players actually in the room.
    private var zones: LeagueZones { LeagueZones(size: board.count) }

    private func makeSelfEntry(rank: Int) -> LeagueEntry {
        var e = LeagueEntry(name: app.displayName, weeklyXP: app.weeklyXP,
                            totalXP: app.lifetimeXP, trophies: app.gold, isYou: true)
        e.rank = rank
        e.avatarTint = CX.orange
        return e
    }

    /// On the first visit of a new league week, look up last week's final rank;
    /// if the player finished in the promotion zone, promote them a tier and
    /// award rank-/tier-scaled coins + XP.
    private func processLeagueRollover() async {
        let week = AppState.gmtWeek()
        guard week > app.lastLeagueResultWeek else { return }
        let prevWeek = week - 1
        let members = await SupabaseService.shared.fetchLeague(week: prevWeek)
        if let me = members.first(where: { $0.player_id == SupabaseService.shared.userId }) {
            // Zones are a third of the room the player actually finished in.
            let size = members.count
            if let reward = app.applyLeagueResult(rank: me.rank, groupSize: size) {
                promotion = reward                              // promoted → celebrate
            } else if let setback = app.applyLeagueDemotion(rank: me.rank, groupSize: size) {
                app.pendingSetback = setback                    // demoted → commiserate
            }
        }
        app.markLeagueResultProcessed(week: week)
    }

    var body: some View {
        ZStack {
            CX.appBackground.ignoresSafeArea()
            PaperGrain().ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 0) {
                TopBar()
                if app.qualifiedForLeague { qualifiedBody } else { notQualifiedBody }
            }
        }
        .fullScreenCover(item: $active, onDismiss: { app.surfaceQueuedSetback(); ensureRandom() }) { c in
            CaseFlow(clinicalCase: c, consumesLife: true)
        }
        .sheet(isPresented: $showLearnMore) { LeagueInfoSheet().trackScreen("League Info") }
        .alert("Promoted! 🎉", isPresented: Binding(get: { promotion != nil }, set: { if !$0 { promotion = nil } })) {
            Button("Awesome") { promotion = nil }
        } message: {
            if let r = promotion {
                Text("You finished #\(r.rank) and moved up to the \(r.league.name) League.\n\n+\(r.xp) score")
            }
        }
        .onAppear { app.refreshForNewDay(); ensureRandom(); loadingLeague = board.isEmpty }
        .task {
            await SupabaseService.shared.submitScore(
                playerId: app.leaderboardId, username: app.displayName, xp: app.lifetimeXP)
            await refreshLeague()
        }
    }

    // MARK: Not-qualified (themed tier intro)

    private var notQualifiedBody: some View {
        let need = max(0, AppState.casesToQualify - app.leagueCasesThisWeek)
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                VStack(spacing: 16) {
                    tierBadge.padding(.top, 8)
                    Text("\(app.league.name) League").font(CX.title(34)).foregroundStyle(CX.navy)
                    Text(app.league.subtitle).font(CX.heading(17)).foregroundStyle(CX.navySoft)
                        .multilineTextAlignment(.center)
                }
                .coachTarget(.leagueBadge)

                Image(systemName: "lock.fill").font(.system(size: 30)).foregroundStyle(CX.navySoft).padding(.top, 8)

                Text("Find your own rank in this week's league")
                    .font(CX.title(24)).foregroundStyle(CX.navy).multilineTextAlignment(.center)
                Text("You need to complete at least \(need) case\(need == 1 ? "" : "s").")
                    .font(CX.body(16)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)

                Button { solveCase() } label: {
                    HStack(spacing: 10) {
                        Text("Solve a Case").font(CX.heading(18)).foregroundStyle(.white)
                        Image(systemName: "arrow.right").foregroundStyle(.white)
                    }.frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
                .padding(.top, 4)

                inviteCard
                learnMoreButton
            }
            .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 24)
        }
    }

    private var tierBadge: some View {
        ZStack {
            // Slow ripples ringing out from the tier disc.
            TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate
                ZStack {
                    ForEach(0..<3, id: \.self) { i in
                        let ph = (t * 0.3 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                        Circle().stroke(tierColor.opacity(0.5 * (1 - ph)), lineWidth: 1.5)
                            .frame(width: 112 + 60 * ph, height: 112 + 60 * ph)
                    }
                }
            }
            .frame(width: 172, height: 172)
            Circle().fill(tierColor)
                .overlay(CXPattern(kind: .ripples, color: .white, opacity: 0.18, fadeFrom: .topTrailing).clipShape(Circle()))
                .frame(width: 112, height: 112)
                .shadow(color: tierColor.opacity(0.35), radius: 12, y: 6)
            Image(systemName: app.league.icon).font(.system(size: 50)).foregroundStyle(.white)
        }
    }

    // MARK: Qualified (leaderboard)

    private var qualifiedBody: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                // League header
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: app.league.icon).foregroundStyle(tierColor)
                        Text("\(app.league.name) League").font(CX.title(22)).foregroundStyle(CX.navy)
                    }
                    Text(zones.movesPlayers
                         ? "Top \(zones.promote) advance · resets in \(app.leagueDaysLeft) day\(app.leagueDaysLeft == 1 ? "" : "s")"
                         : "Needs \(Seed.leagueMinPlayers) players to promote · resets in \(app.leagueDaysLeft) day\(app.leagueDaysLeft == 1 ? "" : "s")")
                        .font(CX.label(13)).foregroundStyle(CX.navySoft)
                }
                .padding(.top, 4)
                .coachTarget(.leagueBadge)

                if board.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView().tint(tierColor)
                        Text(loadingLeague ? "Loading your league…" : "Waiting for competitors to join…")
                            .font(CX.body(14)).foregroundStyle(CX.navySoft)
                    }.padding(.vertical, 40)
                } else {
                    ForEach(Array(board.enumerated()), id: \.element.id) { idx, entry in
                        // Thirds: the line above the safe zone, and the one above
                        // the drop zone. Hidden in rooms too small to move anyone.
                        if zones.movesPlayers && idx == zones.promote {
                            zoneDivider("PROMOTION ZONE — top \(zones.promote) move up", color: CX.teal)
                        }
                        if zones.movesPlayers && idx == zones.safeThrough {
                            zoneDivider("DEMOTION ZONE — bottom \(zones.demote) move down", color: CX.red)
                        }
                        leagueRow(entry)
                    }
                }

                inviteCard.padding(.top, 6)
                learnMoreButton
            }
            .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 90)
        }
        .safeAreaInset(edge: .bottom) {
            if let me = myEntry { pinnedRow(me) }
        }
    }

    private func zoneDivider(_ text: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.up").font(.system(size: 12, weight: .bold))
            Text(text).font(CX.label(13))
            Image(systemName: "chevron.up").font(.system(size: 12, weight: .bold))
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private func leagueRow(_ e: LeagueEntry) -> some View {
        HStack(spacing: 12) {
            Text("\(e.rank)").font(CX.heading(18)).foregroundStyle(rankColor(e.rank))
                .frame(width: 26, alignment: .center)
            avatar(e.avatarTint)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).font(CX.heading(16)).foregroundStyle(CX.navy).lineLimit(1)
                if e.trophies > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "trophy.fill").font(.system(size: 11)).foregroundStyle(CX.gold)
                        Text("\(e.trophies)").font(CX.label(11)).foregroundStyle(CX.navySoft)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text("+\(e.weeklyXP)").font(CX.heading(17)).foregroundStyle(CX.navy)
                Text("\(e.totalXP)").font(CX.label(12)).foregroundStyle(CX.teal)
            }
        }
        .padding(14)
        .background(rowBackground(e), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(e.isYou ? CX.orange : rowStroke(e.rank), lineWidth: e.isYou ? 2.5 : 1.5))
    }

    /// The sticky "you" row pinned above the tab bar.
    private func pinnedRow(_ e: LeagueEntry) -> some View {
        HStack(spacing: 12) {
            Text("\(e.rank)").font(CX.heading(18)).foregroundStyle(CX.navy).frame(width: 26)
            avatar(CX.orange)
            Text(e.name).font(CX.heading(16)).foregroundStyle(CX.navy).lineLimit(1)
            Spacer()
            Text("+\(e.weeklyXP)").font(CX.heading(17)).foregroundStyle(CX.teal)
        }
        .padding(14)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.orange, lineWidth: 2.5))
        .padding(.horizontal, 18).padding(.bottom, 6)
    }

    private func avatar(_ tint: Color) -> some View {
        ZStack {
            Circle().fill(tint.opacity(0.18)).frame(width: 38, height: 38)
            Image(systemName: "pawprint.fill").font(.system(size: 18)).foregroundStyle(tint)
        }
    }

    private func rankColor(_ rank: Int) -> Color {
        switch rank {
        case 1: return CX.gold
        case 2: return Color(hex: 0xB8C2CC)
        case 3: return Color(hex: 0xCD8B5A)
        default: return CX.navySoft
        }
    }
    private func rowBackground(_ e: LeagueEntry) -> Color {
        if e.isYou { return CX.orange.opacity(0.10) }
        switch e.rank {
        case 1: return CX.gold.opacity(0.14)
        case 2: return Color(hex: 0xB8C2CC).opacity(0.16)
        case 3: return Color(hex: 0xCD8B5A).opacity(0.14)
        default: return CX.card
        }
    }
    private func rowStroke(_ rank: Int) -> Color { rank <= 3 ? rankColor(rank).opacity(0.5) : CX.hairline }

    // MARK: Shared pieces

    private var inviteCard: some View {
        ShareLink(item: "I've been climbing the weekly league on Curion - real clinical cases, real ranks. Join me and let's see who tops the leaderboard! 🦊🩺") {
            CXCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Invite your friends").font(CX.title(20)).foregroundStyle(CX.navy)
                        Text("Challenge them everyday with a clinical case.")
                            .font(CX.body(14)).foregroundStyle(CX.navySoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Image(systemName: "gift.fill").font(.system(size: 36)).foregroundStyle(CX.orange)
                }
            }
        }.buttonStyle(.plain)
    }

    private var learnMoreButton: some View {
        Button { showLearnMore = true } label: {
            Text("Learn more about Leagues").font(CX.heading(16)).foregroundStyle(CX.orange)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(CX.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        }.buttonStyle(PressStyle())
    }

    // MARK: Actions

    private func ensureRandom() {
        let unsolved = store.clinicalCases.filter { !app.isCaseSolved($0.id) }
        if let c = randomCase, unsolved.contains(where: { $0.id == c.id }) { return }
        randomCase = unsolved.randomElement() ?? store.clinicalCases.randomElement()
    }
    private func solveCase() {
        ensureRandom()
        active = randomCase
    }
}

/// Explains how the weekly league works + the full rank ladder.
struct LeagueInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var app: AppState
    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                HStack {
                    Text("How Leagues Work").font(CX.title(22)).foregroundStyle(CX.navy)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 26)).foregroundStyle(CX.navySoft)
                    }
                }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        CXCard {
                            VStack(alignment: .leading, spacing: 10) {
                                infoLine("person.3.fill", "Each league room holds up to \(Seed.leagueSize) real players - when one fills, the next players start a fresh room in the same league. Your rank is the score you earn from cases this week.")
                                infoLine("arrow.up.circle.fill", "Every week the top third of your room are promoted to the next league (Bronze → Silver → Gold → … → Diamond), the middle third stay, and the bottom third drop a league. A room needs at least \(Seed.leagueMinPlayers) players before anyone moves.")
                                infoLine("bolt.fill", "Promoted players earn a score bonus scaled by their finishing rank and the league they reach - the higher the league, the bigger the reward.")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text("THE LEAGUES").font(CX.label(13)).foregroundStyle(CX.navySoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(spacing: 0) {
                            ForEach(Array(League.allCases.reversed().enumerated()), id: \.element.rawValue) { idx, lg in
                                HStack(spacing: 12) {
                                    ZStack {
                                        Circle().fill(lg.color.opacity(0.18)).frame(width: 40, height: 40)
                                        Image(systemName: lg.icon).font(.system(size: 19)).foregroundStyle(lg.color)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(lg.name).font(CX.heading(16)).foregroundStyle(CX.navy)
                                        Text(lg == .diamond ? "Top league" : "League \(lg.tierLevel) of 10")
                                            .font(CX.body(13)).foregroundStyle(lg.color)
                                    }
                                    Spacer()
                                    if app.league == lg {
                                        Text("YOU").font(CX.label(11)).foregroundStyle(.white)
                                            .padding(.horizontal, 8).padding(.vertical, 3)
                                            .background(lg.color, in: Capsule())
                                    }
                                }.padding(.horizontal, 14).padding(.vertical, 12)
                                if idx < League.allCases.count - 1 { Divider().padding(.leading, 14) }
                            }
                        }
                        .background(CX.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(CX.hairline, lineWidth: 1.5))
                    }
                    .padding(.horizontal, 18).padding(.bottom, 28)
                }
            }
        }
    }
    private func infoLine(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(CX.teal).frame(width: 22)
            Text(text).font(CX.body(15)).foregroundStyle(CX.navySoft).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Me tab
struct MeView: View {
    @EnvironmentObject var app: AppState
    @State private var editingName = false
    @State private var draftName = ""
    @State private var confirmLogout = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteError: String?
    @State private var showSignIn = false
    @State private var infoPage: InfoPageKind?
    @State private var showPro = false
    @Environment(\.openURL) private var openURL

    /// The Me-page legal/help screens, presented as sheets.
    enum InfoPageKind: String, Identifiable {
        case terms, privacy, faqs, support
        var id: String { rawValue }
    }

    var body: some View {
        // A NavigationStack so the Insights button pushes its page inside the Me tab.
        NavigationStack {
        AppBackground {
            VStack(spacing: 0) {
                TopBar()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        titleRow.padding(.top, 4)
                        identityRow.padding(.top, 22)
                        levelCard.padding(.top, 28)
                        roadToNextLevel.padding(.top, 30)
                        NavigationLink { InsightsView() } label: { InsightsButton() }
                            .buttonStyle(PressStyle())
                            .padding(.top, 26)
                        settingsList.padding(.top, 30)
                        Text(CX.versionLabel).font(CX.label(12)).foregroundStyle(CX.navySoft)
                            .frame(maxWidth: .infinity).padding(.top, 22)
                    }
                    .padding(.horizontal, 20).padding(.bottom, 28)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(item: $infoPage) { page in
            switch page {
            case .terms:   TermsOfUseView().trackScreen("Terms of Use")
            case .privacy: PrivacyPolicyView().trackScreen("Privacy Policy")
            case .faqs:    FAQsView().trackScreen("FAQs")
            case .support: SupportView().trackScreen("Support")
            }
        }
        .alert("Edit Profile", isPresented: $editingName) {
            TextField("Username", text: $draftName)
            Button("Save") { saveName() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Shown on your profile and the global leaderboard.")
        }
        .confirmationDialog("Log out of Curion?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Log Out", role: .destructive) {
                // Save this account's progress, then sign out (returns to sign-in).
                Task { await app.unbindAccount(); SupabaseService.shared.signOutPlayer() }
            }
            Button("Stay Logged In", role: .cancel) {}
        } message: {
            Text(SupabaseService.shared.userEmail.map { "Signed in as \($0).\nYour progress is saved to your account - you'll need to sign in again to play." }
                 ?? "Your progress is saved to your account - you'll need to sign in again to play.")
        }
        .confirmationDialog("Delete your account?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Account", role: .destructive) {
                deleting = true
                Task {
                    do {
                        try await SupabaseService.shared.deleteAccount()
                        app.wipeAfterAccountDeletion()
                    } catch {
                        deleteError = (error as? LocalizedError)?.errorDescription ?? "Couldn't delete your account. Try again."
                    }
                    deleting = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes your account and all your progress, and can't be undone.")
        }
        .alert("Delete Account", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK") {}
        } message: { Text(deleteError ?? "") }
        .sheet(isPresented: $showSignIn) { EmailSignInSheet().trackScreen("Email Sign-in") }
        .sheet(isPresented: $showPro) { GoProSheet() }
        .overlay {
            if deleting {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView("Deleting…").padding(20).background(CX.paper, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    // MARK: Header

    /// Big serif "Profile" title with an outlined Edit pill (edits the name).
    private var titleRow: some View {
        HStack(alignment: .center) {
            Text("Profile").font(CX.serif(44, .bold)).foregroundStyle(CX.ink)
            Spacer()
            Button(action: editName) {
                Text("Edit").font(CX.heading(16)).foregroundStyle(CX.ink)
                    .padding(.horizontal, 20).padding(.vertical, 11)
                    .overlay(Capsule().stroke(CX.ink, lineWidth: 2))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
        }
    }

    /// Ink disc with the doctor and a mustard dot, then the name and a muted line.
    private var identityRow: some View {
        HStack(spacing: 18) {
            // Avatar: the first letter of the name, uppercase, in a dark circle.
            Text(initial)
                .font(CX.serif(46, .bold)).foregroundStyle(CX.cream)
                .frame(width: 88, height: 88)
                .background(Circle().fill(CX.ink))
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(CX.mustard).frame(width: 24, height: 24)
                        .overlay(Circle().stroke(CX.cream, lineWidth: 3))
                        .offset(x: 2, y: 2)
                }
            VStack(alignment: .leading, spacing: 6) {
                Text(app.displayName).font(CX.serif(32, .bold)).foregroundStyle(CX.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(identityLine).font(CX.body(14)).foregroundStyle(CX.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
    }

    /// First letter of the player's name, uppercased ("rudrakshi" → "R").
    private var initial: String {
        let name = app.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.first.map { String($0).uppercased() } ?? "?"
    }

    private var identityLine: String {
        var parts = ["Level \(app.level)", app.skill.name]
        if app.isPro { parts.append("Pro") }
        return parts.joined(separator: " · ")
    }

    private func editName() {
        draftName = app.displayName
        editingName = true
    }

    // MARK: Level card + numbers

    /// The hero card: a flat, slightly tilted tomato card — the level as a big
    /// number, a dot per level in the current rank, and what comes next.
    private var levelCard: some View {
        let inBand = (app.level - 1) % 10 + 1          // 1…10 within the current rank
        let next = app.skillProgress.next
        return VStack(alignment: .leading, spacing: 14) {
            Text("LEVEL").cxKicker(.white.opacity(0.85), size: 12)
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                Text("\(app.level)").font(CX.serif(64, .bold)).foregroundStyle(CX.cream)
                Text(app.skill.name).font(CX.heading(20)).foregroundStyle(CX.cream)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            HStack(spacing: 6) {
                ForEach(1...10, id: \.self) { n in
                    Circle()
                        .fill(n < inBand ? CX.cream.opacity(0.9) : .clear)
                        .overlay(Circle().stroke(CX.cream.opacity(n == inBand ? 1 : 0.55),
                                                 style: StrokeStyle(lineWidth: 2, dash: n == inBand ? [3, 3] : [])))
                        .frame(width: 20, height: 20)
                }
            }
            Text(next.map { "Ten levels in each rank. Keep solving cases to reach \($0.name)." }
                 ?? "You've reached the top rank. Keep the score climbing.")
                .font(CX.body(14)).foregroundStyle(CX.cream.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 22).padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(CX.tomato))
        .rotationEffect(.degrees(-1))
        .coachTarget(.levelCard)
    }

    /// "ROAD TO LEVEL n" — an outlined bar with a striped mustard fill.
    private var roadToNextLevel: some View {
        let p = app.levelProgress
        let frac = min(1.0, Double(p.into) / Double(max(p.needed, 1)))
        let left = max(0, p.needed - p.into)
        let perCase = max(1.0, app.averageScore)
        let cases = Int((Double(left) / perCase).rounded(.up))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("ROAD TO LEVEL \(app.level + 1)").cxKicker(CX.muted, size: 12)
                Spacer()
                Text("\(Int((frac * 100).rounded()))%").font(CX.label(15)).foregroundStyle(CX.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(CX.paper)
                    Capsule().fill(CX.mustard)
                        .overlay(CXPattern(kind: .hatch, color: CX.ink, opacity: 0.45, fadeFrom: .leading).clipShape(Capsule()))
                        .frame(width: max(22, geo.size.width * frac))
                        .padding(3)
                    Capsule().stroke(CX.ink, lineWidth: 2.5)
                }
            }
            .frame(height: 24)
            Text(app.casesFinished == 0
                 ? "\(left) score to go — solve your first case to start."
                 : "\(left) more score — about \(cases) case\(cases == 1 ? "" : "s") at your average.")
                .font(CX.body(14)).foregroundStyle(CX.muted)
        }
    }

    // MARK: Settings list

    /// A thick ink rule, then flat rows: label left, value + chevron right.
    private var settingsList: some View {
        VStack(spacing: 0) {
            Rectangle().fill(CX.ink).frame(height: 2.5)
            row("Name", value: app.displayName, action: editName)
            if SupabaseService.shared.isSignedIn {
                row("Account", value: SupabaseService.shared.userEmail ?? "Signed in", chevron: false)
            } else {
                row("Account", value: "Guest — sign in to save") { showSignIn = true }
            }
            Button { showPro = true } label: {
                rowBody("Plan") {
                    Text(app.isPro ? "Pro" : "Free").font(CX.label(14)).foregroundStyle(app.isPro ? .white : CX.ink)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Capsule().fill(app.isPro ? CX.ink : .clear))
                        .overlay(Capsule().stroke(CX.ink, lineWidth: 2))
                }
            }.buttonStyle(PressStyle())
            row("Terms of use") { openURL(CX.termsURL) }
            row("Privacy Policy") { openURL(CX.privacyURL) }
            row("FAQs") { infoPage = .faqs }
            row("Contact us") { infoPage = .support }
            row("Give feedback") { openURL(CX.feedbackURL) }
            if SupabaseService.shared.isSignedIn {
                row("Log out", tint: CX.tomato, chevron: false) { confirmLogout = true }
                row("Delete account", tint: CX.tomato, chevron: false, last: true) { confirmDelete = true }
            }
        }
    }

    private func row(_ title: String, value: String? = nil, tint: Color = CX.ink, chevron: Bool = true,
                     last: Bool = false, action: (() -> Void)? = nil) -> some View {
        let content = rowBody(title, tint: tint, last: last) {
            HStack(spacing: 12) {
                if let value {
                    Text(value).font(CX.body(16)).foregroundStyle(CX.muted).lineLimit(1).truncationMode(.middle)
                }
                if chevron && action != nil {
                    Image(systemName: "chevron.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.ink)
                }
            }
        }
        return Group {
            if let action { Button(action: action) { content }.buttonStyle(PressStyle()) } else { content }
        }
    }

    private func rowBody<Trailing: View>(_ title: String, tint: Color = CX.ink, last: Bool = false,
                                         @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Text(title).font(CX.heading(17)).foregroundStyle(tint)
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.vertical, 19)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(CX.hairline).frame(height: 1) } }
    }

    private func saveName() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        app.displayName = String(name.prefix(40))
        // Push the new name to the leaderboard right away.
        Task { await SupabaseService.shared.submitScore(
            playerId: app.leaderboardId, username: app.displayName, xp: app.lifetimeXP) }
    }

}

// MARK: - Trophy detail sheet (tap "DETAILS ›")
struct TrophyDetailSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    private static let bronzeColor = Color(hex: 0xCD8B5A)
    private func tierColor(_ tier: Int) -> Color {
        switch tier { case 3: return CX.gold; case 2: return CX.teal; case 1: return Self.bronzeColor
        default: return CX.navySoft }
    }
    private func tierName(_ tier: Int) -> String {
        switch tier { case 3: return "Gold"; case 2: return "Silver"; case 1: return "Bronze"; default: return "—" }
    }

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                HStack {
                    Text("Specialty Trophies").font(CX.title(24)).foregroundStyle(CX.navy)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 26)).foregroundStyle(CX.navySoft)
                    }
                }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        CXCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Master each specialty").font(CX.heading(17)).foregroundStyle(CX.navy)
                                ruleRow(Self.bronzeColor, "Bronze", "Solve \(AppState.bronzeSegment) cases")
                                ruleRow(CX.teal, "Silver", "Solve \(AppState.silverSegment) more (\(AppState.silverMastery))")
                                ruleRow(CX.gold, "Gold", "Solve \(AppState.goldSegment) more (\(AppState.goldMastery))")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if app.specialtiesByProgress.isEmpty {
                            Text("Solve cases to start earning specialty trophies.")
                                .font(CX.body(14)).foregroundStyle(CX.navySoft)
                                .multilineTextAlignment(.center).padding(.top, 10)
                        } else {
                            ForEach(app.specialtiesByProgress, id: \.self) { sp in
                                specialtyRow(sp)
                            }
                        }
                    }
                    .padding(.horizontal, 18).padding(.bottom, 28)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func ruleRow(_ color: Color, _ name: String, _ detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "trophy.fill").foregroundStyle(color).frame(width: 22)
            Text(name).font(CX.body(15)).foregroundStyle(CX.navy)
            Spacer()
            Text(detail).font(CX.label(13)).foregroundStyle(CX.navySoft)
        }
    }

    /// Next milestone above the current solved count (nil once Gold is reached).
    private func nextMilestone(_ solved: Int) -> Int? {
        if solved < AppState.bronzeMastery { return AppState.bronzeMastery }
        if solved < AppState.silverMastery { return AppState.silverMastery }
        if solved < AppState.goldMastery   { return AppState.goldMastery }
        return nil
    }

    private func specialtyRow(_ sp: String) -> some View {
        let solved = app.solvedCount(in: sp)
        let tier = app.masteryTier(sp)
        let color = tierColor(tier)
        let next = nextMilestone(solved)
        return CXCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(color.opacity(0.16)).frame(width: 48, height: 48)
                        Image(systemName: tier > 0 ? "trophy.fill" : "lock.fill")
                            .font(.system(size: 22)).foregroundStyle(color)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sp).font(CX.heading(17)).foregroundStyle(CX.navy)
                        Text(tier > 0 ? "\(tierName(tier)) · \(solved) solved" : "\(solved) solved")
                            .font(CX.body(13)).foregroundStyle(CX.navySoft)
                    }
                    Spacer()
                    if tier > 0 {
                        Text(tierName(tier).uppercased()).font(CX.label(11)).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(color, in: Capsule())
                    }
                }
                if let next {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.08))
                            Capsule().fill(color).frame(width: geo.size.width * min(1, Double(solved) / Double(next)))
                        }
                    }.frame(height: 8)
                    Text("\(solved) / \(next) to \(tierName(tier + 1))")
                        .font(CX.label(12)).foregroundStyle(CX.navySoft)
                } else {
                    Text("Gold mastery — fully complete! 🏆")
                        .font(CX.label(12)).foregroundStyle(CX.gold)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

