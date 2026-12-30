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

    func testNobodyHasAnHourBeforeTheFirstWord() {
        let facts = facts([take("", hour: 9), take("…")])
        XCTAssertNil(facts.busiestHour)
        XCTAssertNil(facts.fastest)
        XCTAssertNil(facts.usualPace)
        XCTAssertEqual(facts.favourites, [])
        XCTAssertEqual(facts.paces, [])
    }

    func testUsualPaceWithTwoTakesIsBetweenThem() {
        let words = "one two three four five six seven eight nine ten"
        XCTAssertEqual(facts([take(words, seconds: 10), take(words, seconds: 5)]).usualPace, 90)
        XCTAssertEqual(facts([take(words, seconds: 10)]).usualPace, 60)
        XCTAssertNil(facts([]).usualPace)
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
}
