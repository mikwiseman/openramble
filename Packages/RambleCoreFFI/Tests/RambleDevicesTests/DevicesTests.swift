import DictationCore
import Foundation
import XCTest

@testable import RambleDevices

/// Two devices on one computer: the real protocol from the shared core, and a
/// network that only carries what is said across the room.
@MainActor
final class DevicesTests: XCTestCase {
    private final class Book: SharedBook {
        var sharedWords: [DictionaryReplacement]?
        var sharedSnippets: [VoiceSnippet]? = []
        var sharedNumbers = RambleStatsSnapshot()
        var isLocked = false

        struct Locked: Error {}

        init(_ words: [String], takes: Int) {
            sharedWords = words.map { DictionaryReplacement(spoken: $0.lowercased(), written: $0) }
            sharedNumbers = RambleStatsSnapshot(
                totalTakes: takes, totalWords: takes * 10, totalAudioSeconds: Double(takes) * 4,
                dailyCounts: [DailyRambleCounts(dayKey: "2026-12-22", takeCount: takes, wordCount: takes * 10)]
            )
        }

        func write(words: [DictionaryReplacement], snippets: [VoiceSnippet]?) throws {
            if isLocked { throw Locked() }
            sharedWords = words
            if let snippets { sharedSnippets = snippets }
        }

        var written: [String] { (sharedWords ?? []).map(\.written).sorted() }
    }

    /// Everyone who is on the air. What is said arrives in the next turn, as
    /// from a real network.
    @MainActor
    private final class Room {
        final class Radio: DevicesNetwork {
            let room: Room
            let tell: @MainActor (DeviceEvent) -> Void
            var text: [String: String]?
            var lastVisitor: Int64 = 0
            var ends: [Int64: (Radio, Int64)] = [:]

            init(_ room: Room, _ tell: @escaping @MainActor (DeviceEvent) -> Void) {
                self.room = room
                self.tell = tell
                room.radios.append(self)
                for other in room.radios where other !== self { room.hears(self, other) }
            }

            func announce(_ text: [String: String]) {
                self.text = text
                for other in room.radios where other !== self { room.hears(other, self) }
            }

            func call(_ call: Int64, name: String) {
                guard let other = room.radios.first(where: { $0.text?["i"] == name }) else {
                    return room.later { [tell] in tell(.closed(call)) }
                }
                other.lastVisitor += 1
                let visit = other.lastVisitor
                ends[call] = (other, visit)
                other.ends[visit] = (self, call)
                room.later { other.tell(.called(visit)) }
            }

            func send(_ call: Int64, frame: Data) {
                guard let (other, theirs) = ends[call] else { return }
                room.later { other.tell(.heard(theirs, frame: frame)) }
            }

            func wait(_ call: Int64, seconds: Double, longest: Int) {}

            func hang(_ call: Int64) {
                guard let (other, theirs) = ends.removeValue(forKey: call) else { return }
                other.ends[theirs] = nil
                room.later { [tell] in
                    other.tell(.closed(theirs))
                    tell(.closed(call))
                }
            }

            func cut(_ call: Int64) { hang(call) }

            func close() {
                room.radios.removeAll { $0 === self }
                for call in ends.keys { hang(call) }
                guard let name = text?["i"] else { return }
                for other in room.radios { room.later { other.tell(.gone(name: name)) } }
            }
        }

        var radios: [Radio] = []
        private var waiting: [@MainActor () -> Void] = []

        func later(_ work: @escaping @MainActor () -> Void) { waiting.append(work) }

        func hears(_ who: Radio, _ said: Radio) {
            guard let text = said.text, let name = text["i"] else { return }
            later { if who.room.radios.contains(where: { $0 === who }) { who.tell(.found(name: name, text: text)) } }
        }

        /// Until nobody has anything more to say.
        func settle() {
            var turns = 0
            while !waiting.isEmpty {
                turns += 1
                XCTAssertLessThan(turns, 10_000, "they never stop talking")
                if turns >= 10_000 { return }
                waiting.removeFirst()()
            }
        }
    }

    private struct Device {
        let devices: Devices
        let book: Book
        let file: URL
    }

    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devices-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func device(_ name: String, in room: Room, words: [String], takes: Int) -> Device {
        let book = Book(words, takes: takes)
        let file = folder.appendingPathComponent(name).appendingPathComponent("devices.json")
        let devices = Devices(fileURL: file, name: name, kind: "mac", book: book) { Room.Radio(room, $0) }
        return Device(devices: devices, book: book, file: file)
    }

    private func compare(_ one: Device, _ other: Device, in room: Room) throws {
        one.devices.tell(.adding(true))
        other.devices.tell(.adding(true))
        room.settle()
        one.devices.tell(.add(id: try XCTUnwrap(one.devices.view.nearby.first).id))
        room.settle()
        XCTAssertEqual(try XCTUnwrap(one.devices.view.asking).digits, other.devices.view.asking?.digits)
    }

