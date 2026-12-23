import Foundation

/// A scan is read from its picture first; its written finding stays hidden until the player
/// taps "Reveal findings". An ECG gives its written finding straight away: its trace is on
/// the live monitor.
enum SimPictureFinding {
    /// What kind of picture a result is read from ("xray", "ct"…); nil for bloods and other
    /// written results, and when there is nothing to picture ("Not indicated").
    static func type(name: String, category: String?, imageType: String? = nil, result: String) -> String? {
        let c = category?.lowercased() ?? ""
        if c == "ecg" || SimResultImages.isECG(name) { return nil }
        if let imageType { return imageType }
        guard !["bloods", "urine", "micro"].contains(c), SimResultImages.isRealResult(result), !SimResultImages.isProcedure(name) else { return nil }
        if let t = SimResultImages.type(for: name) { return t }
        if ["xray", "ct", "mri", "ultrasound"].contains(c) { return c }
        let other = #"\bscans?\b|fluorosc|gastrografin|contrast (swallow|meal|enema)|urogra|cystogra|hysterosalpingogra"#
        return name.lowercased().range(of: other, options: .regularExpression) == nil ? nil : "scan"
    }

    /// What to draw for a scan that came without its own drawing instructions.
    static func prompt(name: String, result: String) -> String {
        "Realistic \(name.prefix(80)), exactly as the image itself appears on a radiology screen. Findings: \(result.prefix(500)) "
            + "No text, letters, numbers, labels, arrows or markings anywhere in the image."
    }

    /// The answer to an order typed in the conversation: where to look, never the finding.
    /// Nil when the server's own reply is fine as it is.
    static func reply(_ response: [String: Any]?) -> String? {
        guard let order = response?["investigation"] as? [String: Any], order["pending"] as? Bool != true,
              let r = order["result"] as? [String: Any], let name = r["name"] as? String,
              type(name: name, category: r["category"] as? String, imageType: r["imageType"] as? String,
                   result: r["result"] as? String ?? "Done") != nil else { return nil }
        return "\(name) is done. You can look at it in the Chart, under Imaging."
    }

    /// What the case calls the result of one order, from the server's answer to it.
    static func resultName(_ response: [String: Any]) -> String? {
        ((response["investigation"] as? [String: Any])?["result"] as? [String: Any])?["name"] as? String
    }

    /// The same for several tests ordered together: ordered test → the result's name.
    static func resultNames(_ response: [String: Any]?) -> [String: String] {
        var out: [String: String] = [:]
        for r in response?["results"] as? [[String: Any]] ?? [] {
            if let key = r["key"] as? String, let name = resultName(r) { out[key] = name }
        }
        return out
    }

    /// The chart's timeline repeats results as "Result: <name>".
    static func timelineDetail(title: String, detail: String, hidden: Set<String>) -> String {
        guard title.hasPrefix("Result: "), hidden.contains(String(title.dropFirst(8))) else { return detail }
        return "See it under Imaging."
    }
}
