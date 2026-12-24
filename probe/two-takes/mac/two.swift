// Two quick dictations with a window switch between them, in the real Mac app.
// Each text has to land once in the field it was meant for, or be kept, and
// never anywhere else. Every window's whole text is read before and after.
//   two HISTORY.json long.aiff short.aiff
import AppKit
import CoreGraphics
let arguments = CommandLine.arguments
let history = arguments[1], long = arguments[2], short = arguments[3]
let rounds = Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "1")!
let places: [String: CGPoint] = ["quiet": .init(x: 160, y: 150), "one": .init(x: 490, y: 150), "two": .init(x: 820, y: 150), "three": .init(x: 160, y: 400), "gone": .init(x: 490, y: 400), "shell": .init(x: 820, y: 400)]
func now() -> Double { ProcessInfo.processInfo.systemUptime }
func nap(_ s: Double) { usleep(UInt32(s * 1_000_000)) }
func say(_ text: String) { print(text); fflush(stdout) }
func until(_ limit: Double, _ what: () -> Bool) -> Bool {
    let end = now() + limit
    while now() < end { if what() { return true }; nap(0.01) }
    return false
}
func read(_ name: String) -> String { (try? String(contentsOfFile: "/tmp/pads/" + name, encoding: .utf8)) ?? "" }
func front() -> String { read("front") }
func words(_ text: String) -> String {
    text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
}
func contents() -> [String: String] { Dictionary(uniqueKeysWithValues: places.keys.map { ($0, read($0 + ".txt")) }) }
/// Everything History holds, oldest first or newest first: only counted.
func rows() -> [String] {
    guard let data = FileManager.default.contents(atPath: history), let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
    let list = json as? [[String: Any]] ?? (json as? [String: Any])?.values.compactMap { $0 as? [[String: Any]] }.first ?? []
    return list.map { words($0["text"] as? String ?? "") }
}
func click(_ place: CGPoint) {
    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: place, mouseButton: .left)
        // As from a real mouse: nobody holds a modifier. Without this a click
        // after a posted Command V counts as one with Command.
        event?.flags = []
        event?.post(tap: .cghidEventTap)
        nap(0.02)
    }
}
func held() -> String { "0x" + String(CGEventSource.flagsState(.combinedSessionState).rawValue & 0x1f0000, radix: 16) }
/// Every field is empty before a case, so what is in it afterwards came in it.
var cleared = 0
func clear() {
    cleared += 1; try? "\(cleared)".write(toFile: "/tmp/pads/clear", atomically: true, encoding: .utf8)
    if !until(3, { contents().values.allSatisfy(\.isEmpty) }) { say("   not empty: \(contents().filter { !$0.value.isEmpty }.keys)") }
}
func go(_ name: String) {
    if front() == name { return }
    for _ in 0..<3 { click(places[name]!); if until(1.5, { front() == name }) { return } }
    say("   not in front: \(name), there is \(front())")
}
/// Right Option, with the bit that tells it from the left one.
func key(_ down: Bool) {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: down)!
    event.type = .flagsChanged
    event.flags = down ? CGEventFlags(rawValue: 0x80000 | 0x40 | 0x100) : CGEventFlags(rawValue: 0x100)
    event.post(tap: .cghidEventTap)
}
func play(_ sound: String) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); process.arguments = [sound]
    try! process.run(); return process
}
func photo(_ name: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); process.arguments = ["-x", "out/\(name).png"]
    try? process.run(); process.waitUntilExit()
}
func hold(_ sound: String, handsFree: Bool = false, during: (() -> Void)? = nil) -> (pressed: Double, letGo: Double) {
    if handsFree { for _ in 0..<2 { key(true); nap(0.05); key(false); nap(0.08) } } else { key(true) }
    let pressed = now(); nap(0.35)
    let talk = play(sound)
    if let during { nap(1); during() }
    while talk.isRunning { nap(0.01) }
    nap(0.25)
    if handsFree { key(true); nap(0.05) }
    key(false)
    return (pressed, now())
}
func alone(_ sound: String) -> String {
    go("quiet"); nap(0.4)
    let had = rows().count, before = read("quiet.txt")
    _ = hold(sound)
    guard until(90, { rows().count > had }) else { say("THE APP WROTE NOTHING"); photo("nothing"); return "" }
    nap(2)
    return words(String(read("quiet.txt").dropFirst(before.count)))
}
var expected: [String: String] = [:], total = 0, bad = 0, early = 0
func trial(_ name: String, _ first: String, _ second: String, gap: Double = 0, during: String? = nil, then: String? = nil, closes: Bool = false, handsFree: Bool = false, sounds: (String, String)? = nil) {
    let (one, two) = sounds ?? (long, short), board = NSPasteboard.general
    clear()
    board.clearContents(); board.setString("mine", forType: .string)
    go(first); nap(0.5)
    let before = contents(), had = rows().count
    let said = hold(one, during: during.map { place in { go(place) } })
    if gap > 0 { nap(gap) }
    if closes { try? first.write(toFile: "/tmp/pads/close", atomically: true, encoding: .utf8); nap(0.06) }
    if second != during ?? first { go(second) }
    let isEarly = rows().count == had
    let again = hold(two, handsFree: handsFree)
    if let then { go(then) }
    let looked = then ?? second
    let came = until(90) { rows().count >= had + 2 }
    nap(2.5)
    let left = held(), after = contents(), kept = rows(), clip = board.string(forType: .string) ?? "nothing"
    var changed: [String: String] = [:], want: [String: String] = [:]
    for (place, text) in after where text != before[place] { changed[place] = words(String(text.dropFirst(before[place]!.count))) }
    for (place, sound) in [(closes ? nil : first, one), (second, two)] {
        if let place { want[place] = want[place].map { $0 + " " + expected[sound]! } ?? expected[sound]! }
    }
    let bothKept = kept.contains(expected[one]!) && kept.contains(expected[two]!)
    let good = came && changed == want && clip == "mine" && bothKept && front() == looked
    total += 1; bad += good ? 0 : 1; early += isEarly ? 1 : 0
    if !good || total == 1 { photo("\(total)-\(good ? "ok" : "fail")") }
    say("\(good ? "ok  " : "FAIL") \(name) | pressed again \(Int((again.pressed - said.letGo) * 1000)) ms after letting go, \(isEarly ? "first still being written" : "first in History already") | "
        + (changed.isEmpty ? "nothing landed" : changed.map { "\($0.key): \(want[$0.key] == $0.value ? "as meant" : $0.value.debugDescription)" }.sorted().joined(separator: "; "))
        + (closes && bothKept ? " | the first is kept in History" : "") + (bothKept ? "" : " | NOT KEPT \(kept.prefix(2)) \(kept.suffix(2))") + (clip == "mine" ? "" : " | clipboard \(clip.prefix(30))")
        + (front() == looked ? "" : " | in front is \(front()), not \(looked)") + (good ? "" : " | the system says held: \(left)"))
}
/// The first words are on their way into one, and the person, already in
/// another window, presses the key again.
func press(_ wait: Double, whileOneIsWrittenFrom second: String) {
    let board = NSPasteboard.general
    clear(); board.clearContents(); board.setString("mine", forType: .string)
    go("one"); nap(0.5)
    let had = rows().count
    _ = hold(long); go(second)
    guard until(90, { front() == "one" || !read("one.txt").isEmpty }) else { say("FAIL the first words never came"); total += 1; bad += 1; return }
    let forward = now(); nap(wait); let there = front()
    let again = hold(short)
    let came = until(90) { rows().count >= had + 2 }
    nap(2.5)
    let left = held(), clip = board.string(forType: .string) ?? "nothing"
    let changed = contents().filter { !$0.value.isEmpty }.mapValues(words), want = ["one": expected[long]!, second: expected[short]!]
    let good = came && changed == want && clip == "mine" && front() == second
    total += 1; bad += good ? 0 : 1
    if !good { photo("press-\(total)-fail") }
    say("\(good ? "ok  " : "FAIL") pressed \(Int((again.pressed - forward) * 1000)) ms after one came forward, in front then: \(there) | "
        + (changed.isEmpty ? "nothing landed" : changed.map { "\($0.key): \(want[$0.key] == $0.value ? "as meant" : $0.value.debugDescription)" }.sorted().joined(separator: "; "))
        + (clip == "mine" ? "" : " | clipboard \(clip.prefix(30))") + (front() == second ? "" : " | in front is \(front())") + (good ? "" : " | the system says held: \(left)"))
}
for sound in [long, short] { expected[sound] = alone(sound); say("said alone: \(expected[sound]!)") }
guard expected.values.allSatisfy({ !$0.isEmpty }) else { say("bad: the app does not dictate here"); exit(1) }
say("held after them: \(held())")
for second in ["two", "shell"] {
    for wait in [0, 0.1, 0.2, 0.35, 0.5, 0.8] { press(wait, whileOneIsWrittenFrom: second) }
}
for _ in 0..<rounds {
    for gap in [0, 0.15, 0.4, 0.8, 1.5, 2.5] { trial("one, then two after \(gap) s", "one", "two", gap: gap) }
    for gap in [0, 0.4, 1.5] { trial("one, then another app after \(gap) s", "one", "shell", gap: gap) }
    trial("another app, then one", "shell", "one")
    trial("one, then two, then look at three", "one", "two", then: "three")
    trial("one, then two, then back to one", "one", "two", then: "one")
    trial("go to two while saying the first", "one", "two", during: "two")
    trial("go to three while saying the first, then two", "one", "two", during: "three")
    trial("the second one hands-free", "one", "two", handsFree: true)
    trial("both into one", "one", "one")
    trial("a short one, then a long one", "one", "two", sounds: (short, long))
    trial("two short ones", "one", "shell", sounds: (short, short))
}
trial("the first window is closed before its words come", "gone", "two", closes: true)
say("\(total - bad) of \(total) as meant, in \(early) the second one began while the first was still being written; bad: \(bad)")
