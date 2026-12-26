import SwiftUI

// MARK: - Debrief loading: "The Encounter Constellation"
//
// While the backend writes the debrief (a single request with no progress
// signal), the player's OWN encounter is drawn as a living constellation around
// Dr. Vix: five clinical domains, one star for each thing they actually did —
// every question asked, system examined, test ordered, diagnosis recorded and
// treatment given. A reading lens drifts from domain to domain; its stars light
// one by one, threads of light carry them inward to Dr. Vix, and the caption
// recaps that part of the encounter with a real item from it.
//
// Honesty: nothing here claims backend progress. The captions recap what was
// submitted for review, the tour simply loops (with a different item on every
// lap, so it never repeats exactly), and the parent swaps to the debrief the
// moment it arrives — the animation never delays it.
//
// Performance: one TimelineView + one Canvas (a single draw pass per frame,
// capped at 30 fps, no per-element view animations). SwiftUI stops the timeline
// as soon as the view leaves, so nothing keeps running. Reduce Motion → a still
// constellation whose focus steps every few seconds with no movement.

struct SimDebriefLoadingView: View {
    @ObservedObject var store: SimulatorStore
    var onClose: () -> Void
    @State private var map: EncounterMap

    init(store: SimulatorStore, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
        _map = State(initialValue: EncounterMap(store))
    }

    var body: some View {
        EncounterConstellationView(map: map, kicker: "DR. VIX IS REVIEWING YOUR CASE",
                                   footnote: "Usually ready in a few seconds", onClose: onClose)
    }
}

/// The constellation itself, for any encounter map (the Simulator's five clinical
/// domains, or an AMC station's own parts). `onClose` nil = no escape link.
struct EncounterConstellationView: View {
    let map: EncounterMap
    var kicker: String
    var footnote: String
    var onClose: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var start = Date()
    @State private var showEscape = false

    /// Seconds the lens spends on each domain.
    fileprivate static let dwell: Double = 3.4

