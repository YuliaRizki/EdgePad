import AppKit

/// For checking the app only: `EdgePad --diagnose <file> --plan <steps>`.
/// Writes what works to a file. It records numbers, never keys.
enum Diagnose {
    static func run(_ app: App, file: String, plan: String) {
        FileManager.default.createFile(atPath: file, contents: nil)
        guard let out = FileHandle(forWritingAtPath: file) else { return }
        func log(_ s: String) { out.write((String(format: "%.3f ", now()) + s + "\n").data(using: .utf8)!) }
        app.log = log
        func later(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

        later(0.5) {
            log("volume \(app.volume.get() ?? -1), brightness \(app.brightness.get() ?? -1), keyboard \(Keyboard.sample())")
            if plan.contains("levels") { levels(app, log) }
            if plan.contains("windows") { windows(app, log, later) }
            if plan.contains("cycle") { cycle(app, log) }
            if plan.contains("pause") { log("sent Pause: \(Music.send(raw: 1))") }
            if plan.contains("nudge") { nudge(app, log) }
            if plan.contains("listen") { listen(log, later) }
            if plan.contains("freeze") { freeze(app, log) }
            if plan.contains("shot") { Screenshot.open { log("screenshot bar failed") } }
            if plan.contains("speed") { speed(app, log, later) }
        }
    }

    /// Processor use while a made-up finger moves 120 times a second: in the middle, then along the volume edge.
    private static func speed(_ app: App, _ log: @escaping (String) -> Void, _ later: @escaping (Double, @escaping () -> Void) -> Void) {
        func cpu() -> Double {
            var u = rusage(); getrusage(RUSAGE_SELF, &u)
            return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        }
        let old = app.volume.get(), queue = DispatchQueue(label: "local.kantor.edgepad.fake", qos: .userInteractive)
        var timer: DispatchSourceTimer?
        func part(_ name: String, x: Float?, at start: Double) {
            var c0 = 0.0
            later(start) {
                c0 = cpu()
                var i = 0
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now(), repeating: 1.0 / 120)
                t.setEventHandler { if let x { fakeFrame(x: x, y: 0.5 - 0.1 * (1 - cos(Float(i) / 40)), down: true) }; i += 1 }
                t.resume(); timer = t
            }
            later(start + 3) {
                log(String(format: "%@: %.1f%% of one core", name, (cpu() - c0) / 3 * 100))
                timer?.cancel(); if let x { queue.async { fakeFrame(x: x, y: 0.5, down: false) } }
            }
        }
        app.beginMode()
        part("on, no finger", x: nil, at: 3)
        part("finger in the middle", x: 0.5, at: 6.5)
        part("sliding the volume edge", x: 0.97, at: 10)
        later(13.5) { if let old { app.volume.set(old) }; log("volume back: \(app.volume.get() == old)"); app.endMode() }
        later(16.5) { log("done"); NSApp.terminate(nil) }
    }

    /// Tiny change, then back to the exact old value.
    private static func levels(_ app: App, _ log: (String) -> Void) {
        for (name, get, set) in [("volume", app.volume.get, app.volume.set), ("brightness", app.brightness.get, app.brightness.set)] {
            guard let old = get() else { log("\(name): cannot read"); continue }
            let ok = set(old + (old > 0.5 ? -0.02 : 0.02))
            usleep(80_000)
            let mid = get() ?? -1
            _ = set(old)
            usleep(80_000)
            log("\(name): set \(ok), \(old) -> \(mid) -> \(get() ?? -1)")
        }
    }

