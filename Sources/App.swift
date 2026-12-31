import AppKit
import ServiceManagement

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem?
    private let onOff = NSMenuItem(title: "Listen for a double Command tap", action: #selector(toggle), keyEquivalent: "")
    private let tryItem = NSMenuItem(title: "Turn the edges on", action: #selector(tryNow), keyEquivalent: "")
    private let login = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
    private var help: NSWindow?

    let overlay = Overlay(), trackpad = Trackpad(), pointer = PointerHold()
    let volume = Volume(), brightness = Brightness(), light = CapsLight()
    private(set) var session = EdgeSession()
    private let pollQueue = DispatchQueue(label: "local.kantor.edgepad.poll", qos: .utility)
    private var poll: DispatchSourceTimer?, modeTimer: Timer?
    private var unmuted = false           // done once for each slide
    private var resume = false            // was on when the Mac went to sleep
    private var level: (kind: SlideKind, value: Double, shown: Double)?      // shown = last value given to the Mac
    private var signals: [DispatchSourceSignal] = []
    var log: ((String) -> Void)?          // used only by --diagnose

    private var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "enabled") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        let how = NSMenuItem(title: "Show me how", action: #selector(showHelp), keyEquivalent: "")
        let quit = NSMenuItem(title: "Quit EdgePad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items = [onOff, .separator(), tryItem, how, .separator(), login, .separator(), quit]
        for i in [onOff, tryItem, how, login] { i.target = self }
        s.menu = menu
        item = s
        refresh()

        let w = NSWorkspace.shared.notificationCenter
        w.addObserver(self, selector: #selector(asleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        w.addObserver(self, selector: #selector(asleep), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        w.addObserver(self, selector: #selector(awake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        w.addObserver(self, selector: #selector(awake), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let d = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            d.setEventHandler { NSApp.terminate(nil) }
            d.resume(); signals.append(d)
        }
        updatePolling()
    }
    func applicationWillTerminate(_ n: Notification) { trackpad.stop(); pointer.release(now: true); light.normal() }

    // MARK: Waiting for the double tap

    /// Looks at the Command key 40 times a second, on a quiet background queue to save power.
    private func updatePolling() {
        poll?.cancel(); poll = nil
        guard enabled else { return }
        var detector = DoubleTapDetector()
        let t = DispatchSource.makeTimerSource(queue: pollQueue)
        t.schedule(deadline: .now(), repeating: 0.025, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in
            let k = Keyboard.sample(countAlways: detector.needsCount)
            if detector.feed(time: now(), command: k.command, otherModifier: k.other, count: k.count) {
                DispatchQueue.main.async { self?.doubleTapped() }
            }
        }
        t.resume()
        poll = t
    }
    private func doubleTapped() {
        guard poll != nil else { return }
        log?("double tap")
        session.active ? endMode() : beginMode()
    }
    @objc private func asleep() {
        if modeTimer != nil { resume = true; stopEdges() }
        light.normal()
        poll?.cancel(); poll = nil; trackpad.forget()
    }
    @objc private func awake() {
        updatePolling()
        if resume { resume = false; _ = startEdges() }
    }

    // MARK: Edge mode. On until the next double tap.

    /// The sign for "on" and for "off": the Caps Lock light and a blue light on the screen, for 2 seconds.
    private func sign(_ text: String) {
        overlay.show(.message("hand.point.up.left.fill", text), glow: true, seconds: 2)
        let ok = light.signal(seconds: 2)
        log?("sign: \(text), light \(ok)")
    }
    private func startEdges() -> Bool {
        level = nil
        session.start(now())
        guard trackpad.start({ [weak self] in self?.frame($0) }) else { session.stop(); return false }
        modeTimer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            let was = self.session.usingEdge
            self.session.tick(now())
            if was && !self.session.usingEdge { self.pointer.release(); self.trackpad.follow(false) }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        modeTimer = t
        return true
    }
    private func stopEdges() {
        modeTimer?.invalidate(); modeTimer = nil
        session.stop()
        trackpad.stop()
        pointer.release()
    }
    func beginMode() {
        if startEdges() { sign("EdgePad on") } else {
            overlay.show(.message("exclamationmark.triangle.fill", "Can't read the trackpad"), glow: false, seconds: 2)
        }
        refresh()
    }
    func endMode() {
        guard modeTimer != nil else { return }
        stopEdges()
        sign("EdgePad off")
        refresh()
    }
    private func frame(_ contacts: [Contact]) {
        guard session.active else { return }
        let was = session.usingEdge
        let actions = session.frame(contacts, at: now())
        if session.usingEdge != was { trackpad.follow(session.usingEdge) }
        if session.usingEdge {
            if !was { level = nil; unmuted = false; pointer.hold() } else { pointer.keep() }
        } else if was { pointer.release() }
        for a in actions { perform(a) }
    }
    private func perform(_ action: EdgeAction) {
        guard !Keyboard.typing else { return }
        log?("action \(action)")
        switch action {
        case .slide(let kind, let change):
            if level?.kind != kind {
                guard let v = kind == .volume ? volume.get() : brightness.get() else {
                    say(kind == .volume ? .message("speaker.slash.fill", "No volume control here")
                                        : .message("sun.max.fill", "No brightness control here"))
                    return
                }
                level = (kind, v, v)
            }
            let value = newLevel(level!.value, change: change, floor: kind == .volume ? 0 : 0.05)
            level!.value = value
            // Half a percent is the smallest step worth sending.
            if abs(value - level!.shown) >= 0.005 || (value != level!.shown && (value <= 0.05 || value == 1)) {
                level!.shown = value
                if kind == .volume {
                    if change > 0 && !unmuted { volume.unmute(); unmuted = true }
                    volume.set(value)
                } else { brightness.set(value) }
            }
            say(.level(kind, (value * 100).rounded() / 100))
        case .screenshot:
            overlay.hideNow()             // so the small message is not in the picture
            Screenshot.open { [weak self] in self?.say(.message("camera.fill", "Can't open the screenshot bar")) }
        case .song(let a):
            say(Music.send(a) ? .song(a) : .message("music.note", "Can't reach your music"))
        }
    }

    private func say(_ c: PillContent) { overlay.show(c, glow: false, seconds: 1.2) }

    // MARK: Menu

    private func refresh() {
        onOff.state = enabled ? .on : .off
        tryItem.title = modeTimer != nil ? "Turn the edges off" : "Turn the edges on"
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let i = NSImage(systemSymbolName: "rectangle.and.hand.point.up.left.fill", accessibilityDescription: "EdgePad")
        i?.isTemplate = true
        item?.button?.image = i
        item?.button?.appearsDisabled = modeTimer == nil      // bright = the edges are on
    }
    func menuWillOpen(_ menu: NSMenu) { refresh() }
    @objc private func toggle() { enabled.toggle(); if !enabled { endMode() }; updatePolling(); refresh() }
    @objc private func tryNow() {
        // A short wait, so the click on the menu is over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.session.active ? self.endMode() : self.beginMode()
        }
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "That did not work"
            a.informativeText = "You can add EdgePad yourself in System Settings > General > Login Items."
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
        refresh()
    }
    @objc private func showHelp() {
        if help == nil {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: HelpView.size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "How EdgePad works"
            w.isReleasedWhenClosed = false
            w.contentView = HelpView(frame: NSRect(origin: .zero, size: HelpView.size))
            w.center()
            help = w
        }
        NSApp.activate(ignoringOtherApps: true)
        help?.makeKeyAndOrderFront(nil)
    }
}

