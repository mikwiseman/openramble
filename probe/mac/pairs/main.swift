// Temporary: the app's own TextInserter against real windows, from an app without one.
import AppKit
import ApplicationServices
import DictationCore

func ax(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func element(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}
func text(_ value: CFTypeRef?) -> String? { value as? String }
func running(_ id: String) -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: id).first }
func windows(_ pid: pid_t) -> [AXUIElement] { (ax(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
func title(_ window: AXUIElement?) -> String { window.flatMap { text(ax($0, kAXTitleAttribute)) } ?? "-" }
func all(_ role: String, in root: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    if depth > 25 { return [] }
    let own = text(ax(root, kAXRoleAttribute)) == role ? [root] : []
    return own + ((ax(root, kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap { all(role, in: $0, depth: depth + 1) }
}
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
func nap(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
func ms(_ duration: Duration) -> Double { Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15 }

/// A click on the title bar, as a hand makes it.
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
/// Bring a window forward the way a person does; what else was needed is said.
func bring(_ id: String, _ window: AXUIElement?) async {
    guard let app = running(id) else { print("   \(id) is not running"); return }
    func isThere() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        guard let window else { return true }
        return element(ax(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute)).map { CFEqual($0, window) } ?? false
    }
    func wait(_ limit: Int) async -> Bool {
        for _ in 0..<(limit / 20) { if isThere() { return true }; await nap(20) }
        return isThere()
    }
    if let window {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        await nap(100)
        click(window)
        if await wait(1500) { return }
    }
    print("   a click did not bring \(app.localizedName ?? id)")
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if let window { AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue) }
    if await !wait(2000) { print("   and it is not in front at all") }
}
func lay(_ window: AXUIElement?, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
    guard let window else { return }
    var place = CGPoint(x: x, y: y), size = CGSize(width: width, height: height)
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &place)!)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
}

let textEdit = "com.apple.TextEdit", safari = "com.apple.Safari", terminal = "com.apple.Terminal"

/// Everything a person could have typed into, by name.
func contents() -> [String: String] {
    var found: [String: String] = [:]
    for (id, role) in [(textEdit, kAXTextAreaRole), (safari, kAXTextAreaRole)] {
        guard let app = running(id) else { continue }
        for window in windows(app.processIdentifier) {
            for (at, area) in all(role, in: window).enumerated() {
                found["\(app.localizedName ?? id)/\(title(window))/\(at)"] = text(ax(area, kAXValueAttribute)) ?? "?"
            }
        }
    }
    found["Terminal"] = (try? String(contentsOfFile: "/tmp/term.txt", encoding: .utf8)) ?? ""
    return found
}
func looking() -> String {
    guard let app = NSWorkspace.shared.frontmostApplication else { return "-" }
    let window = element(ax(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute))
    return "\(app.localizedName ?? "?")/\(title(window))"
}

@MainActor enum Count { static var faults = 0 }
@MainActor func trial(
    _ name: String, words: String, from: () async -> Void, to: () async -> Void, mustWait: Bool = false, sendIt: Bool = false,
    snapshot: ActiveApplicationSnapshot, inserter: TextInserter
) async {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString("mine", forType: .string)
    await from()
    await nap(700)
    let start = looking()
    let target = snapshot.current()
    _ = await target?.hasOriginalFocus?()
    await to()
    await nap(900)
    let before = contents(), looked = looking()
    let began = ContinuousClock.now
    var outcome = "landed", dispatched: Double = -1
    do {
        let marks = try await inserter.insertReportingMarks(words, into: target)
        if let at = marks.pasteDispatchedAt { dispatched = ms(began.duration(to: at)) }
        if sendIt { do { try await inserter.pressReturn(into: target) } catch { outcome += ", Return not pressed: \(error)" } }
        #if AFTER
        if let lookedAt = marks.lookedAt { await inserter.goBack(to: lookedAt, from: target) }
        #endif
    } catch { outcome = "waits (\(error))" }
    let took = ms(began.duration(to: .now))
    await nap(900)
    let after = contents(), now = looking()
    let changed = after.filter { before[$0.key] != $0.value }.map { "\($0.key) = \($0.value.debugDescription)" }
    let mine = board.string(forType: .string) == "mine"
    print("\(name) | from \(start) | looking at \(looked) | \(outcome) | changed: \(changed) | clipboard \(mine ? "back" : "LOST") | now \(now)\(now == looked ? " (as before)" : "") | paste after \(Int(dispatched)) ms, all \(Int(took)) ms")
    if !mine { Count.faults += 1 }
    if mustWait, !changed.isEmpty { Count.faults += 1 }
}

@MainActor func work() async {
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), trusted: \(AXIsProcessTrusted())")
    let snapshot = ActiveApplicationSnapshot()
    let inserter = TextInserter()
    shell("""
    pkill -x TextEdit Safari Terminal; sleep 1
    printf '' > /tmp/one.txt; printf '' > /tmp/two.txt; printf '' > /tmp/term.txt
    echo '<title>Read me</title><h1>Reading</h1><textarea id=a autofocus></textarea><p><textarea id=b></textarea>' > /tmp/page.html
    echo '<title>Second</title><h1>Second page</h1><textarea id=c autofocus></textarea>' > /tmp/second.html
    printf '#!/bin/bash\\nclear; exec cat > /tmp/term.txt\\n' > /tmp/listen.command; chmod +x /tmp/listen.command
    """)
    shell("open -a TextEdit /tmp/two.txt; sleep 4; open -a TextEdit /tmp/one.txt; open -a Safari /tmp/page.html; sleep 6; open /tmp/listen.command; sleep 4; open -a Notes; sleep 4; open -a 'System Settings'; sleep 3; open /tmp; sleep 1")
    shell("screencapture -x \"${OUT:-/tmp}/pairs.png\"")
    print("at the start: \(contents())")

    func window(_ id: String, _ part: String) -> AXUIElement? {
        running(id).flatMap { app in windows(app.processIdentifier).first { part.isEmpty || title($0).contains(part) } }
    }
    func show(_ id: String, _ part: String) async {
        guard let window = window(id, part) else { print("   no window \(part) in \(id)"); return }
        await bring(id, window)
    }
    func area(_ at: Int) {
        guard let window = window(safari, "Read me") else { return }
        let areas = all(kAXTextAreaRole, in: window)
        if at < areas.count { AXUIElementSetAttributeValue(areas[at], kAXFocusedAttribute as CFString, kCFBooleanTrue) }
    }
    print("screen: \(NSScreen.main?.frame ?? .zero)")
    lay(window(textEdit, "one"), 0, 40, 480, 250)
    lay(window(textEdit, "two"), 500, 40, 480, 250)
    lay(window(safari, "Read me"), 0, 320, 700, 400)
    lay(window(terminal, ""), 720, 320, 400, 200)
    lay(window("com.apple.finder", "tmp"), 1000, 40, 500, 250)
    await nap(500)
    for id in [textEdit, safari, terminal, "com.apple.Notes", "com.apple.finder", "com.apple.systempreferences"] {
        print("windows of \(id): \(running(id).map { windows($0.processIdentifier).map(title) } ?? [])")
    }
    shell("screencapture -x \"${OUT:-/tmp}/laid.png\"")
    let one: () async -> Void = { await show(textEdit, "one") }
    let two: () async -> Void = { await show(textEdit, "two") }
    let page: () async -> Void = { await show(safari, "Read me"); await nap(300); area(0) }
    let shellWindow: () async -> Void = { await show(terminal, "") }
    let finder: () async -> Void = { await show("com.apple.finder", "tmp") }
    var count = 0
    func go(_ name: String, _ from: () async -> Void, _ to: () async -> Void, mustWait: Bool = false, sendIt: Bool = false) async {
        count += 1
        await trial(name, words: "words\(count) ", from: from, to: to, mustWait: mustWait, sendIt: sendIt, snapshot: snapshot, inserter: inserter)
    }
    for round in 1...3 {
        print("round \(round)")
        await go("TextEdit, nothing moved", one, {})
        await go("TextEdit > Safari", one, page)
        await go("TextEdit > Terminal", one, shellWindow)
        await go("TextEdit > Notes", one, { await show("com.apple.Notes", "") })
        await go("TextEdit > Finder", one, finder)
        await go("TextEdit > Settings", one, { await show("com.apple.systempreferences", "") })
        await go("TextEdit one > TextEdit two", one, two)
        await go("TextEdit two > TextEdit one", two, one)
        await go("Safari first field > Safari second field", page, { area(1) })
        await go("Safari > TextEdit", page, one)
        await go("Terminal > Safari", shellWindow, page, sendIt: true)
        await go("TextEdit > Safari, Send it", one, page, sendIt: true)
    }
    if let app = running(textEdit) {
        await go("TextEdit in the Dock > Safari", one, {
            if let one = window(textEdit, "one") { AXUIElementSetAttributeValue(one, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
            await nap(1000)
            await page()
        })
        if let one = window(textEdit, "one") { AXUIElementSetAttributeValue(one, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        await nap(1000)
        await go("TextEdit hidden > Safari", one, { app.hide(); await page() })
    }
    if let window = window(safari, "Read me") {
        await go("TextEdit > Safari over the whole screen", one, {
            await page()
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue)
            await nap(3000)
        })
        await nap(1500)
        await page()
        await nap(1500)
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        await nap(3000)
    }
    await go("Safari > another tab of it", page, { shell("open -a Safari /tmp/second.html"); await nap(2500) })
    shell("screencapture -x \"${OUT:-/tmp}/pairs-end.png\"")
    // How long until the paste goes out when nothing has moved.
    await one()
    await nap(700)
    var times: [Double] = []
    for _ in 0..<30 {
        let target = snapshot.current()
        _ = await target?.hasOriginalFocus?()
        let began = ContinuousClock.now
        if let marks = try? await inserter.insertReportingMarks(".", into: target), let at = marks.pasteDispatchedAt {
            times.append(ms(began.duration(to: at)))
        }
        await nap(60)
    }
    times.sort()
    print("nothing moved, until the paste: \(times.count)/30, p50 \(times.isEmpty ? -1 : times[times.count / 2]) ms, max \(times.last ?? -1) ms")
    // Closed or gone: the words have to wait.
    await go("TextEdit two, closed > Safari", two, {
        shell("osascript -e 'tell application \"TextEdit\" to close (every document whose name contains \"two\") saving no'")
        await page()
    }, mustWait: true)
    await go("TextEdit, quit > Safari", one, { running(textEdit)?.forceTerminate(); await nap(500); await page() }, mustWait: true)
    print("faults: \(Count.faults)")
    exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
NSApplication.shared.setActivationPolicy(.accessory)
Task { @MainActor in await work() }
NSApplication.shared.run()
// Second run: with the pause that main has.