    private static func windows(_ app: App, _ log: @escaping (String) -> Void, _ later: @escaping (Double, @escaping () -> Void) -> Void) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        app.beginMode()
        later(0.5) {
            let p = NSEvent.mouseLocation
            let mine = Set(NSApp.windows.map { $0.windowNumber })
            log("glow visible \(app.overlay.glowPanel.isVisible), trackpad running \(app.trackpad.running)")
            log("clicks pass through the light: \(!mine.contains(NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0)))")
            log("focus unchanged: \(front == NSWorkspace.shared.frontmostApplication?.processIdentifier), app active \(NSApp.isActive)")
            app.pointer.hold()
        }
        later(0.7) {
            let q = NSEvent.mouseLocation, f = app.pointer.shield.frame
            log("shield under the pointer: \(NSWindow.windowNumber(at: q, belowWindowWithWindowNumber: 0) == app.pointer.shield.windowNumber), frame holds pointer \(f.contains(q))")
            app.pointer.release(now: true)
        }
        later(0.9) { log("shield gone: \(!app.pointer.shield.isVisible)") }
        later(3.5) { app.endMode(); log("after the mode: glow visible \(app.overlay.glowPanel.isVisible), trackpad running \(app.trackpad.running)") }
    }

    /// Holds the pointer, moves it 20 points on purpose, and checks that it is put back.
    private static func nudge(_ app: App, _ log: (String) -> Void) {
        func at() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
        let a = at()
        app.pointer.hold()
        CGWarpMouseCursorPosition(CGPoint(x: a.x + (a.x > 100 ? -20 : 20), y: a.y)); usleep(30_000)
        let b = at()
        app.pointer.keep(); usleep(30_000)
        let c = at()
        app.pointer.release(now: true)
        log(String(format: "nudge: moved %.1f away, then %.1f away after the hold", hypot(b.x - a.x, b.y - a.y), hypot(c.x - a.x, c.y - a.y)))
    }

    private static func cycle(_ app: App, _ log: (String) -> Void) {
        var good = 0
        for _ in 0..<40 {
            if app.trackpad.start({ _ in }) { good += 1 }
            usleep(15_000); app.trackpad.stop(); usleep(5_000)
        }
        log("trackpad start/stop: \(good) of 40")
    }

    /// Counts finger frames for 75 s, with where each touch began and how far it went.
    private static func listen(_ log: @escaping (String) -> Void, _ later: @escaping (Double, @escaping () -> Void) -> Void) {
        let pad = Trackpad()
        var frames = 0, most = 0
        var open: [Int32: (Contact, Contact, Int)] = [:]
        let before = Keyboard.sample().count
        let ok = pad.start { cs in
            frames += 1; most = max(most, cs.count)
            let down = cs.filter { $0.touching }
            for c in down { open[c.id] = (open[c.id]?.0 ?? c, c, (open[c.id]?.2 ?? 0) + 1) }
            for (id, v) in open where !down.contains(where: { $0.id == id }) {
                log(String(format: "touch id %d: (%.3f, %.3f) to (%.3f, %.3f), %d frames, already down %@", id, v.0.x, v.0.y, v.1.x, v.1.y, v.2, "\(v.0.alreadyDown)"))
                open[id] = nil
            }
        }
        log("listening \(ok)")
        later(75) { pad.stop(); log("frames \(frames), most fingers \(most), key/click count changed by \(Keyboard.sample().count &- before)") }
    }

    /// Waits until a finger is moving, holds the pointer for 0.35 s, and compares the two.
    private static func freeze(_ app: App, _ log: @escaping (String) -> Void) {
        func at() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
        let pad = Trackpad(), begin = now()
        var last: Contact?, finger = 0.0, phase = 0, until = 0.0, origin = CGPoint.zero, worst = 0.0, done = 0
        _ = pad.start { cs in
            let down = cs.filter { $0.touching }, t = now()
            if down.count == 1, let c = down.first {
                if let l = last, l.id == c.id { finger += hypot(c.x - l.x, c.y - l.y) }
                last = c
            } else { last = nil }
            if phase > 0 { worst = max(worst, hypot(at().x - origin.x, at().y - origin.y)) }
            if phase == 1 { app.pointer.keep() }
            if phase == 0, down.count == 1, finger > 0.05 {
                phase = 1; until = t + 0.35; finger = 0; worst = 0; origin = at(); app.pointer.hold()
            } else if phase == 1, t > until {
                log(String(format: "held: finger moved %.2f of the trackpad, pointer at most %.1f points away, ends %.1f away, corrections so far %d", finger, worst, hypot(at().x - origin.x, at().y - origin.y), app.pointer.corrections))
                app.pointer.release(now: true)
                phase = 2; until = t + 0.6; finger = 0; worst = 0; origin = at()
            } else if phase == 2, t > until {
                log(String(format: "free: finger moved %.2f, pointer up to %.1f points away", finger, worst))
                phase = done >= 3 ? 3 : 0; done += 1; finger = 0
            }
        }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { t in
            if phase == 3 || now() - begin > 100 { t.invalidate(); pad.stop(); app.pointer.release(now: true); log("pointer test over, \(done) samples") }
        }
    }
}

func drawIcon(to path: String, pixels: Int) -> Bool {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let g = NSGraphicsContext(bitmapImageRep: rep) else { return false }
    NSGraphicsContext.current = g
    let k = CGFloat(pixels) / 1024
    g.cgContext.scaleBy(x: k, y: k)
    let box = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.10, blue: 0.26, alpha: 1), ending: NSColor(srgbRed: 0.09, green: 0.22, blue: 0.48, alpha: 1))?.draw(in: box, angle: 90)
    let pad = NSBezierPath(roundedRect: NSRect(x: 232, y: 312, width: 560, height: 400), xRadius: 60, yRadius: 60)
    let s = NSShadow(); s.shadowColor = NSColor(srgbRed: 0.3, green: 0.65, blue: 1, alpha: 1); s.shadowBlurRadius = 70 * k; s.set()
    NSColor(srgbRed: 0.45, green: 0.75, blue: 1, alpha: 1).setStroke()
    pad.lineWidth = 26; pad.stroke()
    g.flushGraphics()
    return (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
}
