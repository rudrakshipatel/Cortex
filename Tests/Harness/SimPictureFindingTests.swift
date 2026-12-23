import Foundation

func runSimPictureFindingTests() {
    let one: [String: Any] = ["reply": "x", "investigation": ["result": ["name": "12-Lead Electrocardiogram"]]]
    check(SimPictureFinding.resultName(one) == "12-Lead Electrocardiogram", "an order's result name")
    check(SimPictureFinding.resultName(["reply": "Not available."]) == nil, "no result, no name")
    let many: [String: Any] = ["results": [one.merging(["key": "12-lead ECG"]) { $1 }, ["key": "CBC", "reply": "x"]]]
    check(SimPictureFinding.resultNames(many) == ["12-lead ECG": "12-Lead Electrocardiogram"], "names of several orders")
    check(SimPictureFinding.resultNames(nil).isEmpty, "failed request has no names")

    func line(_ title: String, _ hidden: Set<String>) -> String { SimPictureFinding.timelineDetail(title: title, detail: "Finding.", hidden: hidden) }
    check(!line("Result: ECG", ["ECG"]).contains("Finding"), "timeline hides an unrevealed finding")
    check(line("Result: ECG", []) == "Finding.", "timeline shows it once revealed")
    check(line("Result: CBC", ["ECG"]) == "Finding." && line("ECG", ["ECG"]) == "Finding.", "other timeline lines are untouched")
}
