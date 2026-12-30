import DictationCore
import XCTest

/// Words that are shown while they are spoken: one that stands stays.
final class CalmWordsTests: XCTestCase {
    /// Words of half a second, one after another, from `start`.
    private func said(_ text: String, from start: TimeInterval = 0) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(
                text: String(word), start: start + Double(index) / 2, end: start + Double(index) / 2 + 0.5, confidence: 1
            )
        }
    }

    func testNothingIsTakenAwayWhenLessIsHeard() {
        var calm = CalmWords()
        calm.hear(said("we meet at ten"))
        XCTAssertFalse(calm.hear(said("we meet")))
        XCTAssertFalse(calm.hear([]))
        XCTAssertEqual(calm.text, "we meet at ten")
    }

    /// A word said again later is a new word.
    func testAWordSaidTwiceIsShownTwice() {
        var calm = CalmWords()
        calm.hear(said("very"))
        calm.hear(said("very very good"))
        XCTAssertEqual(calm.text, "very very good")
        var later = CalmWords()
        later.hear(said("yes"))
        later.hear(said("yes", from: 4))
        XCTAssertEqual(later.text, "yes yes")
    }
}
