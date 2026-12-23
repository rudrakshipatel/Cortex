#if DEBUG
import Foundation

/// Verification-only sample debriefs for CX_SCREEN=amc_result (DEBUG only, never
/// shipped). Server-shaped JSON, so parsing is exercised too. Pick one with
/// CX_AMC_RESULT = history (default) | exam | counsel.
extension AMCDemo {
    /// CX_SCREEN=amc_marking: the station to show (CX_AMC_STATION = a demo id, e.g.
    /// demo-sleep for a 2-part station) and sample lines said in each of its parts.
    static var markingStation: AMCStation {
        let id = ProcessInfo.processInfo.environment["CX_AMC_STATION"] ?? ""
        return stations.first { $0.id == id } ?? station
    }
    static var markingLines: [AMCLine] {
        let said: [String: [String]] = [
            "history": ["Hi, I'm one of the doctors. What brings you in today?", "When did this start?",
                        "Have you noticed anything that makes it better or worse?", "Any other medical problems?",
                        "Do you take any regular medications?", "Does anyone in the family have similar problems?"],
            "ask_examiner": ["Can I have the vital signs, please?", "Is there any tenderness or guarding?",
                             "What do you find on auscultation?"],
            "describe_exam": ["I'd start with general inspection and vital signs.", "Then I'd palpate all four quadrants."],
            "explain_investigation": ["This ECG shows sinus rhythm with ST depression in the lateral leads."],
            "diagnosis": ["My most likely diagnosis is migraine with aura.", "Differentials include tension-type headache.",
                          "I'd also consider medication-overuse headache."],
            "management": ["I'd start with simple analgesia and a headache diary.", "I'd review her in four weeks."],
            "counselling": ["Let me explain what we've found so far.", "Do you have any questions about that?"],
        ]
        return markingStation.tasks.enumerated().flatMap { i, t in
            (said[t.type] ?? ["I'd like to summarise what we've covered."])
                .map { AMCLine(speaker: .candidate, text: $0, taskIndex: i) }
        }
    }

    static var debriefKind: String { ProcessInfo.processInfo.environment["CX_AMC_RESULT"] ?? "history" }

    static func debriefResult(_ kind: String) -> AMCResult {
        switch kind {
        case "exam": return AMCResult(exam, globalRating: 5, passed: true, curionAverage: 3.9)!
        case "counsel": return AMCResult(counsel, globalRating: 3, passed: false, curionAverage: 3.1)!
        default: return AMCResult(history, globalRating: 3, passed: false, curionAverage: 3.4)!
        }
    }

    private static func dom(_ k: String, _ n: String, _ s: Int, _ r: String) -> [String: Any] {
        ["key": k, "name": n, "score": s, "reason": r, "evidence": [String]()]
    }
    private static func lost(_ d: String, _ t: String, _ sev: String, _ kind: String, _ m: String, _ w: String,
                             _ n: String, _ e: String = "") -> [String: Any] {
        ["domain": d, "title": t, "severity": sev, "kind": kind, "missed": m, "why": w, "next_time": n, "evidence": e]
    }
    private static func part(_ i: Int, _ label: String, _ allotted: Int, used: Double?, ended: String?, speaking: Double = 0,
                             typing: Double = 0, replies: Double = 0, thinking: Double = 0, unproductive: Double = 0) -> [String: Any] {
        var p: [String: Any] = ["index": i, "label": label, "type": "", "allotted": allotted, "measured": used != nil,
                                "speaking": speaking, "typing": typing, "replies": replies, "thinking": thinking,
                                "unproductive": unproductive]
        if let used { p["used"] = used; p["unused"] = max(0, Double(allotted) - used); p["ended"] = ended ?? "" }
        return p
    }