final class HelpView: NSView {
    static let size = NSSize(width: 460, height: 440)
    override func draw(_ dirtyRect: NSRect) {
        func put(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, center: NSPoint) {
            let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
            a.draw(at: NSPoint(x: center.x - a.size().width / 2, y: center.y - a.size().height / 2))
        }
        NSColor.windowBackgroundColor.setFill(); bounds.fill()
        let blue = NSColor.systemBlue, w = bounds.midX
        put("1.  Tap the Command key twice, quickly", 15, .semibold, .labelColor, center: NSPoint(x: w, y: 408))
        put("2.  The lights show for 2 seconds: the edges are on", 15, .semibold, .labelColor, center: NSPoint(x: w, y: 380))

        let pad = NSRect(x: 50, y: 128, width: 360, height: 228)
        let shape = NSBezierPath(roundedRect: pad, xRadius: 16, yRadius: 16)
        NSColor.controlBackgroundColor.setFill(); shape.fill()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        blue.withAlphaComponent(0.22).setFill()
        let side: CGFloat = 40, top: CGFloat = 46
        NSRect(x: pad.minX, y: pad.minY, width: side, height: pad.height - top).fill()
        NSRect(x: pad.maxX - side, y: pad.minY, width: side, height: pad.height - top).fill()
        for i in 0..<3 {
            NSRect(x: pad.minX + CGFloat(i) * pad.width / 3 + (i > 0 ? 1 : 0), y: pad.maxY - top + 2, width: pad.width / 3 - (i < 2 ? 1 : 0), height: top).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke(); shape.stroke()

        func symbol(_ n: String, _ size: CGFloat, _ p: NSPoint) {
            let c = NSImage.SymbolConfiguration(pointSize: size, weight: .medium).applying(.init(paletteColors: [blue]))
            guard let i = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(c) else { return }
            i.draw(in: NSRect(x: p.x - i.size.width / 2, y: p.y - i.size.height / 2, width: i.size.width, height: i.size.height))
        }
        let ty = pad.maxY - top / 2 + 1
        symbol("backward.fill", 15, NSPoint(x: pad.minX + 60, y: ty))
        symbol("playpause.fill", 15, NSPoint(x: pad.midX, y: ty))
        symbol("forward.fill", 15, NSPoint(x: pad.maxX - 60, y: ty))
        for (x, n) in [(pad.minX + side / 2, "sun.max.fill"), (pad.maxX - side / 2, "speaker.wave.2.fill")] {
            symbol("chevron.up", 12, NSPoint(x: x, y: pad.minY + 130))
            symbol(n, 15, NSPoint(x: x, y: pad.minY + 91))
            symbol("chevron.down", 12, NSPoint(x: x, y: pad.minY + 52))
        }
        put("Top: tap for music, slide for a screenshot", 13, .medium, .secondaryLabelColor, center: NSPoint(x: w, y: 284))
        put("Left: slide for brightness", 13, .medium, .secondaryLabelColor, center: NSPoint(x: w, y: 230))
        put("Right: slide for volume", 13, .medium, .secondaryLabelColor, center: NSPoint(x: w, y: 206))
        put("It stays on until you tap Command twice again.", 13, .regular, .labelColor, center: NSPoint(x: w, y: 92))
        put("The lights then show once more: the edges are off.", 13, .regular, .labelColor, center: NSPoint(x: w, y: 68))
        put("When it is off, your trackpad works as usual.", 13, .regular, .labelColor, center: NSPoint(x: w, y: 44))
    }
}
