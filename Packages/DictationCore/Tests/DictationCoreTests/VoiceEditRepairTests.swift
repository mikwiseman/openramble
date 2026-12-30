import XCTest
@testable import DictationCore

@MainActor
final class VoiceEditRepairTests: XCTestCase {
    func testPasteLastNeverReceivesTheInstructionAsReplacementText() async throws {
        for reply in ["  ", "Shorten it.", "shorten it", "Ready."] {
            let inserter = FakeInserter()
            let controller = DictationController(
                capture: FakeCapture(),
                transcribe: { _ in ASRResult(text: "Shorten it.", audioDuration: 1, processingDuration: 0) },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
            )
            var saved: String?
            var last: String?
            controller.onTakeFinished = { text, _, _, _, _ in saved = text; return true }
            controller.onDictationCompleted = { last = $0.finalText }
            controller.transformBeforeInsert = { _, _ in reply }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            controller.stop()
            let end = ContinuousClock.now + .seconds(60)
            while controller.state != .idle, ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(2))
            }
            let inserted = await inserter.insertedTexts
            let valid = reply == "Ready."
            XCTAssertEqual(inserted, valid ? [reply] : [])
            XCTAssertEqual(saved, valid ? reply : "Shorten it.")
            XCTAssertEqual(last, valid ? reply : nil)
            XCTAssertNil(controller.pendingRecovery)
        }
    }
}
