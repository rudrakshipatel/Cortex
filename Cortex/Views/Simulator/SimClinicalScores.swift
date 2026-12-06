import SwiftUI

// =============================================================================
// Simulator — "Clinical scores" shown under the Live Monitor. Generalised
// bedside scores the case already states (GCS, APGAR, AVPU, pain score, NEWS2,
// PEWS, BMI, capillary refill) arrive in `monitor.scores` from the server. Each is
// drawn on the same cream ECG paper as the monitor, with a plain-language band
// (e.g. GCS 13 → "Mild") coloured olive / amber / tomato. GCS also shows its
// Eye · Verbal · Motor breakdown when the case gives one.
// =============================================================================

struct SimClinicalScores: View {
    let scores: [SimClinicalScore]

    private var gcs: SimClinicalScore? { scores.first { $0.name == "GCS" } }
    private var others: [SimClinicalScore] { scores.filter { $0.name != "GCS" } }

    var body: some View {
        VStack(spacing: 10) {
            if let gcs { GCSCard(score: gcs) }
            if !others.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(others) { ScoreCard(score: $0) }
                }
            }
        }
    }
}

// MARK: - Model

struct SimClinicalScore: Identifiable {
    var id: String { name }
    let name: String
    let value: String
    let max: Int?
    let detail: String?

    init(name: String, value: String, max: Int? = nil, detail: String? = nil) {
        self.name = name; self.value = value; self.max = max; self.detail = detail
    }
    init?(_ d: [String: Any]) {
        guard let n = d["name"] as? String, let v = d["value"] as? String, !v.isEmpty else { return nil }
        name = n; value = v
        max = (d["max"] as? Int) ?? (d["max"] as? NSNumber)?.intValue
        detail = d["detail"] as? String
    }

    /// Plain-language band + colour for the score (nil when there isn't a standard one).
    var band: (label: String, color: Color)? {
        let n = Double(value.filter { "0123456789.".contains($0) })
        switch name {
        case "GCS":
            guard let n else { return nil }
            if n >= 15 { return ("Normal", ScorePalette.ok) }
            if n >= 13 { return ("Mild", ScorePalette.ok) }
            if n >= 9 { return ("Moderate", ScorePalette.warn) }
            return ("Severe", ScorePalette.bad)
        case "APGAR":
            guard let n else { return nil }
            if n >= 7 { return ("Reassuring", ScorePalette.ok) }
            if n >= 4 { return ("Moderately low", ScorePalette.warn) }
            return ("Low", ScorePalette.bad)
        case "Pain score":
            guard let n else { return nil }
            if n == 0 { return ("No pain", ScorePalette.ok) }
            if n <= 3 { return ("Mild", ScorePalette.ok) }
            if n <= 6 { return ("Moderate", ScorePalette.warn) }
            return ("Severe", ScorePalette.bad)
        case "NEWS2":
            guard let n else { return nil }
            if n <= 4 { return ("Low risk", ScorePalette.ok) }
            if n <= 6 { return ("Medium risk", ScorePalette.warn) }
            return ("High risk", ScorePalette.bad)
        case "PEWS", "MEWS":
            guard let n else { return nil }
            if n <= 2 { return ("Low risk", ScorePalette.ok) }
            if n <= 4 { return ("Medium risk", ScorePalette.warn) }
            return ("High risk", ScorePalette.bad)
        case "AVPU":
            switch value.uppercased().first {
            case "A": return ("Alert", ScorePalette.ok)
            case "V": return ("Responds to voice", ScorePalette.warn)
            case "P": return ("Responds to pain", ScorePalette.bad)
            case "U": return ("Unresponsive", ScorePalette.bad)
            default:  return nil
            }
        case "BMI":
            guard let n else { return nil }
            if n < 18.5 { return ("Underweight", ScorePalette.warn) }
            if n < 25 { return ("Healthy", ScorePalette.ok) }
            if n < 30 { return ("Overweight", ScorePalette.warn) }
            return ("Obese", ScorePalette.bad)
        case "Capillary refill":
            guard let n else { return nil }
            return n <= 2 ? ("Normal", ScorePalette.ok) : ("Prolonged", ScorePalette.warn)
        default:
            return nil
        }
    }
}

