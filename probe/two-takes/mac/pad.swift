// A small app of the test's own: windows with one text field each. What stands
// in them, and which one has the keyboard, goes to files.
import AppKit
let folder = "/tmp/pads"
func write(_ text: String, _ name: String) { try? text.write(toFile: "\(folder)/\(name)", atomically: true, encoding: .utf8) }
final class Watch: NSObject, NSWindowDelegate, NSTextViewDelegate {
    func windowDidBecomeKey(_ note: Notification) { write((note.object as! NSWindow).title, "front") }
    func textDidChange(_ note: Notification) {
        let view = note.object as! NSTextView
        write(view.string, view.window!.title + ".txt")
    }
}
let app = NSApplication.shared, watch = Watch()
app.setActivationPolicy(.regular)
let menu = NSMenu(), edit = NSMenuItem()
edit.submenu = NSMenu(title: "Edit")
edit.submenu!.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
menu.addItem(NSMenuItem()); menu.addItem(edit); app.mainMenu = menu
var windows: [NSWindow] = []
for one in Bundle.main.object(forInfoDictionaryKey: "PadWindows") as! [String] {
    let part = one.split(separator: " "), top = NSScreen.screens[0].frame.height
    let left = CGFloat(Double(part[1])!), below = CGFloat(Double(part[2])!)
    let window = NSWindow(contentRect: NSRect(x: left, y: top - below - 190, width: 300, height: 190), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = String(part[0]); window.delegate = watch
    let scroll = NSTextView.scrollableTextView(), text = scroll.documentView as! NSTextView
    window.contentView = scroll
    text.isRichText = false; text.delegate = watch
    text.isAutomaticSpellingCorrectionEnabled = false; text.isAutomaticTextReplacementEnabled = false
    window.initialFirstResponder = text; window.makeFirstResponder(text); window.makeKeyAndOrderFront(nil)
    write("", window.title + ".txt")
    windows.append(window)
}
// A new number in "clear" empties every field. A name in "close" closes that
// window, as a person would.
var cleared = ""
Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
    if let now = try? String(contentsOfFile: folder + "/clear", encoding: .utf8), now != cleared {
        cleared = now
        for window in windows { ((window.contentView as! NSScrollView).documentView as! NSTextView).string = ""; write("", window.title + ".txt") }
    }
    guard let name = try? String(contentsOfFile: folder + "/close", encoding: .utf8), let window = windows.first(where: { $0.title == name }) else { return }
    try? FileManager.default.removeItem(atPath: folder + "/close"); window.close()
}
app.activate(ignoringOtherApps: true)
app.run()
