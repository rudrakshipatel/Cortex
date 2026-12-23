import SwiftUI

/// One moving trace of the live monitor (Simulator, and the preview in Curion Admin).
/// It stands still while a small gap sweeps across it, writing the newest second behind
/// it, so the waves can be read against the squares.
struct MonitorTrace: View {
    /// Points per millimetre of ECG paper.
    static let mm: CGFloat = 5

    let signal: MonitorSignal
    let ecg: ECGPattern
    let hr: Double, rr: Double
    let color: Color
    let now: Double
    let mmPerSecond: Double
    let step: CGFloat
    let y: (_ time: Double, _ height: CGFloat) -> CGFloat

    var body: some View {
        Canvas { ctx, size in
            guard size.width > 1 else { return }
            let speed = mmPerSecond * Self.mm                       // points per second
            let sweep = size.width / speed                     // seconds across the paper
            // The slowest lane (RESP) needs the longest memory; all three share it.
            signal.advance(to: now, history: size.width / (6.25 * Self.mm), pattern: ecg, hr: hr, rr: rr)
            let start = (now / sweep).rounded(.down) * sweep
            let head = (now - start) * speed
            let gap: CGFloat = 16

            func trace(from a: CGFloat, to b: CGFloat, began: Double) -> Path {
                var path = Path()
                var x = a, first = true
                while x <= b {
                    let pt = CGPoint(x: x, y: y(began + x / speed, size.height))
                    if first { path.move(to: pt); first = false } else { path.addLine(to: pt) }
                    x += step
                }
                return path
            }
            let style = StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
            ctx.stroke(trace(from: 0, to: head, began: start), with: .color(color), style: style)
            // Start the older part on a whole step so its points never shift.
            let oldFrom = ((head + gap) / step).rounded(.up) * step
            if oldFrom < size.width {
                ctx.stroke(trace(from: oldFrom, to: size.width, began: start - sweep), with: .color(color.opacity(0.8)), style: style)
            }
            let tip = CGPoint(x: head, y: y(now, size.height))
            ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 2.6, y: tip.y - 2.6, width: 5.2, height: 5.2)), with: .color(color))
        }
    }
}

/// The lead shown and the paper's scale, height and baseline.
extension ECGPattern.Frame {
    func label(_ lead: String) -> String { "LEAD \(lead) · 25 mm/s · \(Int(gain)) mm/mV" }
    var height: CGFloat { (top + bottom) * gain * MonitorTrace.mm }
    func y(_ mV: Double) -> CGFloat { (top - mV) * gain * MonitorTrace.mm }
}

/// Millimetre ECG-paper grid: faint 1 mm lines, stronger every 5 mm.
struct PaperGrid: View {
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            let s = MonitorTrace.mm
            var minor = Path(), major = Path()
            var i = 0
            var x: CGFloat = 0
            while x <= size.width {
                if i % 5 == 0 { major.move(to: .init(x: x, y: 0)); major.addLine(to: .init(x: x, y: size.height)) }
                else { minor.move(to: .init(x: x, y: 0)); minor.addLine(to: .init(x: x, y: size.height)) }
                x += s; i += 1
            }
            i = 0
            var y: CGFloat = 0
            while y <= size.height {
                if i % 5 == 0 { major.move(to: .init(x: 0, y: y)); major.addLine(to: .init(x: size.width, y: y)) }
                else { minor.move(to: .init(x: 0, y: y)); minor.addLine(to: .init(x: size.width, y: y)) }
                y += s; i += 1
            }
            ctx.stroke(minor, with: .color(color.opacity(0.08)), lineWidth: 0.5)
            ctx.stroke(major, with: .color(color.opacity(0.20)), lineWidth: 0.8)
        }
    }
}
