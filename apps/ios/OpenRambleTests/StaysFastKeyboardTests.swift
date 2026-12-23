import DictationCore
import OpenRambleKit
import XCTest
@testable import OpenRamble

/// The keyboard stands on the screen at once, also for someone who left
/// thousands of takes in it. Each test counts the work, and compares what
/// comes out with the plain way of getting it.
@MainActor
final class StaysFastKeyboardTests: XCTestCase {
    private var container: URL!

    override func setUp() async throws {
        container = URL.temporaryDirectory.appending(path: "fast-keyboard-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: container) }

    // MARK: - The recent takes

    func testTheRowReadsOnlyAPageOfNotesAndShowsWhatItAlwaysDid() throws {
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: container))
        try fill(folder, with: 100)
        let filed = [
            KeyboardBridge.RecentTake(id: UUID(), text: "Filed last.", recordedAt: .now),
            KeyboardBridge.RecentTake(id: UUID(), text: "Filed before it.", recordedAt: .now),
        ]
        let plain: [KeyboardBridge.RecentTake] = everyNote(in: folder) + filed

        var row = RecentRow(notes: KeyboardTakes.notes(in: folder), filed: filed)
        XCTAssertEqual(row.notes.count, 100, "nothing is read before the row asks")
        var shown = row.next()
        XCTAssertEqual(shown, Array(plain.prefix(RecentRow.page)), "newest first")
        // Of the twelve and the empty takes between them, and of no others.
        XCTAssertGreaterThanOrEqual(row.notes.count, 100 - RecentRow.page - 3)

        // Moved on to its end, the row has every take it had before.
        while true {
            let older = row.next()
            if older.isEmpty { break }
            shown += older
        }
        XCTAssertEqual(shown, plain)
        XCTAssertEqual(KeyboardTakes.waiting(in: folder).count, 100, "the app still gets all of them")
    }

    func testAShortRowIsReadWholeWithWhatTheAppFiled() throws {
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: container))
        let filed = [KeyboardBridge.RecentTake(id: UUID(), text: "Filed.", recordedAt: .now)]
        var empty = RecentRow(notes: KeyboardTakes.notes(in: folder), filed: filed)
        XCTAssertEqual(empty.next(), filed)
        XCTAssertEqual(empty.next(), [], "once")

        try fill(folder, with: 3)
        // One still being spoken has no note, and is not in the row.
        try Data([1]).write(to: KeyboardTakes.audioURL(for: UUID(), in: folder))
        var row = RecentRow(notes: KeyboardTakes.notes(in: folder), filed: filed)
        XCTAssertEqual(row.next(), everyNote(in: folder) + filed)
        XCTAssertEqual(row.next(), [])
        var nothing = RecentRow()
        XCTAssertEqual(nothing.next(), [])
    }

    /// As the row was made before: every note read, with all its times.
    private func everyNote(in folder: URL) -> [KeyboardBridge.RecentTake] {
        KeyboardTakes.waiting(in: folder)
            .reversed()
            .compactMap(\.note)
            .filter { !$0.text.isEmpty }
            .map { KeyboardBridge.RecentTake(id: $0.id, text: $0.text, recordedAt: $0.recordedAt) }
    }

    /// Takes a minute apart, every tenth without a word.
    private func fill(_ folder: URL, with count: Int) throws {
        let first = Date(timeIntervalSince1970: 1_790_000_000)
        for number in 0..<count {
            let id = UUID()
            let started = first.addingTimeInterval(Double(number) * 60)
            let audio = KeyboardTakes.audioURL(for: id, in: folder)
            try Data([1]).write(to: audio)
            try FileManager.default.setAttributes([.creationDate: started], ofItemAtPath: audio.path)
            let text = number.isMultiple(of: 10) ? "" : "Take \(number)."
            try KeyboardTakes.save(
                KeyboardTakes.Note(
                    id: id, recordedAt: started.addingTimeInterval(1), duration: 4, text: text,
                    heard: [TimedWord(text: "Take", start: 0, end: 1)], writtenIn: 0.2
                ),
                in: folder
            )
        }
    }

    // MARK: - A chip

    func testAChipReadsNoFurtherThanItShows() {
        var read = 0
        let hour = String(repeating: "word ", count: 9_000)
        let line = ChipLine.of(hour.lazy.map { (character: Character) -> Character in
            read += 1
            return character
        })
        XCTAssertEqual(line, plainLine(hour))
        XCTAssertLessThanOrEqual(read, 40, "35 characters say that there are more than 34")
    }

    func testAChipSaysWhatItAlwaysDid() {
        let thirtyFour = String(repeating: "a", count: 34)
        let family = "👨‍👩‍👧‍👦"
        let texts = [
            "", " ", "\n\t ", "Hello.", "  Hello \n\n there.\t How  are you? ",
            thirtyFour, thirtyFour + " ", thirtyFour + "\n", thirtyFour + "b", thirtyFour + " b",
            "one\u{a0}two\u{2003}three\r\nfour", String(repeating: family, count: 40),
            String(repeating: family + " ", count: 17), String(repeating: "🇷🇸", count: 36),
            "мой длинный рассказ о том, как мы искали кафе", "שלום לכולם, זה סיפור ארוך מאוד על בית קפה",
            "e\u{301}\n\u{301}e " + String(repeating: "e\u{301}", count: 33),
        ]
        for text in texts { XCTAssertEqual(ChipLine.of(text), plainLine(text)) }
    }

    /// As a chip was written before: the whole take cut into words.
    private func plainLine(_ text: String) -> String {
        let single = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard single.count > 34 else { return single }
        return String(single.prefix(33)) + "…"
    }

    // MARK: - The person's words

    func testTheWordsAreReadOnceForAllTheTakesAndStylesOfAVisit() throws {
        let replacements = [DictionaryReplacement(spoken: "century", written: "Sentry")]
        let snippets = [VoiceSnippet(trigger: "my address", expansion: "12 Long Street")]
        let file = try DictionaryTransfer.export(replacements, snippets: snippets)
        var reads = 0
        let load = { () -> Data? in
            reads += 1
            return file
        }

        var words = VisitWords()
        words.choose(.casual)
        words.arrive()
        XCTAssertEqual(reads, 0, "not before they are needed")
        let heard = "um we deploy with century on monday. send it to my address"
        for style in [ToneProfile.casual, .prose, .literal, .casual] {
            words.choose(style)
            let polish = words.polish(from: load)
            let plain = Polish(replacements: replacements, snippets: snippets, toneProfile: style)
            XCTAssertEqual(polish.toneProfile, style)
            XCTAssertEqual(polish(heard), plain(heard))
            XCTAssertEqual(polish.vocabulary, plain.vocabulary)
        }
        XCTAssertEqual(reads, 1)
        words.arrive()
        XCTAssertEqual(words.polish(from: load).toneProfile, .casual, "the style stays")
        XCTAssertEqual(reads, 2, "the app may have learned a word in between")
    }

    func testWithoutAFileOfWordsTheStyleStillHolds() {
        var words = VisitWords()
        words.choose(.literal)
        XCTAssertEqual(words.polish(from: { nil }), Polish(toneProfile: .literal))
        words.arrive()
        XCTAssertEqual(words.polish(from: { Data("not ours".utf8) }), Polish(toneProfile: .literal))
        words.choose(.prose)
        XCTAssertEqual(words.polish(from: { nil }), Polish(toneProfile: .prose))
    }
}
