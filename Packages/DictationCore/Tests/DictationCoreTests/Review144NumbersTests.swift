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

    private func en(_ first: String, _ second: String?, locked: Bool = true) -> String? {
        let words = say(first)
        var writer = LeadingEnglish(first: words, length: (words.last?.end ?? 0) + 0.2)
        XCTAssertNotNil(writer.piece())
        writer.take(second, isLocked: locked)
        return writer.outcome()?.text
    }

    func testInternationalPhoneKeepsPlus() {
        XCTAssertEqual(en("please call +441234 today", "Please call four four one two three four today."),
                       "Please call +441234 today.")
    }

    func testOrdinaryEnglishControls() {
        XCTAssertEqual(en("we need 2 or 3 people", "We need two or three people."), "We need two or three people.")
        XCTAssertEqual(en("we need 25 sheets by noon", "We need twenty five sheets by noon."),
                       "We need twenty five sheets by noon.")
        XCTAssertEqual(en("the code is one two three four", "The code is 1234."), "The code is 1234.")
        XCTAssertEqual(en("our code is 1133 today", "Our code is one one three three today."), "Our code is 1133 today.")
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
