import Foundation
import Testing
@testable import VoiceLessons

@Suite("Learn my lips: what waits for a lesson, and when one comes") struct LipLessonShelfTests {
    private func place() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lip-shelf-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("PersonalLips", isDirectory: true)
    }

    private func eyes(_ seconds: Double, _ mark: Float = 1) throws -> EyeNumbers {
        let count = Int(seconds * 25)
        return try EyeNumbers(
            reader: 7, width: 768, shown: "one two three", said: 0..<count, numbers: [Float](repeating: mark, count: count * 768))
    }

    /// As if it had been said so many minutes ago.
    private func age(_ row: LipLessonShelf.Row, by minutes: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60 * minutes)], ofItemAtPath: row.file.path)
    }

    @Test("Each dictation has its numbers under its own name, and only its owner can read them")
    func lay() throws {
        let personal = place(), shelf = LipLessonShelf(in: personal), id = UUID()
        defer { try? FileManager.default.removeItem(at: personal.deletingLastPathComponent()) }
        #expect(shelf.rows().isEmpty && shelf.minutes().all == 0)
        try shelf.lay(eyes(6), of: id)
        let row = try #require(shelf.rows().first)
        #expect(shelf.rows().count == 1 && row.id == id && abs(row.minutes - 0.1) < 0.001)
        #expect(try EyeNumbers(Data(contentsOf: row.file)) == eyes(6))
        func mode(_ url: URL) throws -> Int {
            try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
        }
        #expect(try mode(row.file) == 0o600 && mode(row.file.deletingLastPathComponent()) == 0o700 && mode(personal) == 0o700)
    }

    @Test("The oldest go once twice a lesson lies there")
    func most() throws {
        let personal = place(), shelf = LipLessonShelf(in: personal)
        defer { try? FileManager.default.removeItem(at: personal.deletingLastPathComponent()) }
        let ids = (0..<10).map { _ in UUID() }
        for (index, id) in ids.enumerated() {
            try shelf.lay(eyes(240, Float(index)), of: id)
            // Four minutes each, half a gigabyte would be too much for a test: 8 of them are over 30 minutes.
            for row in shelf.rows() where row.id == id { try age(row, by: Double(14 - index)) }
        }
        #expect(shelf.rows().map(\.id) == Array(ids.reversed().prefix(8)))
        #expect(shelf.minutes().all > 31.9 && shelf.minutes().all < 32.1)
        #expect(abs(shelf.minutes(since: Date(timeIntervalSinceNow: -60 * 6.5)).new - 8) < 0.1)
    }

    @Test("What was deleted from History teaches nothing, and its numbers go")
    func gone() throws {
        let personal = place(), shelf = LipLessonShelf(in: personal), (kept, deleted, dropped) = (UUID(), UUID(), UUID())
        defer { try? FileManager.default.removeItem(at: personal.deletingLastPathComponent()) }
        for id in [kept, deleted, dropped] { try shelf.lay(eyes(3), of: id) }
        shelf.keep(only: [kept, deleted])
        #expect(Set(shelf.rows().map(\.id)) == [kept, deleted])
        let takes = shelf.takes { $0 == kept ? "one two three" : nil }
        #expect(takes.map(\.id) == [kept.uuidString] && takes[0].said == "one two three" && takes[0].onlyTests == nil)
        #expect(shelf.rows().map(\.id) == [kept])
        try Data("{}".utf8).write(to: personal.appendingPathComponent("lips.json"))
        LipLessonDesk.sweep(personal)
        #expect(shelf.rows().count == 1, "the lesson at one sitting has a place of its own")
        shelf.clear()
        #expect(shelf.rows().isEmpty && FileManager.default.fileExists(atPath: personal.appendingPathComponent("lips.json").path))
    }

    @Test("A lesson waits for enough dictations, for power and until nobody needs the Mac")
    func night() {
        var mac = LessonNight()
        (mac.isOnCharger, mac.sinceDictation, mac.sinceTouch) = (true, 700, 700)
        func night(_ minutes: Double, new: Double = 0, since: TimeInterval? = nil, needed: Double = 0) -> LipLessonNight {
            LipLessonNight(mac: mac, minutes: minutes, newMinutes: new, sinceLesson: since, needed: needed)
        }
        #expect(night(3).mayStart && !night(2.9).isNear)
        #expect(!night(3, needed: 4).isNear && night(4, needed: 4).mayStart, "the last one had too little")
        #expect(!night(9, new: 1, since: 90_000).isNear && !night(9, new: 5, since: 3600).isNear)
        #expect(night(9, new: 3, since: 90_000).mayStart)
        for change: (inout LessonNight) -> Void in [
            { $0.isHot = true }, { $0.isBusy = true }, { $0.isWatched = true }, { $0.sinceTouch = 5 }, { $0.sinceDictation = 5 },
        ] {
            var other = night(3)
            change(&other.mac)
            #expect(other.isNear && !other.mayStart, "it comes by itself")
        }
        for change: (inout LessonNight) -> Void in [
            { $0.isOnCharger = false }, { $0.isLowPower = true }, { $0.freeBytes = 1000 },
        ] {
            var other = night(3)
            change(&other.mac)
            #expect(!other.isNear && !other.mayStart)
        }
    }

    @Test("The film has to make the words much likelier than nothing does")
    func witness() {
        #expect(LipWitness.shows(seen: -0.4, blind: -2.1))
        #expect(!LipWitness.shows(seen: -1.9, blind: -2.1), "somebody else's lips")
        #expect(!LipWitness.shows(seen: -.infinity, blind: -.infinity) && !LipWitness.shows(seen: .nan, blind: -1))
    }
}
