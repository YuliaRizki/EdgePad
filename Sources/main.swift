import AppKit
import ServiceManagement

let args = CommandLine.arguments
func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

if args.contains("--self-test") { exit(runSelfTest() ? 0 : 1) }
if let path = value(after: "--preview") {
    _ = NSApplication.shared
    exit(Overlay.preview(to: path) ? 0 : 1)
}
if let path = value(after: "--preview-help") {
    _ = NSApplication.shared
    let v = HelpView(frame: NSRect(origin: .zero, size: HelpView.size))
    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    exit(0)
}
if let path = value(after: "--icon") {
    _ = NSApplication.shared
    exit(drawIcon(to: path, pixels: Int(value(after: "--pixels") ?? "1024") ?? 1024) ? 0 : 1)
}

if args.contains("--open-at-login") {
    do { try SMAppService.mainApp.register() } catch { print("error: \(error)") }
    print("open at login:", SMAppService.mainApp.status == .enabled ? "on" : "not on (\(SMAppService.mainApp.status.rawValue))")
    exit(SMAppService.mainApp.status == .enabled ? 0 : 1)
}

let diagnose = value(after: "--diagnose")
if diagnose == nil, let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) {
    exit(0)      // already open
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
if let diagnose { Diagnose.run(delegate, file: diagnose, plan: value(after: "--plan") ?? "") }
app.run()
