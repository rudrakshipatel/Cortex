import Foundation

func runSimPictureFindingTests() {
    let one: [String: Any] = ["reply": "x", "investigation": ["result": ["name": "12-Lead Electrocardiogram"]]]
    check(SimPictureFinding.resultName(one) == "12-Lead Electrocardiogram", "an order's result name")
    check(SimPictureFinding.resultName(["reply": "Not available."]) == nil, "no result, no name")
    let many: [String: Any] = ["results": [one.merging(["key": "12-lead ECG"]) { $1 }, ["key": "CBC", "reply": "x"]]]
    check(SimPictureFinding.resultNames(many) == ["12-lead ECG": "12-Lead Electrocardiogram"], "names of several orders")
    check(SimPictureFinding.resultNames(nil).isEmpty, "failed request has no names")

    func line(_ title: String, _ hidden: Set<String>) -> String { SimPictureFinding.timelineDetail(title: title, detail: "Finding.", hidden: hidden) }
    check(!line("Result: CT Head", ["CT Head"]).contains("Finding"), "timeline hides an unrevealed finding")
    func type(_ n: String, _ c: String? = nil, _ r: String = "Clear.") -> String? { SimPictureFinding.type(name: n, category: c, result: r) }
    for (n, t) in ["Chest X-ray": "xray", "CT Chest": "ct", "V/Q Scan": "nuclear", "Barium Meal": "xray",
                   "Venous Doppler": "ultrasound", "Echocardiogram": "ultrasound", "Bladder scan": "scan"] {
        check(type(n) == t, "\(n) is read from a picture")
    }
    for n in ["Serum Lactate", "Serum Electrolytes", "Serum Prolactin", "Bedside Swallow Test", "Percutaneous Liver Biopsy", "EEG", "12-lead ECG", "STAT 12-Lead EKG", "Electrocardiogram"] {
        check(type(n) == nil, "\(n) stays written")
    }
    check(type("Chest film", "xray") == "xray" && type("CT Head", "bloods") == nil, "the engine's category counts")
    check(type("Rhythm strip", "ecg") == nil && SimPictureFinding.type(name: "ECG", category: "ecg", imageType: "ecg", result: "x") == nil, "an ECG is written out, even with an old picture")
    check(type("Ultrasound-Guided Thoracentesis", "ultrasound") == nil, "fluid drawn under ultrasound is not a scan")
    check(type("CT Head", "ct", "Not indicated.") == nil, "nothing to picture when it wasn't done")

    func reply(_ name: String, pending: Bool = false) -> String? {
        SimPictureFinding.reply(["reply": "Finding.", "investigation": ["pending": pending, "result": ["name": name, "result": "Finding."]]])
    }
    check(reply("CT Head")?.contains("Chart") == true && reply("CT Head")?.contains("Finding") == false, "a typed order never says the finding")
    check(reply("CBC") == nil && reply("12-lead ECG") == nil && reply("CT Head", pending: true) == nil && SimPictureFinding.reply(["reply": "Hello."]) == nil, "other replies are untouched")
    check(SimPictureFinding.prompt(name: "CT Head", result: String(repeating: "x", count: 2000)).count < 900, "drawing instructions fit the server's limit")

    check(line("Result: CT Head", []) == "Finding.", "timeline shows it once revealed")
    check(line("Result: CBC", ["CT Head"]) == "Finding." && line("CT Head", ["CT Head"]) == "Finding.", "other timeline lines are untouched")
}
