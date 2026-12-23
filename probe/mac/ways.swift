// Temporary: which way brings an app back to the front, from an app that has no window.
import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func ax(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func element(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}
let wide = AXUIElementCreateSystemWide()
func focusedPid() -> pid_t {
    guard let one = element(ax(wide, kAXFocusedApplicationAttribute)) else { return -1 }
    var pid: pid_t = -1
    AXUIElementGetPid(one, &pid)
    return pid
}
func front() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1 }
func running(_ id: String) -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: id).first }
func sleep(_ ms: Int) { usleep(UInt32(ms) * 1000) }
@discardableResult func shell(_ command: String) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", command]
    process.standardOutput = pipe
    process.standardError = pipe
    try! process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
func windows(_ pid: pid_t) -> [AXUIElement] { (ax(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
func title(_ window: AXUIElement) -> String { (ax(window, kAXTitleAttribute) as? String) ?? "?" }
func until(_ limit: Int, _ what: () -> Bool) -> Double? {
    let began = ContinuousClock.now
    while began.duration(to: .now) < .milliseconds(limit) {
        if what() { let d = began.duration(to: .now).components; return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15 }
        usleep(2000)
    }
    return nil
}

func click(_ window: AXUIElement) {
    var place = CGPoint.zero, size = CGSize.zero
    if let value = ax(window, kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &place) }
    if let value = ax(window, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
    let at = CGPoint(x: place.x + size.width - 24, y: place.y + 8)
    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
}
func lay(_ window: AXUIElement, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
    var place = CGPoint(x: x, y: y), size = CGSize(width: width, height: height)
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &place)!)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
}

func work() {
    let version = ProcessInfo.processInfo.operatingSystemVersionString
    print("macOS \(version), trusted: \(AXIsProcessTrusted()), policy \(app.activationPolicy().rawValue), me \(getpid())")
    shell("printf 'one\\n' > /tmp/one.txt; printf 'two\\n' > /tmp/two.txt; open -a TextEdit /tmp/one.txt; sleep 4; open -a TextEdit /tmp/two.txt; sleep 2")
    guard let textEdit = running("com.apple.TextEdit") else { print("no TextEdit"); exit(1) }
    let pid = textEdit.processIdentifier
    let target = AXUIElementCreateApplication(pid)
    print("TextEdit windows: \(windows(pid).map(title))")
    let fronts: [(String, String, String)] = [
        ("Safari", "com.apple.Safari", "open -a Safari /tmp/page.html"),
        ("Terminal", "com.apple.Terminal", "open -a Terminal"),
        ("Notes", "com.apple.Notes", "open -a Notes"),
        ("Finder", "com.apple.finder", "open /tmp"),
        ("Settings", "com.apple.systempreferences", "open -a 'System Settings'"),
    ]
    shell("echo '<title>Read me</title><h1>Reading</h1><textarea autofocus></textarea>' > /tmp/page.html")
    for (name, _, command) in fronts { print("open \(name): \(shell(command))"); sleep(5000) }
    print(shell("screencapture -x \"${OUT:-/tmp}/opened.png\""))

    let ways: [(String, () -> Void)] = [
        ("activate", { _ = textEdit.activate() }),
        ("activateAllWindows", { _ = textEdit.activate(options: [.activateAllWindows]) }),
        ("AXFrontmost", { AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue) }),
        ("activate+AXFrontmost", {
            _ = textEdit.activate()
            AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }),
    ]
    print("screen: \(NSScreen.main?.frame ?? .zero)")
    for (at, window) in windows(pid).enumerated() { lay(window, Double(at) * 500, 40, 480, 250) }
    for (id, x, y) in [("com.apple.Safari", 0.0, 320.0), ("com.apple.Terminal", 720, 320), ("com.apple.finder", 1000, 40)] {
        if let window = running(id).flatMap({ windows($0.processIdentifier).first }) { lay(window, x, y, 600, 280) }
    }
    sleep(500)
    shell("screencapture -x \"${OUT:-/tmp}/laid.png\"")
    var clicksMissed = 0
    func bringOther(_ id: String, _ command: String) -> pid_t? {
        guard let other = running(id) else { return nil }
        // As a person comes there: a click on its title bar.
        if let window = windows(other.processIdentifier).first(where: { id != "com.apple.finder" || title($0) == "tmp" }) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            sleep(80)
            click(window)
        }
        if until(1200, { front() == other.processIdentifier }) == nil {
            clicksMissed += 1
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(other.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        guard until(3000, { front() == other.processIdentifier && focusedPid() == other.processIdentifier }) != nil else { return nil }
        sleep(250)
        return other.processIdentifier
    }
    func measure(_ scene: String, prepare: () -> Bool, reps: Int = 15, limit: Int = 1500) {
        for (name, way) in ways {
            var times: [Double] = [], missed = 0, notReady = 0, agreed: [Double] = []
            for _ in 0..<reps {
                guard prepare() else { notReady += 1; continue }
                let began = ContinuousClock.now
                way()
                // Both views of "in front": the workspace's and the one of Accessibility.
                var workspace: Double?, both: Double?
                while began.duration(to: .now) < .milliseconds(limit) {
                    let d = began.duration(to: .now).components
                    let ms = Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
                    let isFront = front() == pid
                    if isFront, workspace == nil { workspace = ms }
                    if isFront, focusedPid() == pid { both = ms; break }
                    usleep(2000)
                }
                if let workspace { times.append(workspace) } else { missed += 1 }
                if let both { agreed.append(both) }
            }
            func text(_ all: [Double]) -> String {
                let all = all.sorted()
                return all.isEmpty ? "-" : String(format: "p50 %.0f max %.0f", all[all.count / 2], all.last!)
            }
            print("\(scene) | \(name) | came \(times.count)/\(reps - notReady) (not ready \(notReady)) | in 120 ms \(times.filter { $0 <= 120 }.count) | front \(text(times)) | keys too \(text(agreed)) | clicks that missed so far \(clicksMissed)")
        }
    }
    for (name, id, command) in fronts {
        measure(name) { bringOther(id, command) != nil }
    }
    // The document in the Dock.
    measure("Safari, TextEdit minimised", prepare: {
        for window in windows(pid) { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
        sleep(900)
        return bringOther(fronts[0].1, fronts[0].2) != nil
    }, reps: 3)
    print("after that the windows are minimised: \(windows(pid).map { (ax($0, kAXMinimizedAttribute) as? Bool) ?? false })")
    for window in windows(pid) { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
    sleep(1500)
    measure("Safari, TextEdit hidden", prepare: {
        guard bringOther(fronts[0].1, fronts[0].2) != nil else { return false }
        textEdit.hide(); sleep(500)
        return front() != pid
    }, reps: 3)
    // Safari over the whole screen, in a Space of its own.
    if let safari = running(fronts[0].1), let window = windows(safari.processIdentifier).first {
        let result = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue)
        sleep(3000)
        print("Safari full screen: \(result.rawValue) \(String(describing: ax(window, "AXFullScreen")))")
        shell("screencapture -x \"${OUT:-/tmp}/full.png\"")
        measure("Safari full screen", prepare: {
            guard bringOther(fronts[0].1, "open -a Safari") != nil else { return false }
            sleep(1200)
            return true
        }, reps: 4, limit: 3000)
        shell("open -a Safari"); sleep(1500)
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        sleep(3000)
    }
    // And the document over the whole screen.
    _ = textEdit.activate(); sleep(1000)
    if let window = element(ax(target, kAXFocusedWindowAttribute)) {
        let result = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue)
        sleep(3000)
        print("TextEdit full screen: \(result.rawValue) \(String(describing: ax(window, "AXFullScreen")))")
        measure("Finder, TextEdit full screen", prepare: {
            guard bringOther(fronts[3].1, fronts[3].2) != nil else { return false }
            sleep(1200)
            return true
        }, reps: 4, limit: 3000)
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        sleep(3000)
    }

    // Another window of the same app.
    _ = textEdit.activate(); sleep(800)
    let all = windows(pid)
    if all.count >= 2 {
        for (name, raise) in [
            ("raise", { (w: AXUIElement) in _ = AXUIElementPerformAction(w, kAXRaiseAction as CFString) }),
            ("main", { (w: AXUIElement) in _ = AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue) }),
            ("raise+main", { (w: AXUIElement) in
                _ = AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                _ = AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            }),
        ] {
            var times: [Double] = [], missed = 0
            for turn in 0..<10 {
                let other = all[turn % 2], original = all[1 - turn % 2]
                AXUIElementPerformAction(other, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(other, kAXMainAttribute as CFString, kCFBooleanTrue)
                sleep(300)
                raise(original)
                if let ms = until(1000, { element(ax(target, kAXFocusedWindowAttribute)).map { CFEqual($0, original) } ?? false }) { times.append(ms) } else { missed += 1 }
            }
            times.sort()
            print("other window of TextEdit | \(name) | came \(times.count)/10 | p50 \(times.isEmpty ? -1 : times[times.count / 2]) max \(times.last ?? -1)")
        }
    }
    exit(0)
}
Thread.detachNewThread { work() }
app.run()
