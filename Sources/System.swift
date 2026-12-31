import AppKit
import CoreAudio
import AudioToolbox
import IOKit.hidsystem

func now() -> Double { ProcessInfo.processInfo.systemUptime }

private func symbol<T>(_ framework: String, _ name: String, _ type: T.Type) -> T? {
    guard let lib = dlopen("/System/Library/PrivateFrameworks/\(framework).framework/\(framework)", RTLD_NOW),
          let s = dlsym(lib, name) else { return nil }
    return unsafeBitCast(s, to: type)
}

// MARK: Command key (state and a count only, never which key)

enum Keyboard {
    /// Someone is typing: a palm on the trackpad must not change anything.
    static var typing: Bool { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < 0.6 }
    static func sample(countAlways: Bool = true) -> (command: Bool, other: Bool, count: UInt32) {
        let f = CGEventSource.flagsState(.hidSystemState)
        let other = !f.intersection([.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty
        var n: UInt32 = 0
        guard countAlways || f.contains(.maskCommand) else { return (false, other, 0) }
        for t in [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
            n &+= CGEventSource.counterForEventType(.hidSystemState, eventType: t)
        }
        return (f.contains(.maskCommand), other, n)
    }
}

// MARK: The light in the Caps Lock key (main thread only)

/// macOS lights it only together with Caps Lock, unless an app may watch all typing. EdgePad doesn't want that
/// permission, so it switches Caps Lock for a moment and back, and stops early as soon as a key is pressed.
final class CapsLight {
    private var link: io_connect_t = 0
    private var before: Bool?          // Caps Lock as it was before the sign
    private var timer: Timer?

    init() {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard s != 0 else { return }
        IOServiceOpen(s, mach_task_self_, UInt32(kIOHIDParamConnectType), &link)
        IOObjectRelease(s)
    }
    private var state: Bool? {
        var on = false
        return link != 0 && IOHIDGetModifierLockState(link, Int32(kIOHIDCapsLockState), &on) == KERN_SUCCESS ? on : nil
    }
    private func set(_ on: Bool) { _ = IOHIDSetModifierLockState(link, Int32(kIOHIDCapsLockState), on) }

    /// Shows the sign. If Caps Lock is on, it is left alone: apps such as Capsomnia use it as their switch.
    @discardableResult func signal(seconds: Double) -> Bool {
        normal()
        guard let was = state, !was else { return false }
        before = was
        set(!was)
        let end = now() + seconds
        let keys = CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)
        let t = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            if now() >= end || CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown) != keys { self?.normal() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        return state == !was
    }
    /// Puts Caps Lock back, unless the person pressed the key themselves in the meantime.
    func normal() {
        timer?.invalidate(); timer = nil
        guard let was = before else { return }
        before = nil
        if state == !was { set(was) }
    }
}

// MARK: Volume

final class Volume {
    private func address(_ s: AudioObjectPropertySelector, _ element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }
    private var device: AudioDeviceID {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0), size = UInt32(4)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr ? id : 0
    }
    /// The main volume if there is one, otherwise each channel.
    private func controls(_ d: AudioDeviceID) -> [AudioObjectPropertyAddress] {
        func ok(_ x: AudioObjectPropertyAddress) -> Bool {
            var a = x; var can = DarwinBoolean(false)
            return AudioObjectHasProperty(d, &a) && AudioObjectIsPropertySettable(d, &a, &can) == noErr && can.boolValue
        }
        for s in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar] where ok(address(s)) {
            return [address(s)]
        }
        return [1, 2].map { address(kAudioDevicePropertyVolumeScalar, $0) }.filter(ok)
    }
    func get() -> Double? {
        let d = device
        guard d != 0, var a = controls(d).first else { return nil }
        var v = Float32(0), size = UInt32(4)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? Double(v) : nil
    }
    @discardableResult func set(_ value: Double) -> Bool {
        let d = device
        var v = Float32(value), done = false
        for var a in controls(d) where AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v) == noErr { done = true }
        return done
    }
    func unmute() {
        let d = device
        var a = address(kAudioDevicePropertyMute), m = UInt32(0), size = UInt32(4)
        guard AudioObjectHasProperty(d, &a), AudioObjectGetPropertyData(d, &a, 0, nil, &size, &m) == noErr, m == 1 else { return }
        m = 0
        AudioObjectSetPropertyData(d, &a, 0, nil, 4, &m)
    }
}