    var body: some View {
        VStack(spacing: 18) {
            Text(kicker).cxKicker(Sim.dim, size: 11)
                .padding(.top, 6)

            // The constellation redraws per frame; Dr. Vix (a Rive view) sits OUTSIDE
            // the timeline so he is never rebuilt by it.
            GeometryReader { geo in
                let side = min(geo.size.width, 380)
                ZStack {
                    timeline { clock in ConstellationCanvas(map: map, clock: clock, still: clock.still) }
                    VixClip(anim: .thinking, size: side * 0.28, fallback: .idea)
                        .allowsHitTesting(false)
                }
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 380)

            timeline { clock in
                let domain = map.domains[clock.focus]
                caption(domain: domain,
                        item: domain.items.isEmpty ? nil : domain.items[clock.lap % domain.items.count],
                        alpha: clock.captionAlpha)
            }

            Text(footnote)
                .font(Sim.mono(11, .medium)).foregroundStyle(Sim.faint)
            if showEscape, let onClose {
                Button(action: onClose) {
                    Text("Taking longer than usual — tap to close")
                        .font(Sim.mono(11, .semibold)).foregroundStyle(Sim.dim).underline()
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            // A gentle escape appears only after a long wait (never traps the user).
            guard onClose != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 22) {
                withAnimation(.easeInOut(duration: 0.4)) { showEscape = true }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(kicker.capitalized + ". Your result will appear here.")
    }

    // MARK: Timeline

    /// Drives `content` from a clock that is a pure function of elapsed time:
    /// 30 fps normally; with Reduce Motion, a still frame that steps every few seconds.
    @ViewBuilder
    private func timeline<V: View>(@ViewBuilder _ content: @escaping (TourClock) -> V) -> some View {
        let n = map.domains.count
        if reduceMotion {
            TimelineView(.periodic(from: start, by: Self.dwell)) { tl in
                content(TourClock(t: tl.date.timeIntervalSince(start), dwell: Self.dwell, count: n, still: true))
            }
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
                content(TourClock(t: tl.date.timeIntervalSince(start), dwell: Self.dwell, count: n, still: false))
            }
        }
    }

    // MARK: Caption — a recap of this part of the encounter

    private func caption(domain: EncounterDomain, item: EncounterItem?, alpha: Double) -> some View {
        VStack(spacing: 10) {
            (Text("Your ").foregroundColor(CX.ink)
             + Text(domain.title.lowercased()).italic().foregroundColor(domain.ink))
                .font(CX.serif(27, .semibold))
            Text(domain.summary)
                .font(CX.body(14)).foregroundStyle(Sim.dim)

            HStack(alignment: .center, spacing: 12) {
                Capsule().fill(domain.color).frame(width: 4)
                Text(item?.text ?? domain.emptyNote)
                    .font(.system(size: 15, weight: .medium, design: .serif))
                    .foregroundStyle(item == nil ? Sim.dim : CX.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let flag = item?.flag, flag != .normal {
                    Text(flag == .critical ? "CRITICAL" : "ABNORMAL")
                        .font(.system(size: 9, weight: .heavy)).kerning(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(CX.tomato, in: Capsule())
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(height: 66)
            .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1))
            .padding(.horizontal, 6)
        }
        .opacity(alpha)
        .offset(y: (1 - alpha) * 6)
        .frame(maxWidth: 420)
    }
}

// MARK: - Tour clock (pure function of time — no state, no timers)

private struct TourClock {
    let focus: Int        // domain currently under the lens
    let lap: Int          // completed tours (picks a different item per lap)
    let u: Double         // 0…1 progress through the current dwell
    let t: Double
    let count: Int
    let still: Bool

    init(t: Double, dwell: Double, count: Int, still: Bool) {
        let step = max(0, t) / dwell
        let whole = Int(step.rounded(.down))
        self.t = t; self.count = count; self.still = still
        focus = whole % count
        lap = whole / count
        u = still ? 0.5 : step - Double(whole)
    }

    /// Emphasis of domain `d` (0…1): eases in as the lens arrives, out as it leaves.
    func emphasis(_ d: Int) -> Double {
        guard d == focus else { return 0 }
        if still { return 1 }
        return smooth(min(1, u / 0.16)) * smooth(min(1, (1 - u) / 0.14))
    }

    /// Caption fade — dips briefly at each hand-over.
    var captionAlpha: Double {
        if still { return 1 }
        return smooth(min(1, u / 0.12)) * smooth(min(1, (1 - u) / 0.10))
    }

    /// Where the lens sits, as an index between hubs (eases across in the last 16%).
    var lensPosition: Double {
        if still || u < 0.84 { return Double(focus) }
        return Double(focus) + smooth((u - 0.84) / 0.16)
    }
}

private func smooth(_ x: Double) -> Double {
    let c = min(1, max(0, x)); return c * c * (3 - 2 * c)
}

// MARK: - The constellation (one Canvas pass per frame)

private struct ConstellationCanvas: View {
    let map: EncounterMap
    let clock: TourClock
    let still: Bool

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let t = clock.t
            let n = map.domains.count
            let hubR = s * 0.335
            let coreR = s * 0.165
            let focusColor = map.domains[clock.focus].color

            func hub(_ i: Double) -> CGPoint {
                let a = -Double.pi / 2 + i * 2 * .pi / Double(n)
                return CGPoint(x: c.x + hubR * cos(a), y: c.y + hubR * sin(a))
            }

            // 1. Soft field of the focused domain's colour behind Dr. Vix.
            let glow = 0.10 * clock.emphasis(clock.focus) + 0.04
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - s * 0.42, y: c.y - s * 0.42, width: s * 0.84, height: s * 0.84)),
                     with: .radialGradient(Gradient(colors: [focusColor.opacity(glow), focusColor.opacity(0)]),
                                           center: c, startRadius: coreR * 0.6, endRadius: s * 0.42))

            // 2. Orbits — two dashed rings drifting in opposite directions.
            let drift = still ? 0 : t
            for (r, op, dir) in [(hubR, 0.13, 1.0), (s * 0.47, 0.07, -1.0)] {
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(CX.ink.opacity(op)),
                           style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1.5, 7], dashPhase: CGFloat(drift * 6 * dir)))
            }

            // 3. The diagnostic pathway — a faint pentagon joining the domains.
            var pent = Path()
            for i in 0..<n { i == 0 ? pent.move(to: hub(0)) : pent.addLine(to: hub(Double(i))) }
            pent.closeSubpath()
            ctx.stroke(pent, with: .color(CX.ink.opacity(0.06)), lineWidth: 1)

            // 4. Drifting motes (deterministic, slow, low contrast).
            if !still {
                for m in map.motes {
                    let a = m.angle + t * m.speed
                    let p = CGPoint(x: c.x + s * m.radius * cos(a), y: c.y + s * m.radius * sin(a))
                    let tw = 0.5 + 0.5 * sin(t * 0.9 + m.angle * 3)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - m.size / 2, y: p.y - m.size / 2, width: m.size, height: m.size)),
                             with: .color(CX.ink.opacity(0.08 + 0.12 * tw)))
                }
            }

            // 5. Domains: threads to Dr. Vix, filaments, stars, hubs, labels.
            for (d, dom) in map.domains.enumerated() {
                let e = clock.emphasis(d)
                let h = hub(Double(d))
                let col = dom.color

                // Thread hub → core, bowed slightly so the five read as a vortex.
                let toCore = CGPoint(x: c.x + (h.x - c.x) * (coreR + 6) / hubR, y: c.y + (h.y - c.y) * (coreR + 6) / hubR)
                let mid = CGPoint(x: (h.x + toCore.x) / 2, y: (h.y + toCore.y) / 2)
                let perp = CGPoint(x: -(h.y - c.y) / hubR, y: (h.x - c.x) / hubR)
                let ctrl = CGPoint(x: mid.x + perp.x * s * 0.05, y: mid.y + perp.y * s * 0.05)
                var thread = Path(); thread.move(to: h); thread.addQuadCurve(to: toCore, control: ctrl)
                ctx.stroke(thread, with: .color(CX.ink.opacity(0.10)), lineWidth: 1)
                if e > 0.01 {
                    let drawn = still ? 1 : min(1, clock.u / 0.35)
                    ctx.stroke(thread.trimmedPath(from: 0, to: drawn), with: .color(col.opacity(0.85 * e)),
                               style: StrokeStyle(lineWidth: 1.2 + 1.4 * e, lineCap: .round))
                    // Pulses of light travelling inward — insight flowing to Dr. Vix.
                    if !still {
                        for k in 0..<3 {
                            let ph = (clock.u * 1.4 + Double(k) / 3).truncatingRemainder(dividingBy: 1)
                            let p = quadPoint(h, ctrl, toCore, ph)
                            let a = e * sin(.pi * ph)
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                                     with: .color(col.opacity(0.9 * a)))
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)),
                                     with: .color(col.opacity(0.16 * a)))
                        }
                    }
                }

                // Stars — one per thing the player did in this domain.
                let pts = dom.starOffsets.map { CGPoint(x: h.x + $0.x * s, y: h.y + $0.y * s) }
                let current = dom.items.isEmpty ? -1 : clock.lap % dom.items.count
                for (i, p) in pts.enumerated() {
                    var fil = Path(); fil.move(to: h); fil.addLine(to: p)
                    let lit = still ? (e > 0 ? 1 : 0) : e * smooth((clock.u - 0.10 - Double(i) * 0.05) / 0.10)
                    ctx.stroke(fil, with: .color((lit > 0 ? col : CX.ink).opacity(0.10 + 0.40 * lit)), lineWidth: 0.8)
                }
                for (i, p) in pts.enumerated() {
                    let item = i < dom.items.count ? dom.items[i] : nil
                    let lit = still ? (e > 0 ? 1 : 0) : e * smooth((clock.u - 0.10 - Double(i) * 0.05) / 0.10)
                    let r = 2.4 + 1.8 * lit
                    if i == current && lit > 0 {
                        let hr = r + 6 + (still ? 0 : 1.5 * sin(t * 2.2))
                        ctx.stroke(Path(ellipseIn: CGRect(x: p.x - hr, y: p.y - hr, width: 2 * hr, height: 2 * hr)),
                                   with: .color(col.opacity(0.55 * lit)), lineWidth: 1.2)
                    }
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                             with: .color(lit > 0.02 ? col.opacity(0.35 + 0.65 * lit) : CX.ink.opacity(0.28)))
                    if let item, item.flag != .normal {
                        // Abnormal / critical results carry a tomato ring (critical breathes gently).
                        let br = item.flag == .critical && !still ? 1.0 * sin(t * 2) : 0
                        let rr = r + 2.6 + br
                        ctx.stroke(Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: 2 * rr, height: 2 * rr)),
                                   with: .color(CX.tomato.opacity(0.45 + 0.5 * lit)), lineWidth: 1.2)
                    }
                }

                // Hub.
                let hr = s * 0.03
                let hubRect = CGRect(x: h.x - hr, y: h.y - hr, width: 2 * hr, height: 2 * hr)
                ctx.fill(Path(ellipseIn: hubRect), with: .color(CX.paper))
                ctx.stroke(Path(ellipseIn: hubRect), with: .color(col.opacity(0.35 + 0.65 * e)),
                           style: StrokeStyle(lineWidth: 1.6, dash: dom.items.isEmpty ? [2, 3] : []))
                let ir = hr * (0.32 + 0.2 * e)
                ctx.fill(Path(ellipseIn: CGRect(x: h.x - ir, y: h.y - ir, width: 2 * ir, height: 2 * ir)),
                         with: .color(col.opacity(dom.items.isEmpty ? 0.3 : 0.6 + 0.4 * e)))

                // Label, pushed outward from the centre.
                let lr = hubR + s * 0.125
                let a = -Double.pi / 2 + Double(d) * 2 * .pi / Double(n)
                var lp = CGPoint(x: c.x + lr * cos(a), y: c.y + lr * sin(a) + (d == 0 ? -2 : 4))
                // At the sides there's no room beyond the hub: the name sits just
                // above it (below, in the lower half), clear of its stars.
                if abs(cos(a)) > 0.8 { lp = CGPoint(x: h.x, y: h.y + s * 0.125 * (sin(a) > 0.2 ? 1 : -1)) }
                let label = ctx.resolve(Text(dom.short.uppercased())
                    .font(.system(size: 10, weight: .bold)).kerning(1.2)
                    .foregroundColor(e > 0.02 ? dom.ink.opacity(0.55 + 0.45 * e) : CX.muted.opacity(0.75)))
                // A long name ("Counselling") is never cut off at the edge.
                let half = label.measure(in: size).width / 2 + 2
                lp.x = min(max(lp.x, half), max(half, size.width - half))
                ctx.draw(label, at: lp, anchor: .center)
            }

            // 6. The reading lens — a reticle that travels the orbit between domains.
            let lensA = -Double.pi / 2 + clock.lensPosition * 2 * .pi / Double(n)
            let lp = CGPoint(x: c.x + hubR * cos(lensA), y: c.y + hubR * sin(lensA))
            let lr = s * 0.088
            ctx.stroke(Path(ellipseIn: CGRect(x: lp.x - lr, y: lp.y - lr, width: 2 * lr, height: 2 * lr)),
                       with: .color(focusColor.opacity(0.55)), lineWidth: 1.4)
            let spin = still ? 0 : t * 0.6
            for k in 0..<4 {
                let a = spin + Double(k) * .pi / 2
                var tick = Path()
                tick.move(to: CGPoint(x: lp.x + (lr - 4) * cos(a), y: lp.y + (lr - 4) * sin(a)))
                tick.addLine(to: CGPoint(x: lp.x + (lr + 5) * cos(a), y: lp.y + (lr + 5) * sin(a)))
                ctx.stroke(tick, with: .color(focusColor.opacity(0.8)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }

            // 7. Dr. Vix's disc (the Rive character sits on top of the Canvas).
            let coreRect = CGRect(x: c.x - coreR, y: c.y - coreR, width: 2 * coreR, height: 2 * coreR)
            ctx.fill(Path(ellipseIn: coreRect), with: .color(CX.paper))
            ctx.stroke(Path(ellipseIn: coreRect), with: .color(CX.ink.opacity(0.12)), lineWidth: 1)
            let ring = coreR + 5
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - ring, y: c.y - ring, width: 2 * ring, height: 2 * ring)),
                       with: .color(focusColor.opacity(0.25 + 0.35 * clock.emphasis(clock.focus))), lineWidth: 1.5)
        }
    }

    private func quadPoint(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        let mt = 1 - t
        return CGPoint(x: mt * mt * a.x + 2 * mt * t * c.x + t * t * b.x,
                       y: mt * mt * a.y + 2 * mt * t * c.y + t * t * b.y)
    }
}

