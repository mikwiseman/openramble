import DictationCore
import XCTest

final class WordClockTests: XCTestCase {
    func testWordsTakeTheTimesTheyWereHeardAt() {
        let stored = [word("Hello", 0.5, 0.9), word("big", 1, 1.2), word("world", 1.5, 2)]
        let clock = WordClock(text: "Hello, big world.", stored: stored, duration: 3)
        XCTAssertEqual(clock.spans.map(\.lowerBound), [0.5, 1, 1.5])
        XCTAssertEqual(clock.spans.map(\.upperBound), [0.9, 1.2, 2])
    }

    func testACorrectedWordTakesTheTimeBetweenItsNeighbours() {
        let stored = [word("ask", 0, 0.4), word("clod", 0.5, 0.9), word("now", 1, 1.3)]
        let clock = WordClock(text: "Ask Claude now", stored: stored, duration: 2)
        XCTAssertEqual(clock.spans[1], 0.4..<1)
        // Words that were taken out leave no gap in what is counted.
        let shorter = WordClock(text: "Ask now", stored: stored, duration: 2)
        XCTAssertEqual(shorter.spans, [0..<0.4, 1..<1.3])
        // The answer keeps its time when the question gets the same word, or a long number.
        func times(_ said: String, as text: String) -> [Double] {
            let stored = said.split(separator: " ").enumerated().map { word(String($1), Double($0), Double($0 + 1)) }
            return WordClock(text: text, stored: stored, duration: Double(stored.count)).spans.map(\.lowerBound)
        }
        XCTAssertEqual(times("nine or ten 9", as: "9 or ten? 9."), [0, 1, 2, 3])
        XCTAssertEqual(times("one two three four five six seven eight right yes", as: "12345678, right? Yes."), [0, 8, 9])
    }

    func testWithoutTimesTheWordsShareTheSoundByTheirLength() {
        let clock = WordClock(text: "a abc", stored: [], duration: 4)
        XCTAssertEqual(clock.spans, [0..<1, 1..<4])
        XCTAssertEqual(WordClock(text: "", stored: [], duration: 4).spans, [])
        // An unknown length must not trap.
        XCTAssertEqual(WordClock(text: "a b", stored: [], duration: 0).spans, [0..<0, 0..<0])
    }

    func testTheTimesNeverGoBack() {
        let stored = [word("one", 2, 1), word("two", 0.5, 0.6), word("three", 9, 9.5)]
        let clock = WordClock(text: "one two and three four", stored: stored, duration: 5)
        XCTAssertEqual(clock.spans.count, 5)
        for (span, next) in zip(clock.spans, clock.spans.dropFirst()) {
            XCTAssertLessThanOrEqual(span.upperBound, next.lowerBound)
        }
    }

    func testTheWordsThatWereHeardAreCounted() {
        let stored = [word("one", 0, 1), word("two", 1, 2), word("three", 2, 3)]
        let clock = WordClock(text: "one two three", stored: stored, duration: 3)
        XCTAssertEqual(clock.heard(at: -1), 0)
        XCTAssertEqual(clock.heard(at: 0), 1)
        XCTAssertEqual(clock.heard(at: 1.5), 2)
        XCTAssertEqual(clock.heard(at: 60), 3)
        XCTAssertNil(clock.slice(of: 3, duration: 3))
        XCTAssertNotNil(clock.slice(of: 2, duration: 3))
    }

    private func word(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> WordTimestamp {
        WordTimestamp(text: text, start: start, end: end)
    }
}