    // A failed history + diagnosis station (headache), measured timing.
    private static var history: [String: Any] {
        [
            "domains": [
                dom("approach", "Approach to patient", 5, "Warm introduction and open question; checked the patient's concerns."),
                dom("history", "History", 3, "Characterised the headache well but missed analgesic use and the contraceptive pill."),
                dom("diagnosis", "Diagnosis / differential diagnosis", 3, "Said migraine without specifying aura; differentials were a list without reasons."),
            ],
            "key_steps": [
                ["text": "Screens for secondary headache red flags", "observed": true, "evidence": "Any weakness, numbness or trouble speaking?"],
                ["text": "Asks about analgesic use and frequency", "observed": false, "evidence": ""],
                ["text": "Asks about the combined oral contraceptive pill", "observed": false, "evidence": ""],
            ],
            "mistakes": [["quote": "Is it like a really bad pain or a normal pain or what?", "issue": "Double-barrelled, leading question.",
                          "better": "“How would you describe the pain?”"]],
            "global_reason": "Two key steps missed, so the global is capped at 3.",
            "ideal_answer": ["Characterise the headache (SOCRATES) and the aura", "Red flags", "Analgesic days per month", "Combined pill and smoking", "Migraine with aura; differentials with reasons"],
            "summary": "A friendly, organised start, but medication and contraception history were missed and the diagnosis wasn't specific.",
            "station": ["title": "A woman with headaches", "main_focus": "history_taking", "discipline": "medicine"],
            "timing": [
                "v": 1, "measured": true, "limits": [String](), "total_allotted": 480, "total_used": 478,
                "parts": [part(0, "History", 300, used: 300, ended: "time", speaking: 96, replies: 88, thinking: 21, unproductive: 41),
                          part(1, "Diagnosis & differentials", 180, used: 178, ended: "time", speaking: 64, thinking: 12, unproductive: 66)],
                "pauses": [
                    ["task_index": 0, "at": 132.4, "seconds": 14, "kind": "after_reply", "class": "unproductive", "before": "Do you have any other medical problems?"],
                    ["task_index": 0, "at": 210.8, "seconds": 27, "kind": "after_reply", "class": "unproductive", "before": "Okay. Anything else you want to tell me?"],
                    ["task_index": 1, "at": 0, "seconds": 38, "kind": "opening", "class": "unproductive", "before": "So I think this is migraine."],
                    ["task_index": 1, "at": 150, "seconds": 28, "kind": "end", "class": "unproductive", "before": ""],
                ],
                "speech": ["voice_lines": 31, "typed_lines": 0, "words": 412, "speaking_seconds": 160, "wpm": 142,
                           "fillers": ["count": 9, "per_100_words": 2.2, "top": [["um", 6], ["you know", 3]]],
                           "repeats": 2, "long_utterances": 1, "avg_words": 13.3],
            ],
            "debrief": [
                "status": "ready",
                "lost_points": [
                    lost("history", "Medication history", "major", "not_done",
                         "You didn't ask which painkillers Ms Williams takes, how often, or on how many days a month.",
                         "With headaches most days for six months, medication-overuse headache has to be excluded, and it changes management.",
                         "Ask: “What do you take for the headaches, and on how many days a month?”"),
                    lost("history", "Combined oral contraceptive pill", "critical", "not_done",
                         "You didn't ask about contraception, so the combined pill was never identified.",
                         "Migraine with aura makes oestrogen-containing contraception contraindicated because of stroke risk — a patient-safety issue.",
                         "In any woman with headaches, ask about the pill and smoking, then link it to the aura."),
                    lost("history", "Leading, double-barrelled questions", "minor", "poorly_communicated",
                         "Some questions offered the answer or asked two things at once.",
                         "Leading questions bias the history and examiners mark them down.",
                         "Ask one open question at a time, e.g. “How would you describe the pain?”",
                         "Is it like a really bad pain or a normal pain or what?"),
                    lost("diagnosis", "Diagnostic specificity", "major", "inadequate",
                         "You said migraine but not migraine with aura, although she described zig-zag lines before each headache.",
                         "The aura matters: it decides contraceptive safety and how you counsel her.",
                         "State one specific diagnosis and support it with her features: “Migraine with aura, because…”",
                         "So I think this is migraine."),
                    lost("diagnosis", "Differentials without reasons", "minor", "inadequate",
                         "You listed tension-type and cluster headache without saying why each fits or doesn't.",
                         "AMC examiners want a prioritised list with patient-specific reasons, not a textbook list.",
                         "For each differential give one reason for and one against from this patient."),
                ],
                "time_feedback": "You used the full five minutes of history but lost 41 seconds to two long pauses after her answers, and the last questions were general. In the diagnosis task you waited 38 seconds before speaking and then stopped 28 seconds before the bell — plan your opening line during the history so you can start straight away.",
                "fluency": [
                    "rating": 4,
                    "strengths": ["Clear, friendly opening and a good open first question."],
                    "improve": ["Long pauses and filler words (about 2 per 100 words) broke the flow mid-history."],
                    "recommendation": "Practise a set structure (presenting complaint → red flags → medications → social) so the next question is always ready.",
                    "examples": [["quote": "What brings you in today?", "note": "A good open question to start."],
                                 ["quote": "Is it like a really bad pain or a normal pain or what?", "note": "Leading and double-barrelled — ask “How would you describe it?”"]],
                ],
                "australian_practice": [
                    ["area": "patient_safety", "consideration": "Screening for secondary headache red flags", "performance": "demonstrated",
                     "expected": "Ask about thunderclap onset, neurological deficits, fever, and headache that wakes her.",
                     "why": "Red flags identify headaches that need urgent imaging or referral.", "improve": "Keep asking these early and explicitly.",
                     "source": "RACGP – Headache in general practice"],
                    ["area": "evidence_based_management", "consideration": "Contraception safety in migraine with aura", "performance": "not_demonstrated",
                     "expected": "Identify the combined pill and recognise it is contraindicated with migraine with aura.",
                     "why": "Oestrogen raises ischaemic stroke risk in migraine with aura.", "improve": "Always pair a migraine diagnosis with a contraception and smoking check.",
                     "source": ""],
                    ["area": "follow_up", "consideration": "Headache diary and review", "performance": "partial",
                     "expected": "Suggest a headache and medication diary and arrange GP review.",
                     "why": "A diary shows triggers, frequency and analgesic days, which guides preventive treatment.",
                     "improve": "Offer a diary and a review in 4–6 weeks, with clear reasons to come back sooner.", "source": ""],
                ],
            ],
        ]
    }

