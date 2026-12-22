import DictationCore
import XCTest

/// One library of everything said: dictations and recordings in one list by
/// day, with one search over both.
final class LibraryIndexTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute, second: second))!
    }

    private func dictation(_ text: String, _ date: Date) -> HistoryEntry {
        HistoryEntry(date: date, text: text, audioFileName: nil)
    }

    private func recording(_ title: String?, _ date: Date) -> MeetingRecordingMetadata {
        MeetingRecordingMetadata(
            startedAt: date,
            title: title,
            systemAudio: SystemAudioSummary(wasRequested: false)
        )
    }

    private lazy var dictations = [
        dictation("Send it to Ana by noon.", date(7, 9, 38)),
        dictation("Ship the menu bar fix before Friday.", date(6, 16, 12)),
        dictation("Напомни позвонить в банк в четыре.", date(7, 9, 12)),
    ]
    private lazy var recordings = [
        recording("Weekly sync", date(7, 8, 2)),
        recording(nil, date(6, 17, 46)),
    ]

    private func days(
        scope: LibraryScope = .all,
        found: Set<UUID>? = nil
    ) -> [LibraryDay] {
        LibraryIndex.days(
            dictations: dictations,
            recordings: recordings,
            scope: scope,
            found: found,
            calendar: calendar
        )
    }

    /// Newest day first, newest item first, both kinds in one run.
    func testDictationsAndRecordingsShareOneListByDay() {
        let all = days()
        XCTAssertEqual(all.map(\.day), [date(7, 0), date(6, 0)])
        XCTAssertEqual(all[0].items.map(\.date), [date(7, 9, 38), date(7, 9, 12), date(7, 8, 2)])
        XCTAssertEqual(all[1].items.map(\.date), [date(6, 17, 46), date(6, 16, 12)])
        guard case .recording = all[0].items[2], case .dictation = all[0].items[0] else {
            return XCTFail("both kinds in one day")
        }
    }

    func testDeletingFromTheFilteredListKeepsTheNearestRow() {
        let ids = days().flatMap(\.items).map(\.id)
        XCTAssertEqual(LibraryIndex.neighbour(to: [ids[1]], in: ids), ids[2])
        XCTAssertEqual(LibraryIndex.neighbour(to: [ids[4]], in: ids), ids[3])
        XCTAssertEqual(LibraryIndex.neighbour(to: [ids[1], ids[2]], in: ids), ids[3])
        XCTAssertNil(LibraryIndex.neighbour(to: Set(ids), in: ids))
        XCTAssertNil(LibraryIndex.neighbour(to: [UUID()], in: ids))
    }

    func testAScopeShowsOneKind() {
        XCTAssertEqual(days(scope: .dictations).flatMap(\.items).count, 3)
        XCTAssertEqual(days(scope: .recordings).flatMap(\.items).count, 2)
        for item in days(scope: .recordings).flatMap(\.items) {
            guard case .recording = item else { return XCTFail("only recordings") }
        }
    }

    /// What a search found keeps its days and its order, and a day with
    /// nothing left is not listed at all.
    func testASearchLeavesWhatItFound() {
        let found = days(found: [dictations[1].id, recordings[1].id])
        XCTAssertEqual(found.map(\.day), [date(6, 0)])
        XCTAssertEqual(found.flatMap(\.items).map(\.id), [recordings[1].id, dictations[1].id])
        XCTAssertEqual(days(scope: .dictations, found: [recordings[1].id]), [])
        XCTAssertEqual(days(found: []), [], "nothing found")
    }

    /// Seconds appear only where two recordings would otherwise read alike.
    func testSecondsOnlyTellApartRecordingsOfOneMinute() {
        let first = recording(nil, date(7, 10, 0, 5))
        let second = recording(nil, date(7, 10, 0, 40))
        let alone = recording(nil, date(7, 11, 0, 0))
        let day = LibraryIndex.days(
            dictations: [dictation("Same minute, but not a recording.", date(7, 11, 0, 30))],
            recordings: [first, second, alone],
            calendar: calendar
        )[0]
        XCTAssertTrue(day.needsSeconds(for: first, calendar: calendar))
        XCTAssertTrue(day.needsSeconds(for: second, calendar: calendar))
        XCTAssertFalse(day.needsSeconds(for: alone, calendar: calendar))
    }

    /// The lasting fix is offered only where there is one to make: a
    /// terminal's own menu. A password field has none.
    func testTheLastingFixIsOnlyForTerminals() {
        let words = "Ping test"
        XCTAssertEqual(
            WaitingWords(words: words, cause: .typingProtected(by: "Terminal")).lastingFix,
            "To stop this, turn off Secure Keyboard Entry in Terminal's menu."
        )
        XCTAssertNotNil(WaitingWords(words: words, cause: .typingProtected(by: "iTerm2")).lastingFix)
        XCTAssertNil(WaitingWords(words: words, cause: .typingProtected(by: "1Password")).lastingFix)
        XCTAssertNil(WaitingWords(words: words, cause: .typingProtected(by: nil)).lastingFix)
        XCTAssertNil(WaitingWords(words: words, cause: .noTextField).lastingFix)
    }
}
