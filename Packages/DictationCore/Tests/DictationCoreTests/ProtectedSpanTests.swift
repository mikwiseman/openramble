import XCTest
@testable import DictationCore

/// Protected spans: pieces of text that no one touches after the dictionary.
///
/// The rules are intentionally conservative. False span suppresses dictionary and polisher
/// silently - a person sees an uncorrected term and does not understand why. Missed
/// span looks worse, but can be repaired with a dictionary. Therefore, wherever the choice is not obvious,
/// “not span” is selected.
final class ProtectedSpanDetectorTests: XCTestCase {
    private func texts(_ text: String) -> [String] {
        ProtectedSpanDetector.detect(in: text).map(\.text)
    }

    // MARK: - Baktiki

    // MARK: - Paths

    // MARK: - Flags

    // MARK: - Identifiers

    // MARK: - Brackets and quotation marks

    /// Cutting off the brackets has no right to turn ordinary speech into a span.
    ///
    /// A false span silently suppresses the dictionary and the polisher, and that
    /// is worse than a missed one: the person sees an uncorrected term and does
    /// not understand why.
    func testBracketsAroundOrdinarySpeechStillGiveNoSpans() {
        XCTAssertEqual(texts("\u{044D}\u{0442}\u{043E} (\u{0438}/\u{0438}\u{043B}\u{0438}) \u{0442}\u{043E}"), [])
        XCTAssertEqual(texts("«\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}, \u{043A}\u{0430}\u{043A} \u{0434}\u{0435}\u{043B}\u{0430}?»"), [])
        XCTAssertEqual(texts("\u{0440}\u{0430}\u{0431}\u{043E}\u{0442}\u{0430}\u{0435}\u{0442} (24/7)"), [])
        XCTAssertEqual(texts("«\u{0442}\u{0430}\u{0439}\u{043F}-\u{0441}\u{043A}\u{0440}\u{0438}\u{043F}\u{0442}»"), [])
        XCTAssertEqual(texts("\u{0441}\u{043C}\u{0435}\u{0448}\u{043D}\u{043E})))"), [])
        // Versions and domains in brackets remain the same as without them: they
        // are protected by the polisher's guard, and the dictionary has the right
        // to reach them.
        XCTAssertEqual(texts("\u{0432}\u{0435}\u{0440}\u{0441}\u{0438}\u{044F} (2.0.1)"), [])
        XCTAssertEqual(texts("\u{0441}\u{0430}\u{0439}\u{0442} «wai.computer»"), [])
        XCTAssertEqual(texts("\u{043E}\u{0442}\u{0434}\u{0430}\u{0439} «API»"), [])
    }

    // MARK: - General properties

    func testSpansNeverOverlapAndComeInOrder() {
        let text = "`\u{043A}\u{043E}\u{0434}` \u{043F}\u{043E}\u{0442}\u{043E}\u{043C} /usr/local/bin \u{0437}\u{0430}\u{0442}\u{0435}\u{043C} --flag \u{0438} AppState.shared"
        let spans = ProtectedSpanDetector.detect(in: text)
        XCTAssertEqual(spans.count, 4)
        for (earlier, later) in zip(spans, spans.dropFirst()) {
            XCTAssertLessThanOrEqual(earlier.range.upperBound, later.range.lowerBound)
        }
    }
}
