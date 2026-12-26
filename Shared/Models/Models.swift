import SwiftUI
import Combine

// MARK: - App-wide state
@MainActor
final class AppState: ObservableObject {
    /// True while loading this account's cloud profile right after sign-in.
    @Published private(set) var isSyncing = false
    /// True once the signed-in account's profile has been loaded+applied (or a
    /// fresh one created) this session. Only then may autosave write the cloud.
    private var accountBound: Bool { bindState.isBound(SupabaseService.shared.userId) }
    /// Single-flight, account-aware bind bookkeeping (Shared/Logic/ProfileBindMachine).
    private var bindState = ProfileBindMachine()
    /// The bind attempt in flight (single-flight), and the scheduled retry.
    private var bindTask: Task<Void, Never>?
    private var bindRetryTask: Task<Void, Never>?
    /// Cross-device sync (PROFILE_SYNC.md, Shared/Logic/ProfileSync): the
    /// version/base/pending bookkeeping of the bound account, persisted as
    /// `cx.profileSync.<uid>`. Saves and pulls are single-flight (`saveTask`).
    private var syncEngine: ProfileSyncEngine?
    private var syncUid: String?
    /// `_awards` of the live profile: once-only rewards this account was granted
    /// (key → {d: GMT day, v: doc-shaped amounts}); nil = absent. PROFILE_SYNC.md §2.
    private var awards: ProfileJSON? { didSet { Self.storeJSON(awards, K.awards, defaults) } }
    /// `_sync` of the live profile (per-device save ids); nil = absent.
    private var syncMeta: ProfileJSON? { didSet { Self.storeJSON(syncMeta, K.syncMeta, defaults) } }
    private var saveTask: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()