    func testTwoDevicesShareWordsSnippetsAndNumbers() throws {
        let room = Room()
        let mac = device("Mac", in: room, words: ["Kubernetes"], takes: 10)
        let phone = device("Phone", in: room, words: ["WaiWai"], takes: 2)
        mac.book.sharedSnippets = [VoiceSnippet(trigger: "my site", expansion: "https://waiwai.is/ramble")]
        let known = try XCTUnwrap(mac.book.sharedWords?.first)

        try compare(mac, phone, in: room)
        XCTAssertEqual(phone.book.written, ["WaiWai"], "nothing is shared before both agree")
        mac.devices.tell(.compared(same: true))
        phone.devices.tell(.compared(same: true))
        room.settle()

        for device in [mac, phone] {
            XCTAssertEqual(device.book.written, ["Kubernetes", "WaiWai"])
            XCTAssertEqual(device.book.sharedSnippets?.first?.expansion, "https://waiwai.is/ramble")
            let both = device.book.sharedNumbers + device.devices.others
            XCTAssertEqual(both.totalWords, 120)
            XCTAssertEqual(both.dailyCounts, [DailyRambleCounts(dayKey: "2026-12-22", takeCount: 12, wordCount: 120)])
            XCTAssertEqual(device.devices.view.devices.count, 1)
            XCTAssertNotNil(device.devices.view.devices.first?.lastSynced)
            XCTAssertNil(device.devices.view.asking)
            XCTAssertNil(device.devices.view.problem)
        }
        XCTAssertTrue(try XCTUnwrap(mac.book.sharedWords).contains(known), "a word keeps its id")
        let rights = try FileManager.default.attributesOfItem(atPath: mac.file.path)[.posixPermissions] as? Int
        XCTAssertEqual(rights, 0o600, "the file holds keys")

        // The phone leaves the screen and comes back. Meanwhile a word went.
        phone.devices.tell(.stop)
        mac.book.sharedWords?.removeAll { $0.written == "Kubernetes" }
        mac.devices.tell(.changed)
        room.settle()
        XCTAssertEqual(phone.book.written, ["Kubernetes", "WaiWai"])
        phone.devices.tell(.start)
        room.settle()
        XCTAssertEqual(phone.book.written, ["WaiWai"])
    }

    func testTheDevicesAreStillKnownAfterARestart() throws {
        let room = Room()
        let mac = device("Mac", in: room, words: ["Kubernetes"], takes: 1)
        let phone = device("Phone", in: room, words: [], takes: 1)
        try compare(mac, phone, in: room)
        mac.devices.tell(.compared(same: true))
        phone.devices.tell(.compared(same: true))
        room.settle()
        phone.devices.tell(.stop)
        room.settle()

        let again = Devices(fileURL: phone.file, name: "Phone", kind: "iphone", book: phone.book) { Room.Radio(room, $0) }
        phone.book.sharedWords?.append(DictionaryReplacement(spoken: "vai vai", written: "WaiWai"))
        again.tell(.start)
        room.settle()
        XCTAssertEqual(again.view.devices.map(\.name), ["Mac"])
        XCTAssertEqual(mac.book.written, ["Kubernetes", "WaiWai"])
    }

    func testDigitsThatDifferShareNothingAndBothSaySo() throws {
        let room = Room()
        let mac = device("Mac", in: room, words: ["Anna"], takes: 1)
        let phone = device("Phone", in: room, words: [], takes: 1)
        try compare(mac, phone, in: room)
        phone.devices.tell(.compared(same: false))
        room.settle()
        for device in [mac, phone] {
            XCTAssertEqual(device.devices.view.problem, .differed)
            XCTAssertNil(device.devices.view.asking)
            XCTAssertTrue(device.devices.view.devices.isEmpty)
        }
        XCTAssertEqual(phone.book.written, [])
    }

    func testADictionaryThatCannotBeWrittenTakesNothingAwayElsewhere() throws {
        let room = Room()
        let mac = device("Mac", in: room, words: ["Anna", "Boris"], takes: 1)
        let phone = device("Phone", in: room, words: ["Clara"], takes: 1)
        try compare(mac, phone, in: room)
        phone.book.isLocked = true
        mac.devices.tell(.compared(same: true))
        phone.devices.tell(.compared(same: true))
        room.settle()
        XCTAssertEqual(phone.book.written, ["Clara"])
        phone.devices.tell(.start)
        room.settle()
        XCTAssertTrue(Set(["Anna", "Boris"]).isSubset(of: mac.book.written))
    }

    func testWithoutANetworkItSaysSo() {
        struct Nothing: Error {}
        let book = Book([], takes: 0)
        let file = folder.appendingPathComponent("devices.json")
        let devices = Devices(fileURL: file, name: "Mac", kind: "mac", book: book) { _ in throw Nothing() }
        devices.tell(.adding(true))
        XCTAssertEqual(devices.view.problem, .noNetwork)

        XCTAssertFalse(devices.isRefused)
        devices.tell(.permission(false))
        XCTAssertTrue(devices.isRefused)
        devices.tell(.permission(true))
        XCTAssertFalse(devices.isRefused)
    }
}
