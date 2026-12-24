// A small app of the test's own, with real text windows. It opens at once on
// a machine where TextEdit and Terminal take ten minutes.
import AppKit

let titles = CommandLine.arguments.dropFirst().isEmpty ? (Bundle.main.object(forInfoDictionaryKey: "PadWindows") as? [String] ?? ["one"]) : Array(CommandLine.arguments.dropFirst())
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let menu = NSMenu(), edit = NSMenuItem()
edit.submenu = NSMenu(title: "Edit")
edit.submenu!.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
menu.addItem(NSMenuItem())
menu.addItem(edit)
app.mainMenu = menu
var windows: [NSWindow] = []
for name in titles {
    let window = NSWindow(contentRect: NSRect(x: 100, y: 300, width: 480, height: 220), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = name
    let scroll = NSTextView.scrollableTextView()
    window.contentView = scroll
    let text = scroll.documentView as! NSTextView
    text.isRichText = false
    window.initialFirstResponder = text
    window.makeFirstResponder(text)
    window.makeKeyAndOrderFront(nil)
    windows.append(window)
}
app.activate(ignoringOtherApps: true)
app.run()
