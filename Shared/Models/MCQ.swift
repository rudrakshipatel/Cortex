import Foundation

// MARK: - MCQ model
//
// A single-best-answer question. Published from the admin app as a `content`
// row of kind "mcq" (payload = `MCQPayload`), synced to players through the
// `get_mcqs` RPC, grouped in the MCQ tab by specialty → topic.

struct MCQ: Identifiable, Codable, Hashable {
    /// The server id (content row uuid). Locally imported MCQs get a UUID.
    var id: String
    var question: String
    /// Exactly four options, A–D.
    var options: [String]
    /// 0-based index of the correct option (0 = A … 3 = D).
    var correctIndex: Int
    var explanation: String
    var specialty: String
    var topic: String
    /// Optional public image URL shown as part of the question.
    var image: String?

    static let letters = ["A", "B", "C", "D"]
    var correctLetter: String { Self.letters[min(max(correctIndex, 0), 3)] }
}

/// The canonical JSON stored in `content.payload` for an MCQ.
struct MCQPayload: Codable {
    var question: String
    var options: [String]
    var correctIndex: Int
    var explanation: String
    var specialty: String
    var topic: String
    var image: String?

    init(_ m: MCQ) {
        question = m.question; options = m.options; correctIndex = m.correctIndex
        explanation = m.explanation; specialty = m.specialty; topic = m.topic
        image = (m.image?.trimmed.isEmpty ?? true) ? nil : m.image
    }

    func toModel(id: String) -> MCQ {
        MCQ(id: id, question: question, options: options, correctIndex: correctIndex,
            explanation: explanation, specialty: specialty, topic: topic, image: image)
    }
}

// MARK: - Admin import (lenient)
//
// Accepts either a top-level array or { "mcqs": [ … ] }. Each item:
//   question       — the stem                                   (required)
//   options        — array of 4 strings                         (or optionA…optionD / "A"…"D" keys)
//   correct_answer — "B" (letter), the option's exact text, or 1–4 (A = 1)
//                    (also: correctAnswer / answer; or correctIndex 0–3)
//   explanation    — why the answer is right (also: explaination)
//   speciality     — e.g. "Cardiology" (also: specialty)
//   topic          — e.g. "Arrhythmias"
//   image          — optional public image URL (also: imageURL / image_url)

enum MCQImportError: LocalizedError {
    case empty, parse(String), invalid(Int, String), nothing
    var errorDescription: String? {
        switch self {
        case .empty: return "Paste some JSON first."
        case .parse(let m): return "That isn't valid JSON: \(m)"
        case .invalid(let n, let why): return "MCQ #\(n): \(why)"
        case .nothing: return "No MCQs found. Use an array, or an object with an \"mcqs\" array."
        }
    }
}

