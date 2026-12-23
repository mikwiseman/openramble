import DictationCore
import Observation
import os
import XCTest
@testable import OpenRamble

/// The list of dictations is one file, saved after every change and read at
/// every start. Both cost what changed, not all that is there, and the list
/// and the file stay what they always were: `Plain` is the old, simple way.
@MainActor
final class StaysFastStoreTests: XCTestCase {
    private var root: URL!
    private var index: URL { root.appending(path: "takes.json") }
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUp() async throws {
        root = URL.temporaryDirectory.appending(path: "fast-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? diskIsFull(false)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - The old, simple way

    private struct Plain {
        var takes: [Take] = []

        mutating func insert(_ take: Take) {
            takes.append(take)
            takes.sort { $0.recordedAt < $1.recordedAt }
        }

        mutating func update(_ take: Take) {
            guard let place = takes.firstIndex(where: { $0.id == take.id }) else { return }
            var take = take
            if take.text != takes[place].text, take.shapedText == takes[place].shapedText {
                take.shapedText = nil
                take.shapeRecipeID = nil
            }
            takes[place] = take
        }

        mutating func delete(_ id: Take.ID) {
            guard let place = takes.firstIndex(where: { $0.id == id }) else { return }
            takes.remove(at: place)
        }

        mutating func prune(before cutoff: Date) {
            takes.removeAll { $0.state != .writing && $0.pendingContinuation == nil && $0.agesFrom < cutoff }
        }

        func file() throws -> Data { try JSONEncoder.takes.encode(takes) }

        private struct Readable: Decodable {
            let take: Take?
            init(from decoder: any Decoder) throws { take = try? Take(from: decoder) }
        }

        /// What a file says, and whether all of it could be read.
        static func read(_ file: Data) -> (plain: Plain, whole: Bool) {
            let whole = try? JSONDecoder.takes.decode([Take].self, from: file)
            let some = (try? JSONDecoder.takes.decode([Readable].self, from: file))?.compactMap(\.take)
            return (Plain(takes: (whole ?? some ?? []).sorted { $0.recordedAt < $1.recordedAt }), whole != nil)
        }
    }

    // MARK: - Made-up dictations

    private static let texts = [
        "Hello there.", "", "Съешь ещё этих мягких булок", "He said \"no\" / \\ and \\\"", "👩‍👩‍👧 🇮🇱 é e\u{301}",
        "a\nb\tc\r\u{0}\u{1}\u{1F}\u{7F}\u{2028}", "[{\"id\": 1}], ]}{[ \\", "שלום", "https://openramble.org/a?b=1&c=<d>",
    ]

    /// Every state, every text, and each optional part with and without the
    /// others. Dates come in fractions, and some are the same.
    private func made(_ number: Int, at seconds: Double? = nil) -> Take {
        let states: [Take.State] = [.written, .writing, .silent, .failed("no \"sound\" / нет"), .failed("")]
        var take = Take(
            recordedAt: start.addingTimeInterval(seconds ?? Double(number / 2) + 0.25), duration: Double(number) / 3,
            text: Self.texts[number % Self.texts.count], state: states[number % states.count],
            source: number % 3 == 0 ? .file : .microphone
        )
        func has(_ part: Int) -> Bool { number % 7 == 6 || (number >> part) & 1 == 1 }
        if has(0) { take.audioFileName = "\(take.id.uuidString).wav" }
        if has(1) { take.writtenIn = 0.1 + Double(number) }
        if has(2) { take.speakerSegments = [DiarizationSegment(start: 0, end: 1.7, speakerID: "S/1")] }
        if has(3) {
            take.pendingContinuation = Take.PendingContinuation(
                audioFileName: "part-\(number).wav", baseText: take.text, baseDuration: 2, voiceLockDeviceKey: nil
            )
        }
        if has(4) {
            take.shapedText = "- \(take.text)"
            take.shapeRecipeID = "bullets"
        }
        if has(5) {
            take.countsFrom = .distantFuture
            take.fromWatch = true
        }
        if has(1), has(4) {
            take.voiceLockDeviceKey = "built-in"
            take.voiceLockSuppressed = false
            take.voiceLockPartialFiltered = true
        }
        if has(2), has(3) {
            take.rambleID = UUID()
            take.lastAppendedAt = take.recordedAt.addingTimeInterval(30)
            take.segments = [RambleSegment(index: 0, createdAt: take.recordedAt, duration: 1.5, transcript: take.text)]
            take.momentFlags = [MomentFlag(offsetSeconds: 0.5, label: "да / \"yes\"", createdAt: take.recordedAt)]
            take.manualNotes = [ManualNoteBullet(text: "A note", offsetSeconds: 1)]
            take.fromKeyboard = true
        }
        return take
    }

    private func opened(with takes: [Take]) throws -> TakeStore {
        try JSONEncoder.takes.encode(takes).write(to: index)
        return TakeStore(root: root)
    }

    /// What is there can be read, and nothing can be saved.
    private func diskIsFull(_ full: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: full ? 0o500 : 0o700], ofItemAtPath: root.path)
    }