    /// Identity for the global leaderboard — the signed-in account when
    /// available, else the device's anonymous id.
    var leaderboardId: String { SupabaseService.shared.userId ?? playerId }
    /// Whether the user has finished onboarding. Published (not @AppStorage) so
    /// that flipping it actually re-renders RootView and shows the main app.
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }

    /// Drives the one-time Pro paywall shown right after the user solves their
    /// very first case (any practice or simulator case). Not persisted — it's a
    /// transient "present it now" signal observed by the UI.
    @Published var showFirstCasePaywall = false
    /// Sticky flag: the first-case paywall has been shown once (or skipped because
    /// the user was already Pro). Persisted so it never reappears.
    private var firstCasePaywallShown: Bool { didSet { defaults.set(firstCasePaywallShown, forKey: K.firstCasePaywall) } }

    /// XP is the lifetime score that drives the Leagues ranking.
    @Published var lifetimeXP: Int  {
        didSet {
            defaults.set(lifetimeXP, forKey: K.xp)
            // Deferred a tick: a case's XP lands just before the case is counted,
            // so wait for the count to catch up before updating the chart.
            DispatchQueue.main.async { [weak self] in self?.syncAverageHistory() }
        }
    }
    /// Coins are the spendable currency — earned by solving cases, spent to
    /// unlock Mentor Insight.
    @Published var coins: Int       { didSet { defaults.set(coins, forKey: K.coins) } }
    /// Life is energy spent to play cases; it refills to `maxLife` at GMT 00:00.
    /// Fractional so Pro's 8.5-energy cases can be represented exactly (the
    /// on-screen bar shows it rounded).
    @Published var life: Double     { didSet { defaults.set(life, forKey: K.life) } }
    @Published var isPro: Bool = false
    /// Username shown on the profile and the global leaderboard.
    @Published var displayName: String { didSet { defaults.set(displayName, forKey: K.name) } }

    /// Stable anonymous identity for the global leaderboard (generated once).
    let playerId: String

    /// Full Life bar — restored every GMT day.
    nonisolated static let maxLife = 100.0

    /// Country chosen during onboarding (persisted). Reminder timing uses the
    /// device's own timezone, which is more precise than country.
    @Published var country: String { didSet { defaults.set(country, forKey: K.country) } }

    // MARK: Onboarding personalization (persisted)
    /// What the user does — "Medical Student", "Resident", … Shown on the plan
    /// summary and the profile.
    @Published var position: String { didSet { defaults.set(position, forKey: K.position) } }
    /// Self-rated clinical experience — "Just starting out" … "Seasoned".
    @Published var experience: String { didSet { defaults.set(experience, forKey: K.experience) } }
    /// Specialties the user said they're interested in.
    @Published var specialtyInterests: [String] { didSet { defaults.set(specialtyInterests, forKey: K.interests) } }
    /// What they're training for — "Pass my exams", …
    @Published var trainingGoal: String { didSet { defaults.set(trainingGoal, forKey: K.goal) } }
    /// Cases-a-day the user committed to during onboarding.
    @Published var dailyGoalCases: Int { didSet { defaults.set(dailyGoalCases, forKey: K.dailyGoal) } }
    /// An invite code entered during onboarding, redeemed once an account binds.
    @Published var pendingInviteCode: String? { didSet { defaults.set(pendingInviteCode, forKey: K.invite) } }

    /// Marks onboarding complete — the single call that swaps RootView over to
    /// the main app.
    func finishOnboarding() { onboarded = true }

    // MARK: Streak (GMT-day based, persisted)
    @Published private(set) var streak: Int            { didSet { defaults.set(streak, forKey: K.streak) } }
    @Published private(set) var lastActiveEpochDay: Int { didSet { defaults.set(lastActiveEpochDay, forKey: K.lastDay) } }
    /// The best streak ever reached (for the "new record" coin bonus).
    @Published private(set) var highestStreak: Int     { didSet { defaults.set(highestStreak, forKey: K.highStreak) } }
    /// Streak Freezes owned — each covers one missed day (bought in the Shop).
    @Published private(set) var streakFreezes: Int     { didSet { defaults.set(streakFreezes, forKey: K.freezes) } }
    /// GMT days the user was active — drives the streak calendar.
    @Published private(set) var activeDays: Set<Int>   { didSet { defaults.set(Array(activeDays), forKey: K.activeDays) } }
    /// A pending "setback" (lost streak / league demotion) to commiserate with
    /// the player. Transient — surfaced once as a sheet, then cleared. Not saved.
    @Published var pendingSetback: SetbackInfo? = nil
    /// A streak just lost during a case, held until the case flow closes. Setting
    /// `pendingSetback` mid-case would present its sheet on top of the case cover
    /// and tear down the outcome screen, so we queue it and surface it on dismiss
    /// (see `surfaceQueuedSetback()`). Transient — not saved.
    @Published var queuedStreakLoss: Int? = nil
    /// A case link the player tapped outside the app (a friend's challenge).
    /// Transient — the main tab view opens it, then clears it. Not saved.
    @Published var pendingLink: CortexLink? = nil
    /// The GMT day Life was last refilled — drives the daily reset.
    @Published private(set) var lastLifeDay: Int { didSet { defaults.set(lastLifeDay, forKey: K.lifeDay) } }
    /// Timestamp from which energy has been regenerating.
    private var lastEnergyDate: Date { didSet { defaults.set(lastEnergyDate.timeIntervalSince1970, forKey: K.energyDate) } }
    /// GMT days on which the user has already solved that day's Daily Case.
    @Published private(set) var solvedDailyDays: Set<Int> {
        didSet { defaults.set(Array(solvedDailyDays), forKey: K.solvedDaily) }
    }
    /// IDs of clinical/practice cases solved correctly — excluded from "random".
    @Published private(set) var solvedCaseIDs: Set<String> {
        didSet { defaults.set(Array(solvedCaseIDs), forKey: K.solvedCases) }
    }
    /// Simulator case ids the player has completed (reached the debrief) — drives the
    /// green "solved" tick on simulator case rows and buckets.
    @Published private(set) var solvedSimCaseIDs: Set<String> {
        didSet { defaults.set(Array(solvedSimCaseIDs), forKey: K.solvedSimCases) }
    }
    /// Count of distinct cases solved per specialty — drives mastery trophies.
    @Published private(set) var specialtySolved: [String: Int] {
        didSet { defaults.set(specialtySolved, forKey: K.specialtySolved) }
    }
    /// Best trophy tier earned per case (1 = bronze, 2 = silver, 3 = gold),
    /// keyed by case id — shown on that case's Practice card.
    @Published private(set) var caseTrophies: [String: Int] {
        didSet { defaults.set(caseTrophies, forKey: K.caseTrophies) }
    }
    /// When each case was last completed (epoch seconds), and the XP it scored.
    /// A completion below `reviewThresholdXP` is held out of the random pool for
    /// `reviewCooldownDays`, then served again for review.
    @Published private(set) var caseCompletedAt: [String: Double] {
        didSet { defaults.set(caseCompletedAt, forKey: K.caseCompletedAt) }
    }
    @Published private(set) var caseLastXP: [String: Int] {
        didSet { defaults.set(caseLastXP, forKey: K.caseLastXP) }
    }

    // MARK: Solved progress (persisted)
    /// Cases finished with the correct diagnosis. Broken into trophy tiers by
    /// how well the workup went: gold = perfect, silver = strong, bronze = solved.
    @Published private(set) var casesSolved: Int { didSet { defaults.set(casesSolved, forKey: K.casesSolved) } }
    /// Total cases finished (regardless of outcome) — used to qualify for the league.
    @Published private(set) var casesFinished: Int { didSet { defaults.set(casesFinished, forKey: K.casesFinished); syncAverageHistory() } }
    /// The average score (lifetime XP ÷ cases) recorded after each finished case,
    /// oldest first — plotted as the Me tab's "Average Score" line chart.
    @Published private(set) var averageHistory: [Double] { didSet { defaults.set(averageHistory, forKey: K.avgHistory) } }
    /// Lifetime score after each solved case (cases solved → lifetime score),
    /// oldest first — plotted as the Me tab's line chart.
    @Published private(set) var scoreHistory: [ScorePoint] {
        didSet { if let d = try? JSONEncoder().encode(scoreHistory) { defaults.set(d, forKey: K.scoreHistory) } }
    }
    /// Running averages of the five simulator competencies (Me → Insights chart).
    @Published private(set) var competencies: CompetencyTotals {
        didSet { if let d = try? JSONEncoder().encode(competencies) { defaults.set(d, forKey: K.competencies) } }
    }
    /// AMC exam mode (on/off, which exam, exam month) — synced with the account.
    /// Off = the normal app. Its progress lives server-side (amc_attempts), apart
    /// from normal-mode progress.
    @Published var examMode: ExamModeState {
        didSet { if let d = try? JSONEncoder().encode(examMode) { defaults.set(d, forKey: K.examMode) } }
    }
    /// MCQ progress: mastered questions + the review schedule for wrong answers.
    @Published private(set) var mcqProgress: MCQProgress {
        didSet { if let d = try? JSONEncoder().encode(mcqProgress) { defaults.set(d, forKey: K.mcq) } }
    }
    /// The case count the last chart point belongs to (one point per case count).
    private var averageHistoryCount: Int { didSet { defaults.set(averageHistoryCount, forKey: K.avgCount) } }
    /// XP earned in the current league week (resets every week). Drives the league rank.
    @Published private(set) var weeklyXP: Int { didSet { defaults.set(weeklyXP, forKey: K.weeklyXP) } }
    /// Cases finished in the current league week — need ≥1 to enter the leaderboard.
    @Published private(set) var leagueCasesThisWeek: Int { didSet { defaults.set(leagueCasesThisWeek, forKey: K.leagueCases) } }
    private var lastLeagueWeek: Int { didSet { defaults.set(lastLeagueWeek, forKey: K.leagueWeek) } }
    /// Simulator cases started this calendar month (GMT) — Pro is capped at 150/mo.
    @Published private(set) var simCasesThisWeek: Int { didSet { defaults.set(simCasesThisWeek, forKey: K.simWeekCount) } }
    private var lastSimWeek: Int { didSet { defaults.set(lastSimWeek, forKey: K.simWeek) } }
    /// A simulator case the player started but left unfinished (closed the
    /// encounter or quit the app before the debrief). Drives the "continue your
    /// last case" prompt. Cleared when the case finishes or the player discards it.
    /// The case's energy + weekly slot were already spent when it was started, so
    /// resuming never re-charges and discarding never refunds.
    @Published private(set) var inProgressSim: InProgressSim? {
        didSet {
            if let v = inProgressSim, let data = try? JSONEncoder().encode(v) {
                defaults.set(data, forKey: K.inProgressSim)
            } else { defaults.removeObject(forKey: K.inProgressSim) }
        }
    }
    /// Whether this (free) player has already solved their one free simulator case.
    /// Once true, the free case is Pro-locked like every other simulator case.
    /// Pro players ignore this entirely. Persists for the lifetime of the account.
    @Published private(set) var freeSimCaseUsed: Bool { didSet { defaults.set(freeSimCaseUsed, forKey: K.freeSimUsed) } }
    @Published private(set) var gold: Int        { didSet { defaults.set(gold, forKey: K.gold) } }
    @Published private(set) var silver: Int      { didSet { defaults.set(silver, forKey: K.silver) } }
    @Published private(set) var bronze: Int      { didSet { defaults.set(bronze, forKey: K.bronze) } }
    /// Top-3 league finishes (shown as a profile stat).
    @Published private(set) var topThreeFinishes: Int { didSet { defaults.set(topThreeFinishes, forKey: K.topThree) } }

    /// Current league tier (0 = Bronze … 9 = Diamond). Rises on a promotion-zone finish.
    @Published private(set) var leagueTier: Int { didSet { defaults.set(leagueTier, forKey: K.leagueTier) } }
    /// The latest GMT week whose league result we've already applied (promotion + rewards).
    @Published private(set) var lastLeagueResultWeek: Int { didSet { defaults.set(lastLeagueResultWeek, forKey: K.leagueResultWeek) } }
    /// The player's current league tier.
    var league: League { League(rawValue: Swift.min(Swift.max(leagueTier, 0), League.allCases.count - 1)) ?? .bronze }

    /// Account data store: `UserDefaults.standard` in production (keys unchanged);
    /// a separate suite in staging / unconfigured builds (StorageNamespace).
    private let defaults = StorageNamespace.defaults
    private enum K {
        static let xp = "cx.lifetimeXP", coins = "cx.coins", life = "cx.life", lifeDay = "cx.lifeDay"
        static let firstCasePaywall = "cx.firstCasePaywallShown"
        static let energyDate = "cx.lastEnergyDate"
        static let streak = "cx.streak", lastDay = "cx.lastActiveDay", country = "cx.country"
        static let casesSolved = "cx.casesSolved", gold = "cx.gold", silver = "cx.silver", bronze = "cx.bronze"
        static let casesFinished = "cx.casesFinished", topThree = "cx.topThreeFinishes"
        static let avgHistory = "cx.averageHistory", avgCount = "cx.averageHistoryCount"
        static let scoreHistory = "cx.scoreHistory"
        static let competencies = "cx.competencies"
        static let mcq = "cx.mcqProgress"
        static let examMode = "cx.examMode"
        static let weeklyXP = "cx.weeklyXP", leagueCases = "cx.leagueCasesThisWeek", leagueWeek = "cx.leagueWeek"
        static let simWeekCount = "cx.simCasesThisWeek", simWeek = "cx.simWeek"
        static let inProgressSim = "cx.inProgressSimCase"
        static let freeSimUsed = "cx.freeSimCaseUsed"
        static let solvedDaily = "cx.solvedDaily", playerId = "cx.playerId", name = "cx.name"
        static let solvedCases = "cx.solvedCases", caseTrophies = "cx.caseTrophies"
        static let solvedSimCases = "cx.solvedSimCases"
        static let caseCompletedAt = "cx.caseCompletedAt", caseLastXP = "cx.caseLastXP"
        static let freezes = "cx.streakFreezes", activeDays = "cx.activeDays", highStreak = "cx.highStreak"
        static let leagueTier = "cx.leagueTier", leagueResultWeek = "cx.leagueResultWeek"
        static let specialtySolved = "cx.specialtySolved"
        static let position = "cx.position", experience = "cx.experience"
        static let interests = "cx.specialties", goal = "cx.goal"
        static let dailyGoal = "cx.dailyGoalCases", invite = "cx.pendingInviteCode"
        /// Profile sync v2 metadata (`_awards`, `_sync`) of the live profile.
        static let awards = "cx.profileAwards", syncMeta = "cx.profileSyncMeta"
    }

    init() {
        let d = StorageNamespace.defaults
        onboarded = d.bool(forKey: "onboarded")
        firstCasePaywallShown = d.bool(forKey: K.firstCasePaywall)
        if let pid = d.string(forKey: K.playerId) {
            playerId = pid
        } else {
            let pid = UUID().uuidString.lowercased()
            d.set(pid, forKey: K.playerId)
            playerId = pid
        }
        lifetimeXP = d.object(forKey: K.xp)    as? Int ?? 0   // new users start at Level 1
        coins      = d.object(forKey: K.coins) as? Int ?? 500   // new users start with 500 free coins
        life       = d.object(forKey: K.life) != nil ? d.double(forKey: K.life) : Self.maxLife
        lastLifeDay = d.object(forKey: K.lifeDay) as? Int ?? Self.gmtDay()
        let storedEnergyTS = d.double(forKey: K.energyDate)   // 0 when unset
        lastEnergyDate = storedEnergyTS > 0 ? Date(timeIntervalSince1970: storedEnergyTS) : Date()
        // didSet doesn't fire during init, so persist the seed timestamp now —
        // otherwise every launch would reset the regen clock and energy would
        // never accrue across launches.
        if storedEnergyTS <= 0 { d.set(lastEnergyDate.timeIntervalSince1970, forKey: K.energyDate) }
        streak     = d.object(forKey: K.streak) as? Int ?? 0
        lastActiveEpochDay = d.object(forKey: K.lastDay) as? Int ?? 0
        streakFreezes = d.object(forKey: K.freezes) as? Int ?? 0
        highestStreak = d.object(forKey: K.highStreak) as? Int ?? 0
        activeDays = Set(d.array(forKey: K.activeDays) as? [Int] ?? [])
        solvedDailyDays = Set(d.array(forKey: K.solvedDaily) as? [Int] ?? [])
        solvedCaseIDs = Set(d.stringArray(forKey: K.solvedCases) ?? [])
        solvedSimCaseIDs = Set(d.stringArray(forKey: K.solvedSimCases) ?? [])
        specialtySolved = d.dictionary(forKey: K.specialtySolved) as? [String: Int] ?? [:]
        caseTrophies = d.dictionary(forKey: K.caseTrophies) as? [String: Int] ?? [:]
        caseCompletedAt = d.dictionary(forKey: K.caseCompletedAt) as? [String: Double] ?? [:]
        caseLastXP = d.dictionary(forKey: K.caseLastXP) as? [String: Int] ?? [:]
        if let storedName = d.string(forKey: K.name), storedName != "Dr. Vix" {
            displayName = storedName
        } else {
            // First launch (or the legacy "Dr. Vix" default): assign a random
            // alphanumeric guest name (persisted), which stays until the user
            // edits it.
            let guest = AppState.randomGuestName()
            d.set(guest, forKey: K.name)
            displayName = guest
        }
        casesSolved = d.object(forKey: K.casesSolved) as? Int ?? 0
        casesFinished = d.object(forKey: K.casesFinished) as? Int ?? 0
        averageHistory = d.array(forKey: K.avgHistory) as? [Double] ?? []
        averageHistoryCount = d.object(forKey: K.avgCount) as? Int ?? 0
        scoreHistory = d.data(forKey: K.scoreHistory).flatMap { try? JSONDecoder().decode([ScorePoint].self, from: $0) } ?? []
        mcqProgress = d.data(forKey: K.mcq).flatMap { try? JSONDecoder().decode(MCQProgress.self, from: $0) } ?? MCQProgress()
        examMode = d.data(forKey: K.examMode).flatMap { try? JSONDecoder().decode(ExamModeState.self, from: $0) } ?? ExamModeState()
        competencies = d.data(forKey: K.competencies).flatMap { try? JSONDecoder().decode(CompetencyTotals.self, from: $0) } ?? CompetencyTotals()
        weeklyXP = d.object(forKey: K.weeklyXP) as? Int ?? 0
        leagueCasesThisWeek = d.object(forKey: K.leagueCases) as? Int ?? 0
        lastLeagueWeek = d.object(forKey: K.leagueWeek) as? Int ?? Self.gmtWeek()
        simCasesThisWeek = d.object(forKey: K.simWeekCount) as? Int ?? 0
        if let data = d.data(forKey: K.inProgressSim) {
            inProgressSim = try? JSONDecoder().decode(InProgressSim.self, from: data)
        }
        freeSimCaseUsed = d.bool(forKey: K.freeSimUsed)
        lastSimWeek = d.object(forKey: K.simWeek) as? Int ?? Self.gmtWeek()
        gold   = d.object(forKey: K.gold)   as? Int ?? 0
        silver = d.object(forKey: K.silver) as? Int ?? 0
        bronze = d.object(forKey: K.bronze) as? Int ?? 0
        topThreeFinishes = d.object(forKey: K.topThree) as? Int ?? 0
        country = d.string(forKey: K.country) ?? ""
        position = d.string(forKey: K.position) ?? ""
        experience = d.string(forKey: K.experience) ?? ""
        specialtyInterests = d.stringArray(forKey: K.interests) ?? []
        trainingGoal = d.string(forKey: K.goal) ?? ""
        dailyGoalCases = d.object(forKey: K.dailyGoal) as? Int ?? 5
        pendingInviteCode = d.string(forKey: K.invite)
        leagueTier = d.object(forKey: K.leagueTier) as? Int ?? 0          // start in Bronze
        lastLeagueResultWeek = d.object(forKey: K.leagueResultWeek) as? Int ?? Self.gmtWeek()
        awards = d.data(forKey: K.awards).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? ProfileJSON }
        syncMeta = d.data(forKey: K.syncMeta).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? ProfileJSON }
        Self.migrateProfileOwner(d)
        refreshForNewDay()

        // Autosave: 2s after the last change, push the profile to the cloud (only
        // once an account is bound). Captures every mutation without instrumenting
        // each call site.
        objectWillChange
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.autosaveProfile() }
            .store(in: &bag)
    }

    // MARK: - Cloud profile (per-account, syncs on sign-in)

    /// The slice of state that belongs to the account (everything except the
    /// device-local `playerId`). Stored as the `state` JSON in `profiles`.
    /// Note: `onboarded` is deliberately NOT here — onboarding completion is a
    /// sticky, device-local flag (UserDefaults), so a sync hiccup or a fresh
    /// profile can never make the onboarding flow reappear.
    struct ProfileState: Codable {
        var lifetimeXP = 0, coins = 500, life = AppState.maxLife
        var displayName = "Dr. Vix", country = ""
        var streak = 0, lastActiveEpochDay = 0, highestStreak = 0, streakFreezes = 0
        var activeDays: [Int] = [], lastLifeDay = 0, lastEnergyTS = 0.0
        var solvedDailyDays: [Int] = [], solvedCaseIDs: [String] = []
        var caseTrophies: [String: Int] = [:]
        var specialtySolved: [String: Int] = [:]
        var casesSolved = 0, casesFinished = 0, weeklyXP = 0, leagueCasesThisWeek = 0
        var lastLeagueWeek = 0, gold = 0, silver = 0, bronze = 0, topThreeFinishes = 0
        var leagueTier = 0, lastLeagueResultWeek = 0
        // Simulator per-account progress — kept with the account so a new account on
        // the same device starts fresh (one free case, no leftover "resume" case) and
        // a returning account restores its own state. OPTIONAL so older cloud profiles
        // (saved before this existed) still decode — a missing `sim` key → nil →
        // fresh sim defaults (free case available, nothing to resume).
        var sim: SimProgress? = nil
        // Average-score chart history. OPTIONAL so older cloud profiles still decode.
        var avgHistory: [Double]? = nil
        var avgCount: Int? = nil
        // MCQ progress. OPTIONAL so older cloud profiles still decode.
        var mcq: MCQProgress? = nil
        // Lifetime-score chart points. OPTIONAL so older cloud profiles still decode.
        var scoreHistory: [ScorePoint]? = nil
        // Insights chart totals. OPTIONAL so older cloud profiles still decode.
        var competencies: CompetencyTotals? = nil
        // AMC exam mode setting. OPTIONAL so older cloud profiles still decode.
        var examMode: ExamModeState? = nil
    }

    /// Simulator progress that travels with the account (not the device).
    struct SimProgress: Codable {
        var freeSimCaseUsed = false
        var simCasesThisWeek = 0
        var lastSimWeek = 0
        var solvedSimCaseIDs: [String] = []
        var inProgressSim: InProgressSim? = nil

        init(freeSimCaseUsed: Bool = false, simCasesThisWeek: Int = 0, lastSimWeek: Int = 0,
             solvedSimCaseIDs: [String] = [], inProgressSim: InProgressSim? = nil) {
            self.freeSimCaseUsed = freeSimCaseUsed; self.simCasesThisWeek = simCasesThisWeek
            self.lastSimWeek = lastSimWeek; self.solvedSimCaseIDs = solvedSimCaseIDs
            self.inProgressSim = inProgressSim
        }
        // Tolerant decode: the Android app writes this block without
        // `solvedSimCaseIDs` (87 live profiles, 2026-12-17). The synthesized
        // decoder rejected the WHOLE profile for that, so a missing key now
        // falls back to its default instead.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            freeSimCaseUsed = (try? c.decodeIfPresent(Bool.self, forKey: .freeSimCaseUsed)) ?? false
            simCasesThisWeek = (try? c.decodeIfPresent(Int.self, forKey: .simCasesThisWeek)) ?? 0
            lastSimWeek = (try? c.decodeIfPresent(Int.self, forKey: .lastSimWeek)) ?? 0
            solvedSimCaseIDs = (try? c.decodeIfPresent([String].self, forKey: .solvedSimCaseIDs)) ?? []
            inProgressSim = (try? c.decodeIfPresent(InProgressSim.self, forKey: .inProgressSim)) ?? nil
        }
    }

    func exportProfile() -> ProfileState {
        ProfileState(
            lifetimeXP: lifetimeXP, coins: coins, life: life,
            displayName: displayName, country: country, streak: streak,
            lastActiveEpochDay: lastActiveEpochDay, highestStreak: highestStreak,
            streakFreezes: streakFreezes, activeDays: Array(activeDays), lastLifeDay: lastLifeDay,
            lastEnergyTS: lastEnergyDate.timeIntervalSince1970,
            solvedDailyDays: Array(solvedDailyDays), solvedCaseIDs: Array(solvedCaseIDs),
            caseTrophies: caseTrophies, specialtySolved: specialtySolved,
            casesSolved: casesSolved, casesFinished: casesFinished,
            weeklyXP: weeklyXP, leagueCasesThisWeek: leagueCasesThisWeek, lastLeagueWeek: lastLeagueWeek,
            gold: gold, silver: silver, bronze: bronze, topThreeFinishes: topThreeFinishes,
            leagueTier: leagueTier, lastLeagueResultWeek: lastLeagueResultWeek,
            sim: SimProgress(
                freeSimCaseUsed: freeSimCaseUsed,
                simCasesThisWeek: simCasesThisWeek, lastSimWeek: lastSimWeek,
                solvedSimCaseIDs: Array(solvedSimCaseIDs),
                inProgressSim: inProgressSim),
            avgHistory: averageHistory, avgCount: averageHistoryCount, mcq: mcqProgress,
            scoreHistory: scoreHistory, competencies: competencies, examMode: examMode)
    }

    func applyProfile(_ p: ProfileState) {
        // `onboarded` intentionally untouched — it's a sticky local flag.
        lifetimeXP = p.lifetimeXP; coins = p.coins; life = p.life
        displayName = p.displayName; country = p.country
        streak = p.streak; lastActiveEpochDay = p.lastActiveEpochDay
        highestStreak = p.highestStreak; streakFreezes = p.streakFreezes
        activeDays = Set(p.activeDays); lastLifeDay = p.lastLifeDay
        lastEnergyDate = p.lastEnergyTS > 0 ? Date(timeIntervalSince1970: p.lastEnergyTS) : Date()
        solvedDailyDays = Set(p.solvedDailyDays); solvedCaseIDs = Set(p.solvedCaseIDs)
        caseTrophies = p.caseTrophies; specialtySolved = p.specialtySolved
        casesSolved = p.casesSolved; casesFinished = p.casesFinished
        weeklyXP = p.weeklyXP; leagueCasesThisWeek = p.leagueCasesThisWeek
        lastLeagueWeek = p.lastLeagueWeek
        gold = p.gold; silver = p.silver; bronze = p.bronze; topThreeFinishes = p.topThreeFinishes
        leagueTier = p.leagueTier
        lastLeagueResultWeek = Swift.max(lastLeagueResultWeek, p.lastLeagueResultWeek)
        // Simulator per-account progress (fresh account or pre-sim cloud profile →
        // defaults: free case available, no leftover resume case, zero weekly count).
        let sim = p.sim ?? SimProgress()
        freeSimCaseUsed = sim.freeSimCaseUsed
        simCasesThisWeek = sim.simCasesThisWeek; lastSimWeek = sim.lastSimWeek
        solvedSimCaseIDs = Set(sim.solvedSimCaseIDs)
        inProgressSim = sim.inProgressSim
        averageHistory = p.avgHistory ?? []
        averageHistoryCount = p.avgCount ?? (averageHistory.isEmpty ? 0 : casesFinished)
        mcqProgress = p.mcq ?? MCQProgress()
        scoreHistory = p.scoreHistory ?? []
        competencies = p.competencies ?? CompetencyTotals()
        #if DEBUG
        let keepLocalExam = ProcessInfo.processInfo.environment["CX_AMC_DEMO"] != nil
        #else
        let keepLocalExam = false
        #endif
        if !keepLocalExam { examMode = p.examMode ?? ExamModeState() }
        syncAverageHistory()
        refreshForNewDay()
    }

    /// Reset all account progress to a fresh start (used when a new account signs
    /// in on a device that previously held a different one). Leaves `onboarded`
    /// alone — the device has already been through onboarding.
    func resetProgress() {
        applyProfile(ProfileState())
        awards = nil; syncMeta = nil                // sync metadata belongs to the account too
        displayName = Self.randomGuestName()   // a fresh account starts as a new guest
    }

    /// A random alphanumeric guest name, e.g. "Guest7K2QX". Assigned to every new
    /// user until they set their own display name.
    static func randomGuestName() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")   // no ambiguous 0/O/1/I
        return "Guest" + String((0..<5).map { _ in chars.randomElement()! })
    }

    /// Whether a name is one we assigned rather than one the player typed — a
    /// "GuestXXXXX", the legacy "Dr. Vix" default, or nothing at all. Only these
    /// may be replaced by the name on their account.
    static func isAssignedName(_ n: String) -> Bool {
        let t = n.trimmed
        if t.isEmpty || t == "Dr. Vix" { return true }
        guard t.count == 10, t.hasPrefix("Guest") else { return false }
        return t.dropFirst(5).allSatisfy { $0.isUppercase || $0.isNumber }
    }

    /// Take the player's name from their sign-in details, so a signed-in user
    /// isn't left as "Guest7K2QX". Never touches a name they chose themselves.
    private func adoptAccountName() {
        guard Self.isAssignedName(displayName),
              let name = SupabaseService.shared.accountDisplayName else { return }
        displayName = name
    }

    /// Bind the signed-in account: load its cloud profile, or create a fresh one.
    /// Local progress is merged into the account only when it is that account's
    /// (PROFILE_SYNC.md §4.4); a guest's progress only ever goes into an EMPTY account.
    ///
    /// The account is only marked bound (which lets autosave write the cloud)
    /// once its profile was loaded AND decoded AND applied, or a genuinely-empty
    /// one was created. A failed or undecodable load leaves local progress
    /// untouched, never writes, and retries with backoff (2 s, 5 s, 15 s, 30 s,
    /// then every 60 s while signed in; sooner on app foreground).
    func bindAccount() async {
        await bind(showsSyncing: true)
    }

    /// App came to the foreground: if a bind is waiting to retry, do it now.
    /// Already bound → pick up progress another device saved meanwhile.
    func retryBindIfNeeded() {
        guard SupabaseService.shared.isSignedIn else { return }
        if accountBound, bindTask == nil { Task { await pullProfileIfNewer() }; return }
        guard bindRetryTask != nil, bindTask == nil else { return }
        bindRetryTask?.cancel(); bindRetryTask = nil
        Task { await bind(showsSyncing: false) }
    }

    private func bind(showsSyncing: Bool) async {
        guard SupabaseService.shared.isSignedIn else { return }
        // Single-flight: let an attempt already running (maybe for a previous
        // account) finish first, then decide afresh. The task clears `bindTask`
        // itself before it completes, so this loop always makes progress.
        while let running = bindTask { await running.value }
        guard SupabaseService.shared.isSignedIn else { return }
        // A background retry has nothing to do once the account is bound.
        if !showsSyncing, accountBound { return }
        bindRetryTask?.cancel(); bindRetryTask = nil
        let task = Task { [weak self] in
            await self?.performBind(showsSyncing: showsSyncing)
            self?.bindTask = nil
        }
        bindTask = task
        await task.value
    }

    private func performBind(showsSyncing: Bool) async {
        let sb = SupabaseService.shared
        if showsSyncing { isSyncing = true }
        defer { if showsSyncing { isSyncing = false } }
        guard let uid = await sb.currentUserId() else {
            // Couldn't even resolve who is signed in (offline at cold launch).
            if sb.isSignedIn {
                let delay = bindState.noteFailureWithoutUser()
                Telemetry.nonFatal("profile_load_failed", ["reason": "no_user", "attempt": bindState.failures])
                scheduleBindRetry(after: delay, for: nil)
            }
            return
        }
        guard bindState.begin(user: uid) else { return }
        // Never load while a save for this device is still running (it would
        // be applied over the bookkeeping this load is about to set).
        while let running = saveTask { await running.value }
        // First sync for this account on this device: remember the profile at
        // sign-in (§5), so offline play before the first successful load is merged
        // exactly (`merged_from_start`). Not for a profile this account already owns
        // (an upgraded old build's): that one has no known start and takes the
        // history path, as in the reference.
        var startEngine = makeSyncEngine(uid)
        if localOwnership(for: uid) != .owned, startEngine.noteSignIn(local: exportProfileJSON(base: nil)) {
            saveSyncRecord(startEngine.record, uid)
        }
        let load = await sb.loadProfile(userId: uid)
        var decoded: ProfileState?
        var serverJSON: ProfileJSON?
        var serverVersion: Int64?
        var emptyRowExists = false
        let kind: ProfileLoadKind
        switch load {
        case .found(let data, let version):
            decoded = try? JSONDecoder().decode(ProfileState.self, from: data)
            serverJSON = (try? JSONSerialization.jsonObject(with: data)) as? ProfileJSON
            serverVersion = version
            kind = .found(decodes: decoded != nil && serverJSON != nil)
        case .empty(let rowExists, let version):
            emptyRowExists = rowExists; serverVersion = version
            kind = .empty
        case .failed(let reason):
            kind = .failed(reason: reason)
        }
        var bound = false
        let decision = ProfileBindMachine.decide(load: kind, startedFor: uid,
                                                 currentUser: sb.isSignedIn ? sb.userId : nil,
                                                 deviceHadAccount: defaults.bool(forKey: "cx.hasBoundAccount"))
        switch decision {
        case .applyAndBind:
            var engine = makeSyncEngine(uid)
            let server = serverJSON ?? [:]
            let apply: ProfileJSON
            let saveNow: Bool
            if engine.record.bootstrapped {
                // This device has synced the account before: merge its unsynced progress
                // (live state if it is this account's, else the pending save kept across a
                // sign-out) — resolving lost replies by save id (§4.3).
                let localForAccount = localProfileOwner == uid ? exportProfileJSON(base: engine.record.base) : nil
                let m = engine.serverLoaded(state: server, version: serverVersion, localForAccount: localForAccount)
                apply = m.apply; saveNow = m.saveNow
                if saveNow { Telemetry.event("profile_merged", ["source": "bind"]) }
            } else {
                // First sync for this account on this device (§5).
                let ownership = localOwnership(for: uid)
                var history: [ProfileCandidate]?
                if engine.bootstrapNeedsHistory(server: server, ownership: ownership) {
                    let fetched = await sb.profileMergeCandidates()
                    // Signed out / switched meanwhile: drop this attempt (no bind).
                    guard sb.isSignedIn, sb.userId == uid else { break }
                    switch fetched {
                    case .candidates(let c): history = c
                    case .unavailable: history = nil      // migration 8 not applied → no history
                    case .failed: break                   // network: retry the bind (backoff) rather
                    }                                     // than merge without a base
                    if case .failed = fetched {
                        Telemetry.nonFatal("profile_load_failed", ["reason": "history", "attempt": bindState.failures + 1])
                        break
                    }
                }
                let local = exportProfileJSON(base: nil)
                let r = engine.bootstrap(server: server, version: serverVersion, local: local,
                                         ownership: ownership, history: history)
                apply = r.apply; saveNow = r.saveNow
                if r.recoveryLocal != nil { keepRecoveryCopy(uid: uid, result: r) }
                Telemetry.event("profile_bootstrap", [
                    "outcome": r.outcome.rawValue,
                    "recovery": r.recoveryLocal == nil ? "none" : (r.recoveryReason ?? r.outcome.rawValue),
                    "shortfall": r.shortfall.keys.sorted().joined(separator: ","),
                    "history": history.map { "\($0.count)" } ?? "none"])
            }
            if !applyProfileJSON(apply) {
                // Can't happen for two decodable inputs; never lose the server state.
                Telemetry.nonFatal("profile_merge_failed", ["stage": "bind"])
                if let p = decoded { applyProfile(p) }
            }
            syncEngine = engine; syncUid = uid
            saveSyncRecord(engine.record, uid)
            localProfileOwner = uid
            legacyProfileOwner = nil
            adoptAccountName()                           // still unnamed → use the account's own name
            defaults.set(true, forKey: "cx.hasBoundAccount")
            bound = true
            if saveNow { Task { [weak self] in await self?.pushProfileNow() } }   // after the bind finishes
        case .createFresh(let resetLocal):
            // Genuinely no profile for this account. A different account had this device →
            // start fresh; the first ever account (or this account's own progress) claims
            // the current local progress.
            if resetLocal, localOwnership(for: uid) != .owned { resetProgress() }
            adoptAccountName()                           // name the fresh profile before it's created
            var engine = makeSyncEngine(uid)
            // An existing row without a `version` column = old server → legacy upsert.
            engine.serverEmpty(rowVersion: serverVersion, legacyServer: emptyRowExists && serverVersion == nil)
            syncEngine = engine; syncUid = uid
            saveSyncRecord(engine.record, uid)
            localProfileOwner = uid
            legacyProfileOwner = nil
            Telemetry.event("profile_bootstrap", ["outcome": ProfileBootstrapOutcome.localUploaded.rawValue, "shortfall": ""])
            if await runProfileSync(uid: uid) == .saved {   // create the row
                defaults.set(true, forKey: "cx.hasBoundAccount")
                bound = true
            }                                            // create failed → stay unbound, retry
        case .retry(let reason):
            // Transient failure, or a server profile we can't read: keep local
            // state, never overwrite the cloud. Logged on the first failure of a
            // streak and every 10th after (retries run every 60 s).
            if bindState.failures % 10 == 0 {
                Telemetry.nonFatal("profile_load_failed", ["reason": reason, "attempt": bindState.failures + 1])
            }
        case .ignoreStale:
            break                                        // signed-in account changed meanwhile
        }
        let current = sb.isSignedIn ? sb.userId : nil
        if let delay = bindState.finish(user: uid, bound: bound, currentUser: current) {
            scheduleBindRetry(after: delay, for: uid)
        }
    }

    /// Retry the bind after `delay`, only if the same account is still signed in
    /// and still unbound by then.
    private func scheduleBindRetry(after delay: TimeInterval, for uid: String?) {
        bindRetryTask?.cancel()
        bindRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.bindRetryTask = nil
            let sb = SupabaseService.shared
            guard sb.isSignedIn, uid == nil || sb.userId == uid, !self.accountBound else { return }
            await self.bind(showsSyncing: false)
        }
    }

    /// Save the latest state, then forget the account (used on sign-out). The
    /// save only happens if the account is bound (never over an unread profile).
    ///
    /// The sync record (`cx.profileSync.<uid>`) is kept: if that last save
    /// didn't reach the server, its `pending` state is merged in on the next
    /// sign-in to this account. A record that never got past sign-in (no
    /// successful first sync) is dropped, so its `start` can't be misapplied.
    func unbindAccount() async {
        bindRetryTask?.cancel(); bindRetryTask = nil
        let uid = SupabaseService.shared.userId ?? syncUid
        await pushProfileNow()
        if let uid, !loadSyncRecord(uid).bootstrapped { defaults.removeObject(forKey: ProfileSyncRecord.key(uid)) }
        bindState.reset()
        syncEngine = nil; syncUid = nil
        localProfileOwner = nil
        legacyProfileOwner = nil
        defaults.removeObject(forKey: "cx.amcInProgress")   // a paused station belongs to this player
        resetProgress()
    }

    /// Forget a just-deleted account and wipe local progress WITHOUT saving to
    /// the cloud (the account no longer exists). Used after account deletion.
    func wipeAfterAccountDeletion() {
        bindRetryTask?.cancel(); bindRetryTask = nil
        if let uid = syncUid ?? localProfileOwner ?? SupabaseService.shared.userId {
            defaults.removeObject(forKey: ProfileSyncRecord.key(uid))
            defaults.removeObject(forKey: ProfileRecoveryStore.key(uid))
        }
        bindState.reset()
        syncEngine = nil; syncUid = nil
        localProfileOwner = nil
        legacyProfileOwner = nil
        defaults.removeObject(forKey: "cx.amcInProgress")   // a paused station belongs to this player
        resetProgress()
        defaults.set(false, forKey: "cx.hasBoundAccount")
    }

    private func autosaveProfile() {
        let sb = SupabaseService.shared
        guard sb.isSignedIn else { return }
        if accountBound { Task { await pushProfileNow() }; return }
        // Not bound (e.g. the bind keeps failing offline) but the local progress
        // is this account's: record it as `pending` (nothing is sent), so it is
        // merged in on the next bind even after a sign-out. Never during a bind.
        guard bindTask == nil, let uid = sb.userId, localProfileOwner == uid else { return }
        var engine = makeSyncEngine(uid)
        if engine.notePending(local: exportProfileJSON(base: engine.record.base)) {
            saveSyncRecord(engine.record, uid)
        }
    }

    /// Push this account's progress to the cloud. Refuses while the account is
    /// unbound, so local/default state can never overwrite a server profile
    /// that wasn't loaded. Single-flight: waits for a bind or save in flight,
    /// then runs one sync cycle (compare-and-swap on the server version).
    func pushProfileNow() async {
        await waitForProfileWork()
        let sb = SupabaseService.shared
        guard sb.isSignedIn, let uid = sb.userId, bindState.isBound(uid), syncUid == uid else { return }
        let task = Task { [weak self] in
            _ = await self?.runProfileSync(uid: uid)
            self?.saveTask = nil
        }
        saveTask = task
        await task.value
    }

    /// Wait until no bind / save / pull is running.
    private func waitForProfileWork() async {
        while true {
            if let b = bindTask { await b.value; continue }
            if let s = saveTask { await s.value; continue }
            return
        }
    }

    /// Foreground: run a sync cycle. With nothing new locally it only reads the
    /// row and merges another device's progress if the version moved (§4.2);
    /// otherwise it saves.
    func pullProfileIfNewer() async {
        await pushProfileNow()
    }

    private enum ProfileSyncResult { case saved, failed, gaveUp }

    /// One sync cycle (PROFILE_SYNC.md §4): resolve lost replies by save id,
    /// pull when nothing changed, else stamp + send with the last-seen version and
    /// merge + resend on a conflict (up to 4 sends); fall back to the legacy upsert
    /// on an old server; keep pending / unacked (and the same expected version) on
    /// any failure. Callers serialize it.
    private func runProfileSync(uid: String) async -> ProfileSyncResult {
        let sb = SupabaseService.shared
        guard syncUid == uid, var engine = syncEngine else { return .failed }
        engine.beginCycle()
        defer { if syncUid == uid { syncEngine = engine }; saveSyncRecord(engine.record, uid) }
        while true {
            switch engine.next(local: exportProfileJSON(base: engine.record.base), today: Self.gmtDay()) {
            case .done(let outcome):
                switch outcome {
                case .saved, .upToDate, .pulled:
                    if outcome == .pulled { Telemetry.event("profile_merged", ["source": "pull"]) }
                    return .saved
                case .gaveUp:
                    Telemetry.nonFatal("profile_save_failed", ["reason": "conflicts"])
                    return .gaveUp
                case .blocked:
                    Telemetry.nonFatal("profile_save_failed", ["reason": "unacked_limit"])
                    return .failed
                case .failed:
                    return .failed
                }
            case .load:
                saveSyncRecord(engine.record, uid)
                let read = await readProfileRow(uid)
                // Signed out / switched account meanwhile: keep the record, apply nothing.
                guard syncUid == uid, sb.isSignedIn, sb.userId == uid else { return .failed }
                if let merged = engine.handleLoad(read, local: exportProfileJSON(base: engine.record.base)),
                   !applyProfileJSON(merged) {
                    Telemetry.nonFatal("profile_merge_failed", ["stage": "pull"])
                }
            case .send(let req, let stamped):
                // The stamped (pruned) state is now the live state; pending + unacked
                // are on disk before anything is sent.
                applySyncMeta(from: stamped)
                syncEngine = engine
                saveSyncRecord(engine.record, uid)
                let resp: ProfileSaveResponse
                switch req {
                case .rpc(let state, let version):
                    resp = await sb.saveProfileVersioned(state, expectedVersion: version, expectedUserId: uid)
                case .legacy(let state):
                    resp = await sb.saveProfile(state, expectedUserId: uid) ? .legacySaved : .failed(reason: "legacy")
                }
                guard syncUid == uid, sb.isSignedIn, sb.userId == uid else { return .failed }
                if let merged = engine.handleSave(resp, local: exportProfileJSON(base: engine.record.base)),
                   !applyProfileJSON(merged) {
                    Telemetry.nonFatal("profile_merge_failed", ["stage": "save"])
                }
            }
            syncEngine = engine
            saveSyncRecord(engine.record, uid)
        }
    }

    /// The account's row, for the sync cycle.
    private func readProfileRow(_ uid: String) async -> ProfileRowRead {
        switch await SupabaseService.shared.loadProfile(userId: uid) {
        case .found(let data, let version):
            guard let state = (try? JSONSerialization.jsonObject(with: data)) as? ProfileJSON else { return .failed }
            return .found(state: state, version: version)
        case .empty(let rowExists, let version):
            return .found(state: nil, version: version ?? (rowExists ? nil : 0))
        case .failed:
            return .failed
        }
    }

    // MARK: Profile ownership, sync record, recovery

    private func makeSyncEngine(_ uid: String) -> ProfileSyncEngine {
        ProfileSyncEngine(record: loadSyncRecord(uid), deviceId: profileDeviceId)
    }

    /// Stable id of this install for `_sync.saves.<deviceId>`.
    private var profileDeviceId: String {
        if let id = defaults.string(forKey: "cx.profileSync.deviceId"), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: "cx.profileSync.deviceId")
        return id
    }

    /// Which account the live local progress belongs to (set when it was
    /// applied from / claimed for that account; cleared on sign-out).
    private var localProfileOwner: String? {
        get { defaults.string(forKey: "cx.profileSync.localOwner") }
        set { defaults.set(newValue, forKey: "cx.profileSync.localOwner") }
    }

    /// Adoption rule (§4.4): an old store build kept no owner marker — its local
    /// progress belongs to the account whose session it had stored. Captured once,
    /// on the first launch of this build; cleared after the first bind / sign-out.
    private var legacyProfileOwner: String? {
        get { defaults.string(forKey: "cx.profileSync.legacyOwner") }
        set { defaults.set(newValue, forKey: "cx.profileSync.legacyOwner") }
    }

    private static func migrateProfileOwner(_ d: UserDefaults) {
        guard !d.bool(forKey: "cx.profileSync.ownerMigrated") else { return }
        d.set(true, forKey: "cx.profileSync.ownerMigrated")
        // A build with owner markers (v1+) has already decided ownership.
        guard d.string(forKey: "cx.profileSync.localOwner") == nil,
              d.bool(forKey: "cx.hasBoundAccount"),
              let uid = d.string(forKey: "cx.sbUserId"), !uid.isEmpty else { return }
        d.set(uid, forKey: "cx.profileSync.legacyOwner")
    }

    private func localOwnership(for uid: String) -> ProfileLocalOwnership {
        let owner = localProfileOwner, legacy = legacyProfileOwner
        if owner == uid || (owner == nil && legacy == uid) { return .owned }
        if owner != nil || legacy != nil { return .otherAccount }
        return .guest
    }

    private func loadSyncRecord(_ uid: String) -> ProfileSyncRecord {
        ProfileSyncRecord(data: defaults.data(forKey: ProfileSyncRecord.key(uid))) ?? ProfileSyncRecord()
    }

    private func saveSyncRecord(_ r: ProfileSyncRecord, _ uid: String) {
        if let d = r.encoded() { defaults.set(d, forKey: ProfileSyncRecord.key(uid)) }
    }

    /// §6: keep the pre-merge local profile + server copy on the device (90 days)
    /// and upload it to `profile_recovery` when the server has it (404 → stays local).
    private func keepRecoveryCopy(uid: String, result r: ProfileBootstrapResult) {
        guard let local = r.recoveryLocal else { return }
        let key = ProfileRecoveryStore.key(uid)
        if let d = ProfileRecoveryStore.appending(defaults.data(forKey: key), outcome: (r.recoveryReason ?? r.outcome.rawValue), local: local,
                                                  server: r.recoveryServer, shortfall: r.shortfall,
                                                  now: Date().timeIntervalSince1970) {
            defaults.set(d, forKey: key)
        }
        let server = r.recoveryServer, shortfall = r.shortfall, reason = (r.recoveryReason ?? r.outcome.rawValue)
        Task { await SupabaseService.shared.uploadProfileRecovery(reason: reason, local: local, server: server,
                                                                   shortfall: shortfall, expectedUserId: uid) }
    }

    // MARK: Profile JSON (keeps the other platform's keys)

    private static func storeJSON(_ v: ProfileJSON?, _ key: String, _ d: UserDefaults) {
        if let v, let data = try? JSONSerialization.data(withJSONObject: v) { d.set(data, forKey: key) }
        else { d.removeObject(forKey: key) }
    }

    /// Record a once-only reward (`_awards`, PROFILE_SYNC.md §2): `amounts` are
    /// doc-shaped (same paths as the profile JSON) and exactly what was granted.
    private func grantAward(_ key: String, _ amounts: ProfileJSON) {
        var a = awards ?? [:]
        a[key] = ["d": Self.gmtDay(), "v": amounts] as [String: Any]
        awards = a
    }

    /// The live `_sync` / `_awards` become those of `doc` (a stamped save or a merge).
    private func applySyncMeta(from doc: ProfileJSON) {
        awards = doc[ProfileMerge.awardsKey] as? ProfileJSON
        syncMeta = doc[ProfileMerge.syncKey] as? ProfileJSON
    }

    /// Keys this build writes (top level and inside `sim`). Anything else in the
    /// server JSON belongs to the other app and is carried through untouched.
    private static let profileKeys: Set<String> = [
        "lifetimeXP", "coins", "life", "displayName", "country", "streak", "lastActiveEpochDay",
        "highestStreak", "streakFreezes", "activeDays", "lastLifeDay", "lastEnergyTS", "solvedDailyDays",
        "solvedCaseIDs", "caseTrophies", "specialtySolved", "casesSolved", "casesFinished", "weeklyXP",
        "leagueCasesThisWeek", "lastLeagueWeek", "gold", "silver", "bronze", "topThreeFinishes",
        "leagueTier", "lastLeagueResultWeek", "sim", "avgHistory", "avgCount", "mcq", "scoreHistory",
        "competencies", "examMode"]
    private static let simKeys: Set<String> = [
        "freeSimCaseUsed", "simCasesThisWeek", "lastSimWeek", "solvedSimCaseIDs", "inProgressSim"]
    /// Set-valued lists: kept in the server's order, new members appended sorted,
    /// so an unchanged set always exports identically (no phantom "changes").
    private static let setKeys = ["activeDays", "solvedDailyDays", "solvedCaseIDs"]

    /// The account profile as JSON, overlaid on `base` (the last server state)
    /// so keys only the other platform writes (position, caseCompletedAt,
    /// caseXP, …), top level and inside `sim`, survive this device's saves.
    /// `_awards` / `_sync` are the live sync metadata.
    func exportProfileJSON(base: ProfileJSON?) -> ProfileJSON {
        guard let data = try? JSONEncoder().encode(exportProfile()),
              var known = (try? JSONSerialization.jsonObject(with: data)) as? ProfileJSON else {
            Telemetry.nonFatal("profile_save_failed", ["reason": "encode"])
            return base ?? [:]
        }
        for k in Self.setKeys { known[k] = Self.stableOrder(known[k], like: base?[k]) }
        var out = base ?? [:]
        for k in Self.profileKeys where known[k] == nil && out[k] != nil { out[k] = NSNull() }
        for (k, v) in known where k != "sim" { out[k] = v }
        if let simKnown = known["sim"] as? ProfileJSON {
            let baseSim = base?["sim"] as? ProfileJSON
            var sim = baseSim ?? [:]
            for k in Self.simKeys where simKnown[k] == nil && sim[k] != nil { sim[k] = NSNull() }
            for (k, v) in simKnown { sim[k] = v }
            sim["solvedSimCaseIDs"] = Self.stableOrder(simKnown["solvedSimCaseIDs"], like: baseSim?["solvedSimCaseIDs"])
            out["sim"] = sim
        }
        out[ProfileMerge.awardsKey] = awards
        out[ProfileMerge.syncKey] = syncMeta
        #if DEBUG
        // Local AMC preview (CX_AMC_DEMO): exam-mode changes stay on this device.
        if ProcessInfo.processInfo.environment["CX_AMC_DEMO"] != nil { out["examMode"] = base?["examMode"] ?? NSNull() }
        #endif
        return out
    }

    private static func stableOrder(_ value: Any?, like base: Any?) -> Any? {
        guard let items = value as? [Any] else { return value }
        let baseItems = (base as? [Any]) ?? []
        var kept: [Any] = []
        for b in baseItems where items.contains(where: { ProfileMerge.deepEqual($0, b) })
                              && !kept.contains(where: { ProfileMerge.deepEqual($0, b) }) {
            kept.append(b)
        }
        let extra = items.filter { x in !kept.contains(where: { ProfileMerge.deepEqual($0, x) }) }
            .sorted { "\($0)".localizedStandardCompare("\($1)") == .orderedAscending }
        return kept + extra
    }

    /// Apply a profile JSON through the normal `applyProfile` path (plus its sync
    /// metadata). False (and nothing applied) if it doesn't decode.
    @discardableResult
    private func applyProfileJSON(_ json: ProfileJSON) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let p = try? JSONDecoder().decode(ProfileState.self, from: data) else { return false }
        applyProfile(p)
        applySyncMeta(from: json)
        return true
    }

    // MARK: - League promotion

    /// Apply last week's league finish: if the player landed in the promotion
    /// zone (the top third of their room), promote them one tier (capped at
    /// Diamond) and award coins + XP scaled by rank and the new league. Returns
    /// the reward to celebrate, or nil if they didn't promote. `groupSize` is
    /// how many players were in the room — the zones are a third of that, so a
    /// part-full room still moves only a third (and a room under
    /// `Seed.leagueMinPlayers` moves nobody).
    /// `week` = the week recorded in `lastLeagueResultWeek` for this rollover (the
    /// `_awards` key `league:<week>`).
    func applyLeagueResult(rank: Int, groupSize: Int, week: Int = AppState.gmtWeek()) -> LeagueReward? {
        guard rank >= 1 else { return nil }
        let zones = LeagueZones(size: groupSize)
        if zones.isPromotion(rank: rank) {
            // Promotion zone → move up a tier and earn coins (top 3 earn the most).
            let from = league
            if let next = from.next { leagueTier = next.rawValue }   // promote (Diamond stays)
            if rank <= 3 { topThreeFinishes += 1 }
            let award = rank <= 3 ? Seed.leagueTopThreeReward : Seed.leaguePromotionReward
            coins += award
            let reward = LeagueReward(rank: rank, league: league, coins: award)
            lifetimeXP += reward.xp
            // One league result per account per week (§2).
            var amounts: ProfileJSON = ["coins": award, "lifetimeXP": reward.xp]
            if rank <= 3 { amounts["topThreeFinishes"] = 1 }
            grantAward("league:\(week)", amounts)
            return reward
        }
        // Safe zone (middle) → stay in the league and earn a small coin reward.
        if rank <= zones.safeThrough {
            coins += Seed.leagueSafeReward
            grantAward("league:\(week)", ["coins": Seed.leagueSafeReward])
        }
        return nil   // demotion (bottom zone) is handled by applyLeagueDemotion
    }

    /// Apply last week's finish when it lands in the demotion zone (the bottom
    /// third of the room): drop one tier (Bronze is the floor) and return a
    /// setback to commiserate. Returns nil if they finished in a safe rank, or
    /// if the room was too small to move anyone.
    func applyLeagueDemotion(rank: Int, groupSize: Int) -> SetbackInfo? {
        let zones = LeagueZones(size: groupSize)
        guard zones.isDemotion(rank: rank) else { return nil }
        let from = league
        let dropped = from.rawValue > 0
        if dropped { leagueTier = from.rawValue - 1 }                  // demote (Bronze stays)
        return .demoted(to: league, dropped: dropped)
    }

    /// Mark that we've processed league results up to (and including) `week`.
    func markLeagueResultProcessed(week: Int) {
        if week > lastLeagueResultWeek { lastLeagueResultWeek = week }
    }

    /// Whole days since the Unix epoch in **GMT** (all daily resets are at GMT 00:00).
    nonisolated static func gmtDay(_ date: Date = Date()) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "GMT")!
        let start = cal.startOfDay(for: date)
        return Int(start.timeIntervalSince1970 / 86_400)
    }

    /// League week index (Mon-anchored, GMT). Leagues reset each week.
    nonisolated static func gmtWeek(_ date: Date = Date()) -> Int {
        // Unix epoch (1970-01-01) was a Thursday; shift by 4 days so weeks start Monday.
        return (gmtDay(date) + 4) / 7
    }

    /// Whole days remaining in the current league week (for "resets in N days").
    var leagueDaysLeft: Int {
        let dayInWeek = (Self.gmtDay() + 4) % 7      // 0 = Monday … 6 = Sunday
        return Swift.max(1, 7 - dayInWeek)
    }

    /// Top up time-based energy regen and roll the league over on a new week.
    /// Safe to call repeatedly (idempotent between accrued whole units).
    func refreshForNewDay() {
        regenerateEnergy()
        lastLifeDay = Self.gmtDay()
        // Roll the league over at the start of each new week.
        let week = Self.gmtWeek()
        if week != lastLeagueWeek {
            weeklyXP = 0
            leagueCasesThisWeek = 0
            lastLeagueWeek = week
        }
        // Reset the simulator weekly cap at the start of each new week.
        if week != lastSimWeek {
            simCasesThisWeek = 0
            lastSimWeek = week
        }
    }

    // MARK: Energy regeneration
    /// Energy regenerated per minute — 0.0694444…/min = exactly 100 over 24 hours.
    static let energyRegenPerMinute = 100.0 / (24.0 * 60.0)

    /// Grant the energy accrued since `lastEnergyDate`, capped at `maxLife`.
    /// Energy is fractional, so it accrues continuously (no whole-unit remainder
    /// to carry) and the clock simply advances to now.
    func regenerateEnergy() {
        guard life < Self.maxLife else { lastEnergyDate = Date(); return }
        let now = Date()
        let minutes = now.timeIntervalSince(lastEnergyDate) / 60.0
        guard minutes > 0 else { return }
        let gained = minutes * Self.energyRegenPerMinute
        guard gained > 0 else { return }
        life = Swift.min(Self.maxLife, life + gained)
        lastEnergyDate = now
    }

    func solvedDaily(day: Int) -> Bool { solvedDailyDays.contains(day) }

    // MARK: Solved cases (per-case, by id)
    func isCaseSolved(_ id: UUID) -> Bool { solvedCaseIDs.contains(id.uuidString) }

    /// Simulator cases are keyed by their string id (not a UUID).
    func isSimCaseSolved(_ id: String) -> Bool { solvedSimCaseIDs.contains(id) }
    func markSimCaseSolved(_ id: String) {
        guard !id.isEmpty else { return }
        solvedSimCaseIDs.insert(id)
    }

    // MARK: Case review rotation (random-pool cooldown for low scores)
    /// Below this XP a completed case is "needs review" — not counted solved and
    /// re-served in the random section after the cooldown. Matches `CaseSession.solvedXP`.
    static let reviewThresholdXP = 40
    /// The pass mark (out of 100). Below it a case stays unsolved: no lifetime
    /// XP is added and it doesn't count toward the case total.
    static let passingScore = 40
    /// The pass mark for simulator cases (out of 100) — lower than practice
    /// cases. Below it the simulator case stays unsolved and adds nothing.
    static let simPassingScore = 20
    /// Days a low-scoring case is held out of the random pool before it's due again.
    static let reviewCooldownDays = 14.0

    /// Record a case completion (any score) — its most recent XP and the time.
    /// Called on every energy-costing random-case finish; scoring is unchanged.
    func recordCompletion(_ id: UUID, xp: Int) {
        caseCompletedAt[id.uuidString] = Date().timeIntervalSince1970
        caseLastXP[id.uuidString] = xp
    }
    /// Played to a result at least once (or solved before completion-tracking existed).
    func isCaseCompleted(_ id: UUID) -> Bool {
        caseCompletedAt[id.uuidString] != nil || solvedCaseIDs.contains(id.uuidString)
    }
    /// A completed case whose most recent score was below the review threshold.
    func caseNeedsReview(_ id: UUID) -> Bool {
        guard let xp = caseLastXP[id.uuidString] else { return false }
        return xp < Self.reviewThresholdXP
    }
    /// A low-scoring case whose 14-day cooldown has elapsed — due to reappear.
    func isReviewDue(_ id: UUID) -> Bool {
        guard caseNeedsReview(id), let ts = caseCompletedAt[id.uuidString] else { return false }
        return (Date().timeIntervalSince1970 - ts) / 86_400 >= Self.reviewCooldownDays
    }
    /// May appear in the random pool while unfinished, or once a low-scoring
    /// completion is due for review. A case that's ever been solved is held out
    /// for good — an admin edit (which keeps the case's id) or a later low-scoring
    /// replay never flips it back to unsolved. Cases still inside their review
    /// cooldown are also held out.
    func availableForRandom(_ id: UUID) -> Bool {
        if isCaseSolved(id) { return false }
        return !isCaseCompleted(id) || isReviewDue(id)
    }
    /// Mark a case solved. The first time a given case is solved, it also counts
    /// toward that specialty's mastery trophy.
    func markCaseSolved(_ id: UUID, specialty: String = "") {
        let (inserted, _) = solvedCaseIDs.insert(id.uuidString)
        let sp = specialty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard inserted, !sp.isEmpty else { return }
        let n = (specialtySolved[sp] ?? 0) + 1
        specialtySolved[sp] = n
        // A case's first solve counts toward its specialty once per account (§2).
        grantAward("solve:\(id.uuidString)", ["specialtySolved": [sp: 1]])
        // Mastery-trophy coin reward, paid once as each tier is reached.
        let tier: (level: Int, reward: Int)?
        switch n {
        case Self.bronzeMastery: tier = (1, Self.bronzeTrophyReward)
        case Self.silverMastery: tier = (2, Self.silverTrophyReward)
        case Self.goldMastery:   tier = (3, Self.goldTrophyReward)
        default: tier = nil
        }
        if let tier {
            coins += tier.reward
            grantAward("mastery:\(sp):\(tier.level)", ["coins": tier.reward])
        }
    }

    // MARK: Specialty mastery trophies (count of solved cases per specialty)
    /// Cumulative solve totals to earn each trophy. The card chips show this as
    /// three segments — Bronze: first 10, Silver: next 50 (→60), Gold: next 100 (→160).
    static let bronzeMastery = 10, silverMastery = 60, goldMastery = 160
    /// Coins paid once when a specialty reaches each mastery trophy tier.
    static let bronzeTrophyReward = 500, silverTrophyReward = 1000, goldTrophyReward = 1000

    /// Record that the user was active today. Advances the streak on a
    /// consecutive day; a Streak Freeze covers each missed day, otherwise the
    /// streak resets. No-op if already counted today.
    func registerDailyActivity() {
        let today = Self.gmtDay()
        guard lastActiveEpochDay != today else { return }   // already counted today
        var freezesUsed = 0
        if lastActiveEpochDay == 0 {
            streak = 1                                      // first ever play
        } else {
            let missed = Swift.max(0, today - lastActiveEpochDay - 1)
            if missed == 0 {
                streak += 1
            } else if missed <= streakFreezes {
                streakFreezes -= missed                     // freezes save the streak
                freezesUsed = missed
                streak += 1
            } else {
                // Queue the commiseration — surfaced once the case flow closes, so
                // its sheet doesn't erupt over the in-progress case's outcome.
                if streak > 0 { queuedStreakLoss = streak }
                streak = 1                                  // streak broken
            }
        }
        lastActiveEpochDay = today
        activeDays.insert(today)
        let brokeRecord = streak > highestStreak
        if brokeRecord { highestStreak = streak }              // track the record
        // Daily-activity coin rewards (see Cortex Shop → How to Earn Coins).
        var granted = 0
        if streak > 0 {
            granted += 100                                      // completed today's daily streak
            if brokeRecord && streak > 1 { granted += 500 }     // broke your highest-ever streak
            if streak % 10 == 0 { granted += 500 }              // every 10-day streak milestone
            coins += granted
        }
        // Once per account per day (PROFILE_SYNC.md §2): the same day on two devices counts once.
        var amounts: ProfileJSON = [:]
        if granted > 0 { amounts["coins"] = granted }
        if freezesUsed > 0 { amounts["streakFreezes"] = -freezesUsed }
        if !amounts.isEmpty { grantAward("daily:\(today)", amounts) }
    }

    /// Streaks are no longer shown in the app, so a queued streak-loss is just
    /// cleared — the "Streak Lost" sheet never appears.
    func surfaceQueuedSetback() {
        queuedStreakLoss = nil
    }

    /// Pro's weekly simulator ceiling — at most 30 simulator cases per week.
    /// Applies only while Credits are switched OFF server-side
    /// (`SupabaseService.creditsActive == false`); once Credits are on, they
    /// replace this limit.
    static let maxSimulatorPerWeek = 30
    /// Simulator cases a Pro player still has this week (0 for a maxed-out week).
    var simulatorWeeklyRemaining: Int { Swift.max(0, Self.maxSimulatorPerWeek - simCasesThisWeek) }
    /// Whether a Pro player may start another simulator case this week.
    var canStartSimulatorThisWeek: Bool { simCasesThisWeek < Self.maxSimulatorPerWeek }

    /// Record that a Pro player started a simulator case (counts toward the
    /// weekly cap). Rolls the week first so a new week resets the count.
    func recordSimulatorStart() {
        refreshForNewDay()
        simCasesThisWeek += 1
    }

    /// A simulator case left mid-way, enough to resume it or decide its fate.
    struct InProgressSim: Codable, Equatable {
        var encounterId: String
        var caseId: String
        var title: String
        var phase: String
    }

    /// Remember the case the player just started so it can be resumed if they
    /// leave before the debrief. Its energy + weekly slot were already charged at
    /// start, so neither resuming nor discarding changes the balance.
    func setSimInProgress(encounterId: String, caseId: String, title: String, phase: String) {
        guard !encounterId.isEmpty, !caseId.isEmpty else { return }
        inProgressSim = InProgressSim(encounterId: encounterId, caseId: caseId, title: title, phase: phase)
    }
    /// Keep the saved phase current as the player moves through the encounter.
    func updateSimInProgressPhase(_ phase: String) {
        guard var v = inProgressSim else { return }
        v.phase = phase
        inProgressSim = v
    }
    /// Drop the saved case — on completion (debrief) or when the player discards it.
    func clearSimInProgress() { inProgressSim = nil }

    /// Device-local: the encounter the player last set aside (Cancel / Start
    /// over), so it's never offered again even if the cloud restores the record.
    static let simResumeDismissedKey = "cx.simResumeDismissed"

    /// The saved left-unfinished encounter to offer when the player opens
    /// `caseId` again, or nil to start a new one as usual. Same rules as the
    /// launch prompt: Pro only, the same case, not an encounter set aside.
    /// (Before 2026-12-15 opening the case again silently started a NEW
    /// encounter and overwrote this record, so the progress was lost.)
    func resumableSim(forCase caseId: String) -> InProgressSim? {
        guard isPro, let p = inProgressSim, p.caseId == caseId,
              UserDefaults.standard.string(forKey: Self.simResumeDismissedKey) != p.encounterId else { return nil }
        return p
    }

    /// Cancel / "Start over" on a resume prompt: forget the saved encounter and
    /// never offer it again on this device. No refund — it was charged.
    func setSimInProgressAside() {
        if let p = inProgressSim {
            UserDefaults.standard.set(p.encounterId, forKey: Self.simResumeDismissedKey)
        }
        clearSimInProgress()
    }

    /// Record that the (free) player has used their one free simulator case —
    /// set the moment the case OPENS (not when it's finished). After this the free case is Pro-locked like every other simulator case.
    /// No-op for Pro players and if already set.
    func markFreeSimCaseUsed() {
        guard !isPro, !freeSimCaseUsed else { return }
        freeSimCaseUsed = true
    }

    /// Whether this player can play the given simulator case right now.
    /// • Pro → every case is unlocked.
    /// • Free → ONLY the one designated free case, and ONLY until they've opened
    ///   it once. After that the free case re-locks and the whole catalogue is
    ///   Pro-locked until they subscribe.
    func isSimCaseUnlocked(isFree: Bool) -> Bool {
        isPro || (isFree && !freeSimCaseUsed)
    }

    // MARK: Level & skill (XP-based progression)
    /// Player level, starting at 1. Advancing from level L → L+1 costs L×100 XP.
    var level: Int { Self.level(forXP: lifetimeXP) }
    nonisolated static func level(forXP xp: Int) -> Int {
        var lvl = 1, spent = 0
        while spent + lvl * 100 <= xp { spent += lvl * 100; lvl += 1 }
        return lvl
    }
    /// XP earned within the current level, and the XP needed to reach the next.
    var levelProgress: (into: Int, needed: Int) {
        var lvl = 1, spent = 0
        while spent + lvl * 100 <= lifetimeXP { spent += lvl * 100; lvl += 1 }
        return (lifetimeXP - spent, lvl * 100)
    }
    /// The player's current skill rank/title.
    var skill: SkillRank { Seed.skill(forLevel: level) }

    /// Total XP required to reach a given level.
    nonisolated static func xpForLevel(_ level: Int) -> Int { 50 * (level - 1) * level }
    /// Progress through the current skill band and the next skill (nil at top).
    var skillProgress: (into: Int, needed: Int, next: SkillRank?) {
        let band = (level - 1) / 10 + 1
        let bandStartXP = Self.xpForLevel((band - 1) * 10 + 1)
        guard band < Seed.skillRanks.count else { return (lifetimeXP - bandStartXP, 0, nil) }
        let nextStartXP = Self.xpForLevel(band * 10 + 1)
        return (lifetimeXP - bandStartXP, nextStartXP - bandStartXP, Seed.skill(forLevel: band * 10 + 1))
    }

    /// Award XP — the lifetime score that drives levels, plus the weekly score
    /// that drives the league leaderboard.
    func award(xp: Int) { lifetimeXP += xp; weeklyXP += xp }

    /// Award coins — the spendable currency.
    func award(coins amount: Int) { coins += amount }

    /// Record a case finished with the correct diagnosis. Awards a trophy tier
    /// (an achievement) based on the share of the case's reward that was earned.
    /// Coins are awarded only from the case payout (see `award(coins:)`), so the
    /// wallet always matches the amount shown on the outcome screen.
    func recordCaseSolved(_ id: UUID, earned: Int, outOf maxReward: Int) {
        casesSolved += 1
        let ratio = maxReward > 0 ? Double(earned) / Double(maxReward) : 0
        let tier: Int
        if ratio >= 1.0       { gold += 1;   tier = 3 }
        else if ratio >= 0.8  { silver += 1; tier = 2 }
        else                  { bronze += 1; tier = 1 }
        // Record this case's trophy on its Practice card, keeping the best tier.
        caseTrophies[id.uuidString] = Swift.max(caseTrophies[id.uuidString] ?? 0, tier)
    }

    /// Record that a case was finished (any outcome). Drives league qualification.
    func recordCaseFinished() {
        casesFinished += 1
        refreshForNewDay()            // make sure the week is current before counting
        leagueCasesThisWeek += 1
    }

    /// Average score = lifetime XP ÷ cases (0 before the first case).
    var averageScore: Double {
        casesFinished > 0 ? Double(lifetimeXP) / Double(casesFinished) : 0
    }

    // MARK: MCQs
    /// Record an answer. Correct → retired from the random loop. Wrong → due
    /// again after a random 15–20 further answers.
    func recordMCQ(_ id: String, correct: Bool) {
        var p = mcqProgress
        p.answered += 1
        if correct {
            if !p.correctIDs.contains(id) { p.correctIDs.append(id) }
            p.reviewDue[id] = nil
        } else {
            p.correctIDs.removeAll { $0 == id }
            p.reviewDue[id] = p.answered + Int.random(in: 15...20)
        }
        mcqProgress = p
    }

    func isMCQMastered(_ id: String) -> Bool { mcqProgress.correctIDs.contains(id) }
    func mcqNeedsReview(_ id: String) -> Bool { mcqProgress.reviewDue[id] != nil }
    /// Servable in the random loop right now: not mastered, and either new or a
    /// review that has come due.
    func isMCQReadyNow(_ id: String) -> Bool {
        guard !isMCQMastered(id) else { return false }
        guard let due = mcqProgress.reviewDue[id] else { return true }
        return due <= mcqProgress.answered
    }

    /// The next MCQ for the random loop: a review that has come due first, else a
    /// fresh (never-mastered, not-pending) question at random. If only pending
    /// reviews remain, the soonest one is served. nil = everything mastered.
    func nextRandomMCQ(from pool: [MCQ], excluding current: String? = nil) -> MCQ? {
        let p = mcqProgress
        let candidates = pool.filter { $0.id != current }
        let due = candidates.filter { (p.reviewDue[$0.id] ?? .max) <= p.answered }
        if let d = due.randomElement() { return d }
        let fresh = candidates.filter { !p.correctIDs.contains($0.id) && p.reviewDue[$0.id] == nil }
        if let f = fresh.randomElement() { return f }
        let pending = candidates.filter { p.reviewDue[$0.id] != nil }
        return pending.min { (p.reviewDue[$0.id] ?? .max) < (p.reviewDue[$1.id] ?? .max) }
    }

    /// Keep the chart in step with lifetime XP and the case count. Runs whenever
    /// either changes: a new case count adds a point; any other XP change (e.g.
    /// the XP landing just before the case is counted) updates the latest point,
    /// so the last point always equals lifetime XP ÷ cases. Keeps the latest 50.
    /// Add one finished simulator case's competency results to the Insights totals.
    func recordCompetencies(_ result: CaseCompetencyResult) {
        competencies.add(result)
    }

    func syncAverageHistory() {
        guard casesFinished > 0 else { return }
        let avg = averageScore
        if averageHistory.isEmpty || casesFinished > averageHistoryCount {
            averageHistory.append(avg)
        } else {
            averageHistory[averageHistory.count - 1] = avg
        }
        averageHistoryCount = casesFinished
        if averageHistory.count > 50 { averageHistory.removeFirst(averageHistory.count - 50) }

        // Lifetime score vs cases solved: one point per case count — a new point
        // when the count goes up, otherwise the latest point follows the score.
        let point = ScorePoint(cases: casesFinished, score: lifetimeXP)
        if let last = scoreHistory.last, last.cases == casesFinished {
            if last.score != lifetimeXP { scoreHistory[scoreHistory.count - 1] = point }
        } else if (scoreHistory.last?.cases ?? -1) < casesFinished {
            scoreHistory.append(point)
        }
        if scoreHistory.count > 200 { scoreHistory.removeFirst(scoreHistory.count - 200) }
    }

    /// Call when ANY case (practice or simulator) is completed. The first time
    /// this ever happens we surface the Pro paywall once (non-Pro users only); the
    /// sticky flag ensures it never appears again.
    func noteCaseCompleted() {
        guard !firstCasePaywallShown else { return }
        firstCasePaywallShown = true
        if !isPro { showFirstCasePaywall = true }
    }

    /// Cases a trainee must finish this week to enter the league leaderboard.
    static let casesToQualify = 1
    /// True once the user has finished at least one case this league week.
    var qualifiedForLeague: Bool { leagueCasesThisWeek >= Self.casesToQualify }
}

