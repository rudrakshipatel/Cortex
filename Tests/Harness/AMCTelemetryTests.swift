import Foundation

func runAMCTelemetryTests() {
    suite("AMCTelemetry: recording a part") {
        var t = AMCTelemetry()
        t.candidate(part: 0, allotted: 300, start: 5.1234, end: 9.5, typed: false)
        let r = t.replyStarted(part: 0, allotted: 300, at: 9.5)
        t.replyEnded(part: 0, id: r, at: 12.25)
        t.candidate(part: 0, allotted: 300, start: 14, end: 20, typed: true)
        let typed = 2
        t.endPart(0, allotted: 300, used: 301, ended: "time")
        let p = t.parts[0]
        check(p.ev.count == 3, "three events")
        check(p.ev[0].s == 5.123 && p.ev[0].typed == nil, "rounded to the millisecond, voice")
        check(p.ev[1].k == "r" && p.ev[1].s == 9.5 && p.ev[1].e == 12.25 && p.ev[1].audio == true, "reply start → end")
        check(p.ev[typed].typed == true, "typed flagged")
        check(p.used == 300 && p.ended == "time", "used clamped to the allotted time")
        t.endPart(0, allotted: 300, used: 10, ended: "next")
        check(t.parts[0].used == 300, "a part ends once")
    }
    suite("AMCTelemetry: never guesses") {
        var t = AMCTelemetry()
        t.candidate(part: 1, allotted: 120, start: nil, end: 8, typed: false)
        t.candidate(part: 1, allotted: 120, start: 9, end: 8.5, typed: false)
        check(t.parts[0].ev[0].s == nil && t.parts[0].ev[1].s == nil, "missing or impossible starts stay empty")
        t.candidate(part: 1, allotted: 120, start: 10, end: 12.0004, typed: true)
        t.dropCandidate(part: 1, end: 12.0004)
        check(t.parts[0].ev.count == 2, "a line that never reached the server is dropped")
        check(AMCTelemetry().payload == nil, "nothing recorded → nothing sent")
        let json = t.payload
        check((json?["parts"] as? [[String: Any]])?.first?["i"] as? Int == 1, "payload is plain JSON")
    }
}
