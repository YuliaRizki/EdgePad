import AppKit

enum PillContent: Equatable {
    case level(SlideKind, Double)
    case song(SongAction)
    case message(String, String)      // symbol, text
}

private let blue = NSColor(srgbRed: 0.22, green: 0.56, blue: 1, alpha: 1)

/// Soft blue light on the three edges that work. Gradients only, so it uses almost no memory.
final class GlowView: NSView {
    private var parts: [CAGradientLayer] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        for i in 0..<6 {
            let g = CAGradientLayer()
            let strong = i >= 3
            let stops: [(CGFloat, Double)] = strong ? [(0.95, 0), (0, 1)] : [(0.50, 0), (0.26, 0.25), (0.09, 0.6), (0, 1)]
            g.colors = stops.map { blue.withAlphaComponent($0.0).cgColor }
            g.locations = stops.map { NSNumber(value: $0.1) }
            layer?.addSublayer(g)
            parts.append(g)
        }
        // left, right, top; soft first, then a thin bright line
        for (i, d) in [(0.0, 1.0), (1.0, 0.0), (-1.0, 0.0)].enumerated() {
            for g in [parts[i], parts[i + 3]] {
                g.startPoint = i == 2 ? CGPoint(x: 0.5, y: 1) : CGPoint(x: d.0, y: 0.5)
                g.endPoint = i == 2 ? CGPoint(x: 0.5, y: 0) : CGPoint(x: d.1, y: 0.5)
            }
        }
        place()
    }
    required init?(coder: NSCoder) { nil }
    override func layout() { super.layout(); place() }
    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, w) in [CGFloat(64), 3].enumerated() {
            parts[i * 3].frame = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            parts[i * 3 + 1].frame = CGRect(x: bounds.width - w, y: 0, width: w, height: bounds.height)
            parts[i * 3 + 2].frame = CGRect(x: 0, y: bounds.height - w, width: bounds.width, height: w)
        }
        CATransaction.commit()
    }
}

final class PillView: NSView {
    static let size = NSSize(width: 340, height: 92)
    var content = PillContent.message("", "") { didSet { if content != oldValue { needsDisplay = true } } }

    private func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ alpha: CGFloat = 1) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
                                                   .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
    }
    private func icon(_ name: String, _ size: CGFloat, center: NSPoint) {
        let c = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [.white]))
        guard let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(c) else { return }
        i.draw(in: NSRect(x: center.x - i.size.width / 2, y: center.y - i.size.height / 2, width: i.size.width, height: i.size.height))
    }
    /// The dark shape with its soft light. The light is slow to draw, so it is drawn once per kind of screen and kept.
    private static func shape(in box: NSRect) {
        let shape = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = blue.withAlphaComponent(0.75); shadow.shadowBlurRadius = 16
        shadow.set()
        NSColor(srgbRed: 0.05, green: 0.10, blue: 0.22, alpha: 0.94).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        blue.withAlphaComponent(0.7).setStroke()
        shape.lineWidth = 1; shape.stroke()
    }
    private static var kept: [CGFloat: NSImage] = [:]
    private static func background(scale: CGFloat) -> NSImage? {
        if let i = kept[scale] { return i }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        guard let g = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        shape(in: NSRect(origin: .zero, size: size).insetBy(dx: 18, dy: 18))
        NSGraphicsContext.restoreGraphicsState()
        let i = NSImage(size: size); i.addRepresentation(rep)
        kept[scale] = i
        return i
    }
    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 18, dy: 18)
        if let i = PillView.background(scale: window?.backingScaleFactor ?? 2) { i.draw(in: bounds) } else { PillView.shape(in: box) }

        let mid = box.midY
        switch content {
        case .level(let kind, let v):
            let name = kind == .brightness ? "sun.max.fill" : v <= 0.001 ? "speaker.slash.fill" : v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"
            icon(name, 17, center: NSPoint(x: box.minX + 34, y: mid))
            let track = NSRect(x: box.minX + 60, y: mid - 4, width: box.width - 60 - 68, height: 8)
            NSColor.white.withAlphaComponent(0.2).setFill()
            NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
            if v > 0.001 {
                blue.setFill()
                NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(8, track.width * v), height: 8), xRadius: 4, yRadius: 4).fill()
            }
            let label = text("\(Int((v * 100).rounded()))%", 15, .semibold)
            label.draw(at: NSPoint(x: box.maxX - 22 - label.size().width, y: mid - label.size().height / 2))
        case .song(let a):
            line(a == .next ? "forward.fill" : a == .previous ? "backward.fill" : "playpause.fill",
                 a == .next ? "Next song" : a == .previous ? "Previous song" : "Play / Pause", box)
        case .message(let s, let t):
            line(s, t, box)
        }
    }
    private func line(_ symbol: String, _ s: String, _ box: NSRect) {
        let label = text(s, 15, .semibold)
        let x = box.midX - (label.size().width + 32) / 2
        icon(symbol, 16, center: NSPoint(x: x + 10, y: box.midY))
        label.draw(at: NSPoint(x: x + 32, y: box.midY - label.size().height / 2))
    }
}