// MARK: - Departments (home list)
struct Department: Identifiable {
    let id = UUID()
    let name: String
    let emoji: String
    /// Mystery one-liner shown on the Clinical-mode card.
    let teaser: String
    var bronze: Int = 0
    var silver: Int = 0
    var gold: Int = 0
    /// The curated mystery case opened from this department card.
    let caseRef: ClinicalCase
}

/// A skill-rank title derived from the player's level (every 10 levels = next
/// rank): Medical Student → Intern → Resident → … → Super Specialist.
struct SkillRank: Identifiable {
    let id = UUID()
    let name: String
    let subtitle: String
    let icon: String
    let color: Color
}

// MARK: - Clinical case
// Codable so admin-uploaded cases can be persisted to disk (see ContentStore).
struct ClinicalCase: Identifiable, Codable {
    var id = UUID()
    let specialty: String
    let patientName: String
    let gender: String
    let age: String
    let chiefComplaint: String
    let infoCards: [InfoCard]
    let tests: [TestOption]
    let diagnosisQuestion: String
    let diagnoses: [DiagnosisOption]
    let treatments: [TreatmentOption]
    let outcomeTitle: String
    let outcomeBody: String
    let xpReward: Int
    /// Optional structured Mentor Insight, unlocked with coins on the answer screen.
    var mentorInsight: MentorInsightContent? = nil
    /// Optional presenting vitals (BP, PR, RR, SpO₂, Temperature, BMI).
    var vitals: Vitals? = nil
    // Presentation fields for the rich case card (all optional with fallbacks).
    var title: String? = nil        // dramatic case title, e.g. "Collapse in the Night"
    var teaser: String? = nil       // narrative hook shown on the card
    var imageName: String? = nil    // hero image asset name (added to the app)
    var difficulty: Int? = nil      // 1 (easy) … 5 (hard) — pips when no label is authored
    /// Authored difficulty label (e.g. "Intern"). Shown in place of the pips.
    var difficultyLabel: String? = nil
    // Case metadata, all optional.
    var occupation: String? = nil       // e.g. "Elementary School Teacher"
    var duration: String? = nil         // of the presenting complaint, e.g. "3 months"
    var setting: String? = nil          // e.g. "Primary Care Clinic (OPD)"
    var guidelineFocus: String? = nil   // e.g. "NHLBI EPR-4 / GINA Guidelines"
    /// If this case came from the server it arrives answer-stripped; this points
    /// back to the row so the attempt can be graded server-side (where the
    /// answers live). `nil` for built-in cases, which carry their own key.
    var remote: RemoteRef? = nil
}

