import SwiftUI

// MARK: - Home tab (personal dashboard)
/// The first tab: a time-of-day greeting with the player's name, today's patient
/// (the Simulator's animated character) with "See My Patient", and the
/// "Make Your Own Cases" card. Shares the Simulator tab's `SimulatorStore`, and
/// "See My Patient" hands the case to that tab's existing detail page — there is
/// no second Simulator flow here.
struct HomeDashboardView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var store: SimulatorStore
    /// Opens the case on the Simulator tab (MainTabView switches tab + pushes it).
    var onSeePatient: (SimCase) -> Void
    /// The guided tour — scrolls its Home targets into view. Optional for previews.
    var coach: CoachTour? = nil
    /// Make Your Own Cases (opens the page on the Simulator tab).
    var myCases: MakeCasesStore? = nil
    var onMakeCases: () -> Void = {}

    @State private var patient: SimCase?
    @State private var showPro = false
    @State private var showComingSoon = false

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                TopBar()
                ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        greetingRow
                        patientCard
                            .cxEntrance(delay: 0.08)
                        makeCasesCard
                            .cxEntrance(delay: 0.18)
                            .coachTarget(.homeMakeCases)
                            .coachScrollID(.homeMakeCases)
                    }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .background {
                    if let coach { CoachScrollProxy(tour: coach, proxy: proxy, owns: [.homePatient, .homeMakeCases]) }
                }
                }
            }
            .background(alignment: .topTrailing) { cornerDot }
        }
        .task {
            if store.cases.isEmpty && !store.loading { await store.loadCases() }
            pickPatient()
        }
        .onChange(of: store.cases.count) { _, _ in pickPatient() }
        .onChange(of: app.isPro) { _, _ in patient = nil; pickPatient() }
        .sheet(isPresented: $showPro) { GoProSheet() }
        .alert("Coming soon", isPresented: $showComingSoon) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Creating your own clinical cases isn't available yet — it's on its way.")
        }
    }

    /// Same rule as the Simulator tab's featured case: free players get the one
    /// free case; Pro players a random case, kept stable until the list changes.
    private func pickPatient() {
        defer { store.homeFeaturedId = patient?.id }   // the Simulator tab's random card avoids it
        if !app.isPro {
            patient = store.cases.first(where: { $0.isFree })
            return
        }
        if let p = patient, store.cases.contains(where: { $0.id == p.id }) { return }
        patient = store.cases.randomElement()
    }

    // MARK: Corner dot
    /// A large mustard circle centred on the screen's top-right corner, so only
    /// its lower-left quarter shows (behind the status bar and the PRO badge).
    private var cornerDot: some View {
        let d: CGFloat = 270
        return Circle().fill(CX.mustard)
            .frame(width: d, height: d)
            .offset(x: d / 2, y: -d / 2)   // centre = the screen's top-right corner
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Greeting
    private var greetingRow: some View {
        HStack(alignment: .top, spacing: 8) {
            // Re-evaluates every 30s, so the greeting follows the device clock
            // (and is fresh again when the app returns to the foreground).
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.dateKicker(tl.date)).cxKicker(CX.muted, size: 11)
                    (Text(Self.greeting(for: tl.date))
                     + Text(",").foregroundColor(CX.tomato)
                     + Text(" \(Self.greetingName(app.displayName))").foregroundColor(CX.tomato)
                     + Text(".").foregroundColor(CX.tomato))
                        .font(CX.serif(34, .semibold))
                        .foregroundStyle(CX.ink)
                        .lineLimit(2).minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Your patient is waiting. One case at a time.")
                        .font(CX.body(15)).foregroundStyle(CX.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Patient
    @ViewBuilder private var patientCard: some View {
        if let c = patient {
            let locked = !app.isSimCaseUnlocked(isFree: c.isFree)
            CXCard(padding: 0) {
                VStack(spacing: 0) {
                    // A fixed-size backdrop with the same animated disc as the
                    // case page behind the patient. Both sit in overlays, so the
                    // disc's motion never moves or rescales the patient.
                    CX.bgTop
                        .frame(height: 236).frame(maxWidth: .infinity)
                        .overlay { SimBubble(size: 200) }
                        .overlay {
                            SimAvatarWebView(htmlName: c.avatarName, speaking: false)
                                .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                                .padding(.vertical, 18)
                                .allowsHitTesting(false)
                        }
                        .clipped()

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
                            Text(c.title).font(CX.title(24)).foregroundStyle(CX.navy)
                                .multilineTextAlignment(.center)
                        }
                        Button {
                            if locked { showPro = true } else { onSeePatient(c) }
                        } label: {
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
        } else if store.loading || (store.cases.isEmpty && store.loadError == nil) {
            CXCard {
                ProgressView().tint(CX.ink).frame(maxWidth: .infinity).frame(height: 300)
            }
        } else {
            EmptyStateCard(title: "Couldn't load your patient",
                           body: store.loadError ?? "Published simulator cases will appear here.")
        }
    }

    // MARK: Make Your Own Cases
    /// Pro-locked for free players (the page is visible, any tap opens the paywall).
    private var makeCasesLocked: Bool { !app.isPro && !MakeCasesEntryCard.demoUnlocked }

    private var makeCasesCard: some View {
        Button {
            if !FeatureFlags.makeCasesEnabled { showComingSoon = true }
            else if makeCasesLocked { showPro = true }
            else { onMakeCases() }
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    makeCasesBadge
                    Text("Make Your Own Cases").font(CX.title(28)).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(FeatureFlags.makeCasesEnabled
                         ? "Pick a symptom or diagnosis — Dr. Vix writes the patient for you."
                         : "Build a patient, set the findings and challenge yourself.")
                        .font(CX.body(14)).foregroundStyle(.white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.trailing, 150)   // keep the copy clear of Dr. Vix
            .padding(.horizontal, 20).padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cxTile(CX.blue, pattern: .rings, corner: 26)
            .shadow(color: CX.inkFixed.opacity(0.14), radius: 12, y: 6)
            // Dr. Vix typing on the right — oversized so he rises above the
            // card's top edge (same as the Insights bar).
            .overlay(alignment: .bottomTrailing) {
                DoctorTyping(height: 228).offset(x: 8, y: 2)
            }
            .rotationEffect(.degrees(-0.8))
        }
        .buttonStyle(PressStyle())
        .padding(.top, 16)   // room for Dr. Vix above the card
    }

    @ViewBuilder private var makeCasesBadge: some View {
        if !FeatureFlags.makeCasesEnabled {
            Text("COMING SOON").font(.system(size: 10, weight: .bold)).kerning(1.4)
                .foregroundStyle(CX.ink)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(CX.mustard, in: Capsule())
        } else if makeCasesLocked {
            Label("PRO", systemImage: "lock.fill").font(.system(size: 10, weight: .bold)).kerning(1.2)
                .foregroundStyle(CX.inkFixed)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(CX.cream, in: Capsule())
        } else if myCases?.anyWriting == true {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini).tint(CX.inkFixed)
                Text("WRITING YOUR CASE…").font(.system(size: 10, weight: .bold)).kerning(1.2)
            }
            .foregroundStyle(CX.inkFixed)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(CX.mustard, in: Capsule())
        } else {
            Text("NEW").font(.system(size: 10, weight: .bold)).kerning(1.4)
                .foregroundStyle(CX.inkFixed)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(CX.mustard, in: Capsule())
        }
    }

    // MARK: Greeting helpers
    /// Good morning (5–11:59) · afternoon (12–16:59) · evening (17–20:59) · night (21–4:59).
    static func greeting(for date: Date) -> String {
        var h = Calendar.current.component(.hour, from: date)
        #if DEBUG
        if ProcessInfo.processInfo.environment["CX_DEMO"] != nil { h = 8 }   // marketing captures
        #endif
        switch h {
        case 5..<12:  return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<21: return "Good evening"
        default:      return "Good night"
        }
    }

    /// The player's first name, keeping a "Dr." title if their name has one.
    /// Assigned guest names (or none) fall back to "Doctor".
    static func greetingName(_ raw: String) -> String {
        let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        if ProcessInfo.processInfo.environment["CX_DEMO"] != nil { return "Doctor" }   // marketing captures
        #endif
        if n.isEmpty || AppState.isAssignedName(n) { return "Doctor" }
        let parts = n.split(separator: " ").map(String.init)
        guard let first = parts.first else { return "Doctor" }
        if ["dr", "dr."].contains(first.lowercased()) {
            return parts.count > 1 ? "Dr. \(parts[1])" : "Doctor"
        }
        return first
    }

    /// "THURSDAY · 3 DECEMBER"
    static func dateKicker(_ date: Date) -> String {
        let day = date.formatted(.dateTime.weekday(.wide))
        let rest = date.formatted(.dateTime.day().month(.wide))
        return "\(day) · \(rest)".uppercased()
    }
}
