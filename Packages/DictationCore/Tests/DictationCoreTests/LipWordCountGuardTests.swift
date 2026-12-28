import XCTest
@testable import DictationCore

final class LipWordCountGuardTests: XCTestCase {
    private let guardPolicy = LipWordCountGuard()

    func testExactHalfBoundaryAcrossShortAndLongTakes() {
        // (withoutLipsCount, lipsCount, expectedAllowed)
        let cases: [(Int, Int, Bool)] = [
            (1, 0, false),
            (1, 1, true),
            (2, 0, false),
            (2, 1, true),   // 1 is half of 2 -> keep lips
            (2, 2, true),
            (3, 1, false),  // 1 < 1.5 -> fewer than half -> keep without lips
            (3, 2, true),
            (4, 1, false),
            (4, 2, true),   // 2 is half of 4 -> keep lips
            (5, 2, false),  // 2 < 2.5 -> keep without lips
            (5, 3, true),
            (6, 2, false),
            (6, 3, true),
            (10, 4, false),
            (10, 5, true),
            (11, 5, false),
            (11, 6, true),
        ]
        for (baseCount, lipsCount, expected) in cases {
            let base = (0..<baseCount).map { "word\($0)" }.joined(separator: " ")
            let lips = (0..<lipsCount).map { "lip\($0)" }.joined(separator: " ")
            let decision = guardPolicy.evaluate(lipsText: lips, withoutLipsText: base)
            XCTAssertEqual(decision.allowsLips, expected, "base=\(baseCount) lips=\(lipsCount)")
            XCTAssertEqual(decision.withoutLipsWordCount, baseCount)
            XCTAssertEqual(decision.lipsWordCount, lipsCount)
            XCTAssertEqual(guardPolicy.choose(lipsText: lips, withoutLipsText: base), expected ? lips : base)
        }
    }

    func testPunctuationAndWhitespaceDoNotCountAsWords() {
        let base = "we meet at the harbor"
        // Only 2 real words padded with punctuation -> 2 < 2.5 -> rejected.
        let paddedCollapse = "we ... !!! --- harbor ???"
        XCTAssertEqual(LipWordCountGuard.wordCount(in: paddedCollapse), 2)
        XCTAssertFalse(guardPolicy.allows(lipsText: paddedCollapse, withoutLipsText: base))
        XCTAssertEqual(guardPolicy.choose(lipsText: paddedCollapse, withoutLipsText: base), base)

        // Pure punctuation / empty lips always rejected.
        XCTAssertFalse(guardPolicy.allows(lipsText: "   ... ! ", withoutLipsText: "hello"))
        XCTAssertFalse(guardPolicy.allows(lipsText: "", withoutLipsText: ""))
    }

    func testHyphenatedContractionsNumbersAndParagraphBreaksCountProperly() {
        XCTAssertEqual(LipWordCountGuard.wordCount(in: "don't stop CAT-9\u{2029}tomorrow\n\nplease"), 5)
        XCTAssertTrue(guardPolicy.allows(lipsText: "CAT-9 don't stop", withoutLipsText: "one two three four five six"))
        XCTAssertFalse(guardPolicy.allows(lipsText: "CAT-9 stop", withoutLipsText: "one two three four five"))
    }

    func testHesitationNeverPushesASentenceOut() {
        let sentence = "We meet at the harbor tomorrow"
        XCTAssertFalse(guardPolicy.allows(lipsText: "Um uh um uh", withoutLipsText: sentence))
        XCTAssertFalse(guardPolicy.allows(lipsText: "Um uh um. Send it.", withoutLipsText: sentence))
        XCTAssertTrue(guardPolicy.allows(lipsText: "Um, we meet at the barber tomorrow", withoutLipsText: sentence))
        XCTAssertTrue(guardPolicy.allows(lipsText: "Um", withoutLipsText: "Uh"))
        XCTAssertTrue(guardPolicy.allows(lipsText: "Um", withoutLipsText: "Hmm"))
    }

    func testLipReadingPolicyRejectsThreeWordCollapseToOneWord() {
        // Previously missed because LipReadingPolicy only guarded >= 4 words.
        XCTAssertFalse(LipReadingPolicy.isPlausibleJoinedText("cat", forTodayText: "the bat sat"))
        XCTAssertTrue(LipReadingPolicy.isPlausibleJoinedText("the cat", forTodayText: "the bat sat"))
    }
}
