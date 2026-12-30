import XCTest
@testable import DictationCore

/// These rules look like a trifle, but it is on them that dictations in production break down:
/// a lost key release leaves the recording enabled, and an extra one
/// finalization inserts the text twice.
final class DictationStatePolicyTests: XCTestCase {

    // MARK: - Release the key

    // MARK: - Start

    // MARK: - Cancel

    // MARK: - Continued finalization

    func testFinalizationStopsOnCancellation() {
        XCTAssertFalse(
            DictationFinalizationPolicy.shouldContinue(
                state: .transcribing,
                cancellationRequested: true,
                taskCancelled: false
            ),
            "\u{041F}\u{043E}\u{0441}\u{043B}\u{0435} \u{0437}\u{0430}\u{043F}\u{0440}\u{043E}\u{0441}\u{0430} \u{043E}\u{0442}\u{043C}\u{0435}\u{043D}\u{044B} \u{0434}\u{043E}\u{0432}\u{043E}\u{0434}\u{0438}\u{0442}\u{044C} \u{0434}\u{043E} \u{0432}\u{0441}\u{0442}\u{0430}\u{0432}\u{043A}\u{0438} \u{043D}\u{0435}\u{043B}\u{044C}\u{0437}\u{044F}"
        )
        XCTAssertFalse(
            DictationFinalizationPolicy.shouldContinue(
                state: .transcribing,
                cancellationRequested: false,
                taskCancelled: true
            )
        )
    }

    func testFinalizationRefusesFromWrongState() {
        // If the state has already been reset to idle, then the session has been terminated -
        // it's too late to insert text.
        for state in [DictationState.idle, .preparing, .listening] {
            XCTAssertFalse(
                DictationFinalizationPolicy.shouldContinue(
                    state: state,
                    cancellationRequested: false,
                    taskCancelled: false
                ),
                "\u{0421}\u{043E}\u{0441}\u{0442}\u{043E}\u{044F}\u{043D}\u{0438}\u{0435} \(state)"
            )
        }
    }

    // MARK: - Microphone
}
