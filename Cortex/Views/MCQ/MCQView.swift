import SwiftUI

/// "1 question" / "5 questions".
func qCount(_ n: Int) -> String { "\(n) question\(n == 1 ? "" : "s")" }

// MARK: - MCQ tab
/// A random MCQ to dive into (an endless loop until the player exits), then
/// every MCQ grouped specialty → topic.
/// Free for everyone — MCQs are never Pro-gated (no paywall, no limits).
struct MCQView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ContentStore
    @State private var preview: MCQ?
    @State private var session: MCQSessionRequest?
    @State private var loading = false

    private var specialties: [(name: String, items: [MCQ])] {
        Dictionary(grouping: store.mcqs, by: \.specialty)
            .map { (name: $0.key, items: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                VStack(spacing: 0) {
                    TopBar()
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("MCQs").font(CX.title(34)).foregroundStyle(CX.ink)
                                Text("One question at a time. Miss one and it comes back later.")
                                    .font(CX.body(15)).foregroundStyle(CX.muted)
                            }
                            if store.mcqs.isEmpty {
                                if loading {
                                    CXCard { ProgressView().tint(CX.ink).frame(maxWidth: .infinity).frame(height: 160) }
                                } else {
                                    EmptyStateCard(title: "No MCQs yet",
                                                   body: "Published MCQs will appear here, grouped by specialty and topic.")
                                }
                            } else {
                                randomCard.cxEntrance()
                                statsRow
                                SectionTitle(text: "By Specialty").padding(.top, 4)
                                ForEach(Array(specialties.enumerated()), id: \.element.name) { i, sp in
                                    NavigationLink {
                                        MCQSpecialtyView(specialty: sp.name, items: sp.items)
                                    } label: {
                                        specialtyCard(sp.name, sp.items, tone: i)
                                    }
                                    .buttonStyle(PressStyle())
                                    .cxEntrance(delay: 0.05 * Double(min(i, 6)))
                                }
                            }
                        }
                        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 28)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .task {
            if store.mcqs.isEmpty {
                loading = true
                await SupabaseService.shared.syncMCQs(into: store)
                loading = false
            }
            rollPreview()
        }
        .onChange(of: store.mcqs.count) { _, _ in rollPreview() }
        .fullScreenCover(item: $session, onDismiss: { rollPreview() }) { req in
            MCQSessionView(request: req)
        }
    }

    private func rollPreview() {
        // Keep the shown question only while it's still due — a question just
        // answered wrongly waits its 15–20 turns before coming back.
        if let p = preview, store.mcqs.contains(where: { $0.id == p.id }),
           app.isMCQReadyNow(p.id) { return }
        preview = app.nextRandomMCQ(from: store.mcqs)
    }

    // MARK: Random MCQ hero
    @ViewBuilder private var randomCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("RANDOM MCQ").font(.system(size: 10, weight: .bold)).kerning(1.4).foregroundStyle(CX.cream)
                    .padding(.horizontal, 11).padding(.vertical, 6).background(CX.inkFixed, in: Capsule())
                Spacer()
                if let p = preview {
                    Text(p.specialty.uppercased()).cxKicker(CX.inkFixed.opacity(0.7), size: 10).lineLimit(1)
                }
            }
            if let p = preview {
                Text(p.question).font(CX.serif(20)).foregroundStyle(CX.inkFixed)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                if p.image != nil {
                    Label("Includes an image", systemImage: "photo").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CX.inkFixed.opacity(0.7))
                }
            } else {
                Text("You've mastered every MCQ. 🎉").font(CX.serif(20)).foregroundStyle(CX.inkFixed)
                Text("Pick a specialty below to practise any question again.")
                    .font(CX.body(14)).foregroundStyle(CX.inkFixed.opacity(0.75))
            }
            if let p = preview {
                Button { session = MCQSessionRequest(mode: .random, first: p) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill")
                        Text("Start Random MCQs")
                        Image(systemName: "arrow.right")
                    }.font(CX.heading(17)).foregroundStyle(.white)
                }
                .buttonStyle(PushButtonStyle(face: CX.inkFixed, lip: CX.inkFixed))
            }
        }
        .padding(18)
        .cxTile(CX.mustard, pattern: .hatch, corner: 24)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 5)
    }

    private var statsRow: some View {
        let mastered = store.mcqs.filter { app.isMCQMastered($0.id) }.count
        let review = store.mcqs.filter { app.mcqNeedsReview($0.id) }.count
        return HStack(spacing: 8) {
            statChip("\(store.mcqs.count)", "QUESTIONS", .blue)
            statChip("\(mastered)", "MASTERED", .olive)
            statChip("\(review)", "TO REVIEW", .tomato)
        }
    }

    private func statChip(_ n: String, _ label: String, _ t: CXTone) -> some View {
        VStack(spacing: 2) {
            Text(n).font(CX.serif(22, .bold)).foregroundStyle(t.deep)
            Text(label).cxKicker(CX.muted, size: 9)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(t.pastel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Specialty bucket
    private func specialtyCard(_ name: String, _ items: [MCQ], tone i: Int) -> some View {
        let t = CXTone.at(i)
        let mastered = items.filter { app.isMCQMastered($0.id) }.count
        let topics = Set(items.map(\.topic)).count
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(topics) TOPIC\(topics == 1 ? "" : "S")").cxKicker(t.sub, size: 10)
                Text(name).font(CX.title(26)).foregroundStyle(t.text).lineLimit(1).minimumScaleFactor(0.7)
                Text("\(qCount(items.count)) · \(mastered) mastered").font(CX.body(14)).foregroundStyle(t.sub)
            }
            Spacer(minLength: 4)
            CXBadge(actionIcon: "arrow.right", tone: t, disc: false) {
                SpecialtySticker(specialty: name)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(t.fill, pattern: t.pattern, corner: 26)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 6)
        .rotationEffect(.degrees(CXTone.tilt(i)))
        .padding(.vertical, 2)
    }
}

// MARK: - Specialty page (topic buckets)
struct MCQSpecialtyView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let specialty: String
    let items: [MCQ]

    private var topics: [(name: String, items: [MCQ])] {
        Dictionary(grouping: items, by: \.topic)
            .map { (name: $0.key, items: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    MCQBackHeader(kicker: "SPECIALTY", title: specialty) { dismiss() }
                    Text("\(qCount(items.count)) in \(topics.count) topic\(topics.count == 1 ? "" : "s")")
                        .font(CX.body(14)).foregroundStyle(CX.muted)
                    ForEach(Array(topics.enumerated()), id: \.element.name) { i, tp in
                        let t = CXTone.at(i + 2)
                        let mastered = tp.items.filter { app.isMCQMastered($0.id) }.count
                        let review = tp.items.filter { app.mcqNeedsReview($0.id) }.count
                        NavigationLink {
                            MCQTopicView(specialty: specialty, topic: tp.name, items: tp.items)
                        } label: {
                            HStack(spacing: 12) {
                                SimToneIcon(icon: "list.bullet.clipboard.fill", tone: t, size: 44)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tp.name).font(CX.serif(19)).foregroundStyle(CX.ink)
                                        .multilineTextAlignment(.leading)
                                    Text("\(qCount(tp.items.count)) · \(mastered) mastered" + (review > 0 ? " · \(review) to review" : ""))
                                        .font(.system(size: 13, weight: .medium)).foregroundStyle(t.deep)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(t.deep)
                            }
                            .padding(14)
                            .simOutlinedCard(t)
                        }
                        .buttonStyle(PressStyle())
                        .cxEntrance(delay: 0.04 * Double(min(i, 6)))
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: - Topic page (questions)
struct MCQTopicView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let specialty: String
    let topic: String
    let items: [MCQ]
    @State private var session: MCQSessionRequest?

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    MCQBackHeader(kicker: specialty.uppercased(), title: topic) { dismiss() }
                    if let first = items.first {
                        Button { session = MCQSessionRequest(mode: .list(items), first: first) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "play.fill")
                                Text("Practise this topic")
                                Image(systemName: "arrow.right")
                            }.font(CX.heading(17)).foregroundStyle(CX.onCta)
                        }
                        .buttonStyle(PushButtonStyle(face: CX.inkFill, lip: CX.inkFill))
                        .padding(.bottom, 4)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, m in
                        Button { session = MCQSessionRequest(mode: .list(items), first: m) } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Text("\(i + 1)").font(CX.serif(18, .bold)).foregroundStyle(CX.muted).frame(width: 26)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(m.question).font(.system(size: 15, weight: .medium)).foregroundStyle(CX.ink)
                                        .multilineTextAlignment(.leading).lineLimit(3)
                                    status(m)
                                }
                                Spacer(minLength: 4)
                                if m.image != nil {
                                    Image(systemName: "photo").font(.system(size: 13)).foregroundStyle(CX.muted)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CX.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(item: $session) { MCQSessionView(request: $0) }
    }

    @ViewBuilder private func status(_ m: MCQ) -> some View {
        if app.isMCQMastered(m.id) {
            Label("Mastered", systemImage: "checkmark.seal.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(CX.olive)
        } else if app.mcqNeedsReview(m.id) {
            Label("To review", systemImage: "arrow.counterclockwise").font(.system(size: 11, weight: .bold)).foregroundStyle(CX.tomato)
        } else {
            Label("New", systemImage: "circle.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(CX.blue)
        }
    }
}

/// Round back button + kicker + serif title.
private struct MCQBackHeader: View {
    let kicker: String
    let title: String
    var onBack: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onBack) {
                Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold)).foregroundStyle(CX.ink)
                    .frame(width: 40, height: 40)
                    .background(CX.paper, in: Circle())
                    .overlay(Circle().stroke(CX.ink, lineWidth: 1.5))
            }.buttonStyle(.plain)
            Text(kicker).cxKicker(CX.orange, size: 11)
            Text(title).font(CX.title(30)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - The question loop
struct MCQSessionRequest: Identifiable {
    enum Mode { case random, list([MCQ]) }
    let id = UUID()
    let mode: Mode
    let first: MCQ
}

/// One question at a time. Answer → the correct option and explanation are
/// revealed → "Next MCQ" brings the next one. Random mode keeps going until the
/// player exits; topic mode walks the topic's questions in order.
struct MCQSessionView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ContentStore
    @Environment(\.dismiss) private var dismiss
    let request: MCQSessionRequest

    @State private var current: MCQ?
    @State private var picked: Int?
    @State private var answered = 0
    @State private var correctCount = 0
    @State private var finished = false
    @State private var showImage = false

    private var isRandom: Bool { if case .random = request.mode { return true }; return false }
    private var listItems: [MCQ] { if case .list(let l) = request.mode { return l }; return [] }

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                header
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 16) {
                            Color.clear.frame(height: 0).id("top")
                            if finished { finishedCard }
                            else if let m = current { question(m).id(m.id) }
                        }
                        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 24)
                        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: current?.id)
                        .animation(.easeOut(duration: 0.25), value: picked)
                    }
                    .onChange(of: current?.id) { _, _ in proxy.scrollTo("top", anchor: .top) }
                }
                if !finished { bottomBar }
            }
        }
        .onAppear { if current == nil { current = request.first } }
        .sheet(isPresented: $showImage) {
            if let s = current?.image, let u = URL(string: s) {
                ZStack {
                    Color.black.ignoresSafeArea()
                    AsyncImage(url: u) { img in img.resizable().scaledToFit() } placeholder: { ProgressView().tint(.white) }
                }
                .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: Header
    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(CX.ink)
                    .frame(width: 40, height: 40).background(CX.paper, in: Circle())
                    .overlay(Circle().stroke(CX.ink, lineWidth: 1.5))
            }.buttonStyle(.plain)
            Spacer()
            VStack(spacing: 2) {
                Text(isRandom ? "RANDOM MCQS" : (current?.topic ?? "").uppercased()).cxKicker(CX.muted, size: 10).lineLimit(1)
                Text("\(answered) answered · \(correctCount) correct").font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.ink)
            }
            Spacer()
            Color.clear.frame(width: 40, height: 40)
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
    }

    // MARK: Question
    private func question(_ m: MCQ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text(m.specialty.uppercased()).cxKicker(CX.orange, size: 10)
                Text("·").foregroundStyle(CX.muted)
                Text(m.topic.uppercased()).cxKicker(CX.muted, size: 10).lineLimit(1)
                Spacer()
                if app.mcqNeedsReview(m.id) && picked == nil {
                    Label("REVIEW", systemImage: "arrow.counterclockwise").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(CX.tomato)
                }
            }
            Text(m.question).font(CX.serif(21)).foregroundStyle(CX.ink)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if let s = m.image, let u = URL(string: s) {
                Button { showImage = true } label: {
                    AsyncImage(url: u) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFit()
                        case .failure: Label("Image unavailable", systemImage: "photo").foregroundStyle(CX.muted).frame(height: 80)
                        default: ProgressView().tint(CX.ink).frame(height: 160)
                        }
                    }
                    .frame(maxWidth: .infinity).frame(maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white).padding(7).background(CX.ink.opacity(0.7), in: Circle()).padding(8)
                    }
                }.buttonStyle(.plain)
            }
            VStack(spacing: 10) {
                ForEach(0..<min(4, m.options.count), id: \.self) { i in option(m, i) }
            }
            if let p = picked { explanation(m, chosen: p) }
        }
        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .leading).combined(with: .opacity)))
    }

    private func option(_ m: MCQ, _ i: Int) -> some View {
        let answeredNow = picked != nil
        let isCorrect = i == m.correctIndex
        let isPicked = i == picked
        let tone: Color = answeredNow ? (isCorrect ? CX.olive : (isPicked ? CX.tomato : CX.hairline)) : CX.ink
        return Button {
            guard picked == nil else { return }
            picked = i
            let right = i == m.correctIndex
            answered += 1
            if right { correctCount += 1 }
            app.recordMCQ(m.id, correct: right)
            UINotificationFeedbackGenerator().notificationOccurred(right ? .success : .error)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(MCQ.letters[i]).font(.system(size: 15, weight: .bold))
                    .foregroundStyle(answeredNow && (isCorrect || isPicked) ? .white : CX.ink)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(answeredNow && (isCorrect || isPicked) ? tone : CX.cream))
                    .overlay(Circle().stroke(answeredNow ? .clear : CX.ink.opacity(0.25), lineWidth: 1))
                Text(m.options[i]).font(.system(size: 16, weight: .medium))
                    .foregroundStyle(answeredNow && !isCorrect && !isPicked ? CX.muted : CX.ink)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                if answeredNow && (isCorrect || isPicked) {
                    Image(systemName: isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 20)).foregroundStyle(tone).padding(.top, 5)
                }
            }
            .padding(12)
            .background((answeredNow && isCorrect ? CXTone.olive.pastel : (answeredNow && isPicked ? CXTone.tomato.pastel : CX.paper)),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(tone, lineWidth: answeredNow && !isCorrect && !isPicked ? 1 : 2))
        }
        .buttonStyle(PressStyle())
        .disabled(answeredNow)
    }

    private func explanation(_ m: MCQ, chosen: Int) -> some View {
        let right = chosen == m.correctIndex
        return VStack(alignment: .leading, spacing: 8) {
            Text(right ? "Correct!" : "Not quite — the answer is \(m.correctLetter)")
                .font(CX.serif(20, .bold)).foregroundStyle(right ? CX.olive : CX.tomato)
            if !m.explanation.isEmpty {
                Text(m.explanation).font(.system(size: 15, weight: .medium)).foregroundStyle(CX.ink)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            if !right {
                Label("You'll see this question again soon.", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(CX.muted)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(CX.sand, pattern: .hatch, corner: 18, patternColor: CX.mustard)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Bottom bar
    @ViewBuilder private var bottomBar: some View {
        if picked != nil {
            Button { next() } label: {
                HStack(spacing: 10) {
                    Text(nextTitle)
                    Image(systemName: "arrow.right")
                }.font(CX.heading(17)).foregroundStyle(CX.onCta)
            }
            .buttonStyle(PushButtonStyle(face: CX.inkFill, lip: CX.inkFill))
            .padding(.horizontal, 18).padding(.bottom, 10).padding(.top, 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var nextTitle: String {
        if isRandom { return "Next MCQ" }
        guard let c = current, let i = listItems.firstIndex(where: { $0.id == c.id }) else { return "Next MCQ" }
        return i + 1 < listItems.count ? "Next MCQ" : "Finish topic"
    }

    private func next() {
        guard let c = current else { return }
        var upcoming: MCQ?
        if isRandom {
            upcoming = app.nextRandomMCQ(from: store.mcqs, excluding: c.id)
        } else if let i = listItems.firstIndex(where: { $0.id == c.id }), i + 1 < listItems.count {
            upcoming = listItems[i + 1]
        }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            picked = nil
            if let u = upcoming { current = u } else { finished = true }
        }
    }

    // MARK: Finished
    private var finishedCard: some View {
        VStack(spacing: 14) {
            VixClip(anim: .confetti, size: 150, fallback: .cheer)
            Text(isRandom ? "You've mastered every MCQ!" : "Topic complete").font(CX.title(26)).foregroundStyle(CX.ink)
                .multilineTextAlignment(.center)
            Text("\(answered) answered · \(correctCount) correct this session")
                .font(CX.body(15)).foregroundStyle(CX.muted)
            Button { dismiss() } label: {
                Text("Done").font(CX.heading(17)).foregroundStyle(CX.onCta)
            }
            .buttonStyle(PushButtonStyle(face: CX.inkFill, lip: CX.inkFill))
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity).padding(.top, 40)
    }
}
