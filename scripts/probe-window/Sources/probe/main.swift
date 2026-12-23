// probe LABEL TIMES [tree] : reads the front window as Ramble would, and says how long it took. Made-up windows only.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
let words = CommandLine.arguments
guard AXIsProcessTrusted() else { print("NOT TRUSTED"); exit(3) }
guard let app = NSWorkspace.shared.frontmostApplication else { print("NOTHING IN FRONT"); exit(4) }
if words[1] == "electron" {
    let e = AXUIElementCreateApplication(app.processIdentifier)
    print("AXManualAccessibility:", AXUIElementSetAttributeValue(e, "AXManualAccessibility" as CFString, kCFBooleanTrue).rawValue); exit(0)
}
var read: [Double] = [], picked: [Double] = []
for turn in 1...(Int(words[2]) ?? 5) {
    let clock = ContinuousClock(); var reading = WindowReader.Reading(); var names: [String] = []
    let a = clock.measure { reading = WindowReader(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier).read() }
    let b = clock.measure { names = WindowNames.extract(from: reading.pieces) }
    func ms(_ d: Duration) -> Double { Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000 }
    read.append(ms(a)); picked.append(ms(b))
    print("\(words[1]) turn \(turn) \(app.bundleIdentifier ?? "?") end=\(reading.end.rawValue) elements=\(reading.elements) pieces=\(reading.pieces.count) characters=\(reading.pieces.reduce(0) { $0 + $1.text.count }) read=\(String(format: "%.1f", ms(a))) pick=\(String(format: "%.1f", ms(b))) names=\(names.count)")
    if turn == Int(words[2]) { print("   NAMES", names.joined(separator: ", ")) }
    usleep(200_000)
}
if words.count > 3 {
    let root = AXUIElementCreateApplication(app.processIdentifier)
    func v(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var f: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &f) == .success ? f : nil }
    if let w = v(root, kAXFocusedWindowAttribute) {
        let e = w as! AXUIElement
        print("   WINDOW title=\(v(e, kAXTitleAttribute) as? String ?? "-") identifier=\(v(e, kAXIdentifierAttribute) as? String ?? "-") document=\(v(e, kAXDocumentAttribute) as? String ?? "-") secure=\(IsSecureEventInputEnabled())")
        var roles: [String: Int] = [:]; var n = 0
        func walk(_ e: AXUIElement, _ d: Int) {
            n += 1; guard n < 4000, d < 60 else { return }
            let r = v(e, kAXRoleAttribute) as? String ?? "?"; roles[r, default: 0] += 1
            if d < 7 { print("   " + String(repeating: " ", count: d) + r + " " + (v(e, kAXSubroleAttribute) as? String ?? "") + " " + String(((v(e, kAXTitleAttribute) as? String ?? "") + "|" + (v(e, kAXValueAttribute) as? String ?? "")).prefix(60)).replacingOccurrences(of: "\n", with: " ")) }
            for c in (v(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(c, d + 1) }
        }
        walk(e, 0); print("   ROLES", roles.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }
}
