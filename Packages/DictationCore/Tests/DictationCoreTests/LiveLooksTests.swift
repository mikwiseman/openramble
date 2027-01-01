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

    func testLookNowFiresAtOnceForUnspentSpeechWithoutAnotherFrame() {
        var rule = LiveLooks(parameters: .betweenPauses), waiting = 0
        // Speech heard while looks are off (before pointing) emits nothing, yet remembers speech.
        XCTAssertEqual(looks(&rule, waiting: &waiting, speech: true, seconds: 0.7, allowed: false), [])
        XCTAssertFalse(rule.lookNow(waiting: waiting), "below shortest duration")

        XCTAssertEqual(looks(&rule, waiting: &waiting, speech: true, seconds: 0.5, allowed: false), [])
        XCTAssertFalse(rule.lookNow(waiting: waiting, allowed: false), "not while speculative decode owns the engine")
        XCTAssertTrue(rule.lookNow(waiting: waiting), "looks immediately on first point, even while paused")
        XCTAssertFalse(rule.lookNow(waiting: waiting), "does not re-look when nothing new was said")

        // Preserves unspent speech across parameter updates.
        XCTAssertEqual(looks(&rule, waiting: &waiting, speech: true, seconds: 1.2, allowed: false), [])
        var updated = rule.with(parameters: .init(breath: nil, steady: .seconds(2), shortest: .seconds(1)))
        XCTAssertTrue(updated.lookNow(waiting: waiting))
    }
}
