import XCTest
@testable import DictationCore

/// Training on edits and protected spans.
///
/// Editing inside the code is editing the code, not the term. Turn it into
/// the silent rule of future dictations is impossible: the person was repairing a specific line,
/// rather than teaching the application the language.
final class CorrectionLearningSpanTests: XCTestCase {
    func testPathEditsDoNotTeachTheDictionary() {
        let inserted = "\u{043B}\u{0435}\u{0436}\u{0438}\u{0442} \u{0432} /Users/mik/\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}/log"
        let proposals = CorrectionLearning.propose(
            original: inserted,
            edited: "\u{043B}\u{0435}\u{0436}\u{0438}\u{0442} \u{0432} /Users/mik/sentry/log",
            protecting: ProtectedSpanDetector.detect(in: inserted)
        )
        XCTAssertTrue(proposals.isEmpty)
    }
}
