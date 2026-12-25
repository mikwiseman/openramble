import XCTest
@testable import DictationCore

@MainActor
final class UncertainDestinationTests: XCTestCase {
    func testUnconfirmedLateAppLeavesTheWordsForManualPaste() async throws {
        var late = TargetApplication(bundleIdentifier: "test.second", processIdentifier: 2, localizedName: nil)
        late.requiresExplicitPaste = { true }
        var first = TargetApplication(bundleIdentifier: "test.first", processIdentifier: 1, localizedName: nil)
        first.reportedLate = { [late] in late }
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: FakeCapture(),
            transcribe: { _ in ASRResult(text: "A brief note.", audioDuration: 1, processingDuration: 0.01) },
            inserter: inserter, targetApplicationSnapshot: { [first] in first },
            overlay: FakeOverlay(), sounds: FakeSounds()
        )
        var notice: DictationNotice?
        var filed = 0
        controller.onNotice = { notice = $0 }
        controller.onTakeFinished = { _, _, _, _, _ in filed += 1; return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        controller.stop()
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.state != .idle, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let pastes = await inserter.targets
        let returns = await inserter.returnPresses
        XCTAssertTrue(pastes.isEmpty)
        XCTAssertEqual(returns, 0)
        XCTAssertEqual(filed, 1)
        XCTAssertEqual(notice?.insertionFailure, .targetChanged)
        XCTAssertEqual(notice?.recoverableText, "A brief note.")
        XCTAssertNotNil(controller.pendingRecovery)
    }
}