/// Where a server case lives, so we can grade it remotely.
struct RemoteRef: Codable, Equatable {
    var source: String   // "content" (clinical/daily)
    var id: String       // the table row's UUID
}

/// One teaching pearl: the title the player taps, and the note it opens.
struct ClinicalPearl: Codable, Equatable {
    var title: String = ""
    var body: String = ""
    var isEmpty: Bool { title.trimmed.isEmpty && body.trimmed.isEmpty }
}

/// Coin-locked expert teaching attached to a case (shown on the answer screen).
struct MentorInsightContent: Codable, Equatable {
    var reasoning: String = ""            // core clinical insights / expert reasoning
    var differentials: String = ""        // why other diagnoses didn't fit
    var testRationale: String = ""        // test selection rationale
    var treatmentSequencing: String = ""  // treatment priorities & sequencing
    var pearls: [ClinicalPearl] = []      // clinical pearls, one button each

    init(reasoning: String = "", differentials: String = "", testRationale: String = "",
         treatmentSequencing: String = "", pearls: [ClinicalPearl] = []) {
        self.reasoning = reasoning
        self.differentials = differentials
        self.testRationale = testRationale
        self.treatmentSequencing = treatmentSequencing
        self.pearls = pearls
    }

    // Tolerant decoding: every field is optional-with-default, so stored payloads
    // predating a key — or carrying retired ones — still decode cleanly.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String { ((try? c.decodeIfPresent(String.self, forKey: k)) ?? nil) ?? "" }
        reasoning = str(.reasoning)
        differentials = str(.differentials)
        testRationale = str(.testRationale)
        treatmentSequencing = str(.treatmentSequencing)
        // `pearls` was authored as one prose blob before it became a list of
        // titled pearls; a stored blob decodes as a single untitled pearl.
        if let list = ((try? c.decodeIfPresent([ClinicalPearl].self, forKey: .pearls)) ?? nil) {
            pearls = list.filter { !$0.isEmpty }
        } else {
            let blob = str(.pearls)
            pearls = blob.trimmed.isEmpty ? [] : [ClinicalPearl(title: "", body: blob)]
        }
    }

    var isEmpty: Bool {
        [reasoning, differentials, testRationale, treatmentSequencing]
            .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && pearls.isEmpty
    }
    /// The pearls as prose — used where a section needs plain text (the AI's
    /// case context, and pearls carried over from before they had titles).
    var pearlsText: String {
        pearls.map { $0.title.trimmed.isEmpty ? $0.body : "\($0.title): \($0.body)" }
            .joined(separator: "\n")
    }
    /// Non-empty (title, body) sections in display order.
    var sections: [(String, String)] {
        [("Core clinical insights", reasoning), ("Why other diagnoses didn't fit", differentials),
         ("Test selection rationale", testRationale), ("Treatment priorities & sequencing", treatmentSequencing),
         ("Clinical pearls", pearlsText)]
            .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

extension ClinicalCase {
    /// Card title — the authored title, else the chief complaint.
    var displayTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return chiefComplaint
    }
    /// Card narrative — the authored teaser, else a one-line patient summary.
    var displayTeaser: String {
        if let t = teaser?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return "\(patientName), \(age) — \(chiefComplaint)"
    }
    /// Difficulty 1…5 (defaults to a middle 3).
    var difficultyLevel: Int { Swift.min(5, Swift.max(1, difficulty ?? 3)) }

    /// The animated patient character (patient-1 … patient-30) shown for this
    /// case — the same cast the Simulator uses, picked by age, sex and who gives
    /// the history. Stable per case.
    var avatarName: String {
        let a = age.lowercased()
        let infant = a.contains("week") || a.contains("month") || a.contains("day")
        let years = infant ? 1 : (Int(a.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })) ?? 30)
        return PatientAvatar.pick(age: years, sex: gender,
                                  text: chiefComplaint + " " + (title ?? "") + " " + (teaser ?? ""),
                                  seed: specialty + "|" + patientName + "|" + chiefComplaint)
    }

    /// Info arranged into the standard clinical reading order regardless
    /// of how they were authored: chief complaint → history → physical
    /// examination → anything else (kept in its original relative order).
    var orderedInfoCards: [InfoCard] {
        func rank(_ c: InfoCard) -> Int {
            let t = c.title.lowercased()
            if t.contains("complaint") || t.contains("basic info")
                || t.contains("presenting") || t.contains("presentation") { return 0 }
            if t.contains("history") || t.contains("hx") { return 1 }
            if t.contains("exam") { return 2 }
            return 3
        }
        return infoCards.enumerated()
            .sorted { a, b in
                let ra = rank(a.element), rb = rank(b.element)
                return ra == rb ? a.offset < b.offset : ra < rb
            }
            .map(\.element)
    }
}

