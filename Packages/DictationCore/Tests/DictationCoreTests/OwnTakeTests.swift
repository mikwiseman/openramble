import Foundation
import XCTest
@testable import DictationCore

@MainActor
final class OwnTakeTests: XCTestCase {
    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ predicate: @escaping () async -> Bool
    ) async -> Bool {
        let end = ContinuousClock.now + timeout
        while !(await predicate()), ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await predicate()
    }

    /// Take A queues its last pause, then Escape returns
    /// the controller to idle before detached abort reaches capture. Take B starts
    /// while A's capture context is still active. If B installs its live segment
    /// sink via the separate `setLiveSegmentSink` call before `startRecording`
    /// admission, A's still-active context is rebound to B's sink and A's queued
    /// pause feeds A's speculative transcript into B's recognizer.
    func testCancelledTakesLatePauseCannotReachNextTakesReader() async throws {
        let capture = RacyPauseCapture()
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let label = (samples.first ?? 0) > 0 ? "alpha" : "beta"
                return ASRResult(
                    text: label,
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.005
                )
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )

        // Take A begins and listens.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let aListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(aListening)

        // Hold A's abort so Escape -> idle -> B.begin runs while A's capture
        // context is still active (the exact BLOCKERS 14 interleaving).
        await capture.holdNextAbort()
        controller.cancel()
        let becameIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(becameIdle)

        // Start Take B while A's abort has not yet run.
        // When B calls setLiveSegmentSink (old racy path), RacyPauseCapture
        // immediately delivers A's queued pause to A's context sink (which was
        // just overwritten with B's sink!).
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let bListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(bListening)
        await capture.releaseAbort()

        // Finish Take B with B's negative-valued samples (same 38,400 length as A's pause).
        controller.stop()
        let bDone = await waitUntil { controller.state == .idle }
        XCTAssertTrue(bDone)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Beta"], "Take B must never accept cancelled Take A's queued speculative pause")
    }

}

private actor RacyPauseCapture: AudioCapturing {
    private final class Context: @unchecked Sendable {
        let session: DictationSessionID
        let url: URL
        var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
        init(session: DictationSessionID, url: URL, liveSink: (@Sendable (LiveSegmentEvent) -> Void)?) {
            self.session = session
            self.url = url
            self.liveSink = liveSink
        }
    }

    private var activeContext: Context?
    private var defaultLiveSink: (@Sendable (LiveSegmentEvent) -> Void)?
    private var startIndex = 0
    private var holdAbort = false
    private var abortGate: Gate?
    private var deliveredAPause = false

    func holdNextAbort() {
        holdAbort = true
        abortGate = Gate()
    }

    func releaseAbort() async {
        await abortGate?.open()
    }

    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async {
        defaultLiveSink = sink
        // Reproduces MicrophoneCapture.setLiveSegmentSink: mutating activeContext before admission!
        if let active = activeContext, !deliveredAPause {
            active.liveSink = sink
            deliveredAPause = true
            // A's queued pause runs on A's attachment queue right after B overwrote A's sink.
            let aSamples = [Float](repeating: 0.1, count: 32_000)
            active.liveSink?(.startSpeculative(samples: aSamples, baseOffset: 0))
        }
    }

    func startRecording() async throws -> URL {
        try await startRecording(session: DictationSessionID())
    }

    func startRecording(session: DictationSessionID) async throws -> URL {
        startIndex += 1
        let url = URL(fileURLWithPath: "/tmp/own-take-racy-\(startIndex).wav")
        // Supersede any old context cleanly on admission.
        activeContext = Context(session: session, url: url, liveSink: defaultLiveSink)
        return url
    }

    func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        liveSink: (@Sendable (LiveSegmentEvent) -> Void)?,
        looks: LiveLooks.Parameters?
    ) async throws -> URL {
        // Deliver the older session's queued pause to its original sink.
        if let old = activeContext, !deliveredAPause {
            deliveredAPause = true
            old.liveSink?(.startSpeculative(samples: Array(repeating: 0.1, count: 32_000), baseOffset: 0))
        }
        defaultLiveSink = liveSink
        let url = try await startRecording(session: session)
        disposition.register([url])
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        let url = activeContext?.url ?? URL(fileURLWithPath: "/tmp/own-take-racy.wav")
        activeContext = nil
        return (url, 2.4)
    }

    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        guard let active = activeContext, active.session == session else {
            throw AudioCaptureError.notRecording
        }
        activeContext = nil
        // B's 38,400 samples: 32,000 negative speech + 6,400 silence tail (matches A's speculative cut!).
        let bSamples = [Float](repeating: -0.1, count: 32_000) + [Float](repeating: 0, count: 6_400)
        return CapturedRecording(
            url: active.url,
            duration: Double(bSamples.count) / 16_000,
            samples: bSamples,
            consumedSampleCount: 0
        )
    }

    func abortRecording() async {}

    func abortRecording(session: DictationSessionID, expectedURL: URL?) async {
        if holdAbort {
            holdAbort = false
            await abortGate?.pass()
        }
        if activeContext?.session == session {
            activeContext = nil
        }
    }
}
