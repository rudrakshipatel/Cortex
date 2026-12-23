import Foundation

func runAMCClockTests() {
    func near(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) < eps }

    suite("AMCClock: counting down") {
        var c = AMCClock(limit: 120)
        check(c.displaySeconds(at: 0) == 120 && !c.isRunning, "starts full and stopped")
        c.start(at: 10)
        check(near(c.remaining(at: 10.0), 120), "nothing used at the start")
        check(c.displaySeconds(at: 10.999) == 120, "shows 2:00 for the whole first second")
        check(c.displaySeconds(at: 11.0001) == 119, "shows 1:59 just after one second")
        check(near(c.remaining(at: 70.25), 59.75), "millisecond-exact remaining")
        check(c.isUp(at: 130) && c.displaySeconds(at: 130) == 0, "up after 120 s")
        check(c.remaining(at: 999) == 0, "never negative")
    }

    suite("AMCClock: the AI lag is cut out") {
        var c = AMCClock(limit: 240)
        c.start(at: 0)
        // Question ends at 30.000 s; the speech engine only confirms it at 30.8.
        c.stop(at: 30.0)
        check(near(c.elapsed(at: 30.8), 30.0), "stopping in the past hands back the 0.8 s already counted")
        check(near(c.elapsed(at: 33.137), 30.0), "frozen while waiting for the reply")
        // The patient's voice starts at 33.137 s.
        c.start(at: 33.137)
        check(near(c.elapsed(at: 40.137), 37.0), "runs again from the moment the voice starts")
        check(near(c.remaining(at: 40.137), 203.0), "lag of 3.137 s not charged")
        // Voice heard slightly later than playback is asked for (output latency).
        c.stop(at: 50.0)
        c.start(at: 52.010)
        check(near(c.elapsed(at: 52.0), 46.863), "a start a moment in the future doesn't count early")
        check(near(c.elapsed(at: 52.510), 47.363), "then counts from then")
    }

    suite("AMCClock: never hands back time twice") {
        var c = AMCClock(limit: 60)
        c.start(at: 100)
        c.stop(at: 110)                     // 10 s used
        c.start(at: 120)
        c.stop(at: 115)                     // a stop dated before this stretch began
        check(near(c.elapsed(at: 130), 10), "earlier stretches stay counted")
        c.stop(at: 140)                     // already stopped: no effect
        check(near(c.elapsed(at: 200), 10), "stop while stopped does nothing")
        c.start(at: 200); c.start(at: 205)  // second start ignored
        check(near(c.elapsed(at: 210), 20), "start while running does nothing")
    }

    suite("AMCClock: resume and the next wake-up") {
        let r = AMCClock(limit: 120, used: 25)
        check(r.displaySeconds(at: 0) == 95 && !r.isRunning, "resumes at 1:35, stopped")
        var c = AMCClock(limit: 120)
        check(c.nextChange(at: 0) == nil, "no wake-up while stopped")
        c.start(at: 0)
        check(near(c.nextChange(at: 0)!, 1.0), "first change after exactly 1 s")
        check(near(c.nextChange(at: 0.4)!, 1.0), "same change asked mid-second")
        check(near(c.nextChange(at: 1.0001)!, 2.0, 1e-3), "then the next whole second")
        c.stop(at: 3.3); c.start(at: 10)
        check(near(c.nextChange(at: 10)!, 10.7), "after a 6.7 s hold the change lands 0.7 s later")
        var f = AMCClock(limit: 10); f.start(at: 5)
        check(near(f.nextChange(at: 4)!, 6.0), "a future start wakes 1 s after it")
        check(f.nextChange(at: 20) == nil, "no wake-up once time is up")
        check(AMCClock(limit: -5).limit == 0 && AMCClock(limit: 10, used: 99).displaySeconds(at: 0) == 0, "clamps bad input")
    }

    suite("AMCSpeechEndTracker: when the question ended") {
        var t = AMCSpeechEndTracker()
        for i in 0..<20 { t.feed(level: 0.25, at: Double(i) * 0.1) }      // quiet room
        check(t.lastVoiceAt == nil, "room noise isn't voice")
        for i in 20..<40 { t.feed(level: 0.8, at: Double(i) * 0.1) }      // talking until 3.9 s
        for i in 40..<50 { t.feed(level: 0.26, at: Double(i) * 0.1) }     // silence
        check(near(t.lastVoiceAt ?? -1, 3.9), "last voiced moment found")
        check(near(AMCSpeechEndTracker.questionEnded(lastVoiceAt: 3.9, committedAt: 4.8, silence: 0.6), 3.9), "uses the mic's end of speech")
        check(near(AMCSpeechEndTracker.questionEnded(lastVoiceAt: nil, committedAt: 4.8, silence: 0.6), 4.2), "falls back to the silence window")
        check(near(AMCSpeechEndTracker.questionEnded(lastVoiceAt: 4.75, committedAt: 4.8, silence: 0.6), 4.2), "ignores a voice blip at the commit")
        check(near(AMCSpeechEndTracker.questionEnded(lastVoiceAt: 0.5, committedAt: 4.8, silence: 0.6), 4.2), "ignores a stale voice long before")
        var loud = AMCSpeechEndTracker()
        for i in 0..<30 { loud.feed(level: 0.55, at: Double(i) * 0.1) }  // noisy room, steady
        for i in 30..<40 { loud.feed(level: 0.95, at: Double(i) * 0.1) }
        check(near(loud.lastVoiceAt ?? -1, 3.9), "voice above a noisy floor still found")
        var u = AMCSpeechEndTracker()
        for i in 0..<10 { u.feed(level: 0.2, at: Double(i) * 0.1) }
        check(u.utteranceStartAt == nil, "no utterance in a quiet room")
        for i in 10..<20 { u.feed(level: 0.8, at: Double(i) * 0.1) }
        check(near(u.utteranceStartAt ?? -1, 1.0), "utterance start = first voiced moment")
        u.startUtterance()
        check(u.utteranceStartAt == nil, "reset for the next utterance")
        u.feed(level: 0.9, at: 5)
        check(near(u.utteranceStartAt ?? -1, 5), "next utterance starts fresh")
    }
}
