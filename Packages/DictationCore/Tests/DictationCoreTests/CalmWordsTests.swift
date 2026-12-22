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

    func testLaterWordsAreAddedAfterTheOnesShown() {
        var calm = CalmWords()
        XCTAssertTrue(calm.hear(said("I have a small")))
        XCTAssertEqual(calm.text, "I have a small")
        XCTAssertTrue(calm.hear(said("I have a small problem with the")))
        XCTAssertEqual(calm.text, "I have a small problem with the")
    }

    func testAShownWordStaysWhenTheEngineChangesItsMind() {
        var calm = CalmWords()
        calm.hear(said("the cs file is"))
        calm.hear(said("The C.S. file as long"))
        XCTAssertEqual(calm.text, "the cs file is long")
        calm.hear(said("The seas file is long"))
        XCTAssertEqual(calm.text, "the cs file is long")
    }

    func testNothingIsTakenAwayWhenLessIsHeard() {
        var calm = CalmWords()
        calm.hear(said("we meet at ten"))
        XCTAssertFalse(calm.hear(said("we meet")))
        XCTAssertFalse(calm.hear([]))
        XCTAssertEqual(calm.text, "we meet at ten")
    }

    func testAWordAtACutThroughSpeechWaits() {
        var calm = CalmWords()
        // The audio ended at 2.0 s: "prob" is the start of a word.
        calm.hear(said("a small prob"), cut: 1.7)
        XCTAssertEqual(calm.text, "a small")
        calm.hear(said("a small problem"))
        XCTAssertEqual(calm.text, "a small problem")
    }

    func testTheFullStopWaitsForTheNextWord() {
        var calm = CalmWords()
        calm.hear(said("we meet at ten."))
        XCTAssertEqual(calm.text, "we meet at ten", "the sentence may go on")
        calm.hear(said("we meet at ten or eleven."))
        XCTAssertEqual(calm.text, "we meet at ten or eleven")
        calm.hear(said("We meet at ten or eleven. Bring"))
        XCTAssertEqual(calm.text, "we meet at ten or eleven. Bring")
    }

    func testAMarkIsNotGivenToAnotherWord() {
        var calm = CalmWords()
        calm.hear(said("we meet at ten."))
        calm.hear(said("we meet at then, bring"))
        XCTAssertEqual(calm.text, "we meet at ten bring")
    }

    func testAWordHeardALittleLongerIsNotShownTwice() {
        var calm = CalmWords()
        calm.hear([.init(text: "tires", start: 1, end: 1.4, confidence: 1)])
        calm.hear([.init(text: "tires", start: 1, end: 1.6, confidence: 1),
                   .init(text: "and", start: 1.7, end: 1.9, confidence: 1)])
        XCTAssertEqual(calm.text, "tires and")
    }

    /// Two recognitions of one word can put its end a second apart, most of all
    /// before a pause. The word itself says that it is the same.
    func testAWordThatMovedIsNotShownTwice() {
        var calm = CalmWords()
        calm.hear([.init(text: "no", start: 1, end: 1.3), .init(text: "transcript.", start: 1.4, end: 1.9)])
        calm.hear([.init(text: "no", start: 1, end: 1.3), .init(text: "Transcript,", start: 1.9, end: 2.9),
                   .init(text: "instead", start: 3, end: 3.4)])
        XCTAssertEqual(calm.text, "no transcript, instead")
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

    func testMarksAloneAreNoWord() {
        var calm = CalmWords()
        calm.hear(said("wait …"))
        XCTAssertEqual(calm.text, "wait")
        XCTAssertFalse(calm.hear(said("wait …")))
        calm.hear(said("wait … what"))
        XCTAssertEqual(calm.text, "wait what")
    }
}
