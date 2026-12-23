# Puts eyes into testStartAnswersInFrontOfTheGrownReeds. Never to be committed to main.
import sys
f='apps/macos/OpenRambleTests/HistoryCommandTests.swift'; s=open(f).read()
def put(a,b):
    global s
    assert s.count(a)==1,(s.count(a),a); s=s.replace(a,b)
put("""    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
""","""    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        let own = super.constrainFrameRect(frameRect, to: screen)
        print("PROBE asked \\(frameRect) screen \\(screen.map { "\\($0.frame)" } ?? "none"), AppKit answers \\(own)")
        switch ProcessInfo.processInfo.environment["WIN"] {
        case "appkit": return own
        case "small": return NSRect(x: frameRect.minX, y: frameRect.minY, width: min(frameRect.width, 1024), height: min(frameRect.height, 740))
        default: return frameRect
        }
    }
""")
put("""        XCTAssertEqual(window.contentView?.frame.size, size, "on \\(NSScreen.screens.map(\\.frame))")
""","""        print("PROBE content \\(window.contentView?.frame.size ?? .zero) wanted \\(size), window \\(window.frame), screens \\(NSScreen.screens.map(\\.frame))")
""")
put("""        try click(at: NSPoint(x: 262, y: 760 - 491), in: window)
        try await waitUntil({ model.page == .home }, "a click on Start goes on")
""","""        let born = ProcessInfo.processInfo.systemUptime
        func t() -> String { String(format: "%.2f s", ProcessInfo.processInfo.systemUptime - born) }
        func dark() -> String {
            guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return "?" }
            view.cacheDisplay(in: view.bounds, to: picture)
            let k = CGFloat(picture.pixelsHigh) / view.bounds.height
            return picture.colorAt(x: Int(262 * k), y: Int(491 * k)).map { String(format: "%.2f", $0.usingColorSpace(.sRGB)?.brightnessComponent ?? -1) } ?? "none"
        }
        let extra = Double(ProcessInfo.processInfo.environment["EXTRA"] ?? "0") ?? 0
        let looks = ProcessInfo.processInfo.environment["LOOK"] != nil
        if looks { print("PROBE \\(t()) brightness where Start is: \\(dark())") }
        while ProcessInfo.processInfo.systemUptime - born < extra { try await Task.sleep(for: .milliseconds(20)) }
        if looks { print("PROBE \\(t()) brightness where Start is: \\(dark())") }
        print("PROBE \\(t()) click")
        try click(at: NSPoint(x: 262, y: 760 - 491), in: window)
        print("PROBE \\(t()) click has been read, page \\(model.page)")
        var turns = 0
        while model.page != .home, ProcessInfo.processInfo.systemUptime - born < extra + 12 { try await Task.sleep(for: .milliseconds(5)); turns += 1 }
        print("PROBE \\(t()) page \\(model.page) after \\(turns) turns")
        try await waitUntil({ model.page == .home }, "a click on Start goes on")
""")
open(f,'w').write(s)
