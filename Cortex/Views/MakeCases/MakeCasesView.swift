import SwiftUI
import UniformTypeIdentifiers

// =============================================================================
// Make Your Own Cases — the page (pushed on the Simulator tab's stack).
// Two tabs: "Develop case" (the form) and "My cases" (Writing… / Ready / Failed,
// with Replay and Delete). Pro only: free players see the page, locked — any tap
// opens the paywall. Built from the app's own pieces: print tiles, option rows
// with the tomato radio (as in onboarding), capsule chips and the orange push CTA.
// =============================================================================

enum MakeCasesTab: Hashable { case develop, myCases }

struct MakeCasesView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @ObservedObject var myCases: MakeCasesStore
    @ObservedObject var store: SimulatorStore
    var initialTab: MakeCasesTab = .develop

    @State private var tab: MakeCasesTab = .develop
    @State private var req = MakeCaseRequest()
    @State private var showPro = false
    @State private var showPicker = false
    @State private var suggestion: String?
    @State private var notEnough: String?
    @State private var problem: String?
    @State private var problemTitle = Self.startProblem
    private static let startProblem = "Couldn't start your case"
    @State private var busyJob: String?
    @State private var openCase: SimCase?
    @State private var confirmDelete: UserCaseItem?
    @State private var didSetTab = false
    @FocusState private var topicFocused: Bool

    private var locked: Bool {
        #if DEBUG
        if MakeCasesDemo.on { return MakeCasesDemo.locked }
        #endif
        return !app.isPro
    }

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                MakeCasesTabs(tab: $tab, writing: myCases.anyWriting)
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
                ZStack {
                    if tab == .develop {
                        developPage.transition(.opacity)
                    } else {
                        myCasesPage.transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: tab)
            }
        }
        .navigationTitle("Make Your Own Cases").navigationBarTitleDisplayMode(.inline)
        .hidesCortexTabBar()
        .sheet(isPresented: $showPro) { GoProSheet() }
        .outOfCreditsSheet()
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.pdf]) { result in
            guard case .success(let url) = result else { return }
            switch PickedGuidelinePDF.load(url) {
            case .success(let pdf): withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { req.pdf = pdf; req.source = .pdf }
            case .failure(let p): problem = PickedGuidelinePDF.message(p)
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { myCases.watching != nil },
            set: { if !$0 { myCases.watching = nil } })) {
            MakeCaseLoadingView(myCases: myCases, jobId: myCases.watching ?? "",
                                onClose: { myCases.watching = nil; tab = .myCases },
                                onPlay: { c in
                                    myCases.watching = nil; tab = .myCases
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { openCase = c }
                                },
                                onRetry: { item in myCases.watching = nil; refill(from: item) })
            .environmentObject(app)
        }
        .navigationDestination(isPresented: Binding(
            get: { openCase != nil },
            set: { if !$0 { openCase = nil } })) {
            if let c = openCase { SimCaseDetail(caseItem: c, store: store) }
        }
        .alert("Did you mean “\(suggestion ?? "")”?", isPresented: Binding(
            get: { suggestion != nil }, set: { if !$0 { suggestion = nil } })) {
            Button("Use “\(suggestion ?? "")”") {
                if let s = suggestion { req.topic = s }
                suggestion = nil
                submit(confirmed: true)
            }
            Button("Edit", role: .cancel) { suggestion = nil; topicFocused = true }
        } message: {
            Text("Dr. Vix wasn't sure about “\(req.trimmedTopic)”.")
        }
        .alert("Not enough information", isPresented: Binding(
            get: { notEnough != nil }, set: { if !$0 { notEnough = nil } })) {
            Button("Upload a PDF") { notEnough = nil; req.source = .pdf; showPicker = true }
            Button("OK", role: .cancel) { notEnough = nil }
        } message: { Text(notEnough ?? "") }
        .alert(problemTitle, isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil; problemTitle = Self.startProblem } })) {
            Button("OK", role: .cancel) { problem = nil }
        } message: { Text(problem ?? "") }
        .alert("Dr. Vix is still writing", isPresented: Binding(
            get: { busyJob != nil }, set: { if !$0 { busyJob = nil } })) {
            Button("See progress") { let j = busyJob; busyJob = nil; myCases.watching = j }
            Button("OK", role: .cancel) { busyJob = nil }
        } message: { Text("Your last case is still being written. You can start another once it's ready.") }
        .alert("Delete this case?", isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete case", role: .destructive) {
                if let item = confirmDelete {
                    Task {
                        let ok = await myCases.delete(item)
                        if !ok { problemTitle = "Couldn't delete the case"; problem = "Please check your connection and try again." }
                    }
                }
                confirmDelete = nil
            }
            Button("Cancel", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("“\(confirmDelete?.displayTitle ?? "")” will be removed from My cases. This can't be undone.")
        }
        .task {
            if !didSetTab { didSetTab = true; tab = initialTab }
            if !locked { await myCases.load() }
            #if DEBUG
            if MakeCasesDemo.screen == "mycases" { tab = .myCases }
            if MakeCasesDemo.screen == "loading", myCases.watching == nil {
                req.topic = "Chest pain"
                submit(confirmed: true)
            }
            if MakeCasesDemo.screen == "pdf" {
                req.topic = "Heart failure"; req.source = .pdf
                req.pdf = PickedGuidelinePDF(name: "ESC-heart-failure-2023.pdf", data: Data(), pages: 14)
            }
            #endif
        }
    }

    // MARK: - Develop case

    private var developPage: some View {
        ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                if locked { lockBanner }
                developHero
                group("Make your case") {
                    VStack(alignment: .leading, spacing: 8) {
                        MCTextField(text: $req.topic, placeholder: "Explain your patient…", focused: $topicFocused) {
                            topicFocused = false
                        }
                        .disabled(locked)
                        .overlay { if locked { Color.clear.contentShape(Rectangle()).onTapGesture { showPro = true } } }
                        .id("topic")
                        Text("A symptom, a patient or a diagnosis — e.g. “58-year-old smoker with chest pain on the stairs”. If you don't name the diagnosis, it stays hidden until your debrief.")
                            .font(CX.body(13)).foregroundStyle(CX.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                group("Difficulty") {
                    VStack(spacing: 10) {
                        MCSegmented(items: MakeCaseLevel.allCases.map {
                            MCSegment(id: $0.rawValue, label: $0 == .medicalStudent ? "Student" : $0.title,
                                      icon: $0 == .random ? "shuffle" : nil)
                        }, selected: req.level.rawValue, space: "level") { id in
                            if let l = MakeCaseLevel(rawValue: id) { set { req.level = l } }
                        }
                        levelCard
                    }
                }
                group("Language") {
                    VStack(alignment: .leading, spacing: 8) {
                        MCSegmented(items: MakeCaseLanguage.allCases.map {
                            MCSegment(id: $0.rawValue, label: $0.nativeTitle, soon: !$0.available)
                        }, selected: req.language.rawValue, space: "language") { id in
                            if let l = MakeCaseLanguage(rawValue: id), l.available { set { req.language = l } }
                        }
                        .padding(.top, 14)   // room for the SOON labels
                        Text("More languages are on the way.")
                            .font(CX.body(13)).foregroundStyle(CX.muted)
                    }
                }
                group("Guidelines") {
                    VStack(spacing: 10) {
                        MCOption(title: "Curion library", sub: "Indexed international clinical guidelines",
                                 selected: req.source == .library, lead: {
                            MCTile(color: CX.olive, pattern: .waves, icon: "books.vertical.fill")
                        }) { set { req.source = .library } }
                        MCOption(title: "Upload a guideline PDF", sub: "PDF only · up to 20 pages",
                                 selected: req.source == .pdf, lead: {
                            MCTile(color: CX.mustard, pattern: .hatch, icon: "doc.text.fill")
                        }) {
                            set { req.source = .pdf }
                            if req.pdf == nil && !locked { showPicker = true }
                        }
                        if req.source == .pdf { pdfCard.transition(.move(edge: .top).combined(with: .opacity)) }
                        Label(req.source == .library
                              ? "Only Curion's library is used — never the open web."
                              : "Only your PDF is used. It's deleted as soon as your case is written.",
                              systemImage: req.source == .library ? "checkmark.shield.fill" : "trash.circle.fill")
                            .font(CX.label(12)).foregroundStyle(CX.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                group("Case time") { MCMinutesStepper(minutes: $req.minutes, locked: locked) { showPro = true } }
                developButton
            }
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 34)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: topicFocused) { _, f in
            if f { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("topic", anchor: .center) } }
        }
        }
    }

    private var developHero: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("DEVELOP A CASE").cxKicker(.white.opacity(0.9), size: 10)
                Text("Your patient,\nyour rules").font(CX.title(26)).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Dr. Vix writes the story, the findings and the debrief.")
                    .font(CX.body(13.5)).foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.trailing, 118)
        .padding(.horizontal, 20).padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(CX.blue, pattern: .rings, corner: 26)
        .shadow(color: CX.inkFixed.opacity(0.14), radius: 12, y: 6)
        .overlay(alignment: .bottomTrailing) { DoctorTyping(height: 176).offset(x: 6, y: 2).allowsHitTesting(false) }
        .rotationEffect(.degrees(-0.8))
        .padding(.top, 14)
    }

    private var lockBanner: some View {
        Button { showPro = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(CX.inkFixed)
                    .frame(width: 38, height: 38).background(Circle().fill(CX.mustard))
                VStack(alignment: .leading, spacing: 2) {
                    Text("A Curion Pro feature").font(CX.heading(16)).foregroundStyle(CX.cream)
                    Text("Unlock Pro to develop your own cases.").font(CX.body(13)).foregroundStyle(CX.cream.opacity(0.78))
                }
                Spacer(minLength: 0)
                Text("PRO").font(CX.label(11)).foregroundStyle(CX.inkFixed)
                    .padding(.horizontal, 9).padding(.vertical, 4).background(CX.cream, in: Capsule())
            }
            .padding(14)
            .cxTile(CX.inkFill, pattern: .grid, corner: 20)
        }
        .buttonStyle(PressStyle())
    }

    @ViewBuilder private var pdfCard: some View {
        if let pdf = req.pdf {
            HStack(spacing: 12) {
                Image(systemName: "doc.richtext.fill").font(.system(size: 20)).foregroundStyle(CX.tomato)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(CX.orangeSoft))
                VStack(alignment: .leading, spacing: 2) {
                    Text(pdf.name).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(CX.ink).lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(pdf.pages) page\(pdf.pages == 1 ? "" : "s") · PDF").font(.system(size: 12.5)).foregroundStyle(CX.muted)
                }
                Spacer(minLength: 0)
                Button { showPicker = true } label: {
                    Text("Change").font(CX.label(12)).foregroundStyle(CX.ink)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .overlay(Capsule().stroke(CX.hairline, lineWidth: 1.5))
                }.buttonStyle(PressStyle())
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { req.pdf = nil }
                } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(CX.muted)
                        .frame(width: 28, height: 28).background(Circle().fill(CX.hairline.opacity(0.6)))
                }.buttonStyle(PressStyle()).accessibilityLabel("Remove PDF")
            }
            .padding(12)
            .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        } else {
            Button { showPicker = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.doc.fill").font(.system(size: 15, weight: .semibold))
                    Text("Choose a PDF").font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(CX.ink)
                .frame(maxWidth: .infinity).frame(height: 54)
                .background(CX.paper.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(CX.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            }
            .buttonStyle(PressStyle())
        }
    }

    private var developButton: some View {
        VStack(spacing: 10) {
            Button { submit(confirmed: false) } label: {
                HStack(spacing: 9) {
                    if myCases.submitting { ProgressView().tint(CX.onCta) }
                    else { Image(systemName: locked ? "lock.fill" : "wand.and.stars") }
                    Text(myCases.submitting ? "Checking…" : locked ? "Unlock with Pro" : "Develop case")
                }
                .font(CX.heading(18)).foregroundStyle(CX.onCta)
                .frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
            .disabled(myCases.submitting || (!locked && !req.ready))
            .opacity(!locked && !req.ready ? 0.55 : 1)

            Group {
                if sb.creditsActive && !locked {
                    Label("Uses Credits only once your case is made · \(sb.credits.map { creditString($0.total) } ?? "0") left",
                          systemImage: "sparkles")
                } else {
                    Label("Takes about 1–2 minutes. We'll notify you when it's ready.", systemImage: "bell.fill")
                }
            }
            .font(CX.label(12)).foregroundStyle(CX.muted).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 2)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).cxKicker(CX.muted, size: 11)
            content()
        }
    }

    private func set(_ change: () -> Void) {
        guard !locked else { showPro = true; return }
        Feedback.accent(.selection)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { change() }
    }

    private func submit(confirmed: Bool) {
        guard !locked else { showPro = true; return }
        guard req.ready, !myCases.submitting else { return }
        topicFocused = false
        if sb.creditsActive && !sb.canStartSimCase { sb.outOfCredits = true; return }
        Feedback.play(.buttonTapped)
        Task {
            let r = await myCases.start(req, confirmed: confirmed)
            switch r {
            case .started:
                req.topic = ""; req.pdf = nil
                await NotificationManager.shared.askIfNeeded()   // for "Your case is ready"
            case .suggestion(let s): suggestion = s
            case .notEnoughInfo(let m): notEnough = m
            case .proRequired: showPro = true
            case .noCredits: sb.outOfCredits = true
            case .busy(let job, let m): if let job { busyJob = job } else { problem = m }
            case .failed(let m): problem = m
            }
        }
    }

    /// "Try again" on a failed case: back to the form with the same choices.
    private func refill(from item: UserCaseItem) {
        req.topic = item.brief ?? item.topic; req.level = item.levelChoice; req.minutes = item.minutes
        req.source = item.errorCode == "not_enough_info" ? .pdf : item.source; req.pdf = nil
        withAnimation(.easeInOut(duration: 0.2)) { tab = .develop }
    }

    /// The chosen level, explained (under the difficulty pill).
    private var levelCard: some View {
        let i = MakeCaseLevel.allCases.firstIndex(of: req.level) ?? 1
        return HStack(spacing: 12) {
            MCTile(color: [CX.olive, CX.mustard, CX.tomato, CX.inkFill][i],
                   pattern: [.waves, .hatch, .ripples, .grid][i],
                   icon: ["graduationcap.fill", "stethoscope", "cross.case.fill", "shuffle"][i])
            VStack(alignment: .leading, spacing: 2) {
                Text(req.level.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(CX.ink)
                Text(req.level.sub).font(CX.body(13)).foregroundStyle(CX.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .id(req.level)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        .clipped()
        .accessibilityElement(children: .combine)
    }

    // MARK: - My cases

    private var myCasesPage: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                if locked {
                    lockBanner
                    MyCasesEmpty(locked: true) { showPro = true }
                } else if !myCases.loaded && myCases.loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                } else if let err = myCases.loadError, myCases.items.isEmpty {
                    EmptyStateCard(title: "Couldn't load your cases", body: err)
                } else if myCases.items.isEmpty {
                    MyCasesEmpty(locked: false) { withAnimation(.easeInOut(duration: 0.2)) { tab = .develop } }
                } else {
                    Text("\(myCases.items.count) case\(myCases.items.count == 1 ? "" : "s") · only you can see these")
                        .font(CX.label(12)).foregroundStyle(CX.navySoft)
                    ForEach(Array(myCases.items.enumerated()), id: \.element.id) { idx, item in
                        MyCaseRow(item: item, tone: idx,
                                  solved: item.caseId.map { app.isSimCaseSolved($0) } ?? false,
                                  onReplay: { if let c = item.simCase { openCase = c } },
                                  onOpen: { myCases.watching = item.id },
                                  onRetry: { refill(from: item) },
                                  onDelete: { confirmDelete = item })
                            .cxEntrance(delay: 0.05 * Double(min(idx, 6)))
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 30)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .refreshable { if !locked { await myCases.load() } }
    }
}

// MARK: - Top tabs

private struct MakeCasesTabs: View {
    @Binding var tab: MakeCasesTab
    var writing: Bool
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            item(.develop, "Develop case", "wand.and.stars")
            item(.myCases, "My cases", "tray.full.fill")
        }
        .padding(4)
        .background(CX.paper, in: Capsule())
        .overlay(Capsule().stroke(CX.hairline, lineWidth: 1.5))
    }

    private func item(_ t: MakeCasesTab, _ title: String, _ icon: String) -> some View {
        let on = tab == t
        return Button {
            guard tab != t else { return }
            Feedback.play(.tabChanged)
            withAnimation(.spring(response: 0.36, dampingFraction: 0.8)) { tab = t }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .bold))
                Text(title).font(.system(size: 14.5, weight: .semibold))
                if t == .myCases && writing {
                    Circle().fill(CX.mustard).frame(width: 7, height: 7)
                        .overlay(Circle().stroke(on ? CX.cta : CX.paper, lineWidth: 1.5))
                }
            }
            .foregroundStyle(on ? CX.onCta : CX.ink)
            .frame(maxWidth: .infinity).frame(height: 40)
            .background {
                if on { Capsule().fill(CX.cta).matchedGeometryEffect(id: "pill", in: ns) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Form pieces (onboarding vocabulary: radio rows, print tiles, chips)

private struct MCSegment: Identifiable {
    let id: String
    let label: String
    var icon: String? = nil
    var soon = false
}

/// A paper capsule with an ink pill that slides to the chosen segment (same look as the
/// Develop case / My cases switch). "Soon" segments are faded with a tilted mustard label.
private struct MCSegmented: View {
    let items: [MCSegment]
    let selected: String
    let space: String
    let pick: (String) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
                let on = s.id == selected
                Button { if !on { pick(s.id) } } label: {
                    HStack(spacing: 4) {
                        if let icon = s.icon { Image(systemName: icon).font(.system(size: 11, weight: .bold)) }
                        Text(s.label).font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(on ? CX.onCta : (s.soon ? CX.muted : CX.ink))
                    .frame(maxWidth: .infinity).frame(height: 38)
                    .background { if on { Capsule().fill(CX.cta).matchedGeometryEffect(id: space, in: ns) } }
                    .overlay(alignment: .top) {
                        if s.soon {
                            Text("SOON").font(.system(size: 9.5, weight: .heavy)).kerning(0.8)
                                .foregroundStyle(CX.inkFixed)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(CX.mustard, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .rotationEffect(.degrees([-6.0, 5, -4][i % 3]))
                                .offset(y: -16)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!s.soon)          // not .disabled: that would dim the SOON label
                .accessibilityLabel(s.soon ? "\(s.label), coming soon" : s.label)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        // Fill and outline both go BEHIND the segments, so a SOON label sits over the border line.
        .background { Capsule().fill(CX.paper).overlay(Capsule().stroke(CX.hairline, lineWidth: 1.5)) }
    }
}

private struct MCRadio: View {
    let on: Bool
    var body: some View {
        ZStack {
            Circle().fill(on ? CX.tomato : CX.paper)
            Circle().stroke(on ? .clear : CX.hairline, lineWidth: 1.8)
            if on {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
        }
        .frame(width: 22, height: 22)
    }
}

/// A list answer card: leading art, title + subtitle, radio on the right.
private struct MCOption<Lead: View>: View {
    let title: String
    var sub: String? = nil
    let selected: Bool
    @ViewBuilder var lead: Lead
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                lead
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(CX.ink)
                    if let sub {
                        Text(sub).font(.system(size: 12.5)).foregroundStyle(CX.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                MCRadio(on: selected)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(minHeight: 62)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CX.ink)
                        .offset(y: selected ? 3 : 0).opacity(selected ? 1 : 0)
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(selected ? CX.sand : CX.paper)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(selected ? CX.ink : CX.hairline, lineWidth: selected ? 2 : 1.5))
            .offset(y: selected ? -1 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: selected)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small rotated print tile with an icon.
private struct MCTile: View {
    let color: Color
    let pattern: CXPatternKind
    let icon: String
    var size: CGFloat = 38
    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(color)
            .overlay(CXPattern(kind: pattern, color: .white, opacity: 0.5, fadeFrom: .topTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous)))
            .overlay(Image(systemName: icon).font(.system(size: 15, weight: .bold))
                .foregroundStyle(color == CX.mustard ? CX.inkFixed : .white))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(-6))
    }
}

private struct MCChip: View {
    let label: String
    let on: Bool
    var soon = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)) }
                Text(label)
                if soon {
                    Text("SOON").font(.system(size: 9, weight: .heavy)).kerning(0.8)
                        .foregroundStyle(CX.inkFixed)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(CX.mustard.opacity(0.85), in: Capsule())
                }
            }
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(on ? CX.onCta : soon ? CX.muted : CX.ink)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(on ? CX.cta : CX.paper, in: Capsule())
            .overlay(Capsule().stroke(on ? CX.cta : CX.hairline, lineWidth: 1.5))
            .scaleEffect(on ? 1.03 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: on)
        }
        .buttonStyle(PressStyle())
        .disabled(soon)
        .accessibilityLabel(soon ? "\(label), coming soon" : label)
    }
}