    // A passed examination station (abdominal pain), with typed examiner questions.
    private static var exam: [String: Any] {
        [
            "domains": [
                dom("approach", "Approach to patient", 6, "Consent and comfort checked throughout."),
                dom("exam_choice", "Choice & technique of examination", 5, "Focused abdominal examination with appropriate special tests."),
                dom("commentary", "Commentary to examiner", 5, "Clear running commentary."),
                dom("diagnosis", "Diagnosis / differential diagnosis", 6, "Appendicitis with sensible, reasoned differentials incl. ectopic pregnancy."),
            ],
            "key_steps": [
                ["text": "Asks for a pregnancy test", "observed": true, "evidence": "I'd like a urine β-hCG"],
                ["text": "Checks for rebound and guarding", "observed": true, "evidence": "Is there any guarding or rebound?"],
            ],
            "mistakes": [[String: Any]](),
            "global_reason": "Safe, focused and well reasoned.",
            "ideal_answer": ["General inspection and vitals", "Palpation from the left iliac fossa", "Rovsing, psoas, obturator", "β-hCG", "Appendicitis vs ectopic vs ovarian torsion"],
            "summary": "A safe, well-structured examination with good commentary.",
            "station": ["title": "Abdominal pain in a young woman", "main_focus": "examination", "discipline": "surgery"],
            "timing": [
                "v": 1, "measured": true, "limits": [String](), "total_allotted": 480, "total_used": 421,
                "parts": [part(0, "History", 120, used: 120, ended: "time", speaking: 41, replies: 52, thinking: 9),
                          part(1, "Ask examiner (physical examination)", 240, used: 211, ended: "next", speaking: 38, typing: 54, replies: 71, thinking: 18),
                          part(2, "Diagnosis & differentials", 120, used: 90, ended: "next", speaking: 70, thinking: 6)],
                "pauses": [["task_index": 1, "at": 96, "seconds": 7, "kind": "after_reply", "class": "thinking", "before": "Is there any guarding or rebound?"]],
                "speech": ["voice_lines": 22, "typed_lines": 6, "words": 388, "speaking_seconds": 149, "wpm": 131,
                           "fillers": ["count": 2, "per_100_words": 0.6, "top": [["um", 2]]], "repeats": 0, "long_utterances": 0, "avg_words": 13.9],
            ],
            "debrief": [
                "status": "ready",
                "lost_points": [
                    lost("exam_choice", "Hernial orifices", "minor", "not_done",
                         "You didn't ask about the hernial orifices or external genitalia (offering it with a chaperone).",
                         "A complete abdominal examination for right iliac fossa pain includes them, even when appendicitis is likely.",
                         "Say: “I'd also examine the hernial orifices, and offer a pelvic examination with a chaperone.”"),
                    lost("commentary", "Summarising findings", "minor", "inadequate",
                         "You moved to the diagnosis without summarising the positive and negative findings.",
                         "A short summary shows the examiner your reasoning links the findings to the diagnosis.",
                         "Finish with one sentence: “In summary, she has RIF tenderness with guarding and a positive Rovsing sign…”"),
                ],
                "time_feedback": "Well paced: you finished the examination 29 seconds early and the diagnosis with 30 seconds to spare, with no unproductive pauses. Typing six questions cost time — speaking them is quicker.",
                "fluency": [
                    "rating": 6,
                    "strengths": ["Concise, specific requests to the examiner.", "A clear, reasoned diagnosis."],
                    "improve": ["A short summary before the diagnosis would make your reasoning easier to follow."],
                    "recommendation": "Keep the same structure; add a one-line summary of findings.",
                    "examples": [["quote": "Is there any guarding or rebound?", "note": "Specific and to the point."]],
                ],
                "australian_practice": [
                    ["area": "patient_safety", "consideration": "Excluding ectopic pregnancy", "performance": "demonstrated",
                     "expected": "Request a β-hCG in any woman of reproductive age with abdominal pain.",
                     "why": "A ruptured ectopic is life-threatening and can mimic appendicitis.", "improve": "Keep doing this every time.", "source": ""],
                    ["area": "professionalism", "consideration": "Consent and chaperone", "performance": "partial",
                     "expected": "Gain consent before examining and offer a chaperone for sensitive examinations.",
                     "why": "Respects autonomy and professional boundaries.", "improve": "Offer a chaperone explicitly when mentioning pelvic examination.", "source": ""],
                ],
            ],
        ]
    }