struct InfoCard: Identifiable, Codable {
    var id = UUID()
    let title: String
    let bullets: [String]
    let mentor: String
    /// Optional system-grouped findings (e.g. physical exam): each renders as a
    /// heading with its findings as sub-points, alongside any flat `bullets`.
    var groups: [InfoGroup] = []
}

/// A named group of findings inside an info card (e.g. "Respiratory").
struct InfoGroup: Identifiable, Codable, Equatable {
    var id = UUID()
    let system: String
    let findings: [String]

    enum CodingKeys: String, CodingKey { case system, findings }
}

/// Presenting vitals shown on the first case page.
struct Vitals: Codable, Equatable {
    var bp: String = ""
    var pr: String = ""
    var rr: String = ""
    var spo2: String = ""
    var temperature: String = ""
    var bmi: String = ""

    var isEmpty: Bool { pairs.isEmpty }
    /// Non-empty (label, value) pairs in display order.
    var pairs: [(String, String)] {
        [("BP", bp), ("PR", pr), ("RR", rr), ("SpO₂", spo2), ("Temp", temperature), ("BMI", bmi)]
            .filter { !$0.1.trimmed.isEmpty }
    }
}

struct TestOption: Identifiable, Equatable, Codable {
    var id = UUID()
    let category: String
    let name: String
    let result: String
    let helpful: Bool          // drives mentor feedback
    let mentor: String
    /// Optional result image (e.g. an ECG strip or chest X-ray), shown under the
    /// result text. A public URL; empty keeps the plain text-only layout.
    var imageURL: String = ""
    /// Why this test was (in)appropriate here — revealed on the answer screen.
    /// Part of the answer key: stripped from the case until it's been graded.
    var rationale: String = ""
    /// Short label for the role this option plays (e.g. "Definitive /
    /// Segregation Test", "COPD/Emphysema Distractor"), used as the heading of
    /// its rationale. Optional, and an answer: stripped until graded.
    var tag: String = ""
    static func == (l: TestOption, r: TestOption) -> Bool { l.id == r.id }
}