private struct MCTextField: View {
    static let limit = 400
    @Binding var text: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "pencil.line").font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.muted)
                .padding(.top, 2)
            VStack(alignment: .trailing, spacing: 6) {
                TextField(placeholder, text: $text, axis: .vertical)
                    .lineLimit(3...6)
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(CX.ink)
                    .textInputAutocapitalization(.sentences)
                    .submitLabel(.done).focused(focused)
                    .onChange(of: text) { _, v in
                        // Return = done (the field grows instead of taking new lines).
                        if v.contains("\n") { text = v.replacingOccurrences(of: "\n", with: ""); onSubmit(); return }
                        if v.count > Self.limit { text = String(v.prefix(Self.limit)) }
                    }
                if focused.wrappedValue || text.count > Self.limit - 60 {
                    Text("\(text.count)/\(Self.limit)").font(CX.label(11)).monospacedDigit()
                        .foregroundStyle(text.count >= Self.limit ? CX.tomato : CX.muted)
                }
            }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(CX.muted.opacity(0.7))
                }.buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 15)
        .frame(minHeight: 104, alignment: .top)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture { focused.wrappedValue = true }   // the whole box, not just the first line
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(focused.wrappedValue ? CX.ink : CX.hairline, lineWidth: focused.wrappedValue ? 2 : 1.5))
        .animation(.easeInOut(duration: 0.15), value: focused.wrappedValue)
    }
}