    /// Another number after every save, for a save puts a new file in place.
    private func fileNumber(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
    }

    // MARK: - Saving

    func testOnlyTheDictationThatChangedIsEncodedAgain() throws {
        let store = try opened(with: (0..<200).map { made($0) })
        func encoded(_ change: () throws -> Void) rethrows -> Int {
            Drawn.startOver()
            try change()
            return Drawn.counts["take encoded"] ?? 0
        }
        func changed(_ place: Int) -> Take {
            var take = store.takes[place]
            take.text += " and more"
            return take
        }
        XCTAssertEqual(encoded { store.update(changed(70)) }, 1)
        XCTAssertEqual(encoded { store.insert(made(1, at: 5_000)) }, 1)
        XCTAssertEqual(encoded { store.insert(made(2, at: 3)) }, 1, "an older one")
        XCTAssertEqual(encoded { store.update([changed(3), changed(4), changed(5)]) }, 3)
        XCTAssertEqual(try encoded { try store.commitContinuation(changed(9)) }, 1)
        XCTAssertEqual(try encoded { try store.commitContinuation(changed(9), separating: made(3, at: 50)) }, 2)
        XCTAssertEqual(encoded { store.delete(store.takes[100].id) }, 0)
        XCTAssertEqual(encoded { store.delete(Set(store.takes[20..<30].map(\.id))) }, 0)
        XCTAssertEqual(encoded { store.prune(olderThan: 10, now: start.addingTimeInterval(40)) }, 0)
        XCTAssertEqual(try LocalFile.read(index), try JSONEncoder.takes.encode(store.takes))
    }

    /// Any row of changes, with the app closed now and then, leaves the list
    /// and every byte of the file as the old way did.
    func testTheListAndTheFileAreWhatTheyAlwaysWere() throws {
        var luck = Library.Luck(seed: 5)
        func some(_ count: Int) -> Int { Int(luck.next() % UInt64(count)) }
        var plain = Plain()
        var store = TakeStore(root: root)
        var number = 0
        func new() -> Take {
            number += 1
            return made(number, at: some(3) == 0 ? Double(some(40)) : Double(number / 3))
        }
        func edited() -> Take? {
            guard !plain.takes.isEmpty else { return nil }
            var take = plain.takes[some(plain.takes.count)]
            switch some(5) {
            case 0: take.state = .written
            case 1: take.shapedText = "Shaped \(number)"
            case 2: break
            // Another date moves it with the next one that comes, not before.
            case 3: take = Take(id: take.id, recordedAt: start.addingTimeInterval(Double(some(40))), duration: 1, text: "Moved")
            default: take.text = Self.texts[some(Self.texts.count)] + " \(number)"
            }
            return take
        }
        for step in 0..<400 {
            switch some(12) {
            case 0...3:
                let take = new()
                store.insert(take)
                plain.insert(take)
            case 4:
                let more = (0..<some(5)).map { _ in new() }
                store.insert(more)
                for take in more { plain.insert(take) }
            case 5, 6:
                guard let take = edited() else { continue }
                store.update(take)
                plain.update(take)
            case 7:
                let changed = (0..<4).compactMap { _ in edited() }
                store.update(changed)
                for take in changed { plain.update(take) }
            case 8:
                guard let take = edited() else { continue }
                store.delete(take.id)
                plain.delete(take.id)
            case 9:
                let gone = Set((0..<3).compactMap { _ in edited()?.id })
                store.delete(gone)
                for id in gone { plain.delete(id) }
            case 10:
                guard var take = edited() else { continue }
                take.pendingContinuation = nil
                let part = some(2) == 0 ? new() : nil
                try store.commitContinuation(take, separating: part)
                plain.update(take)
                if let part { plain.insert(part) }
            default:
                if step % 5 == 0 {
                    let cutoff = start.addingTimeInterval(Double(number / 6))
                    store.prune(olderThan: 60, now: cutoff.addingTimeInterval(60))
                    plain.prune(before: cutoff)
                }
                guard let file = try? LocalFile.read(index) else { continue }
                store = TakeStore(root: root)
                plain = Plain.read(file).plain
                guard store.takes == plain.takes else { return XCTFail("the list opens differently after step \(step)") }
                // The file is in order again with the next save, not before.
                let take = new()
                store.insert(take)
                plain.insert(take)
            }
            guard store.takes == plain.takes else { return XCTFail("the list differs after step \(step)") }
            guard plain.takes.allSatisfy({ store.take($0.id) == $0 }), store.take(UUID()) == nil else {
                return XCTFail("a dictation is not found after step \(step)")
            }
            if !plain.takes.isEmpty, try LocalFile.read(index) != plain.file() {
                return XCTFail("the file differs after step \(step)")
            }
        }
        XCTAssertGreaterThan(plain.takes.count, 20)
        store.deleteAll()
        XCTAssertEqual(try LocalFile.read(index), Data("[]".utf8))
    }