// MARK: - The encounter, as data (built once, from what the player actually did)

enum EncounterFlag { case normal, abnormal, critical }

struct EncounterItem { let text: String; let flag: EncounterFlag }

struct EncounterDomain {
    let title: String        // "History"
    let short: String        // canvas label
    let color: Color         // fill / glow
    let ink: Color           // the same hue as a readable text colour
    let summary: String      // "9 questions asked"
    let emptyNote: String
    let items: [EncounterItem]
    /// Star positions relative to the hub, as fractions of the scene side.
    let starOffsets: [CGPoint]
}

struct EncounterMap {
    struct Mote { let angle: Double; let radius: Double; let speed: Double; let size: Double }

    let domains: [EncounterDomain]
    let motes: [Mote]

    @MainActor
    init(_ store: SimulatorStore) {
        let m = store.monitor

        func clip(_ s: String, _ n: Int = 92) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            return t.count > n ? String(t.prefix(n - 1)).trimmingCharacters(in: .whitespaces) + "…" : t
        }
        func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

        // History — the questions the player asked.
        let asked = store.transcript.filter { $0.speaker == .doctor }.map(\.text)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let history = asked.map { EncounterItem(text: "“\(clip($0, 86))”", flag: .normal) }

        // Examination — systems examined, flagged where a finding was abnormal.
        let abnormalExam = Set((m?.examFindings ?? []).filter(\.abnormal).map { $0.name.lowercased() })
        var examined: [(String, String)] = store.examResults.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
        if examined.isEmpty { examined = (m?.examFindings ?? []).map { ($0.name, $0.value) } }
        let exam = examined.map { sys, finding -> EncounterItem in
            let first = finding.split(whereSeparator: { ".;".contains($0) }).first.map(String.init) ?? finding
            return EncounterItem(text: clip("\(sys.capitalized) — \(first.trimmingCharacters(in: .whitespaces))"),
                                 flag: abnormalExam.contains(sys.lowercased()) ? .abnormal : .normal)
        }

