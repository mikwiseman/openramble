import Foundation
import XCTest
@testable import DictationCore

@MainActor
final class RetryRecordingTests: XCTestCase {
    private struct Capture: AudioCapturing {
        let file: URL
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 1) }
        func abortRecording() async {}
    }

    func testRecoveryCanMoveTheFileBeforeTheNoticeReturns() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "take-retry.wav")
        try Data(repeating: 7, count: 32_000).write(to: source)
        let store = RecordingRecoveryStore(directory: root.appending(path: "RecoveredAudio"))
        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: Capture(file: source),
            transcribe: { _ in ASRResult(text: "Friday.", audioDuration: 1, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.onNotice = { [weak controller] notice in
            guard notice.wordsDidNotLand, let controller else { return }
            // Maintenance can already be moving this file on its own actor
            // before the next MainActor task starts.
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                _ = try? await store.preserve(source)
                done.signal()
            }
            XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
            let directory = root.appending(path: "RecoveredAudio")
            let moved = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "wav" }
            if let moved {
                XCTAssertTrue(controller.isProcessingRecording(moved))
                XCTAssertFalse(controller.isProcessingRecording(source))
            } else {
                XCTFail("Expected the recovery scan to have moved the take")
            }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = try XCTUnwrap(controller.pendingRecoveryFile)
        let kept = try await store.recordings()
        let destination = try XCTUnwrap(kept.first)
        XCTAssertTrue(waiting.owns(destination))
        XCTAssertFalse(controller.isProcessingRecording(destination))
        controller.retryLanded(waiting)
        for _ in 0..<12_000 where FileManager.default.fileExists(atPath: destination.path) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
