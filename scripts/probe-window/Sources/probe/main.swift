// probe LABEL TIMES [tree] : reads the front window as Ramble would, and says how long it took. Made-up windows only.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
let words = CommandLine.arguments
guard AXIsProcessTrusted() else { print("NOT TRUSTED"); exit(3) }
guard let app = NSWorkspace.shared.frontmostApplication else { print("NOTHING IN FRONT"); exit(4) }
/// probe wake ATTRIBUTE : asks the application for the contents of its page, says how soon they come, and takes the wish back.
if words[1] == "wake" {
    let e = AXUIElementCreateApplication(app.processIdentifier), clock = ContinuousClock(), name = words[2] as CFString
    func look() -> (WindowReader.Reading, Double) {
        let a = clock.now; let r = WindowReader(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier).read()
        let d = clock.now - a; return (r, Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
    }
    func say(_ label: String, _ since: ContinuousClock.Instant) -> Int {
        let at = clock.now - since, (r, ms) = look(), letters = r.pieces.reduce(0) { $0 + $1.text.count }
        print("   \(label) at \(Double(at.components.seconds) + Double(at.components.attoseconds) / 1e18) s: end=\(r.end.rawValue) elements=\(r.elements) characters=\(letters) read=\(String(format: "%.1f", ms)) names=\(WindowNames.extract(from: r.pieces).count)")
        return letters
    }
    print("WAKE \(app.bundleIdentifier ?? "?") \(words[2])"); let before = say("before", clock.now)
    let asked = clock.now
    print("   set true:", AXUIElementSetAttributeValue(e, name, kCFBooleanTrue).rawValue)
    var last = before
    while clock.now - asked < .seconds(8) {
        let (r, _) = look(); let letters = r.pieces.reduce(0) { $0 + $1.text.count }
        if letters != last { last = say("changed", asked) }
        usleep(100_000)
    }
    for _ in 1...4 { _ = say("awake", asked); usleep(200_000) }
    let end = clock.now
    print("   set false:", AXUIElementSetAttributeValue(e, name, kCFBooleanFalse).rawValue)
    for _ in 1...3 { sleep(3); _ = say("after", end) }
    exit(0)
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