/// The glow and the pill. Clicks pass through it and it never takes focus.
final class Overlay {
    let glowPanel: NSPanel, pillPanel: NSPanel
    let pill = PillView(frame: NSRect(origin: .zero, size: PillView.size))
    private var generation = 0
    private var hideAt = 0.0, pillOn = false, glowOn = false

    init() {
        func panel() -> NSPanel {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.animationBehavior = .none
            p.alphaValue = 0
            return p
        }
        glowPanel = panel(); pillPanel = panel()
        glowPanel.contentView = GlowView(frame: .zero)
        pillPanel.contentView = pill
    }
    private func fade(_ panel: NSPanel, to alpha: CGFloat, _ seconds: Double, then: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : seconds
            panel.animator().alphaValue = alpha
        }, completionHandler: then)
    }
    /// Shows the pill (and the blue light, if asked) for a while. A newer call takes over.
    func show(_ content: PillContent, glow: Bool, seconds: Double) {
        hideAt = now() + seconds
        if pillOn && !glowOn && !glow { pill.content = content; return }      // already there: only the text changes
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        generation += 1
        pillOn = true
        let g = generation
        let f = screen.frame
        pillPanel.setFrame(NSRect(x: f.midX - PillView.size.width / 2, y: f.minY + 96, width: PillView.size.width, height: PillView.size.height), display: false)
        pill.content = content
        pillPanel.orderFrontRegardless()
        fade(pillPanel, to: 1, 0.15)
        if glow {
            glowOn = true
            glowPanel.setFrame(f, display: false)
            glowPanel.orderFrontRegardless()
            fade(glowPanel, to: 1, 0.15)
        } else if glowOn { glowOn = false; away(glowPanel, g) }
        wait(g)
    }
    func hideNow() {
        generation += 1
        pillOn = false; glowOn = false
        for p in [pillPanel, glowPanel] { p.alphaValue = 0; p.orderOut(nil) }
    }
    /// Hides everything when the time is over. The time may have moved on in the meantime.
    private func wait(_ g: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, hideAt - now())) { [weak self] in
            guard let self, self.generation == g else { return }
            if now() < self.hideAt { self.wait(g); return }
            self.pillOn = false; self.glowOn = false
            self.away(self.glowPanel, g); self.away(self.pillPanel, g)
        }
    }
    private func away(_ panel: NSPanel, _ g: Int) {
        fade(panel, to: 0, 0.3) { [weak self] in
            // the light may only be switched off by the latest call, or by an older one that no newer light replaced
            guard let self, self.generation == g || panel === self.glowPanel, panel.alphaValue < 0.01 else { return }
            panel.orderOut(nil)
        }
    }

    /// Draws the glow and the pill to a picture, over a plain background. Nothing appears on screen.
    static func preview(to path: String) -> Bool {
        let size = NSSize(width: 1512, height: 982)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1512, pixelsHigh: 982, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let g = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        NSGraphicsContext.current = g
        NSGradient(starting: NSColor(white: 0.93, alpha: 1), ending: NSColor(white: 0.32, alpha: 1))?.draw(in: NSRect(origin: .zero, size: size), angle: 0)
        let glow = GlowView(frame: NSRect(origin: .zero, size: size))
        glow.layer?.render(in: g.cgContext)
        for (i, c) in [PillContent.message("hand.point.up.left.fill", "EdgePad on"), .level(.volume, 0.42), .level(.brightness, 0.8), .song(.next)].enumerated() {
            let p = PillView(frame: NSRect(origin: .zero, size: PillView.size)); p.content = c
            g.cgContext.saveGState()
            g.cgContext.translateBy(x: size.width / 2 - PillView.size.width / 2, y: 96 + CGFloat(i) * 100)
            p.draw(p.bounds)
            g.cgContext.restoreGState()
        }
        g.flushGraphics()
        return (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
    }
}
