import XCTest
@testable import DictationCore

/// Addition to the main policy checks: states to which the usual scenario
/// does not reach, but in which the application gets from quick presses.
final class DictationStateEdgeCaseTests: XCTestCase {

    // MARK: - Busy

    func testEverySessionStateCountsAsBusy() {
        // Busyness protects against a second session over the first:
        // it is enough to forget one state to get two records at once
        // and two texts inserted mixed.
        XCTAssertFalse(DictationState.idle.isBusy)
        for state in [DictationState.preparing, .listening, .transcribing, .inserting] {
            XCTAssertTrue(state.isBusy, "\u{0421}\u{043E}\u{0441}\u{0442}\u{043E}\u{044F}\u{043D}\u{0438}\u{0435} \(state)")
        }
    }

    // MARK: - Start

    // MARK: - Speakerphone

    // MARK: - Record too short

    // MARK: - Continued finalization
}