enum MCQImport {
    /// Parse admin JSON into MCQs, validating every item first (all-or-nothing).
    static func parse(_ text: String) throws -> [MCQ] {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { throw MCQImportError.empty }
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data) }
        catch { throw MCQImportError.parse(error.localizedDescription) }

        let items: [[String: Any]]
        if let arr = root as? [[String: Any]] { items = arr }
        else if let obj = root as? [String: Any], let arr = (obj["mcqs"] ?? obj["mcq"] ?? obj["MCQs"]) as? [[String: Any]] { items = arr }
        else if let obj = root as? [String: Any], obj["question"] != nil { items = [obj] }
        else { throw MCQImportError.nothing }
        guard !items.isEmpty else { throw MCQImportError.nothing }

        return try items.enumerated().map { try item($0.element, number: $0.offset + 1) }
    }

    private static func str(_ d: [String: Any], _ keys: [String]) -> String? {
        for k in keys {
            if let s = d[k] as? String, !s.trimmed.isEmpty { return s.trimmed }
            if let n = d[k] as? NSNumber { return n.stringValue }
        }
        return nil
    }

    private static func item(_ d: [String: Any], number n: Int) throws -> MCQ {
        guard let question = str(d, ["question", "stem", "q"]) else {
            throw MCQImportError.invalid(n, "missing \"question\".")
        }
        var options: [String] = []
        if let arr = d["options"] as? [Any] {
            options = arr.compactMap { ($0 as? String)?.trimmed ?? ($0 as? NSNumber)?.stringValue }
        } else if let obj = d["options"] as? [String: Any] {
            options = MCQ.letters.compactMap { str(obj, [$0, $0.lowercased()]) }
        } else {
            options = MCQ.letters.compactMap { L in
                str(d, ["option\(L)", "option_\(L.lowercased())", "option\(L.lowercased())", L, L.lowercased()])
            }
        }
        guard options.count == 4, options.allSatisfy({ !$0.isEmpty }) else {
            throw MCQImportError.invalid(n, "needs exactly 4 options (found \(options.count)).")
        }

        // Correct answer: letter, exact option text, 1-based number, or correctIndex (0-based).
        var correct: Int?
        if let idx = d["correctIndex"] as? Int, (0...3).contains(idx) { correct = idx }
        if correct == nil, let raw = d["correct_answer"] ?? d["correctAnswer"] ?? d["answer"] ?? d["correct"] {
            if let num = raw as? Int { correct = (1...4).contains(num) ? num - 1 : nil }
            else if let s = (raw as? String)?.trimmed {
                let up = s.uppercased()
                let letter = up.hasPrefix("OPTION ") ? String(up.dropFirst(7)) : up
                if let i = MCQ.letters.firstIndex(of: letter) { correct = i }
                else if let i = options.firstIndex(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) { correct = i }
                else if let num = Int(s), (1...4).contains(num) { correct = num - 1 }
            }
        }
        guard let correctIndex = correct else {
            throw MCQImportError.invalid(n, "\"correct_answer\" must be A–D, 1–4 or one of the option texts.")
        }
        guard let specialty = str(d, ["speciality", "specialty", "subject"]) else {
            throw MCQImportError.invalid(n, "missing \"speciality\".")
        }
        let topic = str(d, ["topic", "chapter", "subtopic"]) ?? "General"
        let explanation = str(d, ["explanation", "explaination", "explanations", "rationale"]) ?? ""
        let image = str(d, ["image", "imageURL", "imageUrl", "image_url"])

        return MCQ(id: UUID().uuidString.lowercased(), question: question, options: options,
                   correctIndex: correctIndex, explanation: explanation,
                   specialty: specialty, topic: topic, image: image)
    }

    /// A copy-paste-ready example for the admin app.
    static let template = """
    {
      "mcqs": [
        {
          "question": "A 54-year-old man has sharp chest pain that is worse lying flat and eased by sitting forward. ECG shows diffuse concave ST elevation with PR depression. What is the most likely diagnosis?",
          "options": ["Acute STEMI", "Acute pericarditis", "Aortic dissection", "Pulmonary embolism"],
          "correct_answer": "B",
          "explanation": "Positional pleuritic pain with diffuse concave ST elevation and PR depression is classic for acute pericarditis. Treat with NSAIDs plus colchicine; thrombolysis is contraindicated.",
          "speciality": "Cardiology",
          "topic": "Pericardial disease",
          "image": ""
        }
      ]
    }
    """
}

// MARK: - Per-account MCQ progress
//
// • Answered correctly → never served again in the random loop (still
//   available from its specialty/topic bucket whenever the player chooses).
// • Answered wrongly → comes back after a random 15–20 further answers.

struct MCQProgress: Codable {
    /// MCQs answered correctly (retired from the random loop).
    var correctIDs: [String] = []
    /// Wrongly answered MCQ → the answered-count at which it is due again.
    var reviewDue: [String: Int] = [:]
    /// Total MCQs answered (drives the review schedule).
    var answered: Int = 0
}