struct DiagnosisOption: Identifiable, Codable {
    var id = UUID()
    let name: String
    let correct: Bool
    /// Why this diagnosis did or didn't fit — revealed on the answer screen.
    /// Part of the answer key: stripped from the case until it's been graded.
    var rationale: String = ""
    /// Short label for the role it plays (e.g. "Definitive Diagnosis"), used as
    /// the heading of its rationale. Optional, and an answer: stripped too.
    var tag: String = ""
}

struct TreatmentOption: Identifiable, Equatable, Codable {
    var id = UUID()
    let category: String
    let name: String
    let appropriate: Bool
    /// Optional grey "dose • frequency • duration" line shown under the name
    /// while choosing. Neutral prescribing info, not an answer — present before
    /// grading. Any/all of the three • parts may be absent (or the whole line).
    var dosing: String = ""
    /// Why this treatment was (in)appropriate here — revealed on the answer
    /// screen. Part of the answer key: stripped until the case has been graded.
    var rationale: String = ""
    /// Short label for the role this option plays, used as the heading of its
    /// rationale. Optional, and an answer: stripped until graded.
    var tag: String = ""
    static func == (l: TreatmentOption, r: TreatmentOption) -> Bool { l.id == r.id }
}

// MARK: - Per-case progress while playing
@MainActor
final class CaseSession: ObservableObject {
    /// The case being played. For server cases this starts answer-stripped and
    /// is replaced with the full (answer-bearing) case once it's been graded.
    @Published private(set) var clinicalCase: ClinicalCase
    @Published var tray: [TestOption] = []
    @Published var pickedDiagnosis: DiagnosisOption?
    @Published var treatmentTray: [TreatmentOption] = []
    /// The in-case hints the player has tapped to reveal (Pro). Kept on the
    /// session so a hint stays open as pages come and go, and so narration only
    /// reads what's actually on screen.
    @Published var revealedMentorHints: Set<String> = []
    /// Server cases are scored remotely; this flips true once the result is in
    /// (or grading failed). The outcome screen waits on it before revealing.
    @Published private(set) var revealed = false
    /// Server grading requires a signed-in player; set when the outcome is
    /// reached without a session, so the outcome screen can prompt sign-in.
    @Published private(set) var needsSignIn = false
    /// A human-readable reason grading failed (e.g. rate-limited, case not found),
    /// so the outcome screen can explain instead of showing a blank 0-XP result.
    @Published private(set) var gradeError: String?