/// 6–20 minutes. Big serif number, − / + discs and a track showing where it sits.
private struct MCMinutesStepper: View {
    @Binding var minutes: Int
    var locked: Bool
    var onLocked: () -> Void
    private let range = 6...20

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                disc("minus", enabled: minutes > range.lowerBound) { minutes -= 1 }
                Spacer()
                VStack(spacing: 0) {
                    Text("\(minutes)").font(CX.title(44)).foregroundStyle(CX.ink)
                        .contentTransition(.numericText(value: Double(minutes)))
                        .monospacedDigit()
                    Text("minutes").font(CX.label(12)).foregroundStyle(CX.muted)
                }
                Spacer()
                disc("plus", enabled: minutes < range.upperBound) { minutes += 1 }
            }
            GeometryReader { geo in
                let f = CGFloat(minutes - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound)
                ZStack(alignment: .leading) {
                    Capsule().fill(CX.hairline)
                    Capsule().fill(CX.mustard).frame(width: max(10, geo.size.width * f))
                    // The official-case mark (15 min).
                    let mark = CGFloat(15 - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound)
                    Capsule().fill(CX.ink.opacity(0.45)).frame(width: 2, height: 12)
                        .offset(x: geo.size.width * mark - 1)
                }
            }
            .frame(height: 8)
            HStack {
                Text("6 min").font(CX.label(11)).foregroundStyle(CX.muted)
                Spacer()
                Text(minutes == 15 ? "Same as Curion cases" : "Curion cases run 15 min")
                    .font(CX.label(11)).foregroundStyle(minutes == 15 ? CX.olive : CX.muted)
                Spacer()
                Text("20 min").font(CX.label(11)).foregroundStyle(CX.muted)
            }
        }
        .padding(16)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: minutes)
    }

    private func disc(_ icon: String, enabled: Bool, _ change: @escaping () -> Void) -> some View {
        Button {
            guard !locked else { onLocked(); return }
            guard enabled else { return }
            Feedback.accent(.selection)
            change()
        } label: {
            Image(systemName: icon).font(.system(size: 17, weight: .heavy))
                .foregroundStyle(enabled ? CX.onCta : CX.muted)
                .frame(width: 48, height: 48)
                .background(Circle().fill(enabled ? CX.cta : CX.hairline))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(icon == "minus" ? "One minute less" : "One minute more")
    }
}