// MARK: Brightness (private DisplayServices)

final class Brightness {
    private let getter = symbol("DisplayServices", "DisplayServicesGetBrightness", (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)
    private let setter = symbol("DisplayServices", "DisplayServicesSetBrightness", (@convention(c) (UInt32, Float) -> Int32).self)
    private var display: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n = UInt32(0)
        CGGetActiveDisplayList(8, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    func get() -> Double? {
        var v: Float = 0
        guard let getter, let display, getter(display, &v) == 0 else { return nil }
        return Double(v)
    }
    @discardableResult func set(_ value: Double) -> Bool {
        guard let setter, let display else { return false }
        return setter(display, Float(value)) == 0
    }
}

// MARK: Music (private MediaRemote: talks to whichever app is playing)

enum Music {
    private static let sendCommand = symbol("MediaRemote", "MRMediaRemoteSendCommand", (@convention(c) (Int32, CFDictionary?) -> Bool).self)
    @discardableResult static func send(raw: Int32) -> Bool { sendCommand?(raw, nil) ?? false }
    @discardableResult static func send(_ a: SongAction) -> Bool {
        send(raw: a == .playPause ? 2 : a == .next ? 4 : 5)
    }
}

// MARK: Screenshot. Opens the screenshot bar of macOS, so EdgePad itself never sees the screen and needs no permission.

enum Screenshot {
    static func open(_ failed: @escaping () -> Void) {
        let app = URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if error != nil { DispatchQueue.main.async(execute: failed) }
        }
    }
}

// MARK: Trackpad (private MultitouchSupport). Runs only while edge mode is on.

private typealias FrameCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
private var frameHandler: (([Contact]) -> Void)?   // main thread only

/// Lets a frame through only if it matters: a finger landed or left, or one is using an edge (then 60 times a second).
private struct FrameGate {
    var edgeInUse = false
    var touching = 0, near = 0           // which fingers there were, as one number
    var seen = Set<Int32>()
    var lastPassed = 0.0
}
private var gate = FrameGate()            // only touched while holding gateLock
private let gateLock = NSLock()

private let onFrame: FrameCallback = { _, data, count, _, _ in
    let n = data == nil ? 0 : Int(max(0, min(count, 16)))
    func finger(_ i: Int) -> (id: Int32, state: Int32, x: Float, y: Float)? {
        let p = data! + i * 96                          // size of one finger record
        let state = p.load(fromByteOffset: 20, as: Int32.self)
        let x = p.load(fromByteOffset: 32, as: Float.self), y = p.load(fromByteOffset: 36, as: Float.self)
        guard (0...7).contains(state), x > -0.5, x < 1.5, y > -0.5, y < 1.5 else { return nil }
        return (p.load(fromByteOffset: 16, as: Int32.self), state, x, y)
    }
    // 3 = landing, 4 = down; 1, 2 = near the surface; 5, 6, 7 = leaving.
    var touching = 0, near = 0
    for i in 0..<n {
        guard let f = finger(i) else { continue }
        let mark = (Int(f.id) &+ 1) &* 0x9E3779B97F4A7C1
        near = near &+ mark
        if f.state == 3 || f.state == 4 { touching = touching &+ mark }
    }
    let contacts: [Contact]? = gateLock.withLock {
        let time = now()
        let pass = touching != gate.touching || (gate.edgeInUse && time - gate.lastPassed >= 0.0155)
        guard pass || near != gate.near else { return nil }
        let list = (0..<n).compactMap(finger).map { f in
            Contact(id: f.id, x: Double(f.x), y: Double(f.y), touching: f.state == 3 || f.state == 4,
                    alreadyDown: f.state == 4 && !gate.seen.contains(f.id))
        }
        if near != gate.near { gate.seen = Set(list.map { $0.id }) }
        gate.near = near; gate.touching = touching
        if pass { gate.lastPassed = time }
        return pass ? list : nil
    }
    if let contacts { DispatchQueue.main.async { frameHandler?(contacts) } }
    return 0
}

/// For --diagnose only: one made-up finger, sent down the same road as a real one. down false = lifted.
func fakeFrame(x: Float, y: Float, down: Bool) {
    let p = UnsafeMutableRawPointer.allocate(byteCount: 96, alignment: 16)
    defer { p.deallocate() }
    p.initializeMemory(as: UInt8.self, repeating: 0, count: 96)
    p.storeBytes(of: 77, toByteOffset: 16, as: Int32.self)
    p.storeBytes(of: 4, toByteOffset: 20, as: Int32.self)
    p.storeBytes(of: x, toByteOffset: 32, as: Float.self)
    p.storeBytes(of: y, toByteOffset: 36, as: Float.self)
    _ = onFrame(nil, p, down ? 1 : 0, 0, 0)
}

final class Trackpad {
    private typealias Dev = UnsafeMutableRawPointer
    private let create = symbol("MultitouchSupport", "MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>?).self)
    private let builtIn = symbol("MultitouchSupport", "MTDeviceIsBuiltIn", (@convention(c) (Dev) -> Bool).self)
    private let register = symbol("MultitouchSupport", "MTRegisterContactFrameCallback", (@convention(c) (Dev, FrameCallback) -> Void).self)
    private let unregister = symbol("MultitouchSupport", "MTUnregisterContactFrameCallback", (@convention(c) (Dev, FrameCallback) -> Void).self)
    private let startDevice = symbol("MultitouchSupport", "MTDeviceStart", (@convention(c) (Dev, Int32) -> Int32).self)
    private let stopDevice = symbol("MultitouchSupport", "MTDeviceStop", (@convention(c) (Dev) -> Int32).self)
    private var lists: [CFArray] = []      // kept, because freeing a device while it stops can crash
    private var device: Dev?
    private(set) var running = false

    /// While a finger uses an edge, its moves are needed too.
    func follow(_ on: Bool) { gateLock.withLock { gate.edgeInUse = on } }

    /// After sleep the old device can be stale.
    func forget() { stop(); device = nil }

    private func find() -> Dev? {
        guard let list = create?()?.takeRetainedValue() else { return nil }
        lists.append(list)
        let all = (0..<CFArrayGetCount(list)).compactMap { CFArrayGetValueAtIndex(list, $0).map { Dev(mutating: $0) } }
        return all.first { builtIn?($0) ?? true }
    }
    func start(_ handler: @escaping ([Contact]) -> Void) -> Bool {
        if running { frameHandler = handler; return true }
        if device == nil { device = find() }
        guard let device, let register, let startDevice, unregister != nil, stopDevice != nil else { return false }
        frameHandler = handler
        gateLock.withLock { gate = FrameGate() }
        register(device, onFrame)
        running = startDevice(device, 0) == 0
        if !running { unregister?(device, onFrame); frameHandler = nil; self.device = nil }
        return running
    }
    func stop() {
        frameHandler = nil
        guard running, let device else { return }
        running = false
        unregister?(device, onFrame)
        _ = stopDevice?(device)
    }
}

// MARK: Pointer. Held still, with a tiny invisible window under it so that a tap clicks nothing.

final class PointerHold {
    private var held: CGPoint?
    private(set) var corrections = 0
    private var hide: DispatchWorkItem?
    let shield: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.ignoresMouseEvents = false
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.animationBehavior = .none
        return p
    }()

    func hold() {
        guard held == nil else { return }
        hide?.cancel()
        held = CGEvent(source: nil)?.location
        let m = NSEvent.mouseLocation
        shield.setFrameOrigin(NSPoint(x: m.x - 30, y: m.y - 30))
        shield.orderFrontRegardless()
    }
    /// Called for every finger frame: puts the pointer back if it moved. Nothing is switched off
    /// in the system, so there is nothing to repair if the app is closed or crashes.
    func keep() {
        guard let held, let p = CGEvent(source: nil)?.location, hypot(p.x - held.x, p.y - held.y) > 0.5 else { return }
        corrections += 1
        CGWarpMouseCursorPosition(held)
    }
    func release(now: Bool = false) {
        held = nil
        hide?.cancel()
        if now { shield.orderOut(nil); return }
        // Tap-to-click arrives a moment after the finger lifts.
        let w = DispatchWorkItem { [weak self] in self?.shield.orderOut(nil) }
        hide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
}
