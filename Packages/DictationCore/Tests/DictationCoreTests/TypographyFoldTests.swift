import XCTest
@testable import DictationCore

/// Typography convolution: bring the writing to what a person would type by hand.
///
/// The stage is narrow by design. She repairs symbols that can be in dictation
/// only traces of someone else's edits or invisible garbage, and does not touch anything that
/// makes sense.
final class TypographyFoldTests: XCTestCase {
    /// The minus is not a hyphen, and this breaks flag recognition.
    func testMinusSignBecomesAHyphenSoFlagsStayFlags() {
        let folded = TypographyFold.fold("\u{043A}\u{043B}\u{044E}\u{0447} \u{2212}x \u{043F}\u{043E}\u{0441}\u{0442}\u{0430}\u{0432}\u{044C}")
        XCTAssertEqual(folded, "\u{043A}\u{043B}\u{044E}\u{0447} -x \u{043F}\u{043E}\u{0441}\u{0442}\u{0430}\u{0432}\u{044C}")
        XCTAssertEqual(ProtectedSpanDetector.detect(in: folded).map(\.kind), [.flag])
    }

    // MARK: - Spans
}
