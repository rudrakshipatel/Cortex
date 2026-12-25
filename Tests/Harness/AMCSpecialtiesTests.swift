import Foundation

func runAMCSpecialtiesTests() {
    typealias S = AMCSpecialties
    let all = ["medicine", "surgery", "womens_health", "paediatrics", "mental_health"]

    suite("AMC specialties: buckets") {
        for d in all {
            let l = S.list(d)
            check(l.count >= 10, "\(d) has its specialties")
            check(l == l.sorted { $0.lowercased() < $1.lowercased() }, "\(d) is alphabetical")
            check(Set(l).count == l.count, "\(d) has no duplicates")
            check(l.contains(S.bucket(nil, in: d)), "\(d): a station without a specialty has a bucket")
        }
        check(["Cardiology", "Gastroenterology", "Haematology", "Rheumatology"].allSatisfy(S.list("medicine").contains), "the four asked for")
    }

    suite("AMC specialties: which bucket") {
        check(S.bucket("Neurology", in: "medicine") == "Neurology", "listed")
        check(S.bucket(" hematology ", in: "medicine") == "Haematology", "US spelling, spaces and case")
        check(S.bucket("Labor and Birth", in: "womens_health") == "Labour & Birth", "and / &")
        check(S.bucket("Labour & Birth", in: "womens_health") == "Labour & Birth", "our own spelling is unchanged")
        check(S.bucket("", in: "medicine") == "General Medicine", "empty → general")
        check(S.bucket("Sleep Medicine", in: "medicine") == "Sleep Medicine", "a new one keeps its name")
        let b = S.buckets("medicine", stationSpecialties: ["Sleep Medicine", "hematology", nil, "sleep medicine"])
        check(b.count == S.list("medicine").count + 1, "a new specialty gets one bucket, known ones none")
        check(b.last == "Sleep Medicine", "and sits in alphabetical order")
    }

    suite("AMC specialties: Random Case") {
        check(S.randomPick(open: [], practised: [], last: nil) == nil, "nothing open → nothing")
        check(S.randomPick(open: ["a"], practised: ["a"], last: "a") == "a", "the only case can come again")
        for _ in 0..<50 {
            check(S.randomPick(open: ["a", "b", "c"], practised: ["a"], last: "b") == "c", "new before practised, never twice in a row")
            check(S.randomPick(open: ["a", "b"], practised: ["a", "b"], last: "a") == "b", "all practised: still not the last one")
        }
    }
}