    /// A newer version wrote what this one does not know. It stays until that
    /// dictation itself is changed here.
    func testWhatIsNotTouchedStaysLetterForLetter() throws {
        let first = made(4), second = made(5, at: 90)
        let known = String(decoding: try JSONEncoder.takes.encode(first), as: UTF8.self)
        let unknown = #"{ "aNewThing" : { "list" : [ 1, "]}\"" , {} ] },"#
        let newer: String = unknown + "\n  " + String(known.dropFirst())
        let other = String(decoding: try JSONEncoder.takes.encode(second), as: UTF8.self)
        try Data("[\n  \(newer) ,\n  \(other)\n]\n".utf8).write(to: index)

        let store = TakeStore(root: root)
        XCTAssertEqual(store.takes.map(\.id), [first.id, second.id])
        var changed = try XCTUnwrap(store.take(second.id))
        changed.text = "Changed"
        store.update(changed)
        XCTAssertTrue(String(decoding: try LocalFile.read(index), as: UTF8.self).contains(newer))
        XCTAssertEqual(TakeStore(root: root).takes, store.takes)

        var itself = try XCTUnwrap(store.take(first.id))
        itself.text = "Changed too"
        store.update(itself)
        XCTAssertEqual(try LocalFile.read(index), try JSONEncoder.takes.encode(store.takes))
    }

    // MARK: - Several at once

