import XCTest
@testable import DictationCore

/// The same numbers and sentences as in `core/ramble-history/src/stats.rs` and
/// the Android tests.
final class RambleNumbersTests: XCTestCase {
    private let utc = TimeZone.gmt

    private func day(_ key: String) -> Date { RambleDay(key: key)!.noon(timeZone: utc) }

    private func said(_ days: [(String, Int)]) -> RambleStatsSnapshot {
        var stats = RambleStatsSnapshot()
        for (key, words) in days {
            stats.add(RambleTakeMetrics(wordCount: words, audioSeconds: 30, recordedAt: day(key)), timeZone: utc)
        }
        return stats
    }

    private func numbers(_ stats: RambleStatsSnapshot, _ today: String) -> RambleNumbers {
        RambleNumbers(stats, today: day(today), timeZone: utc)
    }

    func testANewYearDoesNotBreakTheRowAndSpeedIsMeasuredOverEverything() {
        var stats = RambleStatsSnapshot()
        for (words, seconds, key) in [(159, 60.0, "2026-12-30"), (106, 60, "2026-12-31"), (200, 90, "2027-01-01"), (65, 30, "2027-01-01")] {
            stats.add(RambleTakeMetrics(wordCount: words, audioSeconds: seconds, recordedAt: day(key)), timeZone: utc)
        }
        let page = numbers(stats, "2027-01-01")
        XCTAssertEqual(page.words, 530)
        XCTAssertEqual(page.daysInARow, 3)
        XCTAssertEqual(page.wordsPerMinute, 132.5, accuracy: 1e-9)
        XCTAssertEqual(page.minutesSaved, 6, accuracy: 1e-9)
        XCTAssertEqual(page.days.count, 28)
        XCTAssertEqual(page.days.suffix(3), [159, 106, 265])
        XCTAssertEqual(stats.totalTakes, 4)
        XCTAssertEqual(stats.dailyCounts.count, 3)
        XCTAssertEqual(page.date(of: 27, timeZone: utc), day("2027-01-01"))
        XCTAssertEqual(page.date(of: 25, timeZone: utc), day("2026-12-30"))
    }

    func testARowWaitsForTodayAndEndsTheDayAfter() {
        let stats = said([("2026-02-27", 5), ("2026-02-28", 5), ("2026-03-01", 5)])
        XCTAssertEqual(numbers(stats, "2026-03-01").daysInARow, 3)
        XCTAssertEqual(numbers(stats, "2026-03-02").daysInARow, 3)
        XCTAssertEqual(numbers(stats, "2026-03-03").daysInARow, 0)
        XCTAssertEqual(numbers(said([("2026-02-27", 5), ("2026-03-01", 5)]), "2026-03-01").daysInARow, 1)
    }

    func testTheFieldGrowsFromFourWeeksToTwelve() {
        func field(_ first: String) -> [Int] {
            let days = numbers(said([(first, 7), ("2026-12-22", 3)]), "2026-12-22").days
            return [days.count, days[0], days.last!]
        }
        XCTAssertEqual(field("2026-11-25"), [28, 7, 3])
        XCTAssertEqual(field("2026-11-24"), [56, 0, 3])
        XCTAssertEqual(field("2026-10-28"), [56, 7, 3])
        XCTAssertEqual(field("2026-09-30"), [84, 7, 3])
        XCTAssertEqual(field("2025-01-01"), [84, 0, 3])
    }

    func testNothingSaidYetIsAnEmptyField() {
        let page = numbers(RambleStatsSnapshot(), "2026-12-22")
        XCTAssertEqual(page.days, Array(repeating: 0, count: 28))
        XCTAssertEqual([page.words, page.daysInARow], [0, 0])
        XCTAssertEqual([page.wordsPerMinute, page.minutesSaved], [0, 0])
    }

    func testADayThatHasNotComeYetWaits() {
        let stats = said([("2026-12-22", 3), ("2027-03-01", 9)])
        XCTAssertEqual(numbers(stats, "2026-12-22").daysInARow, 1)
        XCTAssertEqual(numbers(stats, "2026-12-22").days.reduce(0, +), 3)
        XCTAssertEqual(numbers(stats, "2027-03-01").days.last, 9)
    }

    func testWordsAreCountedAsAPersonCountsThem() {
        for (text, count) in [
            ("", 0), (" - — … ", 0), ("Don't stop, it’s a well-known trick.", 6), ("Привет — это я.", 3),
            ("Встретимся в 9:30.", 4), ("שלום עולם", 2), ("cafe\u{301}s", 1),
        ] {
            XCTAssertEqual(RambleTakeMetrics.countWords(in: text), count, text)
        }
    }

