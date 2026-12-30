import DictationCore
import XCTest

/// When a running take is looked at. The iPhone's `LiveTakeTests` pin the same
/// rule at the iPhone's pace, through the type that also cuts its pieces.
final class LiveLooksTests: XCTestCase {
    private static let frame = 1_600  // a tenth of a second

    /// Feeds tenths of a second and answers with the moments of the looks.
    private func looks(
        _ rule: inout LiveLooks, waiting: inout Int, speech: Bool, seconds: Double, allowed: Bool = true
    ) -> [Double] {
        (0..<Int((seconds * 10).rounded())).compactMap { _ in
            waiting += Self.frame
            let look = rule.hear(speech: speech, count: Self.frame, waiting: waiting, allowed: allowed)
            return look ? Double(waiting) / 16_000 : nil
        }
    }

    func testWhatWasReadAnotherWayIsNotLookedAtAgain() {
        var rule = LiveLooks(), waiting = 0
        _ = looks(&rule, waiting: &waiting, speech: true, seconds: 3)
        rule.spent()
        XCTAssertEqual(looks(&rule, waiting: &waiting, speech: false, seconds: 2), [], "nothing new was said")
        XCTAssertEqual(looks(&rule, waiting: &waiting, speech: true, seconds: 4), [9], "four seconds from the next word")
    }
}
