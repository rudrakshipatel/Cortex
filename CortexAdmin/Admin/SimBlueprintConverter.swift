import Foundation

// =============================================================================
// Blueprint → simulator_cases converter (admin authoring)
//
// Cases are authored in a rich "master blueprint" JSON. The app's engine, though,
// reads a specific shape: slug/title/difficulty/est_minutes + intro / truth /
// rubric, where the option MENUS (investigations, treatment, exam, diagnosis)
// must line up EXACTLY with the truth results and the rubric lists.
//
// This converter maps every structured list in the blueprint straight across —
// deterministically, no LLM — so investigations and orders/treatments are never
// dropped (the bug we saw when the case was re-extracted by a model). The admin
// reviews the converted JSON in the editor and then saves it.
// =============================================================================

enum SimBlueprintConverter {

    enum ConvertError: LocalizedError {
        case notJSON
        case notBlueprint(String)
        var errorDescription: String? {
            switch self {
            case .notJSON: return "That text isn't valid JSON."
            case .notBlueprint(let why): return "This doesn't look like a blueprint case (\(why))."
            }
        }
    }

    /// True if `json` looks like a master blueprint (vs already the app shape).
    static func isBlueprint(_ json: String) -> Bool {
        guard let d = dict(json) else { return false }
        return d["master_blueprint_schema_version"] != nil || d["case_metadata"] != nil
    }

    /// Set `intro.guidelines` (the debrief's guideline links) on a case JSON —
    /// a single case object or an array of them. No-op if `links` is empty.
    static func applyGuidelines(to jsonText: String, links: [String]) throws -> String {
        let clean = links.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return jsonText }
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { throw ConvertError.notJSON }
        func setOn(_ c: inout [String: Any]) {
            var intro = c["intro"] as? [String: Any] ?? [:]
            intro["guidelines"] = clean
            c["intro"] = intro
        }
        let result: Any
        if var one = obj as? [String: Any] { setOn(&one); result = one }
        else if let many = obj as? [[String: Any]] { result = many.map { var m = $0; setOn(&m); return m } }
        else { throw ConvertError.notJSON }
        let out = try JSONSerialization.data(withJSONObject: result,
                                             options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(data: out, encoding: .utf8) ?? jsonText
    }

