import CoreGraphics
import CoreText
import Foundation

/// Draws a 12-lead ECG on paper, to scale: 25 mm/s and 10 mm/mV, three rows of four
/// leads and a lead II rhythm strip, all from the same ten seconds.
enum ECG12LeadSheet {
    private static let mm: CGFloat = 8                       // pixels per millimetre
    private static let left: CGFloat = 13, right: CGFloat = 5, top: CGFloat = 22, row: CGFloat = 32, bottom: CGFloat = 18
    private static let rows = [["I", "aVR", "V1", "V4"], ["II", "aVL", "V2", "V5"], ["III", "aVF", "V3", "V6"]]

    static func image(_ spec: ECG12Spec) -> CGImage? {
        let w = left + 250 + right, h = top + row * 3 + bottom
        guard let c = CGContext(data: nil, width: Int(w * mm), height: Int(h * mm), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
        c.scaleBy(x: mm, y: mm)                              // everything below is in millimetres, y up
        c.setFillColor(rgb(1, 0.975, 0.965)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for major in [false, true] {
            c.setStrokeColor(major ? rgb(0.90, 0.62, 0.60) : rgb(0.965, 0.835, 0.82))
            c.setLineWidth(major ? 0.17 : 0.10)
            for x in 0...Int(w) where (x % 5 == Int(left) % 5) == major { c.move(to: CGPoint(x: CGFloat(x), y: 0)); c.addLine(to: CGPoint(x: CGFloat(x), y: h)) }
            for y in 0...Int(h) where (y % 5 == 0) == major { c.move(to: CGPoint(x: 0, y: CGFloat(y))); c.addLine(to: CGPoint(x: w, y: CGFloat(y))) }
            c.strokePath()
        }

        let ink = rgb(0.09, 0.09, 0.11), signal = ECG12Signal(spec)
        c.setStrokeColor(ink); c.setLineJoin(.round); c.setLineCap(.round)
        func trace(_ lead: String, _ from: Double, _ to: Double, base: CGFloat) {
            c.setLineWidth(0.30)
            var first = true
            for k in 0...Int((to - from) * 500) {
                let t = from + Double(k) / 500
                let p = CGPoint(x: left + CGFloat(t) * 25, y: base + CGFloat(signal.mV(lead, at: t)) * 10)
                if first { c.move(to: p); first = false } else { c.addLine(to: p) }
            }
            c.strokePath()
            text(lead, CGPoint(x: left + CGFloat(from) * 25 + 1.4, y: base + 13.6), 3.9)
        }
        func text(_ s: String, _ at: CGPoint, _ size: CGFloat) {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink]))
            c.textPosition = at
            CTLineDraw(line, c)
        }
        for r in 0...3 {
            let base = h - top - row * CGFloat(r)
            // Calibration: 1 mV tall, 0.2 s wide.
            c.setLineWidth(0.30)
            c.addLines(between: [(3, 0), (4.5, 0), (4.5, 10), (9.5, 10), (9.5, 0), (11, 0)].map { CGPoint(x: $0.0, y: base + $0.1) })
            c.strokePath()
            if r == 3 { trace("II", 0, 10, base: base); continue }
            for (k, lead) in rows[r].enumerated() {
                trace(lead, Double(k) * 2.5, Double(k + 1) * 2.5, base: base)
                if k > 0 {
                    c.setLineWidth(0.25)
                    let x = left + CGFloat(k) * 62.5
                    c.move(to: CGPoint(x: x, y: base - 3)); c.addLine(to: CGPoint(x: x, y: base + 3)); c.strokePath()
                }
            }
        }
        text("25 mm/s    10 mm/mV", CGPoint(x: left, y: 3), 3.2)
        return c.makeImage()
    }
}