// MARK: - My cases pieces

private struct MyCasesEmpty: View {
    var locked: Bool
    var action: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            VixClip(anim: .writing, size: 130, fallback: .idea)
            Text(locked ? "Your cases live here" : "No cases yet").font(CX.title(24)).foregroundStyle(CX.ink)
            Text(locked ? "With Pro, every case you develop is saved here so you can replay it any time."
                        : "Develop your first case — it's saved here so you can replay it any time.")
                .font(CX.body(14)).foregroundStyle(CX.muted).multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: locked ? "lock.fill" : "wand.and.stars")
                    Text(locked ? "Unlock with Pro" : "Develop a case")
                }
                .font(CX.heading(17)).foregroundStyle(CX.onCta).padding(.horizontal, 10)
            }
            .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity).padding(.top, 26)
    }
}

/// One case in My cases. Ready = a coloured print tile (like the specialty rows);
/// Writing… and Failed = paper cards.
private struct MyCaseRow: View {
    let item: UserCaseItem
    var tone: Int
    var solved: Bool
    var onReplay: () -> Void
    var onOpen: () -> Void
    var onRetry: () -> Void
    var onDelete: () -> Void

    private var meta: String {
        "\(item.levelText.uppercased()) · \(item.minutes) MIN"
    }
    private var sourceText: String {
        item.source == .pdf ? (item.pdfName.map { "PDF · \($0)" } ?? "Your PDF") : "Curion library"
    }
    private var sourceIcon: String { item.source == .pdf ? "doc.text.fill" : "books.vertical.fill" }
    private var when: String {
        guard let d = item.createdAt else { return "" }
        return d.formatted(.relative(presentation: .named))
    }

