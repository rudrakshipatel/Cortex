import CryptoKit
import Foundation

// =============================================================================
// Which picture belongs to which investigation of a simulator case.
//
//   truth.investigation_images = [{ investigation, type, description, url }]
//
// Curion Case Studio writes the description. Curion Admin makes the picture from it,
// stores it, and writes `url`. It lives in `truth`, which players never receive; the
// server sends a picture's link only with the result the player has ordered.
// Scans only: an ECG is read from the live monitor and its written result.
// type(for:) and isRealResult() mirror packages/case-schema/src/simulator/images.ts
// in the Case Studio repo: change both together.
// =============================================================================

struct SimResultImage: Equatable, Identifiable {
    var investigation: String
    var type: String
    var description: String
    var url: String?
    var id: String { investigation }
    /// Set when it is a film (CT, MRI, echo…) rather than one still.
    var motion: SimFilm.Motion? { SimFilm.motion(type: type, name: investigation) }

    var dict: [String: Any] {
        var d: [String: Any] = ["investigation": investigation, "type": type, "description": description]
        if let url { d["url"] = url }
        return d
    }
}

enum SimResultImages {
    static let key = "investigation_images"
    static let labels = ["xray": "X-ray", "ct": "CT", "mri": "MRI", "ultrasound": "Ultrasound",
                         "angiogram": "Angiogram", "mammogram": "Mammogram", "nuclear": "Nuclear scan"]

