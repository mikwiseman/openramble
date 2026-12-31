import AppKit
import ApplicationServices

/// A hand and an eye for the trial: the real key, and what stands in an app's windows.
let words = CommandLine.arguments
func key(_ down: Bool) {
    let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 54, keyDown: down)!
    event.type = .flagsChanged
    event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10) : []
    event.post(tap: .cghidEventTap)
}
func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &found)
    return found
}
func walk(_ element: AXUIElement, _ depth: Int = 0, _ visit: (AXUIElement, Int) -> Void) {
    visit(element, depth)
    guard depth < 14 else { return }
    for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1, visit) }
}
func windows(_ pid: String) -> [AXUIElement] {
    value(AXUIElementCreateApplication(pid_t(pid)!), kAXWindowsAttribute) as? [AXUIElement] ?? []
}
func said(_ element: AXUIElement) -> String {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { value(element, $0) as? String }
        .filter { !$0.isEmpty }.joined(separator: " | ")
}
switch words[1] {
case "tap": key(true); usleep(90_000); key(false)
case "down": key(true)
case "up": key(false)
case "front": print("in front:", NSWorkspace.shared.frontmostApplication?.localizedName ?? "nobody", "trusted:", AXIsProcessTrusted())
case "see":
    let all = windows(words[2])
    if all.isEmpty { print("  no window") }
    for window in all {
        walk(window) { element, depth in
            let text = said(element)
            if !text.isEmpty { print(String(repeating: "  ", count: depth + 1) + (value(element, kAXRoleAttribute) as? String ?? "?") + ": " + text.prefix(300)) }
        }
    }
case "press":
    var pressed = false
    for window in windows(words[2]) {
        walk(window) { element, _ in
            if !pressed, value(element, kAXRoleAttribute) as? String == kAXButtonRole, said(element).contains(words[3]) {
                pressed = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            }
        }
    }
    print(pressed ? "pressed" : "no such button")
default: exit(64)
}