        // Investigations — what was ordered and how it came back.
        let tests = (m?.investigations ?? []).map { r -> EncounterItem in
            let name = r.name.components(separatedBy: CharacterSet(charactersIn: "/(,")).first?
                .trimmingCharacters(in: .whitespaces) ?? r.name
            let state = r.pending ? "awaiting result" : r.critical ? "critical result" : r.abnormal ? "abnormal" : "normal"
            return EncounterItem(text: clip("\(name.isEmpty ? r.name : name) — \(state)"),
                                 flag: r.critical ? .critical : (r.abnormal && !r.pending ? .abnormal : .normal))
        }
        let abnormalTests = tests.filter { $0.flag != .normal }.count

        // Diagnosis — the working diagnosis and differentials recorded.
        var dx: [EncounterItem] = []
        if let d = store.diagnosisChoice, !d.isEmpty { dx.append(EncounterItem(text: clip("Working diagnosis — \(d)"), flag: .normal)) }
        for d in m?.differentials ?? [] where !d.isEmpty && d != store.diagnosisChoice {
            dx.append(EncounterItem(text: clip("Differential — \(d)"), flag: .normal))
        }

        // Management — treatment given, referrals, transfer.
        var mgmt: [EncounterItem] = (m?.medications ?? []).filter { !$0.isEmpty }
            .map { EncounterItem(text: clip("Treatment — \($0)"), flag: .normal) }
        if let tx = store.treatmentChoice, !tx.isEmpty, !(m?.medications ?? []).contains(tx) {
            mgmt.append(EncounterItem(text: clip("Treatment — \(tx)"), flag: .normal))
        }
        mgmt += store.referredSpecialties.map { EncounterItem(text: clip("Referred to \($0)"), flag: .normal) }
        if let dest = store.transferDestination, !dest.isEmpty {
            mgmt.append(EncounterItem(text: clip("Transfer — \(dest)"), flag: .normal))
        }

