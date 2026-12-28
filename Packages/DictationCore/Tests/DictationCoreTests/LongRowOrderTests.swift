import XCTest
@testable import DictationCore

/// Check the order that LeadingEnglish.gaps requires BEFORE it constructs
/// a Swift Range. When reversed, running take directly trips a precondition.
final class LongRowOrderTests: XCTestCase {
    func testTwoUnwrittenCodesAtOneBoundary() {
        let first = [
            ASRResult.Word(text: "codes", start: 0, end: 0.3, confidence: 0.95),
            ASRResult.Word(text: "1234", start: 0.4, end: 0.8, confidence: 0.95),
            ASRResult.Word(text: "5678", start: 2, end: 2.4, confidence: 0.95)
        ]
        let words = first.map { WholeNumbers.Word(letters: LeadingEar.letters(of: $0.text), time: $0.start..<$0.end) }
        let edits = WholeNumbers.places(in: [words[0]], partners: [0], of: words)
        var partners = [0]
        for edit in edits { partners.replaceSubrange(edit.words, with: edit.number) }
        XCTAssertEqual(partners, [0, 1, 2], "gaps would construct a backwards Range from \(partners)")
        guard partners == [0, 1, 2] else { return }
        var writer = LeadingEnglish(first: first, length: 3)
        XCTAssertNotNil(writer.piece())
        writer.take("Codes.", isLocked: true)
        XCTAssertEqual(writer.outcome()?.text, "Codes 1234 5678.")
    }
}
