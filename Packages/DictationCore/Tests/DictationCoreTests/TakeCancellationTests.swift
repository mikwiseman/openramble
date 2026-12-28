import XCTest
@testable import DictationCore

@MainActor
final class TakeCancellationTests: XCTestCase {
    func testWatchdogWinsBeforeTheWorkerHandleIsPublished() async {
        let tasks = DeadlineTasks()
        let gate = Gate()
        let worker = Task { await gate.pass() }
        let watchdog = Task { await gate.pass() }
        tasks.cancelWork()
        tasks.install(work: worker, watchdog: watchdog)
        XCTAssertTrue(worker.isCancelled)
        await gate.open()
        await worker.value
        await watchdog.value
    }

    func testCancelledCameraWaitDoesNotRegisterOrAcceptReadyHints() async {
        let latch = ReadyLatch<Int>()
        let wait = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let start = ContinuousClock.now
            let missing = await latch.wait(upTo: .seconds(1))
            XCTAssertNil(missing)
            XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500))
            latch.resolve(42)
            let ready = await latch.wait(upTo: .seconds(1))
            XCTAssertNil(ready)
        }
        await wait.value
        XCTAssertEqual(latch.currentValue, 42)
    }

    func testEscapeCancelsTheMicrophoneWorkerEvenBeforeItReturnsAURL() async {
        let capture = OpeningMicrophone()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let started = await capture.started.wait(upTo: .seconds(2))
        XCTAssertEqual(started, true)
        controller.cancel()
        await capture.gate.open()
        let cancelled = await capture.finished.wait(upTo: .seconds(2))
        XCTAssertEqual(cancelled, true)
    }
}

private actor OpeningMicrophone: AudioCapturing {
    let gate = Gate()
    let started = ReadyLatch<Bool>()
    let finished = ReadyLatch<Bool>()

    func startRecording() async throws -> URL {
        started.resolve(true)
        await gate.pass()
        finished.resolve(Task.isCancelled)
        throw CancellationError()
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { throw CancellationError() }
    func abortRecording() async {}
}