        let specs: [Spec] = [
            ("History", "History", CX.blue, CXTone.blue.deep, history,
             history.isEmpty ? "No questions recorded" : plural(history.count, "question asked", "questions asked"),
             "No history was taken in this encounter."),
            ("Examination", "Exam", CX.olive, CXTone.olive.deep, exam,
             exam.isEmpty ? "No examination recorded" : plural(exam.count, "system examined", "systems examined"),
             "No examination was performed."),
            ("Investigations", "Tests", CX.mustard, CXTone.mustard.deep, tests,
             tests.isEmpty ? "No investigations ordered"
                : plural(tests.count, "test ordered", "tests ordered") + (abnormalTests > 0 ? " · \(abnormalTests) abnormal" : ""),
             "No tests were ordered."),
            ("Diagnosis", "Diagnosis", CX.tomato, CXTone.tomato.deep, dx,
             dx.isEmpty ? "No diagnosis recorded" : plural(dx.count, "diagnosis considered", "diagnoses considered"),
             "No diagnosis was recorded."),
            ("Management", "Plan", CX.purple, Color.dyn(0x6A4C93, 0xB9A2DC), mgmt,
             mgmt.isEmpty ? "No management recorded" : plural(mgmt.count, "decision made", "decisions made"),
             "No treatment, referral or transfer was recorded."),
        ]