    /// True when the case carries its own answer key (built-in/seed cases).
    /// Server cases arrive stripped of answers and are graded remotely instead.
    var hasLocalKey: Bool { clinicalCase.diagnoses.contains { $0.correct } }

    /// Server-authoritative reward, set when a remote case is graded.
    private var serverXP: Int?
    private var serverCoins: Int?

    // MARK: Display order
    //
    // The pick lists, shuffled once per play so no two players are asked the
    // same arrangement. Tests and treatments shuffle only *within* a category,
    // leaving the authored headings and their order untouched.
    //
    // `clinicalCase` itself is never reordered: grading addresses options by
    // their authored index, so these are strictly a display concern. They hold
    // the same option values (same ids), so picks map back correctly.
    @Published private(set) var shuffledTests: [TestOption] = []
    @Published private(set) var shuffledTreatments: [TreatmentOption] = []
    @Published private(set) var shuffledDiagnoses: [DiagnosisOption] = []

    init(_ c: ClinicalCase) {
        self.clinicalCase = c
        makeDisplayOrder()
    }

    /// Re-roll the display order for the current case. Called once per session,
    /// and again when a graded case replaces the stripped one.
    private func makeDisplayOrder() {
        shuffledTests      = Self.shuffledWithinCategory(clinicalCase.tests, by: \.category)
        shuffledTreatments = Self.shuffledWithinCategory(clinicalCase.treatments, by: \.category)
        shuffledDiagnoses  = clinicalCase.diagnoses.shuffled()
    }