    private static func has(_ pattern: String, _ s: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    /// A needle or a scope guided by imaging reports fluid, tissue or a camera view, not a scan.
    static func isProcedure(_ name: String) -> Bool {
        has(#"biops|aspirat|centesis|\bfna\b|guided|endoscop|colonoscop|\bercp\b"#, name.lowercased())
    }

    static func isECG(_ name: String) -> Bool { has(#"\becg\b|\bekg\b|electrocardio"#, name.lowercased()) }

    /// What kind of picture an investigation gives, from its name; nil when it gives none.
    static func type(for name: String) -> String? {
        let n = name.lowercased()
        if isProcedure(n) || isECG(n) { return nil }
        if has(#"mammogra|tomosynthesis"#, n) { return "mammogram" }
        if has(#"\bpet\b|\bspect\b|scintigra|\braiu\b|\bhida\b|\bv/?q\b|bone scan|thyroid scan"#, n) { return "nuclear" }
        if has(#"\bmri\b|\bmra\b|\bmrv\b|\bmrcp\b|magnetic resonance"#, n) { return "mri" }
        if has(#"\bct(a|p|pa|v|e|u)?\b|computed tomogra"#, n) { return "ct" }
        if has(#"ultraso|sonogra|\bus\b|\busg\b|\bpocus\b|\bfast\b|\btvus\b|echocardio|\becho\b|\btte\b|\btee\b|doppler|duplex"#, n) { return "ultrasound" }
        if has(#"x-?\s?rays?\b|radiogra|\bcxr\b|\baxr\b|\bkub\b|barium|skeletal survey"#, n) { return "xray" }
        if has(#"angiogra|venogra"#, n) { return "angiogram" }
        return nil
    }

    /// False for placeholder results ("Not indicated…"): there is nothing to picture.
    static func isRealResult(_ result: String) -> Bool {
        let r = result.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !r.isEmpty && !has(#"^(not (indicated|performed|done|required|needed|applicable|available)|unnecessary|result available|deferred|pending)\b"#, r)
    }

    /// The pictures a case describes, each matched to one of its investigations.
    static func images(in caseObject: [String: Any]) -> [SimResultImage] {
        let truth = caseObject["truth"] as? [String: Any] ?? [:]
        let results = truth["investigations"] as? [String: Any] ?? [:]
        var out: [SimResultImage] = []
        for d in truth[key] as? [[String: Any]] ?? [] {
            guard let name = d["investigation"] as? String, !isECG(name), results[name] != nil, !out.contains(where: { $0.investigation == name }),
                  let text = (d["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let type = (d["type"] as? String).flatMap({ labels[$0] == nil ? nil : $0 }) ?? type(for: name) else { continue }
            out.append(SimResultImage(investigation: name, type: type, description: text,
                                      url: (d["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
        }
        return out
    }

    /// For cases written before pictures: one from each scan result the case has
    /// no picture for, described by the result itself.
    static func fromResults(in caseObject: [String: Any]) -> [SimResultImage] {
        let have = Set(images(in: caseObject).map(\.investigation))
        let results = (caseObject["truth"] as? [String: Any])?["investigations"] as? [String: Any] ?? [:]
        return results.keys.sorted().compactMap { name in
            guard !have.contains(name), let type = type(for: name), let r = results[name] as? String, isRealResult(r) else { return nil }
            return SimResultImage(investigation: name, type: type, description: r.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Where a picture is stored. It depends on the description, so a case sent again
    /// unchanged finds its picture, and a changed description gets a new one. Hashed:
    /// the link must not give away the case.
    static func storageName(slug: String, _ i: SimResultImage) -> String {
        baseName(slug: slug, i) + (i.motion.map(SimFilm.nameEnding) ?? ".jpg")
    }

    private static func baseName(slug: String, _ i: SimResultImage) -> String {
        let hash = SHA256.hash(data: Data("\(slug)\n\(i.investigation)\n\(i.type)\n\(i.description)".utf8))
        return "sim/" + hash.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Has no picture yet, or its description changed since the picture was made. A still
    /// made before films existed counts as made: turning it into a film is the admin's choice.
    static func needsPicture(slug: String, _ i: SimResultImage) -> Bool {
        !(i.url ?? "").contains(storageName(slug: slug, i)) && !isOldStill(slug: slug, i)
    }

    /// A still, made before films existed, of a scan that now gets a film.
    static func isOldStill(slug: String, _ i: SimResultImage) -> Bool {
        i.motion != nil && (i.url ?? "").contains(baseName(slug: slug, i) + ".jpg")
    }

    /// `truth` with a finished picture on its investigation. Unchanged when the case moved
    /// on meanwhile (investigation gone, or described differently).
    static func assign(_ i: SimResultImage, to truth: [String: Any]) -> [String: Any] {
        guard (truth["investigations"] as? [String: Any])?[i.investigation] != nil else { return truth }
        var list = truth[key] as? [[String: Any]] ?? []
        if let at = list.firstIndex(where: { $0["investigation"] as? String == i.investigation }) {
            let now = (list[at]["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard now == i.description else { return truth }
            list[at] = i.dict
        } else { list.append(i.dict) }
        var t = truth
        t[key] = list
        return t
    }

    /// Saving a case from JSON opened before its pictures were made must not lose them.
    static func keepingPictures(of saved: [String: Any], in truth: [String: Any]) -> [String: Any] {
        let made = (saved[key] as? [[String: Any]] ?? []).filter { !($0["url"] as? String ?? "").isEmpty }
        guard !made.isEmpty else { return truth }
        func text(_ d: [String: Any], _ k: String) -> String { (d[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var t = truth
        if var list = truth[key] as? [[String: Any]] {
            for i in list.indices where text(list[i], "url").isEmpty {
                guard let old = made.first(where: { text($0, "investigation") == text(list[i], "investigation")
                    && text($0, "description") == text(list[i], "description") }) else { continue }
                list[i] = old
            }
            t[key] = list
        } else {
            let now = truth["investigations"] as? [String: Any] ?? [:], before = saved["investigations"] as? [String: Any] ?? [:]
            let same = made.filter { d in
                let name = d["investigation"] as? String ?? ""
                return now[name] != nil && now[name] as? String == before[name] as? String
            }
            if !same.isEmpty { t[key] = same }
        }
        return t
    }

    /// Imported blueprints: copy each `image_description`, and what the live monitor's ECG
    /// shows (`monitor_ecg`, see ECGPattern), onto the converted case.
    static func attach(fromBlueprint blueprint: String, to caseJSON: String) -> String {
        func object(_ s: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }
        guard var c = object(caseJSON), var truth = c["truth"] as? [String: Any],
              let tests = object(blueprint)?["investigation_protocol"] as? [String: Any] else { return caseJSON }
        if let ecg = tests["monitor_ecg"] as? [String: Any] { truth["monitor_ecg"] = ecg }
        for t in tests["available_investigations"] as? [[String: Any]] ?? [] {
            guard let name = (t["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), let type = type(for: name),
                  let text = (t["image_description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            truth = assign(SimResultImage(investigation: name, type: type, description: text), to: truth)
        }
        guard truth[key] != nil || truth["monitor_ecg"] != nil else { return caseJSON }
        c["truth"] = truth
        return (try? JSONSerialization.data(withJSONObject: c, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? caseJSON
    }
}