    func testSeveralAtOnceAreOneSaveWithTheSameResult() throws {
        let one = TakeStore(root: root.appending(path: "one", directoryHint: .isDirectory))
        let all = TakeStore(root: root.appending(path: "all", directoryHint: .isDirectory))
        let oneList = one.root.appending(path: "takes.json"), allList = all.root.appending(path: "takes.json")
        var changes = 0
        all.onChange = { changes += 1 }
        func same(_ what: String) throws {
            XCTAssertEqual(all.takes, one.takes, what)
            XCTAssertEqual(try LocalFile.read(allList), try LocalFile.read(oneList), what)
            XCTAssertEqual(changes, 1, what)
            changes = 0
        }

        // Out of order, and with dates that are the same.
        let takes = (0..<40).map { made($0, at: Double(($0 * 7) % 13)) }
        for take in takes { one.insert(take) }
        all.insert(takes)
        try same("insert")

        var changed: [Take] = takes.indices.filter { $0 % 3 == 0 }.map { takes[$0] }
        for place in changed.indices { changed[place].text += " more" }
        // The same one twice: the last word counts.
        changed.append(changed[2])
        changed[changed.count - 1].shapedText = "Shaped"
        for take in changed { one.update(take) }
        all.update(changed)
        try same("update")

        let gone = Set(takes.indices.filter { $0 % 4 == 1 }.map { takes[$0].id })
        for store in [one, all] {
            for take in takes {
                if let name = take.audioFileName { try Data([1]).write(to: store.audioFolder.appending(path: name)) }
                store.setTimes([TimedWord(text: "a", start: 0, end: 1)], for: take.id)
            }
            // A damaged list set aside earlier holds the same words.
            try JSONEncoder.takes.encode(takes).write(to: store.root.appending(path: "takes-unreadable-1.json"))
        }
        for id in gone { one.delete(id) }
        all.delete(gone.union([UUID()]))
        try same("delete")
        for (kept, expected) in [(all.audioFolder, one.audioFolder), (all.timesFolder, one.timesFolder)] {
            XCTAssertEqual(
                Set(try FileManager.default.contentsOfDirectory(atPath: kept.path)),
                Set(try FileManager.default.contentsOfDirectory(atPath: expected.path))
            )
        }
        let aside = String(decoding: try LocalFile.read(all.root.appending(path: "takes-unreadable-1.json")), as: UTF8.self)
        XCTAssertFalse(gone.contains { aside.contains($0.uuidString) }, "nor in the list set aside")
        XCTAssertTrue(all.takes.allSatisfy { aside.contains($0.id.uuidString) })

        let file = try fileNumber(allList)
        all.insert([])
        all.update([])
        all.delete([])
        all.update([made(1)])
        all.delete([UUID()])
        XCTAssertEqual(changes, 0, "nothing to do is nothing done")
        XCTAssertEqual(try fileNumber(allList), file)
    }

    // MARK: - Nothing new

    func testAnUpdateWithNothingNewIsNeitherSavedNorDrawn() throws {
        let store = try opened(with: (0..<9).map { made($0) })
        let file = try fileNumber(index)
        var changes = 0
        store.onChange = { changes += 1 }
        let drawn = OSAllocatedUnfairLock(initialState: 0)
        let id = store.takes[4].id
        withObservationTracking { _ = store.take(id) } onChange: { drawn.withLock { $0 += 1 } }

        store.update(store.takes[4])
        store.update(store.takes)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(drawn.withLock { $0 }, 0)
        XCTAssertEqual(try fileNumber(index), file)

        var changed = store.takes[4]
        changed.text = "Caf\u{E9}"
        store.update(changed)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(drawn.withLock { $0 }, 1, "a page that shows one dictation hears of its change")

        // Swift takes both for the same text. The letters are others.
        changed.text = "Cafe\u{301}"
        XCTAssertEqual(store.takes[4], changed)
        store.update(changed)
        XCTAssertEqual(TakeStore(root: root).take(id)?.text.unicodeScalars.count, 5)
    }

    /// A save that failed is tried again with the same dictation: the watch
    /// and the keyboard wait for it before they let go of theirs.
    func testTheSameDictationAgainSavesWhatCouldNotBeSaved() throws {
        let store = try opened(with: [made(0), made(1)])
        let before = store.takes
        var changes = 0
        store.onChange = { changes += 1 }
        let new = made(2, at: 70)
        try diskIsFull(true)
        store.insert(new)
        XCTAssertNotNil(store.saveFailure)
        store.update(new)
        XCTAssertNotNil(store.saveFailure)
        XCTAssertEqual(changes, 2)

        var merged = before[0]
        merged.text = "Merged"
        XCTAssertThrowsError(try store.commitContinuation(merged, separating: made(3)))
        XCTAssertEqual(store.takes, before + [new], "nothing is shown that is not on the disk")
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(TakeStore(root: root).takes, before)

        try diskIsFull(false)
        store.update(new)
        XCTAssertNil(store.saveFailure)
        XCTAssertEqual(try LocalFile.read(index), try JSONEncoder.takes.encode(before + [new]))
    }