        self.init(specs: specs)
    }

    /// (title, canvas label, colour, text colour, items, summary, empty note) per domain.
    typealias Spec = (String, String, Color, Color, [EncounterItem], String, String)

    init(specs: [Spec]) {
        let n = max(specs.count, 1)
        var rng = SeededRandom(seed: 41)
        domains = specs.enumerated().map { d, spec in
            // A small golden-angle cluster around the hub, one star per item (max 9),
            // biased outward so stars never crowd Dr. Vix.
            let count = min(spec.4.count, 9)
            let outward = -Double.pi / 2 + Double(d) * 2 * .pi / Double(n)
            let offsets: [CGPoint] = (0..<count).map { i in
                let a = outward + Double(i) * 2.39996 + Double(rng.next()) * 0.4
                let r = 0.04 + 0.045 * sqrt(Double(i + 1) / 9.0)
                return CGPoint(x: r * cos(a), y: r * sin(a))
            }
            return EncounterDomain(title: spec.0, short: spec.1, color: spec.2, ink: spec.3,
                                   summary: spec.5, emptyNote: spec.6, items: Array(spec.4.prefix(9)),
                                   starOffsets: offsets)
        }
        motes = (0..<22).map { _ in
            Mote(angle: Double(rng.next()) * 2 * .pi,
                 radius: 0.20 + Double(rng.next()) * 0.30,
                 speed: (0.025 + Double(rng.next()) * 0.05) * (rng.next() > 0.5 ? 1 : -1),
                 size: 1.4 + Double(rng.next()) * 1.4)
        }
    }
}
