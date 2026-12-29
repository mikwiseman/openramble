import XCTest
@testable import DictationCore

/// How fast this Mac reads lips, and that nobody waits for what can't be in time.
final class LipPaceTests: XCTestCase {
    func testNobodyKnowsBeforeTheFirstFilm() {
        XCTAssertNil(LipPace().perSecond)
        XCTAssertTrue(LipPace().isRead(30, within: .milliseconds(1)))
    }

    func testTheLastFilmTellsHowLongTheNextOneTakes() {
        var pace = LipPace()
        pace.took(.seconds(1), for: 10, isDone: true)
        XCTAssertTrue(pace.isRead(28, within: .seconds(2.9)))
        XCTAssertFalse(pace.isRead(28, within: .seconds(2.7)))
        pace.took(.seconds(0.5), for: 10, isDone: true)
        XCTAssertTrue(pace.isRead(28, within: .seconds(2.7)), "it was busy with something else")
    }

    /// The person went on after a second, so nobody knows how long it would have taken.
    func testAReadingThatWasStoppedTookAtLeastSoLong() {
        var pace = LipPace()
        pace.took(.seconds(2), for: 10, isDone: true)
        pace.took(.seconds(1), for: 10, isDone: false)
        XCTAssertEqual(pace.perSecond, 0.2)
        pace.took(.seconds(3), for: 10, isDone: false)
        XCTAssertEqual(pace.perSecond, 0.3)
    }

    func testAShortFilmSaysLittleAboutALongOne() {
        var pace = LipPace()
        pace.took(.seconds(0.4), for: 1, isDone: true)
        XCTAssertEqual(pace.perSecond, 0.1)
        XCTAssertTrue(pace.isRead(1, within: .milliseconds(400)))
    }
}