    var body: some View {
        switch item.status {
        case .ready: ready
        case .generating: writing
        case .failed: failed
        }
    }

    private var ready: some View {
        let t = CXTone.at(tone)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                if let c = item.simCase { SpecialtySticker(specialty: c.specialty, size: 54) }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(meta).cxKicker(t.sub, size: 9).lineLimit(1)
                        if solved {
                            Image(systemName: "checkmark.seal.fill").font(.system(size: 13)).foregroundStyle(t.text)
                        }
                        Spacer(minLength: 0)
                        statusPill("READY", icon: "checkmark", fill: CX.cream, text: CX.inkFixed)
                    }
                    Text(item.displayTitle).font(CX.title(19)).foregroundStyle(t.text).lineLimit(2)
                    if let c = item.simCase {
                        Text("\(c.patientName), \(c.patientAgeText) · \(c.chiefComplaint)")
                            .font(CX.body(13)).foregroundStyle(t.sub).lineLimit(2)
                    }
                }
            }
            HStack(spacing: 8) {
                Label(item.topic, systemImage: sourceIcon)
                    .font(CX.label(11)).foregroundStyle(t.sub).lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel("\(item.topic), from \(sourceText)")
                Spacer(minLength: 6)
                Button(action: onDelete) {
                    Image(systemName: "trash").font(.system(size: 14, weight: .bold)).foregroundStyle(t.text)
                        .frame(width: 38, height: 38).background(Circle().fill(t.text.opacity(0.16)))
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Delete case")
                // A case that can't be read has nothing to play.
                if item.simCase != nil { Button(action: onReplay) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                        Text(solved ? "Replay" : "Play").font(.system(size: 14.5, weight: .bold))
                    }
                    .foregroundStyle(t.discIcon)
                    .padding(.horizontal, 16).frame(height: 38)
                    .background(Capsule().fill(t.disc))
                }
                .buttonStyle(PressStyle()) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(t.fill, pattern: t.pattern, corner: 22)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 5)
        .rotationEffect(.degrees(CXTone.tilt(tone) * 0.6))
    }

    private var writing: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(meta).cxKicker(CX.muted, size: 9).lineLimit(1)
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini).tint(CX.inkFixed)
                        Text("WRITING…").font(.system(size: 9.5, weight: .heavy)).kerning(0.8)
                    }
                    .foregroundStyle(CX.inkFixed)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(CX.mustard, in: Capsule())
                }
                Text(item.topic).font(CX.title(19)).foregroundStyle(CX.ink).lineLimit(2)
                let step = MakeCaseSteps.index(for: item.stage)
                Text(MakeCaseSteps.labels(for: item)[min(step, 4)] + "…")
                    .font(CX.body(13)).foregroundStyle(CX.muted)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(CX.hairline)
                        Capsule().fill(CX.mustard).frame(width: g.size.width * CGFloat(step + 1) / 6)
                    }
                }
                .frame(height: 6)
                .animation(.easeInOut(duration: 0.5), value: step)
                HStack {
                    Label(sourceText, systemImage: sourceIcon)
                        .font(CX.label(11)).foregroundStyle(CX.muted).lineLimit(1)
                    Spacer()
                    Text("See progress").font(CX.label(12)).foregroundStyle(CX.ink)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(CX.ink)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CX.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        }
        .buttonStyle(PressStyle())
    }

    private var failed: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(meta).cxKicker(CX.muted, size: 9).lineLimit(1)
                Spacer(minLength: 0)
                statusPill("FAILED", icon: "exclamationmark", fill: CX.tomato, text: .white)
            }
            Text(item.topic).font(CX.title(19)).foregroundStyle(CX.ink).lineLimit(2)
            Text(item.errorMessage ?? "Dr. Vix couldn't finish this one. You haven't been charged.")
                .font(CX.body(13)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(when).font(CX.label(11)).foregroundStyle(CX.muted)
                Spacer()
                Button(action: onDelete) {
                    Image(systemName: "trash").font(.system(size: 14, weight: .bold)).foregroundStyle(CX.ink)
                        .frame(width: 38, height: 38).overlay(Circle().stroke(CX.hairline, lineWidth: 1.5))
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Delete case")
                Button(action: onRetry) {
                    HStack(spacing: 6) {
                        Image(systemName: item.errorCode == "not_enough_info" ? "doc.badge.plus" : "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                        Text(item.errorCode == "not_enough_info" ? "Try with a PDF" : "Try again")
                            .font(.system(size: 14.5, weight: .bold))
                    }
                    .foregroundStyle(CX.onCta).padding(.horizontal, 16).frame(height: 38)
                    .background(Capsule().fill(CX.cta))
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
    }

    private func statusPill(_ text: String, icon: String, fill: Color, text tc: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 8.5, weight: .heavy))
            Text(text).font(.system(size: 9.5, weight: .heavy)).kerning(0.8)
        }
        .foregroundStyle(tc)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(fill, in: Capsule())
    }
}