    /// Shuffle the options inside each category, keeping the categories
    /// themselves in the order the author wrote them.
    private static func shuffledWithinCategory<T>(_ items: [T], by category: KeyPath<T, String>) -> [T] {
        var order: [String] = []
        var byCategory: [String: [T]] = [:]
        for item in items {
            let key = item[keyPath: category]
            if byCategory[key] == nil { order.append(key) }
            byCategory[key, default: []].append(item)
        }
        return order.flatMap { byCategory[$0]!.shuffled() }
    }

    var diagnosisCorrect: Bool { pickedDiagnosis?.correct ?? false }

    // MARK: Scoring — Dynamic Pro-Rata Valuation
    //
    // Out of 100: the diagnosis is worth a flat 35, and the remaining 65 is
    // split pro-rata across every correct investigation and treatment the case
    // defines. Each correct pick earns that per-item value (VC); a wrong pick
    // costs half a VC; each recommended item left un-picked costs 0.25·VC.
    // Investigations and treatments are each floored at 0 before summing, so a
    // wasteful tray never drags the total negative. Must stay in lock-step with
    // the server's grade_case() in supabase/setup_all.sql.

    /// Flat award for naming the right diagnosis.
    nonisolated static let diagnosisPoints = 35.0
    /// Split pro-rata across the case's correct investigations + treatments.
    /// `diagnosisPoints + itemPool` is the 100-point maximum.
    nonisolated static let itemPool = 65.0
    /// A wrong pick costs this fraction of one correct pick's value.
    nonisolated static let wrongPickPenalty = 0.5
    /// A recommended item left un-picked costs this fraction.
    nonisolated static let omissionPenalty = 0.25

    /// Correct investigations (helpful tests) + correct treatments — the
    /// pro-rata denominator.
    private var correctItemCount: Int {
        clinicalCase.tests.filter(\.helpful).count + clinicalCase.treatments.filter(\.appropriate).count
    }
    /// Value of one correct clinical decision: the item pool split evenly.
    private var itemValue: Double {
        let n = correctItemCount
        return n > 0 ? Self.itemPool / Double(n) : 0
    }

    /// Diagnosis — flat and all-or-nothing.
    var diagnosisScore: Double { diagnosisCorrect ? Self.diagnosisPoints : 0.0 }

    /// Investigations — floored at 0.
    var investigationScore: Double {
        let vc = itemValue
        var raw = 0.0
        for t in tray { raw += t.helpful ? vc : -Self.wrongPickPenalty * vc }
        let picked = Set(tray.map(\.id))
        for t in clinicalCase.tests where t.helpful && !picked.contains(t.id) {
            raw -= Self.omissionPenalty * vc
        }
        return Swift.max(0, raw)
    }

    /// Treatments — floored at 0.
    var treatmentScore: Double {
        let vc = itemValue
        var raw = 0.0
        for t in treatmentTray { raw += t.appropriate ? vc : -Self.wrongPickPenalty * vc }
        let picked = Set(treatmentTray.map(\.id))
        for t in clinicalCase.treatments where t.appropriate && !picked.contains(t.id) {
            raw -= Self.omissionPenalty * vc
        }
        return Swift.max(0, raw)
    }

    /// Raw final score, 0...100 (each category floored, then summed).
    var rawScore: Double { diagnosisScore + investigationScore + treatmentScore }

    /// Workup quality for this attempt, 0...1 — drives the coin reward.
    var performance: Double { Swift.min(1.0, Swift.max(0.0, rawScore / 100.0)) }

    /// XP for this attempt — out of a fixed 100. Round half-up, then clamp.
    static let maxXP = 100
    /// Minimum XP for an attempt to count the case as "solved" (and stop it
    /// reappearing). Below this it stays unsolved and is re-served for review
    /// after a cooldown (see `AppState.reviewThresholdXP` / `reviewCooldownDays`).
    static let solvedXP = 40
    var earnedXP: Int { serverXP ?? Swift.min(100, Swift.max(0, Int(rawScore.rounded()))) }

    /// Whether this attempt solves the case — scored at least `solvedXP`.
    var solved: Bool { earnedXP >= Self.solvedXP }

    /// Coins for this attempt — scale with the case's own reward value.
    var earnedCoins: Int { serverCoins ?? Int((performance * Double(clinicalCase.xpReward)).rounded()) }

    // MARK: Server-side grading (answers never ship to the device)

    /// The picked options as array indices into the played (stripped) case —
    /// these line up with the server's stored arrays because stripping keeps
    /// option order intact.
    /// The player's picks captured both as array indices (legacy) and as option
    /// NAMES. Grading matches by name, so a case that was edited or reordered
    /// after it loaded still scores correctly.
    struct Picks {
        var testIdx: [Int]; var dxIdx: Int?; var txIdx: [Int]
        var testNames: [String]; var dxName: String?; var txNames: [String]
    }
    private func gatherPicks() -> Picks {
        // Indices stay parallel to the name arrays (use -1 when not found), so the
        // review re-map can zip them safely; the server ignores negative indices.
        Picks(testIdx: tray.map { p in clinicalCase.tests.firstIndex { $0.id == p.id } ?? -1 },
              dxIdx: pickedDiagnosis.flatMap { p in clinicalCase.diagnoses.firstIndex { $0.id == p.id } },
              txIdx: treatmentTray.map { p in clinicalCase.treatments.firstIndex { $0.id == p.id } ?? -1 },
              testNames: tray.map(\.name),
              dxName: pickedDiagnosis?.name,
              txNames: treatmentTray.map(\.name))
    }

    /// Grade a server case: submit the picks, get back the score and the full
    /// (answer-bearing) case, then reveal it so the outcome screen renders as
    /// usual. Grading needs a signed-in player (the server enforces this); if
    /// there's no session we ask the outcome screen to prompt sign-in instead of
    /// revealing. Marks `revealed` on success/failure so the flow never hangs.
    func gradeRemotely() async {
        guard let ref = clinicalCase.remote else { revealed = true; return }
        guard SupabaseService.shared.isSignedIn else { needsSignIn = true; return }
        needsSignIn = false
        gradeError = nil
        let picks = gatherPicks()
        let (result, error) = await SupabaseService.shared.gradeCase(
            ref, testIdx: picks.testIdx, dxIdx: picks.dxIdx, txIdx: picks.txIdx,
            testNames: picks.testNames, dxName: picks.dxName, txNames: picks.txNames)
        if let result {
            apply(full: result.fullCase, xp: result.earnedXP, coins: result.earnedCoins, picks: picks)
        } else {
            gradeError = error
        }
        revealed = true
    }

    /// Mark the outcome ready without remote grading (built-in cases, or a case
    /// with neither a local key nor a server ref).
    func markRevealed() { revealed = true }

    /// Swap the stripped case for the graded one and re-map the player's picks
    /// onto the now-complete option objects (so the review screens show ✓/✗).
    private func apply(full: ClinicalCase, xp: Int, coins: Int, picks: Picks) {
        var graded = full
        graded.id = clinicalCase.id          // keep the progress-tracking id stable
        graded.remote = clinicalCase.remote
        // Re-map picks onto the graded (answer-bearing) options BY NAME (falling
        // back to index), so the review ✓/✗ stays correct even if option order
        // changed since load, and never comes back blank.
        tray = zip(picks.testNames, picks.testIdx).compactMap { name, idx in
            graded.tests.first { $0.name == name } ?? (graded.tests.indices.contains(idx) ? graded.tests[idx] : nil)
        }
        pickedDiagnosis = (picks.dxName.flatMap { n in graded.diagnoses.first { $0.name == n } })
            ?? picks.dxIdx.flatMap { graded.diagnoses.indices.contains($0) ? graded.diagnoses[$0] : nil }
        treatmentTray = zip(picks.txNames, picks.txIdx).compactMap { name, idx in
            graded.treatments.first { $0.name == name } ?? (graded.treatments.indices.contains(idx) ? graded.treatments[idx] : nil)
        }
        clinicalCase = graded
        makeDisplayOrder()   // the stripped options are gone; re-order the new ones
        serverXP = xp
        serverCoins = coins
    }
}

/// The five simulator competencies plotted on the Insights pentagon chart,
/// in vertex order (top, then clockwise).
enum Competency: String, Codable, CaseIterable {
    case history, communication, management, diagnosis, patientSafety
    var label: String {
        switch self {
        case .history: "History Taking"
        case .communication: "Communication"
        case .management: "Management"
        case .diagnosis: "Diagnosis"
        case .patientSafety: "Patient Safety"
        }
    }
}

/// One finished simulator case, as fed into the Insights totals.
struct CaseCompetencyResult {
    /// Score per competency, 0–100 (−1 = not assessed in this case).
    var scores: [Competency: Int]
    /// Rubric criteria graded in this case (achievement level 0–4).
    var criteria: [(competency: Competency, id: String, label: String, level: Int)] = []
    /// The debrief's case-specific "went wrong / should have done" points.
    var notes: [Competency: [String]] = [:]
}

/// Running tally of one rubric criterion across cases.
struct CriterionTally: Codable, Equatable {
    var competency: String
    var label: String
    var sum = 0        // sum of achievement levels (0–4)
    var count = 0
    /// Average as a percentage (level 4 = 100%).
    var percent: Double { count > 0 ? Double(sum) / Double(count) * 25 : 0 }
}

/// Running totals per competency across finished simulator cases. Each
/// competency keeps its own count, since a case may not assess every one.
struct CompetencyTotals: Codable, Equatable {
    var sums: [String: Int] = [:]
    var counts: [String: Int] = [:]
    /// Finished cases recorded.
    var cases = 0
    /// Last scores per competency, oldest first (for trends). Optional so older
    /// saved values still decode.
    var recent: [String: [Int]]? = nil
    /// Criterion id → running tally.
    var criteria: [String: CriterionTally]? = nil
    /// Competency → recent case-specific improvement points, newest first.
    var notes: [String: [String]]? = nil

    /// Average score (0–100) for a competency, or nil if never assessed.
    func average(_ c: Competency) -> Double? {
        guard let n = counts[c.rawValue], n > 0 else { return nil }
        return Double(sums[c.rawValue] ?? 0) / Double(n)
    }
    func recentScores(_ c: Competency) -> [Int] { recent?[c.rawValue] ?? [] }
    func criteria(for c: Competency) -> [(id: String, tally: CriterionTally)] {
        (criteria ?? [:]).filter { $0.value.competency == c.rawValue && $0.value.count > 0 }
            .map { (id: $0.key, tally: $0.value) }
    }
    func notes(for c: Competency) -> [String] { notes?[c.rawValue] ?? [] }

    mutating func add(_ r: CaseCompetencyResult) {
        var any = false
        var rec = recent ?? [:]
        for (c, v) in r.scores where v >= 0 {
            let v = min(100, v)
            sums[c.rawValue, default: 0] += v
            counts[c.rawValue, default: 0] += 1
            rec[c.rawValue, default: []].append(v)
            if rec[c.rawValue]!.count > 20 { rec[c.rawValue]!.removeFirst() }
            any = true
        }
        guard any else { return }
        cases += 1
        recent = rec
        var crit = criteria ?? [:]
        for x in r.criteria where (0...4).contains(x.level) {
            var t = crit[x.id] ?? CriterionTally(competency: x.competency.rawValue, label: x.label)
            t.label = x.label; t.sum += x.level; t.count += 1
            crit[x.id] = t
        }
        criteria = crit
        var n = notes ?? [:]
        for (c, items) in r.notes {
            let fresh = items.filter { !$0.isEmpty }.prefix(3)
            var list = Array(fresh) + (n[c.rawValue] ?? []).filter { !fresh.contains($0) }
            if list.count > 6 { list = Array(list.prefix(6)) }
            n[c.rawValue] = list
        }
        notes = n
    }
}

/// One point on the Me tab's chart: the lifetime score after `cases` solved cases.
struct ScorePoint: Codable, Equatable {
    var cases: Int
    var score: Int
}
