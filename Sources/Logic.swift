import Foundation

// Pure gesture logic. Nothing here talks to the system, so --self-test can check it.

/// Finds two quick, clean taps of Command. Fed by polling.
struct DoubleTapDetector {
    var maxTap = 0.25          // longest a single tap may be held
    var maxBetween = 0.45      // first press to second press

    private enum Phase { case idle, firstDown, gap, secondDown, blocked }
    private var phase = Phase.idle
    private var pressedAt = 0.0
    private var firstPressAt = 0.0
    private var baseline: UInt32 = 0
    /// While true, the caller must give a fresh count.
    var needsCount: Bool { phase != .idle }

    /// `count` is how many keys and mouse buttons were pressed so far (a number only).
    mutating func feed(time: Double, command: Bool, otherModifier: Bool, count: UInt32) -> Bool {
        if phase != .idle && phase != .blocked && (count != baseline || otherModifier) {
            phase = .blocked
        }
        switch phase {
        case .idle:
            if command {
                baseline = count
                pressedAt = time; firstPressAt = time
                phase = otherModifier ? .blocked : .firstDown
            }
        case .firstDown:
            if time - pressedAt > maxTap { phase = command ? .blocked : .idle }
            else if !command { phase = .gap }
        case .gap:
            if time - firstPressAt > maxBetween {
                // Too slow: this press, if any, counts as a new first tap.
                phase = command ? .firstDown : .idle
                pressedAt = time; firstPressAt = time
            } else if command { phase = .secondDown; pressedAt = time }
        case .secondDown:
            if time - pressedAt > maxTap { phase = command ? .blocked : .idle }
            else if !command { phase = .idle; return true }
        case .blocked:
            if !command && !otherModifier { phase = .idle }
        }
        return false
    }
}

/// One finger on the trackpad. x: 0 left ... 1 right. y: 0 near you ... 1 near the keyboard.
struct Contact {
    var id: Int32
    var x: Double
    var y: Double
    var touching: Bool         // false = only hovering or lifting
    var alreadyDown = false    // first reported as fully down, with no landing seen
}

enum SlideKind { case volume, brightness }
enum SongAction { case previous, playPause, next }
enum EdgeAction: Equatable {
    case slide(SlideKind, Double)   // change, as a part of the full range
    case song(SongAction)
    case screenshot
}

/// Edge mode: who may use an edge and what each touch means. It stays on until it is switched off.
struct EdgeSession {
    var restLimit = 10.0       // a finger that only rests lets go of the pointer after this time
    var sideWidth = 0.09
    var topHeight = 0.15
    var slideStart = 0.025     // travel before a slide begins
    var gain = 1.1             // full height of the trackpad = a bit more than the full range
    var tapTravel = 0.05
    var tapTime = 0.45
    var swipeTravel = 0.3      // along the top, as a part of the width
    var swipeTime = 1.5
    let aspect = 1.6           // the trackpad is wider than it is tall

    private(set) var active = false
    private var startedAt = 0.0
    private var lastUse = 0.0
    private var lastFrame = 0.0

    private struct Touch {
        var id: Int32
        var startX, startY, startTime: Double
        var lastY: Double
        var lastX: Double
        var lowestY: Double
        var travel = 0.0
        var side: SlideKind?
        var top: Bool
        var sliding = false
    }
    private var touch: Touch?
    private var ignored = Set<Int32>()

    var usingEdge: Bool { touch != nil }

    mutating func start(_ t: Double) {
        active = true; startedAt = t; lastUse = t; lastFrame = t
        touch = nil; ignored = []
    }
    mutating func stop() { active = false; touch = nil; ignored = [] }

    /// Call regularly: lets go of a finger that was lost or only rests.
    mutating func tick(_ t: Double) {
        guard active, let old = touch else { return }
        if t - lastFrame > 0.5 { touch = nil } else if t - lastUse >= restLimit { ignored.insert(old.id); touch = nil }
    }

    mutating func frame(_ contacts: [Contact], at t: Double) -> [EdgeAction] {
        guard active else { return [] }
        lastFrame = t
        let down = contacts.filter { $0.touching }
        let ids = Set(down.map { $0.id })
        ignored.formIntersection(ids)
        var actions: [EdgeAction] = []

        if let current = touch {
            if let c = down.first(where: { $0.id == current.id }) {
                if down.count > 1 {            // a second finger: a normal system gesture
                    ignored.formUnion(ids); touch = nil
                } else {
                    actions += move(c, t)
                }
            } else {
                actions += lift(t)
            }
        }
        for c in down where c.id != touch?.id && !ignored.contains(c.id) {
            // Fingers that were on the trackpad before the mode began never count.
            let old = c.alreadyDown && t - startedAt < 0.25
            if !old && down.count == 1 && touch == nil, let new = begin(c, t) {
                touch = new; lastUse = t
            } else { ignored.insert(c.id) }
        }
        return actions
    }

    private func begin(_ c: Contact, _ t: Double) -> Touch? {
        let side: SlideKind? = c.x >= 1 - sideWidth ? .volume : c.x <= sideWidth ? .brightness : nil
        let top = c.y >= 1 - topHeight
        guard side != nil || top else { return nil }
        return Touch(id: c.id, startX: c.x, startY: c.y, startTime: t, lastY: c.y, lastX: c.x, lowestY: c.y, side: side, top: top)
    }

    private mutating func move(_ c: Contact, _ t: Double) -> [EdgeAction] {
        guard var now = touch else { return [] }
        defer { touch = now }
        let dx = (c.x - now.startX) * aspect, dy = c.y - now.startY
        now.travel = max(now.travel, (dx * dx + dy * dy).squareRoot())
        now.lastX = c.x; now.lowestY = min(now.lowestY, c.y)
        guard let side = now.side else { return [] }
        if !now.sliding {
            // In a corner the direction decides: along the side = slide.
            guard abs(dy) >= slideStart, abs(dy) > abs(dx) else { return [] }
            now.sliding = true
            now.lastY = now.startY + (dy > 0 ? slideStart : -slideStart)   // no jump
        }
        let change = (c.y - now.lastY) * gain
        guard change != 0 else { return [] }
        now.lastY = c.y
        lastUse = t
        return [.slide(side, change)]
    }

    private mutating func lift(_ t: Double) -> [EdgeAction] {
        guard let old = touch else { return [] }
        touch = nil
        lastUse = t
        // A slide along the top, either way, that stays near the top.
        if old.top, !old.sliding, abs(old.lastX - old.startX) >= swipeTravel, old.lowestY >= 1 - topHeight - 0.08,
           t - old.startTime <= swipeTime { return [.screenshot] }
        guard old.top, !old.sliding, old.travel <= tapTravel, t - old.startTime <= tapTime else { return [] }
        return [.song(old.startX < 1.0 / 3 ? .previous : old.startX > 2.0 / 3 ? .next : .playPause)]
    }
}

/// Keeps a level inside its limits. Never jumps up if it already is below the floor.
func newLevel(_ current: Double, change: Double, floor: Double) -> Double {
    min(1, max(min(floor, current), current + change))
}
