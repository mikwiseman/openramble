// Does AppKit push a window together that is larger than the screen, off screen and ordered to the back?
import AppKit
class W: NSWindow {
    var calls: [String] = []
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect {
        let a = super.constrainFrameRect(r, to: s)
        calls.append("  asked \(r) screen \(s.map { "\($0.frame)" } ?? "nil") answer \(a)"); return a
    }
}
let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
print("screens", NSScreen.screens.map { "\($0.frame) visible \($0.visibleFrame)" })
let tall = NSScreen.screens.map(\.frame.height).max()! + 300
for (name, size) in [("fits", NSSize(width: 1080, height: 760)), ("too tall", NSSize(width: 1080, height: tall))] {
    for mask in [NSWindow.StyleMask([.titled, .closable, .resizable, .fullSizeContentView]), [.borderless]] {
        let w = W(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: mask, backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.setContentSize(size); w.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        let before = w.frame; w.calls.append("  -- ordered to the back"); w.orderBack(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        print(name, mask.contains(.titled) ? "titled" : "borderless", "before", before, "after", w.frame, "content", w.contentView!.frame.size, "screen", w.screen as Any); w.calls.forEach { print($0) }
        w.close()
    }
}
