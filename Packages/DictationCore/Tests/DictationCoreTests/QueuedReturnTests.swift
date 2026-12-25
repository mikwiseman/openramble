import XCTest
@testable import DictationCore

@MainActor
final class QueuedReturnTests: XCTestCase {
    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ predicate: () -> Bool
    ) async -> Bool {
        let end = ContinuousClock.now + timeout
        while !predicate(), ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }

    func testNextTakeDuringInsertingIsNotDroppedWhenPressReturnFails() async throws {
        let capture = MultiTakeCapture()
        let returnGate = Gate()
        let inserter = FailingReturnInserter(returnGate: returnGate)
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                let n = capture.callCount
                return n == 1
                    ? ASRResult(text: "First take. Send it.", audioDuration: 2, processingDuration: 0.01)
                    : ASRResult(text: "Second take.", audioDuration: 2, processingDuration: 0.01)
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) }
        )

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.stop()

        // Wait until Take 1's text is inserted and pressReturn is in flight.
        let inReturn = await waitUntil { inserter.inPressReturnSync }
        XCTAssertTrue(inReturn)
        XCTAssertEqual(controller.state, .inserting)

        // User starts Take 2 during .inserting; Take 1's pressReturn immediately fails (< 20ms).
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await returnGate.open()

        // Take 2 must NOT be silently dropped: it must open the mic and transition to .listening.
        let secondListening = await waitUntil(timeout: .milliseconds(800)) {
            capture.startCountSync == 2 && controller.state == .listening
        }
        XCTAssertTrue(secondListening, "Take 2 begun during .inserting must not be forgotten when Take 1's pressReturn fails")

        controller.stop()
        let done = await waitUntil(timeout: .milliseconds(800)) { controller.state == .idle }
        XCTAssertTrue(done)
        let texts = inserter.inserted
        XCTAssertEqual(texts.count, 2, "Both Take 1 and Take 2 must insert their words")
    }
}

private final class MultiTakeCapture: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var calls = 0
    var startCountSync: Int { lock.withLock { starts } }
    var callCount: Int { lock.withLock { calls += 1; return calls } }

    func startRecording() async throws -> URL {
        let n = lock.withLock { () -> Int in starts += 1; return starts }
        return URL(fileURLWithPath: "/tmp/queued-return-\(n).wav")
    }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        (URL(fileURLWithPath: "/tmp/queued-return.wav"), 2.0)
    }
    func abortRecording() async {}
}

private final class FailingReturnInserter: TextInserting, @unchecked Sendable {
    private let returnGate: Gate
    private let lock = NSLock()
    private var inReturn = false
    private var insertedList: [String] = []
    var inPressReturnSync: Bool { lock.withLock { inReturn } }
    var inserted: [String] { lock.withLock { insertedList } }

    init(returnGate: Gate) { self.returnGate = returnGate }

    func insert(_ text: String, into target: TargetApplication?) async throws {
        lock.withLock { insertedList.append(text) }
    }

    func pressReturn() async throws {
        lock.withLock { inReturn = true }
        await returnGate.pass()
        throw TextInsertionError.modifiersStillHeld
    }

    func frontmostApplication() -> TargetApplication? { nil }
}
