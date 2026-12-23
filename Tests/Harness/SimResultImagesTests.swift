import Foundation

func runSimResultImagesTests() {
    // Same table as the Case Studio's images.test.ts.
    let names: [(String, String?)] = [
        ("12-Lead Electrocardiogram", "ecg"), ("STAT 12-Lead EKG", "ecg"), ("Portable Chest X-Ray", "xray"),
        ("Bilateral Hand and Wrist Radiographs (AP and Oblique)", "xray"),
        ("STAT Blood Cultures, Urinalysis, and Portable Chest Radiograph", "xray"),
        ("Non-Contrast Head CT Scan", "ct"), ("CT Angiography (CTA) Head and Neck", "ct"), ("CTPA", "ct"),
        ("MRI Brain with and without IV Gadolinium", "mri"), ("Transthoracic Echocardiogram (TTE)", "ultrasound"),
        ("Bedside Transvaginal Ultrasound (TVUS) & FAST Scan", "ultrasound"), ("Carotid Duplex", "ultrasound"),
        ("Coronary Angiography", "angiogram"), ("Digital Breast Tomosynthesis", "mammogram"),
        ("Whole-Body 18F-FDG PET-CT Scan", "nuclear"), ("Serum Electrolytes", nil), ("Lactate", nil), ("Fasting Glucose", nil),
        ("Ultrasound-Guided Fine-Needle Aspiration (FNA) Biopsy", nil), ("Upper Endoscopy (EGD)", nil), ("Electroencephalogram (EEG)", nil),
    ]
    for (n, t) in names { check(SimResultImages.type(for: n) == t, "picture type of \(n)") }
    check(!SimResultImages.isRealResult("Not indicated in this presentation; no contributory findings."), "placeholder result has no picture")
    check(SimResultImages.isRealResult("No acute intracranial hemorrhage."), "a normal result has a picture")

    var c: [String: Any] = ["slug": "S1", "truth": [
        "investigations": ["Head CT": "Clear.", "ECG": "Normal sinus rhythm.", "MRI": "Not indicated.", "Sodium": "140"],
        "investigation_images": [["investigation": "Head CT", "type": "ct", "description": " Axial slice. "],
                                 ["investigation": "Gone", "type": "ct", "description": "x"], ["investigation": "ECG", "type": "ecg", "description": ""]],
    ] as [String: Any]]
    let described = SimResultImages.images(in: c)
    check(described.map(\.investigation) == ["Head CT"] && described[0].description == "Axial slice.", "only described pictures of real investigations")
    check(SimResultImages.fromResults(in: c).map(\.investigation) == ["ECG"], "older cases: pictures from ECG and scan results without one")

    var ct = described[0]
    let name = SimResultImages.storageName(slug: "S1", ct)
    check(name == SimResultImages.storageName(slug: "S1", ct) && name != SimResultImages.storageName(slug: "S2", ct), "storage name is stable and per case")
    check(name.range(of: #"^sim/[0-9a-f]{32}\.jpg$"#, options: .regularExpression) != nil, "the link gives nothing away")
    check(SimResultImages.needsPicture(slug: "S1", ct), "no picture yet")
    ct.url = "https://x/\(name)?v=2"
    check(!SimResultImages.needsPicture(slug: "S1", ct), "picture made")
    var edited = ct; edited.description = "Changed."
    check(SimResultImages.needsPicture(slug: "S1", edited), "a changed description needs a new picture")

    let truth = c["truth"] as! [String: Any]
    c["truth"] = SimResultImages.assign(ct, to: truth)
    check(SimResultImages.images(in: c).first?.url == ct.url, "the picture lands on its own investigation")
    check((SimResultImages.assign(edited, to: truth)["investigation_images"] as! [[String: Any]])[0]["url"] == nil, "a picture for an old description is dropped")
    let stray = SimResultImage(investigation: "Nope", type: "ct", description: "d", url: "u")
    check((SimResultImages.assign(stray, to: truth)["investigation_images"] as! [[String: Any]]).count == 3, "never added to a missing investigation")
    let ecg = SimResultImage(investigation: "ECG", type: "ecg", description: "d", url: "u")
    check((SimResultImages.assign(ecg, to: ["investigations": ["ECG": "r"]])["investigation_images"] as? [[String: Any]])?.count == 1, "added when the case had none")

    // Saving JSON opened before the picture was made keeps the picture, unless it no longer fits.
    let withPicture = c["truth"] as! [String: Any]
    func url(_ t: [String: Any]) -> String? { (t["investigation_images"] as? [[String: Any]])?.first?["url"] as? String }
    check(url(SimResultImages.keepingPictures(of: withPicture, in: truth)) == ct.url, "a stale save keeps the picture")
    check(url(SimResultImages.keepingPictures(of: withPicture, in: SimResultImages.assign(ct, to: ["investigations": ["Head CT": "x"]]))) == ct.url, "a current save is untouched")
    let reworded: [String: Any] = ["investigations": ["Head CT": "Clear."], "investigation_images": [["investigation": "Head CT", "type": "ct", "description": "New."]]]
    check(url(SimResultImages.keepingPictures(of: withPicture, in: reworded)) == nil, "a new description drops the old picture")
    check(url(SimResultImages.keepingPictures(of: withPicture, in: ["investigations": ["Head CT": "Clear."]])) == ct.url, "a save without the list keeps it")
    check(url(SimResultImages.keepingPictures(of: withPicture, in: ["investigations": ["Head CT": "Bleed."]])) == nil, "but not when the result changed")

    let bp = #"{"investigation_protocol":{"available_investigations":[{"name":"Head CT","image_description":"Seen."},{"name":"Sodium","image_description":"No."}]}}"#
    let plain = #"{"slug":"a","truth":{"investigations":{"Head CT":"r","Sodium":"140"}}}"#
    let out = (try? JSONSerialization.jsonObject(with: Data(SimResultImages.attach(fromBlueprint: bp, to: plain).utf8))) as? [String: Any] ?? [:]
    check(SimResultImages.images(in: out).map(\.description) == ["Seen."], "blueprint descriptions are kept on import")
    check(SimResultImages.attach(fromBlueprint: "{}", to: plain) == plain, "no descriptions: the case is untouched")

    runECG12Tests()
}

private func runECG12Tests() {
    func spec(_ d: [String: Any]) -> ECG12Spec { ECG12Spec(["rhythm": "sinus", "rate": 75].merging(d) { $1 })! }
    check(ECG12Spec(nil) == nil && ECG12Spec(["rhythm": "odd", "rate": 70]) == nil && ECG12Spec(["rhythm": "sinus"]) == nil, "unusable measurements are refused")
    let normal = ECG12Signal(spec([:]))
    let r = normal.rPeaks(in: 1...9)
    check(abs(Double(r.count - 1) / (r.last! - r.first!) * 60 - 75) < 4, "beats at the stated rate")

    // Einthoven and Goldberger hold at every moment, including with a changed axis.
    for s in [normal, ECG12Signal(spec(["axis_deg": -50, "bundle": "lbbb"])), ECG12Signal(spec(["rhythm": "flutter", "rate": 150]))] {
        var worst = 0.0
        for k in 0..<1000 {
            let t = Double(k) / 100
            worst = max(worst, abs(s.mV("I", at: t) + s.mV("III", at: t) - s.mV("II", at: t)),
                        abs(s.mV("aVR", at: t) + s.mV("aVL", at: t) + s.mV("aVF", at: t)))
        }
        check(worst < 1e-9, "limb leads agree with each other")
    }
    func range(_ s: ECG12Signal, _ lead: String) -> (min: Double, max: Double) {
        let v = stride(from: r[0] - 0.05, to: r[0] + 0.06, by: 0.001).map { s.mV(lead, at: $0) }
        return (v.min()!, v.max()!)
    }
    let v1 = range(normal, "V1"), v5 = range(normal, "V5"), avr = range(normal, "aVR")
    check(-v1.min > v1.max && v5.max > -v5.min && -avr.min > avr.max, "normal: S in V1, R in V5, aVR upside down")
    let lvh = ECG12Signal(spec(["lvh": true]))
    check(-range(lvh, "V1").min + range(lvh, "V5").max >= 3.5, "LVH meets the voltage criterion")
    let small = ECG12Signal(spec(["low_voltage": true]))
    check(["I", "II", "III", "aVF"].allSatisfy { let g = range(small, $0); return g.max - g.min < 0.5 }, "low voltage: limb leads under 5 mm")
    let left = ECG12Signal(spec(["axis_deg": -45]))
    check(range(left, "I").max > 0.5 && -range(left, "aVF").min > 0.4, "left axis: I up, aVF down")

    // ST and T changes appear in the named leads, at the stated size, and nowhere else.
    let stemi = ECG12Signal(spec(["leads": ["V2": ["st_mm": 3.0, "t": "peaked"], "III": ["st_mm": -1.0], "V5": ["t": "inverted"], "II": ["q": true]]]))
    func st(_ lead: String) -> Double { (stemi.mV(lead, at: r[0] + 0.075) - normal.mV(lead, at: r[0] + 0.075)) * 10 }
    check(abs(st("V2") - 3) < 0.6 && abs(st("III") + 1) < 0.2 && abs(st("V4")) < 1e-9, "ST shifts in the right leads (\(st("V2")), \(st("III")))")
    let tAt = stride(from: r[0] + 0.18, to: r[0] + 0.42, by: 0.002)
    check(tAt.map { stemi.mV("V5", at: $0) }.min()! < -0.25 && tAt.map { stemi.mV("V6", at: $0) }.max()! > 0.2, "T inverted only where stated")
    check(range(stemi, "II").min < -0.3 && range(normal, "II").min > -0.25, "pathological Q wave")

    let af = ECG12Signal(ECG12Spec(["rhythm": "afib", "rate": 110])!).rPeaks(in: 0...10)
    let gaps = zip(af, af.dropFirst()).map { $1 - $0 }
    check(gaps.max()! - gaps.min()! > 0.15, "AF is irregular")
}