    /// Convert a blueprint JSON string into the app's simulator_cases JSON.
    static func convert(_ json: String) throws -> String {
        guard let root = dict(json) else { throw ConvertError.notJSON }
        guard let meta = root["case_metadata"] as? [String: Any] else {
            throw ConvertError.notBlueprint("missing case_metadata")
        }
        let narrative = meta["initial_scenario_narrative"] as? [String: Any] ?? [:]
        let hidden    = meta["hidden_truth"] as? [String: Any] ?? [:]
        let personaEngine = root["patient_and_informant_persona_engine"] as? [String: Any] ?? [:]
        let histMatrix    = root["clinical_history_matrix"] as? [String: Any] ?? [:]
        let examProto     = root["targeted_physical_examination_protocol"] as? [String: Any] ?? [:]
        let invProto      = root["investigation_protocol"] as? [String: Any] ?? [:]
        let mgmt          = root["acute_stabilization_and_management_engine"] as? [String: Any] ?? [:]
        let evalPayload   = root["evaluation_and_telemetry_payload"] as? [String: Any] ?? [:]
        let mentor        = root["mentor_ai_copilot"] as? [String: Any] ?? [:]
        let physEngine    = root["dynamic_physiological_engine"] as? [String: Any] ?? [:]

        // --- Patient demographics (parsed from the narrative / persona prose) ---
        let hook = str(narrative["prompt_hook"]) ?? ""
        let ptPersona = personaEngine["patient_persona"] as? [String: Any] ?? [:]
        let ptTemplate = str(ptPersona["prompt_template"]) ?? ""
        let name = parseName(ptTemplate) ?? "Patient"
        let (age, sex) = parseAgeSex(hook.isEmpty ? ptTemplate : hook)
        let chief = chiefComplaint(from: hook)

        // --- Investigations (menus + truth results + rubric) ---
        let available  = arr(invProto["available_investigations"])
        let distractors = arr(invProto["distractor_tests"])
        var invMenu: [String] = []
        var invTruth: [String: Any] = [:]
        for t in available {
            guard let n = str(t["name"]) else { continue }
            invMenu.append(n)
            invTruth[n] = str(t["results"]) ?? "Result available."
        }
        for t in distractors {
            guard let n = str(t["name"]) else { continue }
            invMenu.append(n)
            invTruth[n] = "Not indicated in this presentation; no contributory findings."
        }
        let invIndicated = available.compactMap { str($0["name"]) }
        let invUnnecessary = distractors.compactMap { str($0["name"]) }
        // Critical = decisive tests (rule out / identify / confirm eligibility).
        let critKeywords = ["rule out", "exclude", "identif", "eligib", "confirm"]
        let invCritical = available.filter { t in
            let sig = (str(t["clinical_significance"]) ?? "").lowercased()
            return critKeywords.contains { sig.contains($0) }
        }.compactMap { str($0["name"]) }

        // --- Treatments / orders (menus + rubric) ---
        let valid  = arr(mgmt["valid_interventions"])
        let contra = arr(mgmt["contraindicated_actions"])
        let txAppropriate = valid.compactMap { str($0["description"]) }
        let txHarmful     = contra.compactMap { str($0["description"]) }
        let txMenu = txAppropriate + txHarmful

        // --- Physical examination ---
        let findings = examProto["key_physical_findings"] as? [String: Any] ?? [:]
        var examTruth: [String: Any] = [:]
        for (k, v) in findings { if let vs = str(v) { examTruth[cap(k)] = vs } }
        // A "General" inspection line from the patient's expected interaction.
        if examTruth["General"] == nil {
            let pdc = (meta["history_giver_profile"] as? [String: Any])?["patient_direct_communication"] as? [String: Any]
            if let e = str(pdc?["expected_interaction"]) { examTruth["General"] = e }
        }
        var examMenu = examTruth.keys.sorted()
        if let gi = examMenu.firstIndex(of: "General") { examMenu.remove(at: gi); examMenu.insert("General", at: 0) }

        // --- Diagnosis + differentials ---
        let primaryDx = clean(str((hidden["primary_diagnosis"] as? [String: Any])?["terminology"]) ?? "")
        let diffs = (hidden["secondary_differential_diagnoses"] as? [String] ?? []).map(clean)
        let dxMenu = ([primaryDx] + diffs).filter { !$0.isEmpty }

        // --- History (interrogation mapping → facts + required domains) ---
        var histTruth: [String: Any] = [:]
        var histRequired: [String] = []
        for m in arr(histMatrix["interrogation_mapping"]) {
            guard let domain = str(m["domain"]), let data = str(m["revealed_data"]) else { continue }
            let key = slug(domain)
            histTruth[key] = data
            histRequired.append(key)
        }

        // --- Vitals ---
        let bv = narrative["baseline_vitals"] as? [String: Any] ?? [:]
        var vitals: [String: Any] = [:]
        if let hr = num(bv["hr"]) { vitals["HR"] = "\(hr) bpm" }
        if let s = num(bv["bp_sys"]), let d = num(bv["bp_dia"]) { vitals["BP"] = "\(s)/\(d) mmHg" }
        if let rr = num(bv["rr"]) { vitals["RR"] = "\(rr)" }
        if let sp = num(bv["spo2"]) { vitals["SpO2"] = "\(sp)% RA" }
        if let t = num(bv["temp"]) { vitals["Temp"] = "\(t)°C" }
        if let g = num(bv["gcs"]) { vitals["GCS"] = "\(g)" }

        // --- Assemble ---
        let intro: [String: Any] = [
            "patient": ["name": name, "age": age, "sex": sex, "avatar": "case-img-1"],
            "chief_complaint": chief,
            "personality": ["anxiety": "moderate", "cooperation": "high",
                            "talkativeness": "medium", "health_literacy": "average", "language": "english"],
            "menus": [
                "exam": examMenu,
                "investigations": invMenu,
                "diagnosis": dxMenu,
                "treatment": txMenu
            ]
        ]

        var truth: [String: Any] = [
            "history": histTruth,
            "physical_exam": examTruth,
            "investigations": invTruth,
            "vital_signs": vitals,
            "diagnosis": dxMenu.first ?? primaryDx,
            "differentials": diffs
        ]
        // Server-only extras that can enrich the debrief (never shipped in intro).
        if let pearls = (evalPayload["debrief_payload"] as? [String: Any])?["key_teaching_pearls"] as? [String] {
            truth["teaching_pearls"] = pearls
        }
        if let gold = mentor["gold_standard_pathway"] as? [String] {
            truth["gold_standard_pathway"] = gold
        }
        if let path = str((hidden["pathophysiological_core"])) { truth["pathophysiology"] = path }
        _ = physEngine   // physiology triggers aren't consumed by the engine (it derives its own)

        let rubric: [String: Any] = [
            "history": ["required": histRequired],
            "exam": ["indicated": examTruth.keys.sorted()],
            "investigations": ["indicated": invIndicated, "critical": invCritical, "unnecessary": invUnnecessary],
            "treatment": ["appropriate": txAppropriate, "harmful": txHarmful]
        ]

        let out: [String: Any] = [
            "slug": str(meta["case_id"]) ?? "SIM_NEW",
            "title": str(meta["title"]) ?? "Simulator Case",
            "difficulty": titleCase(str(meta["target_audience"]) ?? "Resident"),
            "est_minutes": 15,
            "is_published": false,
            "intro": intro,
            "truth": truth,
            "rubric": rubric
        ]

        let data = try JSONSerialization.data(withJSONObject: out,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    // MARK: - Helpers

    private static func dict(_ s: String) -> [String: Any]? {
        guard let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return o
    }
    private static func arr(_ any: Any?) -> [[String: Any]] { (any as? [[String: Any]]) ?? [] }
    private static func str(_ any: Any?) -> String? {
        if let s = any as? String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        return nil
    }
    private static func num(_ any: Any?) -> String? {
        if let i = any as? Int { return String(i) }
        if let d = any as? Double { return d == d.rounded() ? String(Int(d)) : String(d) }
        return str(any)
    }
    /// Capitalise the first letter only ("neurological" → "Neurological").
    private static func cap(_ s: String) -> String { s.isEmpty ? s : s.prefix(1).uppercased() + s.dropFirst() }
    /// Title-case each word ("medical student" → "Medical Student").
    private static func titleCase(_ s: String) -> String {
        s.split(separator: " ").map { cap(String($0).lowercased()) }.joined(separator: " ")
    }
    /// A safe snake_case key from a free-text domain label.
    private static func slug(_ s: String) -> String {
        var out = String(s.lowercased().map { ($0.isLetter || $0.isNumber) ? $0 : "_" })
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }
    /// Strip a trailing "(ICD-10: …)" tag from a diagnosis string.
    private static func clean(_ s: String) -> String {
        var r = s
        if let range = r.range(of: #" *\(ICD-10[^)]*\)"#, options: .regularExpression) { r.removeSubrange(range) }
        return r.trimmingCharacters(in: .whitespaces)
    }
    private static func firstGroup(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
    private static func parseName(_ t: String) -> String? {
        firstGroup(#"You are ([A-Z][A-Za-z.'\-]+(?: [A-Z][A-Za-z.'\-]+)+)"#, t)
    }
    private static func parseAgeSex(_ text: String) -> (Int, String) {
        let age = Int(firstGroup(#"(\d{1,3})[\s-]?year"#, text) ?? "") ?? 0
        let l = text.lowercased()
        let sex: String
        if l.contains("female") || l.contains(" woman") || l.contains(" girl") { sex = "female" }
        else if l.contains("male") || l.contains(" man") || l.contains(" boy") { sex = "male" }
        else { sex = "" }
        return (age, sex)
    }
    /// A concise professional chief complaint derived from the narrative hook.
    private static func chiefComplaint(from hook: String) -> String {
        guard !hook.isEmpty else { return "" }
        var s = hook
        if let r = s.range(of: "after ", options: .caseInsensitive) { s = String(s[r.upperBound...]) }
        for sep in [" while ", ". ", "; ", " and her ", " and was "] {
            if let r = s.range(of: sep, options: .caseInsensitive) { s = String(s[..<r.lowerBound]) }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !s.isEmpty else { return hook }
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
