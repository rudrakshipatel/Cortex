import Foundation

func runAMCInsightsTests() {
    func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) < eps }
    let day = 86_400.0
    /// Station i is marked i days after the epoch (higher i = newer).
    func st(_ i: Int, _ g: Int, _ domains: [(String, Int)] = [], missed: [(String, String)] = [], station: String = "s") -> AMCRatedStation {
        AMCRatedStation(attemptId: "a\(i)", stationId: station, markedAt: Date(timeIntervalSince1970: Double(i) * day), global: g,
                        domains: domains.map { .init(key: $0.0, name: $0.0.capitalized, score: $0.1) },
                        steps: missed.map { .init(domain: $0.0, text: $0.1, observed: false) })
    }
    typealias M = AMCInsightsMath

    suite("AMC Insights: average global rating") {
        check(M.averageGlobal([]) == nil, "no stations → no average")
        let few = (1...8).map { st($0, $0 % 2 == 0 ? 5 : 3) }
        check(M.averageGlobal(few) == .init(average: 4, count: 8), "fewer than 20 → all of them, count shown")
        // 45 stations: the oldest 25 scored 2, the newest 20 scored 6.
        let many = (1...45).map { st($0, $0 > 25 ? 6 : 2) }
        check(M.averageGlobal(many) == .init(average: 6, count: 20), "latest 20 only")
        check(M.averageGlobal(many.shuffled()) == .init(average: 6, count: 20), "chronological, whatever order they arrive in")
        check(M.averageGlobal([st(1, 0), st(2, 5)]) == .init(average: 5, count: 1), "an invalid rating is ignored")
    }

    suite("AMC Insights: rating improvement") {
        check(M.improvement((1...5).map { st($0, 4) }) == .needMore(1), "5 stations → 1 more needed")
        check(M.improvement([]) == .needMore(6), "none → 6 needed")
        // 45: newest 20 avg 6, the 20 before avg 2 (stations 6…25), oldest 5 ignored.
        let many = (1...45).map { st($0, $0 > 25 ? 6 : 2) }
        if case .value(let v) = M.improvement(many) {
            check(near(v.delta, 4) && v.groupSize == 20 && v.direction == .up, "latest 20 vs previous 20: +4")
        } else { check(false, "45 stations → a value") }
        // 7 stations: halves of 3 (the oldest one is left out).
        let seven = [st(1, 7), st(2, 2), st(3, 2), st(4, 2), st(5, 3), st(6, 3), st(7, 3)]
        if case .value(let v) = M.improvement(seven) {
            check(near(v.delta, 1) && v.groupSize == 3, "fewer than 40 → equal halves (3 vs 3)")
        } else { check(false, "7 stations → a value") }
        let down = (1...10).map { st($0, $0 > 5 ? 3 : 5) }
        if case .value(let v) = M.improvement(down) { check(v.direction == .down && near(v.delta, -2), "a fall shows as down") }
        let flat = (1...10).map { st($0, $0 % 2 == 0 ? 4 : 5) }
        if case .value(let v) = M.improvement(flat) { check(v.direction == .flat, "within ±0.2 → no real change") }
    }

    suite("AMC Insights: domains") {
        let xs = [
            st(1, 3, [("approach", 5), ("history", 2), ("diagnosis", 0)], missed: [("history", "Asked about medications")]),
            st(2, 4, [("approach", 4), ("history", 3), ("diagnosis", 4)], missed: [("history", "Asked about medications")]),
            st(3, 5, [("approach", 6), ("management", 5)]),
        ]
        let d = M.domains(xs)
        check(d.map(\.key) == ["approach", "history", "diagnosis", "management"], "only marked domains, registry order")
        let dx = d.first { $0.key == "diagnosis" }!
        check(dx.count == 1 && dx.notAttempted == 1 && dx.average == 4, "0 = not attempted: out of the average, counted apart")
        let mg = d.first { $0.key == "management" }!
        check(mg.count == 1 && mg.average == 5, "a domain only some stations mark isn't zero-filled")
        let hx = d.first { $0.key == "history" }!
        check(hx.repeats == [.init(text: "Asked about medications", count: 2)], "a key step missed in 2 stations is a repeat")
        check(hx.earlyRead && hx.trend == nil, "2 stations → early read, no trend")
        check(near(d[0].average!, 5), "approach average 5")
    }

    suite("AMC Insights: recent stations weigh more") {
        // History: 2,2,2,2,2 long ago, then 5,5,5,5,5 recently.
        let xs = (1...10).map { st($0, 4, [("history", $0 > 5 ? 5 : 2)]) }
        let h = M.domains(xs)[0]
        check(near(h.average!, 3.5), "plain average 3.5")
        check(h.current! >= 4 && h.level == .passing, "but the current level reflects the recent 5s (borderline by plain average)")
        check(h.trend == .up, "trend up")
        // One terrible station among good ones doesn't define the domain.
        let ys = (1...8).map { st($0, 5, [("history", $0 == 8 ? 1 : 5)]) }
        check(M.domains(ys)[0].level == .passing, "one bad station doesn't sink the level")
    }

    suite("AMC Insights: new domains appear by themselves") {
        let xs = [st(1, 4, [("approach", 4), ("history", 4), ("handover", 3), ("diagnosis", 4)]),
                  st(2, 4, [("brand_new", 5)])]
        let keys = M.domains(xs).map(\.key)
        check(keys == ["approach", "history", "handover", "diagnosis", "brand_new"],
              "unknown key sits after its mark-sheet neighbour; a lone unknown goes last")
        check(M.order(["zeta", "approach"], sheets: [["zeta", "approach"]]) == ["approach", "zeta"],
              "Approach to patient is always first")
        check(M.order(["diagnosis", "zeta", "history"], sheets: [["zeta", "diagnosis"]]) == ["history", "zeta", "diagnosis"],
              "an unknown key listed first goes just before the domain it precedes")
    }

    suite("AMC Insights: recommended stations") {
        let opts = [
            M.StationOption(id: "a", title: "Chest pain", domains: ["approach", "history"], coreDomains: ["history"]),
            M.StationOption(id: "b", title: "Abdo pain", domains: ["approach", "history"], coreDomains: ["history"]),
            M.StationOption(id: "c", title: "Asthma plan", domains: ["approach", "history", "management"], coreDomains: ["management"]),
            M.StationOption(id: "d", title: "Knee exam", domains: ["approach", "exam_choice"], coreDomains: ["exam_choice"]),
        ]
        let r = M.recommend(domain: "history", stations: opts, best: ["a": 3])
        check(r.map(\.id) == ["b", "a", "c"], "core first, never-done before done, only stations marking it")
        check(M.recommend(domain: "counselling", stations: opts, best: [:]).isEmpty, "no match → nothing (never invented)")
    }
}

