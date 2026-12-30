import XCTest
@testable import DictationCore

@MainActor
final class VoiceLockDeadlineTests: XCTestCase {
    func testWedgedSpeakerScanEndsUnavailableAndLateAnswerNeverPastes() async throws {
        let capture = FakeCapture()
        await capture.setBufferedSamples([Float](repeating: 0.1, count: 32_000))
        let inserter = FakeInserter()
        let first = ASRResult(text: "other speaker", words: [
            .init(text: "other", start: 0, end: 0.5), .init(text: "speaker", start: 0.6, end: 1.1),
        ], audioDuration: 2, processingDuration: 0)
        let controller = DictationController(
            capture: capture, transcribe: { _ in first }, transcribeSamples: { _ in first },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            transcriptionDeadline: { _ in .milliseconds(250) },
            recoveryForegroundGrace: .seconds(20)
        )
        var release: CheckedContinuation<Void, Never>?
        var saved: [(String, Bool)] = []
        controller.filterVoiceLockWords = { _, _ in
            await withCheckedContinuation { release = $0 }
            return .passThrough(.speakerMatched)
        }
        controller.onTakeFinished = { text, _, _, locked, _ in
            saved.append((text, locked))
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(release)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(saved.first?.0, "")
        XCTAssertEqual(saved.first?.1, true)
        release?.resume()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(saved.count, 1)
    }
}
