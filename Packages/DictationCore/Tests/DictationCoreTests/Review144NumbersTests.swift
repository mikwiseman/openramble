import XCTest
@testable import DictationCore

/// Invented transcripts only. Expected results protect the owner's words.
/// In each case the first transcript is Voice 5.1.
final class Review144NumbersTests: XCTestCase {
    private typealias Word = ASRResult.Word

    private func word(_ text: String, _ start: Double, _ end: Double) -> Word {
        Word(text: text, start: start, end: end, confidence: 0.95)
    }

    private func say(_ text: String) -> [Word] {
        text.split(separator: " ").enumerated().map { i, w in
            let at = 0.4 * Double(i)
            return word(String(w), at, at + 0.3)
        }
    }

    private func voice(_ score: Float = 0.7, _ count: Int = 80) -> [Float] {
        (0..<count).flatMap { _ in [score, score, -0.5, 1] }
    }

    private func ru(_ first: [Word], _ second: [Word], lock: [Float]? = nil) -> String {
        LeadingEar.write(second: second, first: first, lock: lock ?? voice(), today: "", todaysWords: []).text
    }

    func testKeepNegationBetweenTwoNumbers() {
        let first = [word("бери", 0, 0.3), word("1234", 0.4, 0.7), word("5678", 1.2, 1.5)]
        XCTAssertEqual(ru(first, say("бери 1234 не 5678")), "бери 1234 не 5678")
    }

    func testDoNotEatWordBesideCode() {
        let first = [word("назови", 0, 0.3), word("4182", 0.4, 1.1)]
        XCTAssertEqual(ru(first, say("назови только 4182")), "назови только 4182")
    }

    func testYearWithOffsetAppearsOnce() {
        let first = [word("за", 0, 0.3), word("2024", 0.4, 0.7), word("год", 1.2, 1.5)]
        let second = [first[0], word("2024", 0.8, 1.1), first[2]]
        XCTAssertEqual(ru(first, second), "за 2024 год")
    }

    func testShortNumberCannotReplaceWord() {
        XCTAssertEqual(ru(say("привези 12 коробок"), say("привези пару коробок")), "привези пару коробок")
    }

    func testNoNumberFromOtherVoiceWithoutPairs() {
        let first = [word("9274", 1.6, 2.3)]
        let second = [word("готово", 0.1, 0.5)]
        XCTAssertEqual(ru(first, second, lock: voice(0.7, 14) + voice(0.02, 30)), "готово")
    }

    func testForeignTailDoesNotBorrowOwnerLikeness() {
        let first = [word("код", 0, 0.3), word("1234", 0.4, 1.6), word("99", 2, 2.3)]
        XCTAssertEqual(ru(first, Array(first.prefix(2)), lock: voice(0.7, 23) + voice(0.01, 30)), "код 1234")
    }

    func testNormalCodeAndRefusedRangeControls() {
        let first = say("код 1234 готов")
        XCTAssertEqual(ru(first, say("код 1233 готов")), "код 1234 готов")
        let excluded = RefusedSound(5600..<12000)
        let kept = excluded.allowedWords(first)
        XCTAssertEqual(ru(kept, excluded.allowedWords(say("код 1233 готов"))), "код готов")
    }

    private func en(_ first: String, _ second: String?, locked: Bool = true) -> String? {
        let words = say(first)
        var writer = LeadingEnglish(first: words, length: (words.last?.end ?? 0) + 0.2)
        XCTAssertNotNil(writer.piece())
        writer.take(second, isLocked: locked)
        return writer.outcome()?.text
    }

    func testEnglishKeepsConnectorAndAdjacentWords() {
        for locked in [false, true] {
            XCTAssertEqual(en("use gate 1234 5678 today", "Use gate 1234 or 5678 today.", locked: locked),
                           "Use gate 1234 or 5678 today.")
            // With Voice Lock a word that only the second one has beside a number goes.
            XCTAssertEqual(en("please use 4831 today", "Please use only four eight three one today.", locked: locked),
                           locked ? "Please use 4831 today." : "Please use only 4831 today.")
        }
    }

    func testInternationalPhoneKeepsPlus() {
        XCTAssertEqual(en("please call +441234 today", "Please call four four one two three four today."),
                       "Please call +441234 today.")
    }

    func testLongerPhoneIsNotTruncatedToHalf() {
        XCTAssertEqual(en("please call 55501 today", "Please call 5550109876 today."), "Please call 5550109876 today.")
    }

    func testOrdinaryEnglishControls() {
        XCTAssertEqual(en("we need 2 or 3 people", "We need two or three people."), "We need two or three people.")
        XCTAssertEqual(en("we need 25 sheets by noon", "We need twenty five sheets by noon."),
                       "We need twenty five sheets by noon.")
        XCTAssertEqual(en("the code is one two three four", "The code is 1234."), "The code is 1234.")
        XCTAssertEqual(en("our code is 1133 today", "Our code is one one three three today."), "Our code is 1133 today.")
    }

    func testANilReplyNeverCreatesNumberOnlyDraft() {
        XCTAssertNil(en("call extension 1234", nil))
    }

    private func split(_ left: String, _ right: String, _ a: String, _ b: String) -> String? {
        let words = say(left + " " + right)
        let n = left.split(separator: " ").count
        var writer = LeadingEnglish(first: words, length: (words.last?.end ?? 0) + 0.2)
        XCTAssertEqual(writer.piece(until: words[n].start - 0.05), 0..<n)
        writer.take(a, isLocked: true, ending: .sentence)
        XCTAssertEqual(writer.piece()?.words, n..<words.count)
        writer.take(b, isLocked: true)
        return writer.outcome()?.text
    }

    func testIndependentNumbersOnOppositeSidesOfCut() {
        XCTAssertEqual(split("use code 1234", "2 or 3 people may enter", "Use code 1234.", "Two or three people may enter."),
                       "Use code 1234. Two or three people may enter.")
        XCTAssertEqual(split("pick one", "2 or 3 people may enter", "Pick one.", "Two or three people may enter."),
                       "Pick one. Two or three people may enter.")
    }

    func testHyphenatedNumberCutInTwo() {
        XCTAssertEqual(split("use code 294-0044", "never share it again", "Use code two nine four zero zero.", "Four four never share it again."),
                       "Use code 294-0044. Never share it again.")
    }

    func testLateSecondPieceDoesNotLoseOwnerWords() {
        let words = say("take the next exit and call extension 1234")
        var writer = LeadingEnglish(first: words, length: 3.5)
        XCTAssertEqual(writer.piece(until: 1.95), 0..<5)
        writer.take("Take the next exit and", isLocked: true, ending: .cut)
        XCTAssertEqual(writer.piece()?.words, 5..<8)
        writer.take(nil, isLocked: true)
        XCTAssertEqual(writer.outcome()?.text, "Take the next exit and call extension 1234")
    }
}
