import SwiftUI

// =============================================================================
// AMC exam mode — the paper roller blind between parts (reading → task 1 and
// task → task). AMC only; the Simulator never shows it.
//
//   unroll  A tube travels down the screen and unrolls a cream paper sheet
//           with the next part printed on it ("Now · Task 2 of 2 · Diagnosis.").
//   hold    The sheet is fully down; AMCSession swaps the next part in
//           underneath it and the clock waits.
//   roll up The tube rolls the paper back up, uncovering the next part.
//
// AMCSession owns the timing (AMCBlind below) and shows this view while
// `blindTask` is set; `lifting` flips when it's time to roll up.
// Reduce Motion: the sheet simply fades in and out.
// =============================================================================

enum AMCBlind {
    static let unroll = 1.0
    static let hold = 1.5
    static let rollUp = 0.85
}

struct AMCRollerBlind: View {
    let task: AMCTask
    let number: Int
    let count: Int
    let patientName: String
    let lifting: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 = rolled up at the top, 1 = fully down.
    @State private var reveal: CGFloat = 0
    @State private var shown = false

    private let tube: CGFloat = 20

    var body: some View {
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let full = geo.size.height + safeTop + geo.safeAreaInsets.bottom
            // The housing sits just below the status bar; the sheet hangs from it.
            let sheetTop = max(safeTop - 8, 24)
            let sheetH = full - sheetTop
            let r = reduceMotion ? 1 : reveal
            ZStack(alignment: .top) {
                Color.clear
                sheet(height: sheetH, safeBottom: geo.safeAreaInsets.bottom)
                    .mask(alignment: .top) {
                        Rectangle().frame(height: max(0, r * sheetH))
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .padding(.horizontal, 6)
                    .offset(y: sheetTop)
                housing.offset(y: sheetTop - 9)
                if !reduceMotion {
                    roll
                        .scaleEffect(x: 1, y: 1.3 - 0.45 * reveal)
                        .offset(y: sheetTop - tube / 2 + reveal * (sheetH - tube / 2 - 6))
                        .opacity(reveal > 0.005 ? 1 : 0)
                }
            }
            .frame(width: geo.size.width, height: full, alignment: .top)
            .offset(y: -safeTop)
        }
        .opacity(reduceMotion ? (shown ? 1 : 0) : 1)
        .contentShape(Rectangle())   // nothing underneath can be tapped while it's down
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Now, task \(number) of \(count): \(task.label). \(instruction). \(task.minutesText).")
        .onAppear(perform: lower)
        .onChange(of: lifting) { _, up in if up { raise() } }
    }

    private var instruction: String { task.instruction.isEmpty ? task.label : task.instruction }

    // MARK: Motion