func runAMCInsightsRecencyTests() {
    suite("AMC Insights: a long history doesn't drown recent form") {
        // 45 stations: history 2 for the oldest 35, then 5 for the latest 10.
        let xs = (1...45).map { i in
            AMCRatedStation(attemptId: "a\(i)", stationId: "s", markedAt: Date(timeIntervalSince1970: Double(i) * 86_400), global: 4,
                            domains: [.init(key: "history", name: "History", score: i > 35 ? 5 : 2)], steps: [])
        }
        let h = AMCInsightsMath.domains(xs)[0]
        check(h.average! < 3, "plain average still low (2.7)")
        check(h.level == .passing || h.level == .strong, "current level reflects the latest 10 stations")
    }
}

func runAMCInsightsFoldTests() {
    suite("AMC Insights: safety/communication fold into Approach, time never shown") {
        let st = AMCRatedStation(attemptId: "a", stationId: "s", markedAt: Date(), global: 4,
                                 domains: [.init(key: "approach", name: "Approach", score: 5),
                                           .init(key: "patient_safety", name: "Patient safety", score: 3),
                                           .init(key: "communication", name: "Communication", score: 4),
                                           .init(key: "time_management", name: "Time management", score: 2),
                                           .init(key: "history", name: "History", score: 4)], steps: [])
        let keys = AMCInsightsMath.domains([st]).map(\.key)
        check(keys == ["approach", "history"], "only approach + history cards (got \(keys))")
    }
}
