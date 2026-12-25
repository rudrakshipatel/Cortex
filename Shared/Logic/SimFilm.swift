import CoreGraphics
import Foundation

/// A scan that a doctor reads as a moving picture (CT, MRI, echo…), not as one still.
///
/// It is stored as one square picture holding nine frames, 3 across and 3 down, read left to
/// right and top to bottom. The app shows the frames one after another, on a loop. The link's
/// name says how it moves ("…-film-scroll.jpg"), so nothing else has to be sent; an app that
/// doesn't know films shows the sheet itself, like an X-ray film.
///
/// motion() mirrors filmMotion() in supabase/functions/_shared/simulator/result_image.ts and
/// lib/models/sim_film.dart in the Android app: change all three together.
enum SimFilm {
    static let side = 3
    static let frameCount = side * side

    enum Motion: String, CaseIterable {
        case scroll   // through the slices and back
        case beat     // one heartbeat
        case sweep    // the ultrasound probe moves across and back
        case run      // contrast flows in, then stays a moment

        /// The frames in playing order; one pass joins up with the next.
        var order: [Int] {
            switch self {
            case .scroll, .sweep: return Array(0..<frameCount) + (1..<(frameCount - 1)).reversed()
            case .beat: return Array(0..<frameCount)
            case .run: return Array(0..<frameCount) + Array(repeating: frameCount - 1, count: 5)
            }
        }
        /// How long each frame stays.
        var step: Double { self == .beat ? 0.1 : 0.25 }

        /// What to show when nothing moves: the middle slice, or the vessels once filled.
        var still: Int { self == .run ? frameCount - 1 : frameCount / 2 }
    }

    /// How a scan moves on the doctor's screen; nil when it is a single still (X-ray…).
    static func motion(type: String?, name: String) -> Motion? {
        let n = name.lowercased()
        func has(_ pattern: String) -> Bool { n.range(of: pattern, options: .regularExpression) != nil }
        switch type {
        case "ct", "mri": return .scroll
        case "ultrasound": return has(#"echocardio|\becho\b|\btte\b|\btee\b"#) ? .beat : .sweep
        case "angiogram": return .run
        case "mammogram": return has("tomosynthesis") ? .scroll : nil
        case "nuclear": return has(#"\bpet\b|\bspect\b"#) ? .scroll : nil
        case "xray", "scan": return has("swallow|fluorosc") ? .run : nil
        default: return nil
        }
    }

    static func nameEnding(_ m: Motion) -> String { "-film-\(m.rawValue).jpg" }

    /// The motion a stored picture's link names; nil for a still.
    static func motion(of url: URL) -> Motion? { Motion.allCases.first { url.path.hasSuffix(nameEnding($0)) } }

    /// Trimmed off each side of a frame: the image model lets a panel spill over a little.
    static let trim = 0.0125

    /// Where a frame sits on a sheet of this size.
    static func rect(_ frame: Int, width: Int, height: Int) -> CGRect {
        let x: Int = (frame % side) * width / side
        let y: Int = (frame / side) * height / side
        let w: Int = width / side, h: Int = height / side
        let dx = Int(Double(w) * trim), dy = Int(Double(h) * trim)
        return CGRect(x: CGFloat(x + dx), y: CGFloat(y + dy), width: CGFloat(w - 2 * dx), height: CGFloat(h - 2 * dy))
    }

    /// What to draw for a scan the case has no film of. Under the server's 900 characters.
    static func prompt(name: String, result: String, motion: Motion) -> String {
        let frames: String
        switch motion {
        case .scroll: frames = "slices of one scan, one scroll through the whole body part from end to end, each finding only at its own level"
        case .beat: frames = "frames of one heart ultrasound loop, exactly one heartbeat, only walls and valves moving"
        case .sweep: frames = "frames of one ultrasound clip, the probe moving slowly across the area"
        case .run: frames = "frames of one contrast run, from no contrast to fully filled"
        }
        return "Square contact sheet, 3 by 3, of nine consecutive \(frames). \(name.prefix(80)), realistic, as on a radiology screen. "
            + "The panels are cut apart and played as a video: each exactly one third wide and high, same centre, scale and brightness, no gaps or borders, black around. "
            + "Findings: \(result.prefix(330)) No text, letters, numbers, labels, arrows or markings anywhere in the image."
    }
}