/// The five steps shown while a case is written, mapped from the server's stage.
enum MakeCaseSteps {
    static func labels(for item: UserCaseItem?) -> [String] {
        [item?.source == .pdf ? "Reading your PDF" : "Searching the library",
         item?.mode == .diagnosis ? "Checking the diagnosis" : "Choosing the diagnosis",
         "Writing the story", "Setting findings", "Safety check"]
    }
    static func index(for stage: String?) -> Int {
        switch stage {
        case "choosing": return 1
        case "writing": return 2
        case "findings": return 3
        case "safety": return 4
        case "done": return 5
        default: return 0
        }
    }
}

// MARK: - Entry card (Simulator tab)

/// The "Make Your Own Cases" card on the Simulator tab, under the random case.
/// Free players see it locked (PRO) — a tap opens the paywall.
struct MakeCasesEntryCard: View {
    var locked: Bool
    var writing: Bool
    var count: Int
    var action: () -> Void

    /// Debug demo (`CX_MYOC_DEMO=1`): treat the player as Pro for this section.
    static var demoUnlocked: Bool {
        #if DEBUG
        return MakeCasesDemo.on && !MakeCasesDemo.locked
        #else
        return false
        #endif
    }

    var body: some View {
        let t = CXTone.ink
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("YOUR CASES").cxKicker(t.sub, size: 10)
                        if locked {
                            Label("PRO", systemImage: "lock.fill").font(CX.label(10))
                                .foregroundStyle(CX.inkFixed)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(CX.cream, in: Capsule())
                        } else if writing {
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.mini).tint(CX.inkFixed)
                                Text("WRITING…").font(.system(size: 9.5, weight: .heavy)).kerning(0.8)
                            }
                            .foregroundStyle(CX.inkFixed)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(CX.mustard, in: Capsule())
                        }
                    }
                    Text("Make Your Own Cases").font(CX.title(24)).foregroundStyle(t.text)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(count > 0 && !locked
                         ? "\(count) saved · pick a symptom or diagnosis for a new one"
                         : "Pick a symptom or diagnosis — Dr. Vix writes the patient.")
                        .font(CX.body(14)).foregroundStyle(t.sub)
                        .lineLimit(2, reservesSpace: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 4)
                CXBadge(actionIcon: locked ? "lock.fill" : "plus", tone: t, disc: true) {
                    Image(systemName: "wand.and.stars").font(.system(size: 26, weight: .semibold))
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
