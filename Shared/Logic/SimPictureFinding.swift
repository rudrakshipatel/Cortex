import Foundation

/// A result with a picture shows the picture first; its written finding stays hidden until
/// the player taps "Reveal finding".
enum SimPictureFinding {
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
        return "Look at the picture under Imaging."
    }
}
