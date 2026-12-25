#if DEBUG
import SwiftUI

/// DEBUG-only marketing demo: fills the real Simulator screens with a scripted
/// case (the app's free AFib case) so App Store screenshots and the preview video
/// show genuine UI without an account, a live AI session or any server calls.
/// Opened through the DebugRouter (`CX_SCREEN=demo_*`). Never compiled into release.
enum MarketingDemo {
    static let transcript: [(SimTranscriptLine.Speaker, String)] = [
        (.doctor,  "Hi Sarah, I'm the doctor on duty today. What brought you in?"),
        (.patient, "My heart suddenly started racing at my desk. It felt like it was fluttering out of control."),
        (.doctor,  "Did you have any chest pain, or feel faint?"),
        (.patient, "A bit of tightness, and I got really dizzy and sweaty. I'm scared, doctor."),
        (.doctor,  "Have you been drinking more coffee or alcohol than usual?"),
        (.patient, "Lots of coffee this week. I've had a big deadline at work."),
    ]

    /// AFib by default; `CX_ECG=sinus,72` shows another rhythm and rate on the monitor.
    /// `CX_ECG='{"lead":"V3","st_mm":4,"t_wave":"peaked"}'` shows any finding (ECGPattern).
    private static var demoECG: (pattern: [String: Any], hr: Int) {
        let set = ProcessInfo.processInfo.environment["CX_ECG"] ?? ""
        if let d = (try? JSONSerialization.jsonObject(with: Data(set.utf8))) as? [String: Any] { return (d, d["hr"] as? Int ?? 90) }
        let parts = (ProcessInfo.processInfo.environment["CX_ECG"] ?? "").split(separator: ",").map(String.init)
        guard parts.count == 2, let hr = Int(parts[1]) else { return (["rhythm": "afib", "st_mm": -1], 148) }
        return (["rhythm": parts[0]], hr)
    }

    static var monitorDict: [String: Any] {
        [
            "patientName": "Sarah Jenkins",
            "chiefComplaint": "Sudden palpitations, dizziness and breathlessness for 2 hours",
            "vitals": ["hr": demoECG.hr, "sbp": 108, "dbp": 72, "rr": 22, "spo2": 95, "tempC": 36.9],
            "ecg": demoECG.pattern,
            "timeElapsedMin": 6,
            "scores": [
                ["name": "GCS", "value": "14", "max": 15, "detail": "E4 V4 M6"],
                ["name": "Pain score", "value": "3", "max": 10],
                ["name": "NEWS2", "value": "6"],
            ],
            "status": "Anxious, alert, diaphoretic",
            "examFindings": [
                ["system": "Cardiovascular", "finding": "Irregularly irregular pulse, apex ~150 bpm. No murmurs.", "abnormal": true],
                ["system": "Respiratory", "finding": "Chest clear, no crackles.", "abnormal": false],
            ],
            "investigations": [
                ["name": "12-Lead ECG", "result": "Irregularly irregular narrow-complex tachycardia, no P waves, rate ~148 bpm. Atrial fibrillation with rapid ventricular response.", "abnormal": true, "critical": true, "category": "ecg"],
                ["name": "Cardiac Troponin I / High-Sensitivity Troponin", "result": "hs-Troponin I 6 ng/L (normal)", "abnormal": false],
                ["name": "CBC, Comprehensive Metabolic Panel (BMP/CMP), Magnesium", "result": "Hb 13.4 g/dL · K⁺ 3.4 mmol/L (low) · Mg 0.68 mmol/L (low) · Creatinine normal", "abnormal": true],
                ["name": "Thyroid Stimulating Hormone (TSH) & Free T4", "result": "TSH 1.9 mIU/L (normal)", "abnormal": false],
            ] + (ProcessInfo.processInfo.environment["CX_SCAN_PICTURE"] == nil ? [] : [
                ["name": "Chest X-ray", "result": "Hyperinflated lungs with low, flattened diaphragms.", "abnormal": true, "category": "xray"],
                ["name": "CT Chest", "result": "Normal chest CT.", "abnormal": false, "category": "ct"],
            ]) + (ProcessInfo.processInfo.environment["CX_SCAN_FILM"].map { film in [
                ["name": "CT Chest", "result": "Normal chest CT.", "abnormal": false, "category": "ct", "imageUrl": film, "imageType": "ct"],
            ] } ?? []) + [
                ["name": "Portable Chest X-Ray", "result": "", "pending": true, "etaMin": 8],
            ],
            "differentials": ["Atrial fibrillation with RVR", "Atrial flutter", "SVT"],
            "medications": [],
            "timeline": ProcessInfo.processInfo.environment["CX_SCAN_PICTURE"] == nil ? [] : [
                ["title": "Ordered 12-Lead ECG", "detail": ""], ["title": "Result: 12-Lead ECG", "detail": "Atrial fibrillation with rapid ventricular response."]],
            "patientConfidence": 78,
        ]
    }