    // MARK: The year

    private func year(_ stats: RambleStatsSnapshot, _ today: String) -> [YearDay] { numbers(stats, today).year }

    func testAYoungHistoryBeginsWithTheMonthOfItsFirstWords() {
        let days = year(said([("2026-11-20", 7), ("2026-11-20", 5), ("2026-12-22", 3)]), "2026-12-23")
        XCTAssertEqual(days.count, 30 + 23)
        XCTAssertEqual(days.first, YearDay(day: 2026_11_01, words: 0, takes: 0))
        XCTAssertEqual(days[19], YearDay(day: 2026_11_20, words: 12, takes: 2))
        XCTAssertEqual(days[29].day, 2026_11_30)
        XCTAssertEqual(days[30].day, 2026_12_01)
        XCTAssertEqual(days.suffix(2), [YearDay(day: 2026_12_22, words: 3, takes: 1), YearDay(day: 2026_12_23, words: 0, takes: 0)])
    }

    func testThreeYearsShowTheLastTwelveMonths() {
        let days = year(said([("2024-02-29", 7), ("2025-12-31", 8), ("2026-01-01", 9), ("2026-12-23", 3)]), "2026-12-23")
        XCTAssertEqual(days.count, 365 - 8)
        XCTAssertEqual(days.first, YearDay(day: 2026_01_01, words: 9, takes: 1))
        XCTAssertEqual(days.last, YearDay(day: 2026_12_23, words: 3, takes: 1))
        XCTAssertEqual(Set(days.map { $0.day / 100 }).count, 12)
    }

    func testAYearCanGoOverNewYear() {
        let days = year(said([("2025-01-01", 7), ("2026-02-28", 3)]), "2026-02-28")
        XCTAssertEqual(days.first?.day, 2025_03_01)
        XCTAssertEqual(days.count, 365)
    }

    func testNothingSaidInTwelveMonthsIsNoYear() {
        let stats = said([("2023-03-01", 7)])
        XCTAssertEqual(year(stats, "2024-03-01"), [])
        XCTAssertEqual(year(stats, "2024-02-29").count, 366, "the month of it is still on the page")
    }

    func testNothingSaidIsNoYear() {
        XCTAssertEqual(year(RambleStatsSnapshot(), "2026-12-23"), [])
        // A dictation in which nobody spoke says nothing either.
        XCTAssertEqual(year(said([("2026-12-20", 0)]), "2026-12-23"), [])
    }

    func testADayThatHasNotComeYetIsNotOnThePage() {
        let stats = said([("2026-12-22", 3), ("2027-03-01", 9)])
        XCTAssertEqual(year(stats, "2026-12-23").count, 23)
        XCTAssertEqual(year(stats, "2026-12-23").reduce(0) { $0 + $1.words }, 3)
        XCTAssertEqual(year(said([("2027-03-01", 9)]), "2026-12-23"), [])
    }

    func testTheFirstOfJanuaryBeginsALineOfItsOwn() {
        XCTAssertEqual(year(said([("2027-01-01", 4)]), "2027-01-01"), [YearDay(day: 2027_01_01, words: 4, takes: 1)])
        let days = year(said([("2025-06-01", 4), ("2026-06-01", 4)]), "2027-01-01")
        XCTAssertEqual(days.first?.day, 2026_02_01)
        XCTAssertEqual(days.last?.day, 2027_01_01)
        XCTAssertEqual(days.first?.noon(timeZone: utc), day("2026-02-01"))
    }