private enum ScorePalette {
    static let ok    = CX.olive
    static let warn  = Color(hex: 0xB07A1E)     // deepened mustard — readable on paper
    static let bad   = CX.tomato
    static let paper = Color(hex: 0xFBF4EA)     // same cream as the Live Monitor
    static let ink   = CX.inkFixed
    static let edge  = CX.tomato.opacity(0.25)
}

private extension View {
    func scorePaper() -> some View {
        self
            .background(ScorePalette.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(ScorePalette.edge, lineWidth: 1))
            .shadow(color: CX.inkFixed.opacity(0.08), radius: 8, y: 4)
    }
}

private struct BandPill: View {
    let label: String
    let color: Color
    var body: some View {
        Text(label.uppercased()).font(.system(size: 9, weight: .heavy)).kerning(0.8)
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1).minimumScaleFactor(0.7)
    }
}

// MARK: - GCS (full width, with Eye / Verbal / Motor)

private struct GCSCard: View {
    let score: SimClinicalScore
    private let ink = ScorePalette.ink

    /// E / V / M parsed from the detail ("E3 V4 M6"); V may be "T" (intubated).
    private var parts: [(label: String, value: String, max: Int)]? {
        guard let d = score.detail else { return nil }
        let pattern = #"E\s*(\d)\s*V\s*(\d|T)\s*M\s*(\d)"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: d, range: NSRange(d.startIndex..., in: d)),
              let e = Range(m.range(at: 1), in: d), let v = Range(m.range(at: 2), in: d),
              let mo = Range(m.range(at: 3), in: d) else { return nil }
        return [("Eye", String(d[e]), 4), ("Verbal", String(d[v]).uppercased(), 5), ("Motor", String(d[mo]), 6)]
    }

    var body: some View {
        let band = score.band
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("GLASGOW COMA SCALE").font(.system(size: 10, weight: .bold)).kerning(1.1)
                        .foregroundStyle(ink.opacity(0.55))
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(score.value).font(.system(size: 40, weight: .semibold, design: .serif)).foregroundStyle(ink)
                        Text("/ 15").font(.system(size: 15, weight: .semibold)).foregroundStyle(ink.opacity(0.45))
                    }
                }
                Spacer()
                if let band { BandPill(label: band.label, color: band.color) }
            }
            if let parts {
                HStack(spacing: 10) {
                    ForEach(parts, id: \.label) { p in
                        component(p.label, p.value, p.max, band?.color ?? ink)
                    }
                }
            }
        }
        .padding(16)
        .scorePaper()
    }

    private func component(_ label: String, _ value: String, _ max: Int, _ color: Color) -> some View {
        let n = Int(value) ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(ink.opacity(0.6))
                Spacer(minLength: 2)
                Text(value).font(.system(size: 17, weight: .semibold, design: .serif)).foregroundStyle(ink)
                Text("/\(max)").font(.system(size: 10, weight: .medium)).foregroundStyle(ink.opacity(0.4))
            }
            HStack(spacing: 3) {
                ForEach(0..<max, id: \.self) { i in
                    Capsule().fill(i < n ? color : ink.opacity(0.10)).frame(height: 5)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Any other score (half width)

private struct ScoreCard: View {
    let score: SimClinicalScore
    private let ink = ScorePalette.ink
    var body: some View {
        let band = score.band
        VStack(alignment: .leading, spacing: 4) {
            Text(score.name.uppercased()).font(.system(size: 10, weight: .bold)).kerning(1)
                .foregroundStyle(ink.opacity(0.55)).lineLimit(1).minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(score.value).font(.system(size: 30, weight: .semibold, design: .serif)).foregroundStyle(ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let max = score.max {
                    Text("/ \(max)").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.opacity(0.45))
                }
            }
            if let detail = score.detail, score.name != "AVPU" {
                Text(detail).font(.system(size: 11, weight: .medium)).foregroundStyle(ink.opacity(0.5))
            }
            if let band { BandPill(label: band.label, color: band.color).padding(.top, 2) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .scorePaper()
    }
}
