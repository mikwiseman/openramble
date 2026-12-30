import XCTest
@testable import DictationCore

/// Mode without holding down a key.
///
/// Previously, it was unattainable: a double click came when the session was already in progress,
/// and the attempt to start a new one did not pass the free state check. B
/// the mode was promised in the settings, but it was impossible to enable it.
@MainActor
final class HandsFreeTests: XCTestCase {
    private var capture: FakeCapture!
    private var inserter: FakeInserter!

    override func setUp() async throws {
        capture = FakeCapture()
        inserter = FakeInserter()
    }

    private func makeController() -> DictationController {
        DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "\u{0442}\u{0435}\u{043A}\u{0441}\u{0442}", audioDuration: 2, processingDuration: 0.1) },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
    }

    func testPromotionIsIgnoredWhenNothingIsRunning() {
        let controller = makeController()

        controller.promoteToHandsFree()

        XCTAssertFalse(controller.isHandsFreeActive, "\u{0411}\u{0435}\u{0437} \u{0441}\u{0435}\u{0441}\u{0441}\u{0438}\u{0438} \u{0432}\u{043A}\u{043B}\u{044E}\u{0447}\u{0430}\u{0442}\u{044C} \u{043D}\u{0435}\u{0447}\u{0435}\u{0433}\u{043E}")
    }
}
