import Foundation

func runSimFilmTests() {
    let motions: [(String, String, SimFilm.Motion?)] = [
        ("ct", "CT Head", .scroll), ("mri", "MRI Brain", .scroll), ("ultrasound", "Transthoracic Echocardiogram (TTE)", .beat),
        ("ultrasound", "Abdominal Ultrasound", .sweep), ("angiogram", "Invasive Coronary Angiography", .run),
        ("mammogram", "Digital Breast Tomosynthesis", .scroll), ("nuclear", "DaTscan / SPECT", .scroll), ("xray", "Barium Swallow", .run),
        ("xray", "Chest X-ray", nil), ("mammogram", "Screening Mammography", nil), ("nuclear", "Thyroid Scan", nil),
    ]
    for (type, name, m) in motions { check(SimFilm.motion(type: type, name: name) == m, "film or still: \(name)") }
    check(SimFilm.motion(type: nil, name: "Sodium") == nil, "bloods have no film")

    for m in SimFilm.Motion.allCases {
        let url = URL(string: "https://x/sim/ab\(SimFilm.nameEnding(m))?v=1")!
        check(SimFilm.motion(of: url) == m, "the link says it is a \(m) film")
        check(Set(m.order) == Set(0..<9), "\(m) shows every frame")
        let p = SimFilm.prompt(name: String(repeating: "n", count: 200), result: String(repeating: "x", count: 2000), motion: m)
        check(p.count < 900, "\(m) drawing instructions fit the server's limit (\(p.count))")
    }
    check(SimFilm.motion(of: URL(string: "https://x/sim/ab.jpg?v=1")!) == nil, "an older picture is a still")
    let scroll = SimFilm.Motion.scroll
    check(scroll.order == [0, 1, 2, 3, 4, 5, 6, 7, 8, 7, 6, 5, 4, 3, 2, 1], "a scroll goes there and back")
    check((3...5).contains(Double(scroll.order.count) * scroll.step), "a scroll lasts 3 to 5 seconds")
    check(SimFilm.rect(5, width: 2016, height: 2016) == CGRect(x: 1352, y: 680, width: 656, height: 656), "frames are cut out in reading order, edges trimmed")
    check((0..<9).allSatisfy { SimFilm.rect($0, width: 1024, height: 1024).maxX <= 1024 }, "frames stay on a sheet that doesn't divide by three")

    var ct = SimResultImage(investigation: "Head CT", type: "ct", description: "Seen.")
    let film = SimResultImages.storageName(slug: "S", ct)
    check(film.hasSuffix("-film-scroll.jpg"), "a CT is stored as a film")
    ct.url = "https://x/" + film.replacingOccurrences(of: "-film-scroll", with: "") + "?v=1"
    check(SimResultImages.isOldStill(slug: "S", ct) && !SimResultImages.needsPicture(slug: "S", ct), "an older still is never remade by itself")
    ct.url = "https://x/" + film + "?v=1"
    check(!SimResultImages.isOldStill(slug: "S", ct) && !SimResultImages.needsPicture(slug: "S", ct), "a finished film is done")
    ct.description = "Other."
    check(SimResultImages.needsPicture(slug: "S", ct), "a changed description needs a new film")
}