    static var debrief: SimDebrief {
        SimDebrief(
            overall: 86,
            narrative: "A calm, focused history and an early ECG. You recognised atrial fibrillation with a fast ventricular rate and started rate control quickly. Next time, work out her CHA₂DS₂-VASc score before you talk about anticoagulation.",
            history: 88, communication: 84, patientSafety: 78, management: 82, diagnosis: 94,
            strengths: [
                "Ordered the 12-lead ECG within the first few minutes",
                "Asked about triggers: caffeine, alcohol, stress",
                "Explained the plan clearly to an anxious patient",
            ],
            mistakesByCategory: [("Management", ["Discussed anticoagulation before calculating CHA₂DS₂-VASc"])],
            missedByCategory: [("History", ["Ask about previous episodes and thyroid symptoms"])],
            guidelines: ["https://www.ahajournals.org/doi/10.1161/CIR.0000000000001193"],
            idealManagement: [
                "Confirm AF on a 12-lead ECG and assess haemodynamic stability",
                "Rate control with a beta-blocker if stable; correct K⁺ and Mg²⁺",
                "Calculate CHA₂DS₂-VASc to guide anticoagulation",
            ],
            learningPoints: [])
    }

    static var score: SimScore? {
        SimScore(["overall": 86, "history": 88, "examination": 80, "investigations": 90, "diagnosis": 94, "treatment": 82])
    }

    static var simCase: SimCase {
        SimCase(id: "01f738c8-5be3-4792-9124-8f1f5589d763",
                intro: [
                    "patient": ["name": "Sarah Jenkins", "age": 62, "sex": "female"],
                    "chief_complaint": "My chest suddenly felt like it was fluttering out of control, and I got dizzy, sweaty and short of breath.",
                    "specialty": "Cardiology",
                    "guidelines": ["https://www.ahajournals.org/doi/10.1161/CIR.0000000000001193"],
                ],
                title: "A Sudden Fluttering Heart", difficulty: "Resident", estMinutes: 15,
                slug: "MED_SIM_CV_003_AFIB_RVR", isFree: true)
    }

    /// A store in the given demo stage. `lines` = how many transcript lines to show.
    @MainActor
    static func store(lines: Int = transcript.count, debriefReady: Bool = false) -> SimulatorStore {
        let s = SimulatorStore()
        s.demoMode = true
        s.activeCase = simCase
        s.encounterId = "demo-encounter"
        s.phase = .history
        s.monitor = SimMonitor(monitorDict)
        // `CX_SCAN_FILM=<file url ending in -film-scroll.jpg>`: a CT that plays as a film.
        // `CX_SCAN_PICTURE=<file url>`: a scan illustration that has already been made.
        if let scan = ProcessInfo.processInfo.environment["CX_SCAN_PICTURE"].flatMap(URL.init(string:)), let d = try? Data(contentsOf: scan) {
            s.investigationImages["Chest X-ray"] = d
            s.investigationResults["Chest X-ray"] = "Result"
        }
        s.transcript = transcript.prefix(lines).map { SimTranscriptLine(speaker: $0.0, text: $0.1) }
        s.mentorChat = [
            SimMentorLine(fromMentor: false, text: "Should I give her a beta-blocker or diltiazem?"),
            SimMentorLine(fromMentor: true, text: "She's stable with a normal blood pressure, so either works for rate control. Check for asthma or heart failure first, and correct her low potassium and magnesium."),
        ]
        s.xpAwarded = true   // never write demo results into the profile
        if debriefReady {
            s.phase = .debrief
            s.debrief = debrief
            s.score = score
            // `CX_LECTURE=<url>`: the case's lecture video.
            s.lecture = ProcessInfo.processInfo.environment["CX_LECTURE"].flatMap(URL.init(string:)).map { CaseVideo(url: $0, seconds: nil) }
        }
        return s
    }
}

/// Encounter that types its transcript out line by line (for the preview video).
struct MarketingDemoLive: View {
    @StateObject private var store = MarketingDemo.store(lines: 0)
    var body: some View {
        SimEncounterView(store: store)
            .task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                for (who, text) in MarketingDemo.transcript {
                    if who == .patient {
                        store.voiceState = .speaking
                        // Synthetic speech levels so the waveform moves while she "talks".
                        let start = Date()
                        while Date().timeIntervalSince(start) < 1.6 {
                            store.waveform.ingest(Double.random(in: 0.25...0.9))
                            try? await Task.sleep(nanoseconds: 60_000_000)
                        }
                    }
                    withAnimation(.easeOut(duration: 0.3)) {
                        store.transcript.append(SimTranscriptLine(speaker: who, text: text))
                    }
                    store.voiceState = .idle
                    try? await Task.sleep(nanoseconds: who == .doctor ? 900_000_000 : 1_400_000_000)
                }
            }
    }
}

/// Debrief that appears after a short "reviewing" beat (for the preview video).
struct MarketingDemoDebrief: View {
    @StateObject private var store = MarketingDemo.store()
    var body: some View {
        SimEncounterView(store: store)
            .onAppear { store.phase = .debrief }
            .task {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                store.debrief = MarketingDemo.debrief
                store.score = MarketingDemo.score
            }
    }
}
#endif
