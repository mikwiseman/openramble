import XCTest
@testable import DictationCore

final class EnglishEyesRuleTests: XCTestCase {
    typealias Rule = EnglishEyesRule

    func testSixteenOrSeventeenDifferentWordsNoLongerChangeWhoseReadingStands() {
        let words = (1...100).map(String.init)
        let eyes = words.joined(separator: " ")
        for missing in [16, 17] {
            let lips = words.dropLast(missing).joined(separator: " ")
            XCTAssertEqual(Rule.choose(.believed, eyes: eyes, lips: lips, seconds: 15), .eyes)
            XCTAssertEqual(Rule.choose(.unsure, eyes: eyes, lips: lips, seconds: 15), .today)
        }
    }

    func testRateUsesTheTakeLengthAndLoopsAreNotSilence() {
        let text = "one two three four five six seven eight"
        XCTAssertFalse(Rule.runaway(text, seconds: 1))
        XCTAssertTrue(Rule.runaway(text, seconds: 0.999))
        XCTAssertFalse(Rule.runaway("", seconds: 0))
        XCTAssertTrue(Rule.loops(String(repeating: "a b c ", count: 8)))
        XCTAssertTrue(Rule.loops(String(repeating: "well um er uh ", count: 6)))
        XCTAssertFalse(Rule.loops(String(repeating: "a b c ", count: 7)))
        XCTAssertFalse(Rule.loops("one two three four five one one one one six seven eight nine ten eleven"))
    }

    /// Slow enough to be said, and nobody says it: a model that lost its way writes the same sentence to the end.
    func testALongPhraseFiveTimesInARowIsALoop() {
        let start = "First we take the blue one and put it down there. "
        for phrase in ["And I will write on it. ", "and then we go on to ", "so now I am going to show you how to do it "] {
            XCTAssertTrue(Rule.loops(start + String(repeating: phrase, count: 5)), phrase)
            XCTAssertTrue(Rule.loops(start + String(repeating: phrase, count: 5) + start + start), phrase)
            XCTAssertFalse(Rule.loops(start + String(repeating: phrase, count: 4)), "people do say things four times")
            XCTAssertFalse(Rule.says(start + String(repeating: phrase, count: 5), seconds: 60), phrase)
        }
    }

    func testAShortSentenceFiveTimesInARowIsALoopToo() {
        XCTAssertTrue(Rule.loops(String(repeating: "I will do it. ", count: 5)))
        XCTAssertTrue(Rule.loops("Well then " + String(repeating: "please close the door ", count: 5)))
        XCTAssertFalse(Rule.loops(String(repeating: "I will do it. ", count: 4)), "people do say things four times")
    }

    /// Each thing in a list can have the same word before it. A model that is stuck says the same after it, too.
    func testAListIsNoLoop() {
        for list in ["no eggs, no milk, no sugar, no flour, no butter, no salt", "без яиц, без молока, без сахара, без муки, без масла, без соли"] {
            XCTAssertFalse(Rule.loops(list), list)
        }
        XCTAssertFalse(Rule.loops("Run, run north. Run, run south. Run, run east. Run, run west."))
        for stuck in [
            "zero zero one, zero zero two, zero zero one, zero zero two",
            "zero zero zero zero zero zero zero zero one two three four",
            "no no no no no no no no no no no no", "you know you know you know you know you know you know",
            "we meet at six the the the the the the the the", "no eggs no milk no eggs no milk no eggs no milk no eggs",
        ] { XCTAssertTrue(Rule.loops(stuck), stuck) }
    }
}
