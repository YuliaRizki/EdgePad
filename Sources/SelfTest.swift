import Foundation

func runSelfTest() -> Bool {
    var failed = 0, total = 0
    func check(_ name: String, _ ok: Bool) {
        total += 1; if !ok { failed += 1 }
        print((ok ? "ok    " : "FAIL  ") + name)
    }

    // --- Double tap. Events are (time, Command down, other modifier, key count), polled every 25 ms.
    func taps(_ events: [(Double, Bool, Bool, UInt32)]) -> Int {
        var d = DoubleTapDetector(), fired = 0, i = 0
        var s: (Double, Bool, Bool, UInt32) = (0, false, false, 100)
        for step in 0...160 {
            let t = Double(step) * 0.025
            while i < events.count && events[i].0 <= t { s = events[i]; i += 1 }
            if d.feed(time: t, command: s.1, otherModifier: s.2, count: s.3) { fired += 1 }
        }
        return fired
    }
    check("two clean taps trigger once", taps([(1, true, false, 100), (1.08, false, false, 100), (1.25, true, false, 100), (1.33, false, false, 100)]) == 1)
    check("one tap does nothing", taps([(1, true, false, 100), (1.08, false, false, 100)]) == 0)
    check("Cmd+C twice does nothing", taps([(1, true, false, 100), (1.05, true, false, 101), (1.12, false, false, 101), (1.25, true, false, 101), (1.3, true, false, 102), (1.37, false, false, 102)]) == 0)
    check("Cmd+C then a clean tap does nothing", taps([(1, true, false, 100), (1.05, true, false, 101), (1.1, false, false, 101), (1.25, true, false, 101), (1.33, false, false, 101)]) == 0)
    check("clean tap then Cmd+V does nothing", taps([(1, true, false, 100), (1.08, false, false, 100), (1.2, true, false, 100), (1.25, true, false, 101), (1.33, false, false, 101)]) == 0)
    check("a letter typed between taps does nothing", taps([(1, true, false, 100), (1.08, false, false, 100), (1.15, false, false, 101), (1.25, true, false, 101), (1.33, false, false, 101)]) == 0)
    check("Cmd held with Tab, Tab does nothing", taps([(1, true, false, 100), (1.1, true, false, 101), (1.2, true, false, 102), (1.3, false, false, 102)]) == 0)
    check("long hold does nothing", taps([(1, true, false, 100), (2.2, false, false, 100)]) == 0)
    check("long hold then a tap does nothing", taps([(1, true, false, 100), (1.6, false, false, 100), (1.7, true, false, 100), (1.78, false, false, 100)]) == 0)
    check("tap then a long hold does nothing", taps([(1, true, false, 100), (1.08, false, false, 100), (1.2, true, false, 100), (2, false, false, 100)]) == 0)
    check("two slow taps do nothing", taps([(1, true, false, 100), (1.08, false, false, 100), (1.8, true, false, 100), (1.88, false, false, 100)]) == 0)
    check("Cmd+Shift taps do nothing", taps([(1, true, true, 100), (1.08, false, false, 100), (1.25, true, true, 100), (1.33, false, false, 100)]) == 0)
    check("slow tap, then a quick pair triggers once", taps([(0.3, true, false, 100), (0.38, false, false, 100), (1, true, false, 100), (1.08, false, false, 100), (1.25, true, false, 100), (1.33, false, false, 100)]) == 1)

    // --- Edges.
    func c(_ x: Double, _ y: Double, id: Int32 = 1, old: Bool = false) -> Contact {
        Contact(id: id, x: x, y: y, touching: true, alreadyDown: old)
    }
    /// Moves one finger in a line, lifts it, and returns what happened.
    func stroke(_ s: inout EdgeSession, _ a: (Double, Double), _ b: (Double, Double), from t: Double, time: Double, old: Bool = false) -> [EdgeAction] {
        var out: [EdgeAction] = []
        let n = max(2, Int(time / 0.01))
        for i in 0...n {
            let f = Double(i) / Double(n)
            out += s.frame([c(a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f, old: old)], at: t + time * f)
        }
        return out + s.frame([], at: t + time + 0.01)
    }
    func fresh() -> EdgeSession { var s = EdgeSession(); s.start(0); return s }
    func sum(_ actions: [EdgeAction], _ kind: SlideKind) -> Double {
        actions.reduce(0) { if case .slide(let k, let d) = $1, k == kind { return $0 + d }; return $0 }
    }

    var s = fresh()
    var r = stroke(&s, (0.96, 0.3), (0.96, 0.6), from: 0.5, time: 0.4)
    check("right edge up = volume up, about 30%", abs(sum(r, .volume) - 0.3025) < 0.001 && sum(r, .brightness) == 0)
    s = fresh(); r = stroke(&s, (0.96, 0.6), (0.96, 0.3), from: 0.5, time: 0.4)
    check("right edge down = volume down", sum(r, .volume) < -0.25)
    s = fresh(); r = stroke(&s, (0.04, 0.3), (0.04, 0.6), from: 0.5, time: 0.4)
    check("left edge up = brightness up", sum(r, .brightness) > 0.25 && sum(r, .volume) == 0)
    s = fresh(); r = stroke(&s, (0.96, 0.4), (0.96, 0.6), from: 0.5, time: 0.4)
    check("a slide moves smoothly (small steps)", r.allSatisfy { if case .slide(_, let d) = $0 { return abs(d) < 0.02 }; return false })
    s = fresh(); check("top left tap = previous", stroke(&s, (0.2, 0.93), (0.2, 0.93), from: 0.5, time: 0.1) == [.song(.previous)])
    s = fresh(); check("top middle tap = play/pause", stroke(&s, (0.5, 0.93), (0.51, 0.93), from: 0.5, time: 0.1) == [.song(.playPause)])
    s = fresh(); check("top right tap = next", stroke(&s, (0.8, 0.93), (0.8, 0.93), from: 0.5, time: 0.1) == [.song(.next)])
    s = fresh(); check("top right corner tap = next", stroke(&s, (0.97, 0.95), (0.97, 0.95), from: 0.5, time: 0.1) == [.song(.next)])
    s = fresh(); r = stroke(&s, (0.97, 0.95), (0.97, 0.6), from: 0.5, time: 0.3)
    check("corner slide down = volume, no song", sum(r, .volume) < -0.3 && !r.contains(.song(.next)))
    s = fresh(); check("sliding along the top = screenshot, once", stroke(&s, (0.3, 0.93), (0.7, 0.93), from: 0.5, time: 0.3) == [.screenshot])
    s = fresh(); check("the other way too", stroke(&s, (0.8, 0.93), (0.3, 0.9), from: 0.5, time: 0.3) == [.screenshot])
    s = fresh(); check("from the corner too, without changing the volume", stroke(&s, (0.97, 0.95), (0.4, 0.93), from: 0.5, time: 0.3) == [.screenshot])
    s = fresh(); check("a short slide along the top does nothing", stroke(&s, (0.4, 0.93), (0.6, 0.93), from: 0.5, time: 0.3).isEmpty)
    s = fresh(); check("sliding from the top down to the middle does nothing", stroke(&s, (0.3, 0.93), (0.7, 0.5), from: 0.5, time: 0.3).isEmpty)
    s = fresh(); check("a very slow slide along the top does nothing", stroke(&s, (0.3, 0.93), (0.7, 0.93), from: 0.5, time: 2).isEmpty)
    s = fresh(); check("sliding along the middle does nothing", stroke(&s, (0.2, 0.5), (0.8, 0.5), from: 0.5, time: 0.3).isEmpty)
    s = fresh(); check("long press on the top does nothing", stroke(&s, (0.5, 0.93), (0.5, 0.93), from: 0.5, time: 0.9).isEmpty)
    s = fresh(); check("resting tap on the side does nothing", stroke(&s, (0.96, 0.5), (0.96, 0.5), from: 0.5, time: 0.1).isEmpty)
    s = fresh(); check("start in the middle, slide to right edge: nothing", stroke(&s, (0.5, 0.5), (0.98, 0.6), from: 0.5, time: 0.4).isEmpty)
    s = fresh()
    var path: [EdgeAction] = []
    for i in 0...20 { path += s.frame([c(0.5 + Double(i) * 0.024, 0.5)], at: 0.5 + Double(i) * 0.01) }
    for i in 0...20 { path += s.frame([c(0.98, 0.5 + Double(i) * 0.02)], at: 0.71 + Double(i) * 0.01) }
    check("middle to edge, then along the edge: nothing", path.isEmpty)
    s = fresh(); check("finger already down when the mode begins: nothing", stroke(&s, (0.96, 0.3), (0.96, 0.7), from: 0.02, time: 0.4, old: true).isEmpty)
    s = fresh(); r = []
    for i in 0...20 { r += s.frame([c(0.96, 0.3 + Double(i) * 0.02), c(0.8, 0.3 + Double(i) * 0.02, id: 2)], at: 0.5 + Double(i) * 0.01) }
    check("two fingers do nothing", r.isEmpty)
    s = fresh()
    let hover = Contact(id: 1, x: 0.99, y: 0.5, touching: false)
    check("hovering does nothing", s.frame([hover], at: 0.5).isEmpty && !s.usingEdge)
    s = EdgeSession(); check("mode off: nothing", stroke(&s, (0.96, 0.3), (0.96, 0.6), from: 0.5, time: 0.4).isEmpty)

    // --- Staying on.
    s = fresh(); s.tick(3600); check("still on after an hour", s.active)
    check("and the edges still work then", sum(stroke(&s, (0.96, 0.3), (0.96, 0.6), from: 3601, time: 0.4), .volume) > 0.25)
    s.stop(); check("switched off: nothing", !s.active && stroke(&s, (0.96, 0.3), (0.96, 0.6), from: 3603, time: 0.4).isEmpty)
    s = fresh()
    for i in 0...1100 { let t = 1 + Double(i) * 0.01; _ = s.frame([c(0.96, 0.5)], at: t); s.tick(t) }
    check("a finger only resting is let go after 10 s", !s.usingEdge && s.active)
    s = fresh(); _ = s.frame([c(0.96, 0.5)], at: 1); s.tick(1.8)
    check("lost finger data counts as lifted", !s.usingEdge && s.active)

    // --- Levels.
    check("brightness stops at 5%", newLevel(0.1, change: -0.5, floor: 0.05) == 0.05)
    check("already darker than 5% does not jump up", newLevel(0.02, change: -0.1, floor: 0.05) == 0.02)
    check("level stops at 100%", newLevel(0.9, change: 0.5, floor: 0) == 1)

    print("\(total - failed) of \(total) checks passed")
    return failed == 0
}