    // An older counselling attempt: no timing was recorded; mostly typed.
    private static var counsel: [String: Any] {
        [
            "domains": [
                dom("approach", "Approach to patient", 4, "Polite but rushed; little empathy at the start."),
                dom("management", "Management plan", 3, "Triple assessment mentioned without explaining what happens next."),
                dom("counselling", "Patient counselling / education", 3, "Some jargon and no check of understanding."),
            ],
            "key_steps": [["text": "Explains triple assessment", "observed": true, "evidence": "we'll do triple assessment"],
                          ["text": "Checks the patient's understanding", "observed": false, "evidence": ""]],
            "mistakes": [["quote": "We'll do triple assessment and see.", "issue": "Jargon, no explanation.", "better": "Explain each step in plain words."]],
            "global_reason": "Management incomplete and counselling unclear.",
            "ideal_answer": ["Acknowledge worry", "Explain triple assessment in plain language", "Timeframe and referral", "Check understanding", "Safety-net"],
            "summary": "The plan was right in outline, but explained in jargon without checking understanding.",
            "station": ["title": "A woman with a breast lump", "main_focus": "management_counselling", "discipline": "surgery"],
            "debrief": [
                "status": "ready",
                "lost_points": [
                    lost("counselling", "Plain-language explanation", "major", "poorly_communicated",
                         "You said “triple assessment” without explaining it means examination, imaging and a biopsy.",
                         "The patient can't make sense of a plan she doesn't understand — and she is frightened.",
                         "Explain each step simply: “First I'll examine you, then an ultrasound and mammogram, and a small sample with a needle.”",
                         "We'll do triple assessment and see."),
                    lost("counselling", "Checking understanding", "major", "not_done",
                         "You never asked her to explain the plan back or whether she had questions.",
                         "Checking understanding is an AMC key step in counselling stations.",
                         "Ask: “Can you tell me what you understand will happen next?”"),
                    lost("management", "Timeframe and referral", "major", "not_done",
                         "You didn't say how soon the tests would happen or who she would see.",
                         "A clear timeframe reduces anxiety and avoids delay in a possible cancer.",
                         "Say you'll arrange urgent imaging and a breast clinic referral, ideally within two weeks."),
                ],
                "time_feedback": "Detailed timing wasn't recorded for this attempt. From the transcript, most of your plan came in the first minute, leaving the counselling short.",
                "fluency": [
                    "rating": 3,
                    "strengths": ["Polite and respectful throughout."],
                    "improve": ["Most answers were typed, so speech fluency couldn't be assessed; the written explanations used jargon."],
                    "recommendation": "Practise explaining the plan out loud in plain words, pausing to check understanding.",
                    "examples": [[String: Any]](),
                ],
                "australian_practice": [
                    ["area": "communication_cultural_safety", "consideration": "Shared decision-making", "performance": "not_demonstrated",
                     "expected": "Explain the options and timeframe and involve her in the plan.",
                     "why": "Patients who understand and agree with the plan are more likely to attend.", "improve": "Ask what matters to her and agree next steps together.", "source": ""],
                    ["area": "follow_up", "consideration": "Safety-netting and follow-up", "performance": "partial",
                     "expected": "Tell her when and how she'll get results and who to call in the meantime.",
                     "why": "Waiting for results is when patients get lost to follow-up.", "improve": "Give a date for results and a contact number.", "source": ""],
                ],
            ],
        ]
    }
}
#endif