    private func lower() {
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.3)) { shown = true }
            return
        }
        // Eases in, runs a hair past the bottom, then settles.
        withAnimation(.timingCurve(0.45, 0, 0.2, 1, duration: AMCBlind.unroll * 0.82)) {
            reveal = 1.012
        } completion: {
            withAnimation(.easeInOut(duration: AMCBlind.unroll * 0.18)) { reveal = 1 }
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
        }
    }

    private func raise() {
        if reduceMotion {
            withAnimation(.easeIn(duration: 0.3)) { shown = false }
            return
        }
        withAnimation(.timingCurve(0.6, 0, 0.35, 1, duration: AMCBlind.rollUp - 0.05)) { reveal = 0 }
    }

    // MARK: Pieces

    /// The dark bar the blind hangs from.
    private var housing: some View {
        Capsule()
            .fill(LinearGradient(colors: [Color(hex: 0x4A3D52), CX.inkFixed, Color(hex: 0x120C16)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(height: 14)
    }

    /// The paper tube at the unrolling edge. Its stripes slide as it travels,
    /// so it reads as turning.
    private var roll: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0xEADCC8)))
            let gap: CGFloat = 4.5
            let phase = (reveal * 66).truncatingRemainder(dividingBy: gap)
            var y = -gap + phase
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1.5)), with: .color(Color(hex: 0xD4C0A6)))
                y += gap
            }
        }
        .overlay(
            LinearGradient(stops: [
                .init(color: CX.inkFixed.opacity(0.45), location: 0),
                .init(color: CX.inkFixed.opacity(0.05), location: 0.3),
                .init(color: .white.opacity(0.75), location: 0.48),
                .init(color: CX.inkFixed.opacity(0.05), location: 0.62),
                .init(color: CX.inkFixed.opacity(0.5), location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
        .clipShape(Capsule())
        .overlay(Capsule().stroke(CX.inkFixed.opacity(0.35), lineWidth: 1))
        .overlay(alignment: .leading) { cap }
        .overlay(alignment: .trailing) { cap }
        .frame(height: tube)
        .shadow(color: CX.inkFixed.opacity(0.3), radius: 7, y: 8)
    }

    private var cap: some View {
        RoundedRectangle(cornerRadius: 3).fill(CX.inkFixed).frame(width: 8, height: 14).padding(.horizontal, -2)
    }

    /// The printed sheet: what's next, how long, and who's listening. Fixed
    /// light paper in both themes (it's a printed page).
    private func sheet(height: CGFloat, safeBottom: CGFloat) -> some View {
        let paper = Color(hex: 0xFCF7F1)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "bell.fill").font(.system(size: 12, weight: .bold))
                Text("NOW · TASK \(number) OF \(count)").font(.system(size: 11, weight: .bold)).tracking(1.8)
            }
            .foregroundStyle(CX.tomato)
            Text(title)
                .font(.system(size: 46, weight: .bold, design: .serif)).tracking(-1)
                .foregroundStyle(CX.inkFixed)
                .lineLimit(2).minimumScaleFactor(0.55)
                .padding(.top, 14)
            Rectangle().fill(CX.inkFixed.opacity(0.85)).frame(width: 40, height: 1.5).padding(.top, 14)
            Text(instruction)
                .font(.system(size: 16)).lineSpacing(3)
                .foregroundStyle(CX.inkFixed)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            HStack(spacing: 8) {
                pill(task.minutesText.uppercased(), filled: true)
                pill(whoReplies, filled: false)
            }
            .padding(.top, 18)
            Spacer(minLength: 0)
            footer.padding(.bottom, max(safeBottom, 16) + 18)
        }
        .padding(.horizontal, 26)
        .padding(.top, 70)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height, alignment: .top)
        .background(paper.overlay(PaperGrain()))
        .environment(\.colorScheme, .light)
    }

    private var title: String {
        let l = task.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return l.hasSuffix(".") ? l : l + "."
    }

    private var whoReplies: String {
        if task.patientListensOnly { return "PATIENT LISTENS" }
        switch task.whoAnswers {
        case .patient, .patientScripted: return "PATIENT ANSWERS"
        case .examiner: return "EXAMINER ANSWERS"
        case .nobody: return task.talksTo == .examiner ? "EXAMINER LISTENS" : "NOBODY REPLIES"
        }
    }

    private func pill(_ text: String, filled: Bool) -> some View {
        Text(text).font(.system(size: 11, weight: .bold)).tracking(0.6)
            .foregroundStyle(filled ? CX.cream : CX.inkFixed)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(filled ? CX.inkFixed : .clear))
            .overlay(Capsule().stroke(CX.inkFixed, lineWidth: 1.5))
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 10) {
            switch task.onScreen {
            case .examiner:
                Image("vix-bust").resizable().scaledToFill()
                    .frame(width: 34, height: 34).offset(y: 4)
                    .background(CX.mustard).clipShape(Circle())
                Text("Dr. Vix is waiting for you")
            case .patient:
                let name = patientName.isEmpty ? "The patient" : patientName
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: 15, weight: .bold, design: .serif)).foregroundStyle(CX.inkFixed)
                    .frame(width: 34, height: 34).background(Circle().fill(CX.mustard))
                Text("\(name.split(separator: " ").first.map(String.init) ?? name) is waiting for you")
            case .image:
                Image(systemName: "photo").font(.system(size: 14, weight: .bold)).foregroundStyle(CX.inkFixed)
                    .frame(width: 34, height: 34).background(Circle().fill(CX.mustard))
                Text("Look at the image on the next screen")
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color(hex: 0x6E6470))
    }
}
