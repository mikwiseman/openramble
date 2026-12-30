import XCTest
@testable import DictationCore

@MainActor
final class FinalReadingPriorityTests: XCTestCase {
    private final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        var order: [String] { lock.withLock { events } }
        func note(_ event: String) { lock.withLock { events.append(event) } }

        func hold() async {
            await withTaskCancellationHandler {
                note("early")
                try? await Task.sleep(for: .seconds(5))
            } onCancel: { self.note("cancel") }
        }
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<15_000 where !condition() { try await Task.sleep(for: .milliseconds(4)) }
        XCTAssertTrue(condition())
    }

    func testEscapeCancelsTheRunningReadEvenAfterAnotherPieceWasQueued() async throws {
        let trace = Trace()
        let stream = StreamedSegmentRecognizer { _ in
            await trace.hold()
            return ASRResult(text: "", audioDuration: 2, processingDuration: 0)
        }
        stream.submit([0.3])
        try await waitFor { trace.order == ["early"] }
        stream.submit([0.4])
        stream.cancel()
        XCTAssertEqual(trace.order, ["early", "cancel"])
    }

    func testEscapeCancelsAnOverlappedReadEvenAfterAnotherPieceWasQueued() async throws {
        let trace = Trace()
        let stream = StreamedSegmentRecognizer { samples in
            if samples.count == 2 { await trace.hold() }
            return ASRResult(text: "one", audioDuration: 2, processingDuration: 0)
        }
        stream.submitOverlapped([0.2], baseOffset: 0, coreCount: 1, overlap: 0, endedUnbroken: true)
        stream.submitOverlapped([0.2, 0.3], baseOffset: 1, coreCount: 1, overlap: 1, endedUnbroken: false)
        try await waitFor { trace.order == ["early"] }
        stream.submit([0.4])
        stream.cancel()
        XCTAssertEqual(trace.order, ["early", "cancel"])
    }

    func testReleaseDoesNotStartANewSpeculativeDecode() async {
        let trace = Trace()
        let stream = StreamedSegmentRecognizer { _ in
            trace.note("early")
            return ASRResult(text: "", audioDuration: 2, processingDuration: 0)
        }
        stream.keyUp()
        stream.submitSpeculative([0.1], baseOffset: 0)
        _ = await stream.finish()
        XCTAssertEqual(trace.order, [])
    }
}