    func testTheSameDictationAgainReadsAListThatWasLocked() throws {
        _ = try opened(with: [made(0), made(1)])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: index.path)
        let store = TakeStore(root: root)
        let new = [made(2, at: 70), made(3, at: 71)]
        store.insert(new)
        XCTAssertTrue(store.isUnread)
        XCTAssertNotNil(store.saveFailure)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        store.update(new[0])
        XCTAssertNil(store.saveFailure)
        XCTAssertEqual(store.takes.count, 4)
        XCTAssertEqual(TakeStore(root: root).takes.map(\.id), store.takes.map(\.id))
    }

    /// A length that is no number has no JSON.
    func testADictationThatCannotBeEncodedIsReportedAndHoldsUpNothingAfterIt() throws {
        let store = try opened(with: [made(0)])
        let file = try LocalFile.read(index)
        let odd = Take(recordedAt: start.addingTimeInterval(9), duration: .nan)
        store.insert(odd)
        XCTAssertNotNil(store.saveFailure)
        XCTAssertEqual(try LocalFile.read(index), file)
        store.insert(made(1, at: 10))
        XCTAssertNotNil(store.saveFailure, "still")
        store.delete(odd.id)
        XCTAssertNil(store.saveFailure)
        XCTAssertEqual(TakeStore(root: root).takes.count, 2)
    }

    // MARK: - Opening

    func testEveryFileOpensAsItAlwaysDid() throws {
        for (name, file) in try files() {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let index = folder.appending(path: "takes.json")
            try file.write(to: index)
            let (plain, whole) = Plain.read(file)

            let store = TakeStore(root: folder)
            XCTAssertTrue(store.takes == plain.takes, name)
            for take in plain.takes {
                XCTAssertTrue(store.take(take.id) == plain.takes.first { $0.id == take.id }, name)
            }
            XCTAssertFalse(store.isUnread, name)
            XCTAssertEqual(store.saveFailure == nil, whole, name)
            let aside = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("takes-unreadable-") }
            XCTAssertEqual(aside.count, whole ? 0 : 1, name)
            if let copy = aside.first { XCTAssertEqual(try LocalFile.read(folder.appending(path: copy)), file, name) }
            XCTAssertEqual(try LocalFile.read(index), whole ? file : try plain.file(), name)

            // What is saved next holds all of it.
            store.insert(made(1, at: 9_000))
            XCTAssertNil(store.saveFailure, name)
            let again = Plain.read(try LocalFile.read(index))
            XCTAssertTrue(again.whole, name)
            XCTAssertEqual(again.plain.takes.count, plain.takes.count + 1, name)
            XCTAssertTrue(Array(again.plain.takes.dropLast()) == plain.takes, name)
        }
    }

    /// The first one with an id is the one that every change means.
    func testAnIDThatIsThereTwiceIsTakenAsItAlwaysWas() throws {
        var plain = Plain(takes: (0..<8).map { made($0) })
        let id = plain.takes[2].id
        for second in [3.0, 0] {
            plain.insert(Take(id: id, recordedAt: start.addingTimeInterval(second), duration: 1, text: "At \(second)", state: .written))
        }
        let store = try opened(with: plain.takes)
        plain = Plain.read(try LocalFile.read(index)).plain
        func same(_ what: String) throws {
            XCTAssertTrue(store.takes == plain.takes, what)
            XCTAssertTrue(store.take(id) == plain.takes.first { $0.id == id }, what)
            XCTAssertEqual(try LocalFile.read(index), try plain.file(), what)
        }
        try same("opened")
        for round in 1...4 {
            if var take = store.take(id) {
                take.text = "Round \(round)"
                store.update(take)
                plain.update(take)
                try same("changed \(round)")
            }
            store.delete(id)
            plain.delete(id)
            try same("deleted \(round)")
        }
        XCTAssertNil(store.take(id))
        XCTAssertEqual(store.takes.count, 7)
    }

    private func files() throws -> [(name: String, file: Data)] {
        var files: [(name: String, file: Data)] = []
        func add(_ name: String, _ file: Data) { files.append((name, file)) }
        func add(_ name: String, _ text: String) { add(name, Data(text.utf8)) }

        let takes = (0..<30).map { made($0) }
        let long = (0..<300).map { made($0) }
        let list = try JSONEncoder.takes.encode(takes)
        let text = String(decoding: list, as: UTF8.self)
        let inside = String(text.dropFirst().dropLast())

        // Whole ones, as this and other versions may leave them.
        add("as written", list)
        add("long", try JSONEncoder.takes.encode(long))
        add("not in order", try JSONEncoder.takes.encode(Array(long.reversed())))
        var twice = takes
        twice.append(Take(id: takes[3].id, recordedAt: start.addingTimeInterval(2), duration: 1, text: "Again", state: .written))
        add("an id twice", try JSONEncoder.takes.encode(twice))
        let indented = JSONEncoder.takes
        indented.outputFormatting = [.prettyPrinted]
        add("indented", try indented.encode(takes))
        let anyOrder = JSONEncoder.takes
        anyOrder.outputFormatting = []
        add("keys in any order", try anyOrder.encode(takes))
        add("none", "[]")
        add("none, with space", " \n[ ]\t\r\n ")
        add("a mark in front", Data([0xEF, 0xBB, 0xBF]) + list)
        add("sixteen bits", try XCTUnwrap(text.data(using: .utf16)))

        // Damaged ones.
        add("nothing", Data())
        add("something after it", text + "x")
        add("a second list after it", text + text)
        add("a zero after it", list + Data([0]))
        add("cut off", String(text.dropLast(40)))
        add("cut off after one", text.components(separatedBy: "},{\"")[0])
        add("a comma too many", "[\(inside),]")
        add("a comma in front", "[,\(inside)]")
        add("two commas", text.replacing("},{\"", with: "},,{\"", maxReplacements: 1))
        add("no comma", text.replacing("},{\"", with: "}{\"", maxReplacements: 1))
        add("another bracket", String(text.dropLast(2)) + "]]")
        add("null in it", "[null,\(inside)]")
        add("a number", "[1]")
        add("no list", "{}")
        add("a list in a list", "[\(text)]")
        var letters = list
        letters[try XCTUnwrap(list.range(of: Data("Hello".utf8))).lowerBound] = 0xFF
        add("letters that are none", letters)
        for (name, takes, place) in [("one damaged", takes, 11), ("one damaged far in", long, 211)] {
            let whole = try JSONSerialization.jsonObject(with: try JSONEncoder.takes.encode(takes))
            var objects = try XCTUnwrap(whole as? [[String: Any]])
            objects[place]["duration"] = "a minute"
            add(name, try JSONSerialization.data(withJSONObject: objects))
        }
        return files
    }

    // MARK: - One dictation

    /// Pages ask for theirs each time they are drawn. The newest is the last
    /// one: how many are before it must not matter.
    func testTheNewestDictationIsFoundAsFastAsTheOldest() throws {
        let store = try opened(with: (0..<5_000).map { made($0) })
        func time(_ id: Take.ID) -> Duration {
            let clock = ContinuousClock()
            let times = (0..<5).map { _ in clock.measure { for _ in 0..<50 { _ = store.take(id) } } }
            return times.min() ?? .zero
        }
        let oldest = store.takes[0].id, newest = store.takes[4_999].id
        XCTAssertEqual(store.take(newest)?.id, newest)
        XCTAssertLessThan(time(newest), time(oldest) * 20)
    }

    // MARK: - Search

    /// A search that is replaced stops between two dictations. The next one
    /// must not take the list for read because it was read before that.
    func testASearchAfterACancelledOneFindsWhatIsThere() async {
        let recall = TakeRecall()
        let here = [Take(duration: 1, text: "Buy lemons.", state: .written), Take(duration: 1, text: "Buy oranges.", state: .written)]
        func found(_ query: String) async -> [Take.ID]? {
            await recall.find(query, in: here)?.exact.map(\.id)
        }
        var ids = await found("lemons")
        XCTAssertEqual(ids, [here[0].id])
        ids = await found("oranges")
        XCTAssertEqual(ids, [here[1].id], "the same list again")

        let other = [Take(duration: 1, text: "Something else.", state: .written)]
        let cancelled = Task { () -> RecallResults? in
            while !Task.isCancelled { await Task.yield() }
            return await recall.find("else", in: other)
        }
        cancelled.cancel()
        let nothing = await cancelled.value
        XCTAssertNil(nothing)
        ids = await found("lemons")
        XCTAssertEqual(ids, [here[0].id])
    }
}
