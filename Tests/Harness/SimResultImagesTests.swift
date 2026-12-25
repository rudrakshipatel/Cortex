import Foundation

func runSimResultImagesTests() {
    // Same table as the Case Studio's images.test.ts.
    let names: [(String, String?)] = [
        ("12-Lead Electrocardiogram", nil), ("STAT 12-Lead EKG", nil), ("Portable Chest X-Ray", "xray"),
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
        "investigations": ["Head CT": "Clear.", "ECG": "Normal sinus rhythm.", "Chest X-ray": "Clear.", "MRI": "Not indicated.", "Sodium": "140"],
        "investigation_images": [["investigation": "Head CT", "type": "ct", "description": " Axial slice. "],
                                 ["investigation": "Gone", "type": "ct", "description": "x"], ["investigation": "ECG", "type": "ecg", "description": "Old."]],
    ] as [String: Any]]
    let described = SimResultImages.images(in: c)
    check(described.map(\.investigation) == ["Head CT"] && described[0].description == "Axial slice.", "only described pictures of real investigations")
    check(SimResultImages.fromResults(in: c).map(\.investigation) == ["Chest X-ray"], "older cases: pictures from scan results without one, never an ECG")

    var ct = described[0]
    let name = SimResultImages.storageName(slug: "S1", ct)
    check(name == SimResultImages.storageName(slug: "S1", ct) && name != SimResultImages.storageName(slug: "S2", ct), "storage name is stable and per case")
    check(name.range(of: #"^sim/[0-9a-f]{32}-film-scroll\.jpg$"#, options: .regularExpression) != nil, "the link says only that it is a scroll film, nothing about the case")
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
    let film = SimResultImage(investigation: "Chest X-ray", type: "xray", description: "d", url: "u")
    check((SimResultImages.assign(film, to: ["investigations": ["Chest X-ray": "r"]])["investigation_images"] as? [[String: Any]])?.count == 1, "added when the case had none")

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

    let withECG = #"{"investigation_protocol":{"monitor_ecg":{"lead":"V3","rhythm":"sinus","st_mm":4},"available_investigations":[{"name":"Sodium"}]}}"#
    let set = (try? JSONSerialization.jsonObject(with: Data(SimResultImages.attach(fromBlueprint: withECG, to: plain).utf8))) as? [String: Any] ?? [:]
    let ecg = ECGPattern((set["truth"] as? [String: Any])?["monitor_ecg"] as? [String: Any])
    check(ecg.lead == "V3" && ecg.stMm == 4, "the monitor's ECG comes with an imported blueprint")
}
