import Foundation
import XCTest
@testable import DictationCore

final class SpokenFactsTests: XCTestCase {
    private let utc = TimeZone.gmt
    /// Thursday, 10 December 2026, noon.
    private let now = Date(timeIntervalSince1970: 1_796_904_000)

    private func take(_ text: String, seconds: TimeInterval = 10, daysAgo: Double = 0, hour: Double = 12, id: UUID = UUID()) -> SpokenTake {
        SpokenTake(id: id, date: now.addingTimeInterval(-daysAgo * 86_400 + (hour - 12) * 3_600), text: text, seconds: seconds)
    }

    private func facts(_ takes: [SpokenTake]) -> SpokenFacts { SpokenFacts(takes, today: now, timeZone: utc) }

    func testWordsAreCountedAsEverywhereElse() {
        for text in [
            "", "one", "It's half-past ten – isn’t it?", "a - b", "rock 'n' roll", "-minus", "end-", "дом, и ещё 25 домов.",
            "ד״ר כהן אמר: כן", "  spaces\nand lines ", "''", "well-", "C++ and C#",
        ] {
            XCTAssertEqual(SpokenFacts.words(in: text).count, RambleTakeMetrics.countWords(in: text), text)
        }
        XCTAssertEqual(SpokenFacts.words(in: "It’s half-past- ten"), ["It's", "half-past", "ten"])
    }

    func testTheHourWithTheMostWords() {
        let late = UUID()
        let facts = facts([
            take("one two three", hour: 9), take("one two", hour: 23, id: UUID()),
            take("one two three four", daysAgo: -0.0, hour: 23.5, id: late),
        ])
        XCTAssertEqual(facts.hours[9], 3)
        XCTAssertEqual(facts.hours[23], 6)
        XCTAssertEqual(facts.busiestHour, 23)
        XCTAssertEqual(facts.newestOfHour[23], late)
        XCTAssertNil(facts.newestOfHour[4])
    }

    func testNobodyHasAnHourBeforeTheFirstWord() {
        let facts = facts([take("", hour: 9), take("…")])
        XCTAssertNil(facts.busiestHour)
        XCTAssertNil(facts.fastest)
        XCTAssertNil(facts.usualPace)
        XCTAssertEqual(facts.favourites, [])
        XCTAssertEqual(facts.paces, [])
    }

    func testAPaceNeedsEnoughOfASentence() {
        XCTAssertEqual(SpokenFacts.pace(words: 25, seconds: 10), 150)
        XCTAssertNil(SpokenFacts.pace(words: 9, seconds: 5), "too few words")
        XCTAssertNil(SpokenFacts.pace(words: 20, seconds: 4.9), "too short")
        XCTAssertNil(SpokenFacts.pace(words: 200, seconds: 10), "nobody speaks like that")
        XCTAssertNil(SpokenFacts.pace(words: 20, seconds: .nan))
        XCTAssertNil(SpokenFacts.pace(words: 20, seconds: .infinity))
    }

    func testUsualPaceWithTwoTakesIsBetweenThem() {
        let words = "one two three four five six seven eight nine ten"
        XCTAssertEqual(facts([take(words, seconds: 10), take(words, seconds: 5)]).usualPace, 90)
        XCTAssertEqual(facts([take(words, seconds: 10)]).usualPace, 60)
        XCTAssertNil(facts([]).usualPace)
    }

    func testTheFastestOfAllAndTheLastOnes() {
        let words = Array(repeating: "word", count: 20).joined(separator: " ")
        let fast = UUID()
        var takes = (0..<60).map { take(words, seconds: 10, daysAgo: Double($0) / 10) }
        takes.append(take(words, seconds: 6, daysAgo: 300, id: fast))
        let facts = facts(takes.shuffled())
        XCTAssertEqual(facts.paces.count, SpokenFacts.most)
        XCTAssertEqual(facts.paces.map(\.date), facts.paces.map(\.date).sorted(), "the newest at the end")
        XCTAssertEqual(facts.fastest?.id, fast)
        XCTAssertEqual(facts.fastest?.wordsPerMinute, 200)
        XCTAssertEqual(facts.usualPace, 120)
    }

    func testAFavouriteWordIsNotOneThatEverySentenceNeeds() {
        let facts = facts([
            take("Maybe the lighthouse, maybe the harbour. That would have been maybe."),
            take("the the the the the would would would would"), take("Lighthouse lighthouse", daysAgo: 3),
            take("harbour", daysAgo: 100), take("harbour 2026 2026 2026 2026"),
        ])
        XCTAssertEqual(facts.favourites.map(\.text), ["harbour", "lighthouse", "maybe"], "as often as each other: by the letters")
        XCTAssertEqual(facts.favourites.map(\.count), [3, 3, 3])
        let lighthouse = facts.favourites[1]
        XCTAssertEqual(lighthouse.days.count, SpokenFacts.most)
        XCTAssertEqual(lighthouse.days[55], 1)
        XCTAssertEqual(lighthouse.days[52], 2)
        XCTAssertEqual(facts.favourites[0].days.reduce(0, +), 2, "one of them was too long ago for the field")
    }

    func testAnyWordCanBeAskedFor() throws {
        let facts = facts([take("Ёлка, ёлка и Café, CAFE")])
        XCTAssertEqual(facts.word("елка")?.count, 2)
        XCTAssertEqual(facts.word("елка")?.text, "ёлка")
        XCTAssertEqual(facts.word("  café! ")?.count, 2)
        let never = try XCTUnwrap(facts.word("lighthouse keeper"))
        XCTAssertEqual(never.text, "lighthouse")
        XCTAssertEqual(never.count, 0)
        XCTAssertEqual(never.days, [Int](repeating: 0, count: 56))
        XCTAssertNil(facts.word(" … "))
    }

    func testTheDatesOfTheField() {
        let calendar = { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt; return calendar }()
        XCTAssertTrue(calendar.isDate(SpokenFacts.date(of: 55, today: now, timeZone: utc), inSameDayAs: now))
        XCTAssertTrue(calendar.isDate(SpokenFacts.date(of: 52, today: now, timeZone: utc), inSameDayAs: now.addingTimeInterval(-3 * 86_400)))
    }

    func testCountingCanStopInTheMiddle() {
        let takes = [take("lantern"), take("harbour"), take("harbour")]
        let counted = SpokenFacts(
            counting: takes.lazy.prefix { $0.text != "harbour" }.compactMap { Optional($0) }, today: now, timeZone: utc
        )
        XCTAssertEqual(counted.word("lantern")?.count, 1)
        XCTAssertEqual(counted.word("harbour")?.count, 0)
        XCTAssertFalse(counted.isEmpty)
        XCTAssertTrue(facts([]).isEmpty)
    }

    func testYearsOfDictationsTakeAMoment() {
        let sentence = "So the harbour is where we meet, and maybe Tamar brings the lamp for the lighthouse keeper number "
        let takes = (0..<5_000).map { take(sentence + sentence + String($0 % 900), daysAgo: Double($0) / 12) }
        let start = Date()
        let facts = facts(takes)
        XCTAssertEqual(facts.favourites.first?.count, 10_000)
        // Beside the main thread, and in a debug build: a release build is many times faster.
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }
}
