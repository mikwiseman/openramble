// probe LABEL TIMES [tree] : reads the front window as Ramble would, and says how long it took. Made-up windows only.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
let words = CommandLine.arguments
guard AXIsProcessTrusted() else { print("NOT TRUSTED"); exit(3) }
guard let app = NSWorkspace.shared.frontmostApplication else { print("NOTHING IN FRONT"); exit(4) }
/// probe names SECONDS : the app's own reader, stopped after so many seconds as the end of a take would.
if words[1] == "names" {
    let clock = ContinuousClock(), asked = clock.now
    func now() -> String { let d = clock.now - asked; return String(format: "%.2f", Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) }
    func tree(_ label: String) {
        let r = WindowReader(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier).read()
        print("   \(label) at \(now()) s: end=\(r.end.rawValue) elements=\(r.elements) page=\(r.sawPage)")
    }
    print("NAMES-OF \(app.bundleIdentifier ?? "?") for \(words[2]) s"); tree("before")
    let target = TargetApplication(bundleIdentifier: app.bundleIdentifier, processIdentifier: app.processIdentifier, localizedName: nil)
    let take = Task {
        for await names in SystemWindowNamesReader().names(in: target, writtenByRamble: []) { print("   names at \(now()) s: \(names.count) \(names.prefix(40).joined(separator: ", "))") }
        print("   over at \(now()) s")
    }
    try await Task.sleep(for: .seconds(Double(words[2]) ?? 8)); take.cancel(); await take.value
    if words.count > 3 { for _ in 1...3 { try await Task.sleep(for: .seconds(2)); tree("after") } }
    exit(0)
}
/// probe frames ATTRIBUTE : where the application says that its lines are, also those below the edge.
if words[1] == "frames" {
    let e = AXUIElementCreateApplication(app.processIdentifier)
    func v(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var f: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &f) == .success ? f : nil }
    func place(_ e: AXUIElement) -> CGRect { var r = CGRect.zero; if let f = v(e, "AXFrame") { AXValueGetValue(f as! AXValue, .cgRect, &r) }; return r }
    AXUIElementSetAttributeValue(e, words[2] as CFString, kCFBooleanTrue); sleep(4)
    if let w = v(e, kAXFocusedWindowAttribute) {
        var lines: [CGRect] = [], todo = [w as! AXUIElement], n = 0
        while let next = todo.popLast(), n < 3000 {
            n += 1; if v(next, kAXRoleAttribute) as? String == kAXStaticTextRole { lines.append(place(next)) }
            todo += ((v(next, kAXChildrenAttribute) as? [AXUIElement]) ?? []).reversed()
        }
        print("FRAMES window=\(place(w as! AXUIElement)) lines=\(lines.count)")
        for i in [0, 5, 10, 15, 20, 25, 30, 100, 500] where i < lines.count { print("   line \(i): \(lines[i])") }
    }
    AXUIElementSetAttributeValue(e, words[2] as CFString, kCFBooleanFalse); exit(0)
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
        func say(_ e: AXUIElement, _ names: [String]) -> String {
            names.compactMap { name in (v(e, name) as? String).flatMap { $0.isEmpty ? nil : "\(name.dropFirst(2))=\"\($0.prefix(70))\"" } }.joined(separator: " ").replacingOccurrences(of: "\n", with: " ")
        }
        func walk(_ e: AXUIElement, _ d: Int, _ inBar: Bool) {
            n += 1; guard n < 4000, d < 60 else { return }
            let r = v(e, kAXRoleAttribute) as? String ?? "?"; roles[r, default: 0] += 1
            if d < 6 || inBar || r == "AXWebArea" {
                print("   " + String(repeating: " ", count: d) + r + " " + say(e, [kAXSubroleAttribute, kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]))
            }
            if r == "AXWebArea" { print("   PAGE title=\(v(e, kAXTitleAttribute) as? String ?? "-") description=\(v(e, kAXDescriptionAttribute) as? String ?? "-") address=\((v(e, kAXURLAttribute) as? URL)?.lastPathComponent ?? "-")") }
            for c in (v(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(c, d + 1, inBar || r == "AXToolbar") }
        }
        var all: CFArray?; AXUIElementCopyAttributeNames(e, &all); print("   ASKS", ((all as? [String]) ?? []).joined(separator: " "))
        walk(e, 0, false); print("   ROLES", roles.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }
}