    func testAFileFrom0_64OpensAndGoesOn() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "stats.json")
        try Data("""
        {"schemaVersion":1,"totalTakes":2,"totalWords":265,"totalAudioSeconds":120,"longestRambleSeconds":60,
         "longestRambleWords":159,"noisyVoiceLockRescues":1,"dailyCounts":[
         {"dayKey":"2026-12-21","takeCount":1,"wordCount":159,"audioSeconds":60,"noisyRescues":1},
         {"dayKey":"2026-12-22","takeCount":1,"wordCount":106,"audioSeconds":60,"noisyRescues":0}]}
        """.utf8).write(to: file)
        let store = RambleStatsStore(fileURL: file)
        XCTAssertEqual(numbers(store.load(), "2026-12-22").days.suffix(2), [159, 106])

        try store.record(RambleTakeMetrics(wordCount: 10, audioSeconds: 5, recordedAt: day("2026-12-22")), timeZone: utc)
        XCTAssertEqual(numbers(store.load(), "2026-12-22").days.suffix(2), [159, 116])
        XCTAssertEqual(store.load().totalWords, 275)
    }

    /// Mac 0.65 and iPhone 1.10 read a day only when it has all five of its
    /// parts, and start from nothing when one day does not.
    func testWhoeverGoesBackAVersionKeepsTheNumbers() throws {
        struct Then: Decodable {
            struct Day: Decodable { let dayKey: String; let takeCount, wordCount: Int; let audioSeconds: Double; let noisyRescues: Int }
            let dailyCounts: [Day]
        }
        let written = try JSONEncoder().encode(said([("2026-12-22", 106)]))
        XCTAssertEqual(try JSONDecoder().decode(Then.self, from: written).dailyCounts.map(\.wordCount), [106])
        XCTAssertEqual(try JSONDecoder().decode(RambleStatsSnapshot.self, from: written), said([("2026-12-22", 106)]))
    }

    /// The same versions wrote the year of the person's own calendar.
    func testDaysWrittenInAnotherCalendarStillCount() {
        for (written, day) in [("2569-12-21", "2026-12-21"), ("0008-12-21", "2026-12-21"), ("2026-12-21", "2026-12-21")] {
            XCTAssertEqual(RambleDay(key: written)?.key, day, written)
        }
        XCTAssertNil(RambleDay(key: "1200-12-21"))
    }

    /// Somebody who goes back to 0.65 keeps every number: that version asks for
    /// five keys in each day and starts from nothing when one is missing.
    func test0_65StillReadsWhatIsWritten() throws {
        struct Day: Decodable { let dayKey: String, takeCount, wordCount: Int, audioSeconds: Double, noisyRescues: Int }
        struct File: Decodable { let totalTakes, totalWords: Int, totalAudioSeconds: Double, dailyCounts: [Day] }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RambleStatsStore(fileURL: folder.appending(path: "stats.json"))
        try store.record(RambleTakeMetrics(wordCount: 159, audioSeconds: 60, recordedAt: day("2026-12-21")), timeZone: utc)
        try store.record(RambleTakeMetrics(wordCount: 106, audioSeconds: 60, recordedAt: day("2026-12-22")), timeZone: utc)

        let data = try XCTUnwrap(FileManager.default.contents(atPath: store.fileURL.path))
        let file = try JSONDecoder().decode(File.self, from: data)
        XCTAssertEqual(file.totalWords, 265)
        XCTAssertEqual(file.dailyCounts.map(\.wordCount), [159, 106])
        XCTAssertEqual(file.dailyCounts.map(\.dayKey), ["2026-12-21", "2026-12-22"])
        XCTAssertEqual(store.load().dailyCounts.map(\.takeCount), [1, 1])
    }

    /// The version before this one wrote days without those two keys.
    func testADayWithoutTheOldKeysOpens() throws {
        let stats = try JSONDecoder().decode(RambleStatsSnapshot.self, from: Data("""
        {"totalTakes":1,"totalWords":7,"totalAudioSeconds":3,
         "dailyCounts":[{"dayKey":"2026-12-22","takeCount":1,"wordCount":7}]}
        """.utf8))
        XCTAssertEqual(numbers(stats, "2026-12-22").days.last, 7)
    }

    func testTheDayIsTheOneWhereThePersonIs() {
        // 23:30 in New York is already the next day in London.
        let late = ISO8601DateFormatter().date(from: "2026-12-23T04:30:00Z")!
        var stats = RambleStatsSnapshot()
        stats.add(RambleTakeMetrics(wordCount: 5, audioSeconds: 2, recordedAt: late), timeZone: TimeZone(identifier: "America/New_York")!)
        XCTAssertEqual(stats.dailyCounts.map(\.dayKey), ["2026-12-22"])
    }

    func testTimeSavedIsSaidInTheUnitThatSaysItBest() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(RambleNumbers.span(minutes: 0.66, locale: english), "40 sec")
        XCTAssertEqual(RambleNumbers.span(minutes: 12.4, locale: english), "12 min")
        XCTAssertEqual(RambleNumbers.span(minutes: 1_578, locale: english), "26.3 hr")
        XCTAssertEqual(RambleNumbers.span(minutes: 1_578, locale: Locale(identifier: "ru_RU")), "26,3 ч")
    }
}
