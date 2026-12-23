import XCTest
@testable import OpenRamble

/// The keys of a keyboard attached to the iPad.
@MainActor
final class HomeKeysTests: XCTestCase {
    func testARecordingStartsOnlyWhereHomeIs() {
        let keys = HomeKeys()
        XCTAssertNil(keys.record(in: .idle), "the first run, or no speech model")
        XCTAssertFalse(keys.searches(in: .idle, covered: false))
        keys.isHome = true
        XCTAssertEqual(keys.record(in: .idle), .start)
        XCTAssertTrue(keys.searches(in: .idle, covered: false))
        XCTAssertFalse(keys.searches(in: .idle, covered: true))
    }

    /// Pressed twice at once, the key must not throw away what it began.
    func testTheSecondPressStopsOnlyWhatIsAlreadyRecorded() {
        let keys = HomeKeys()
        keys.isHome = true
        XCTAssertNil(keys.record(in: .starting))
        XCTAssertEqual(keys.record(in: .recording(since: .now)), .stop)
        XCTAssertEqual(keys.record(in: .paused(elapsed: 3)), .stop)
        XCTAssertFalse(keys.searches(in: .recording(since: .now), covered: false))
        keys.isHome = false
        XCTAssertEqual(keys.record(in: .recording(since: .now)), .stop, "what runs can be ended from anywhere")
    }

    func testSpaceIsALetterWhileSomethingIsTyped() {
        let read = TakeKeys(isRead: true, isSearching: false)
        XCTAssertTrue(read.plays && read.copies)
        let searching = TakeKeys(isRead: true, isSearching: true)
        XCTAssertFalse(searching.plays)
        XCTAssertTrue(searching.copies)
        let edited = TakeKeys(isRead: false, isSearching: false)
        XCTAssertFalse(edited.plays || edited.copies)
    }
}
