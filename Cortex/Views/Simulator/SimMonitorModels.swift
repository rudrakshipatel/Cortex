import Foundation

// Client models for the immersive Simulator "monitor" (the persistent vitals
// strip + the CHART sheet). Parsed from the `monitor` object the Orchestrator
// attaches to every turn response. Observable clinical data only.

struct SimVitals {
    var hr: Int?
    var sbp: Int?
    var dbp: Int?
    var rr: Int?
    var spo2: Int?
    var tempC: Double?
    // Extra scoring / measurements shown in the live monitor (when the case has them).
    var gcs: Int?
    var bmi: Double?
    var painScore: Int?

    init(_ d: [String: Any]) {
        hr = SimVitals.int(d["hr"])
        sbp = SimVitals.int(d["sbp"])
        dbp = SimVitals.int(d["dbp"])
        rr = SimVitals.int(d["rr"])
        spo2 = SimVitals.int(d["spo2"])
        if let t = d["tempC"] as? Double { tempC = t }
        else if let t = d["tempC"] as? NSNumber { tempC = t.doubleValue }
        gcs = SimVitals.int(d["gcs"])
        painScore = SimVitals.int(d["painScore"])
        if let b = d["bmi"] as? Double { bmi = b }
        else if let b = d["bmi"] as? NSNumber { bmi = b.doubleValue }
    }

    var bp: String? { (sbp != nil && dbp != nil) ? "\(sbp!)/\(dbp!)" : nil }

    fileprivate static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let d = v as? Double { return Int(d) }
        return nil
    }
}

struct SimMonitorRow: Identifiable {
    let id = UUID()
    let name: String
    let value: String
    let abnormal: Bool
    let critical: Bool
    let pending: Bool
    var etaMin: Int? = nil
    /// Investigation Result Engine extras (nil for exam rows / authored results).
    var category: String? = nil
    var imageRequired: Bool = false
    var imagePrompt: String? = nil
    /// The case's own stored picture of this result, and what kind it is ("ecg", "ct"…).
    var imageURL: URL? = nil
    var imageType: String? = nil
    /// Set for a scan: the player reads its picture before the written finding.
    var pictureType: String? {
        pending ? nil : SimPictureFinding.type(name: name, category: category, imageType: imageURL == nil ? nil : imageType ?? "scan", result: value)
    }
    /// How this scan moves when the app has its picture made; nil for a still. A stored
    /// picture says so itself (SimFilm.motion(of:)).
    var motion: SimFilm.Motion? { SimFilm.motion(type: pictureType, name: name) }
}

struct SimTimelineEntry: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
}

struct SimMonitor {
    var patientName: String
    var chiefComplaint: String
    var vitals: SimVitals
    /// How to draw the ECG; a normal rhythm when the server doesn't say.
    var ecg: ECGPattern
    var timeElapsedMin: Int
    var status: String
    var examFindings: [SimMonitorRow]
    var investigations: [SimMonitorRow]
    var differentials: [String]
    var medications: [String]
    var timeline: [SimTimelineEntry]
    var latestPatientLine: String?
    /// The full doctor/patient conversation so far, rebuilt server-side from the
    /// event log — used to restore the transcript when resuming a left-off case.
    var conversation: [SimTranscriptLine]
    /// 0–100 — the patient's current confidence/trust in the doctor.
    var patientConfidence: Int?
    /// Generalised bedside scores the case states (GCS, APGAR, AVPU, pain, NEWS2 …),
    /// shown under the Live Monitor. Falls back to GCS / pain / BMI in the vitals
    /// for servers that don't send `scores` yet.
    var scores: [SimClinicalScore]

    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        patientConfidence = SimVitals.int(d["patientConfidence"])
        patientName = d["patientName"] as? String ?? ""
        chiefComplaint = d["chiefComplaint"] as? String ?? ""
        vitals = SimVitals(d["vitals"] as? [String: Any] ?? [:])
        ecg = ECGPattern(d["ecg"] as? [String: Any])
        timeElapsedMin = (d["timeElapsedMin"] as? Int) ?? 0
        status = d["status"] as? String ?? ""
        examFindings = (d["examFindings"] as? [[String: Any]] ?? []).map {
            SimMonitorRow(name: $0["system"] as? String ?? "",
                          value: $0["finding"] as? String ?? "",
                          abnormal: $0["abnormal"] as? Bool ?? false, critical: false, pending: false)
        }
        investigations = (d["investigations"] as? [[String: Any]] ?? []).map {
            SimMonitorRow(name: $0["name"] as? String ?? "",
                          value: $0["result"] as? String ?? "",
                          abnormal: $0["abnormal"] as? Bool ?? false,
                          critical: $0["critical"] as? Bool ?? false,
                          pending: $0["pending"] as? Bool ?? false,
                          etaMin: SimVitals.int($0["etaMin"]),
                          category: $0["category"] as? String,
                          imageRequired: $0["imageRequired"] as? Bool ?? false,
                          imagePrompt: $0["imageGenerationPrompt"] as? String,
                          imageURL: ($0["imageUrl"] as? String).flatMap(URL.init(string:)),
                          imageType: $0["imageType"] as? String)
        }
        differentials = d["differentials"] as? [String] ?? []
        medications = d["medications"] as? [String] ?? []
        timeline = (d["timeline"] as? [[String: Any]] ?? []).map {
            SimTimelineEntry(title: $0["title"] as? String ?? "", detail: $0["detail"] as? String ?? "")
        }
        latestPatientLine = d["latestPatientLine"] as? String
        var sc = (d["scores"] as? [[String: Any]] ?? []).compactMap(SimClinicalScore.init)
        let have = Set(sc.map(\.name))
        if !have.contains("GCS"), let g = vitals.gcs { sc.insert(SimClinicalScore(name: "GCS", value: "\(g)", max: 15), at: 0) }
        if !have.contains("Pain score"), let p = vitals.painScore { sc.append(SimClinicalScore(name: "Pain score", value: "\(p)", max: 10)) }
        if !have.contains("BMI"), let b = vitals.bmi { sc.append(SimClinicalScore(name: "BMI", value: String(format: "%.1f", b), detail: "kg/m²")) }
        scores = sc
        conversation = (d["conversation"] as? [[String: Any]] ?? []).compactMap { row in
            let text = (row["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let speaker: SimTranscriptLine.Speaker = (row["speaker"] as? String == "doctor") ? .doctor : .patient
            return SimTranscriptLine(speaker: speaker, text: text)
        }
    }
}
