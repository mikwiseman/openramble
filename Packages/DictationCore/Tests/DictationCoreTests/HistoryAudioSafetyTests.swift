import XCTest
@testable import DictationCore

/// When neither the live writer nor the in-memory rebuild can produce whole
/// audio for History, the transcript is still kept and the person is told once,
/// quietly, with existing words.
@MainActor
final class HistoryAudioSafetyTests: XCTestCase {
    private let samples = [Float](repeating: 0.1, count: 32_000)

    func testUnwritableAudioKeepsTextAndNotifiesOnceQuietly() async throws {
        let capture = UnwritableAudioCapture(samples: samples)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            disposer: nowhere(),
            pipeline: { _ in TextPipeline() }
        )

        var archivedTexts: [String] = []
        var audioAvailableFlags: [Bool] = []
        controller.onTakeFinished = { [weak controller] text, _, _, _, _ in
            archivedTexts.append(text)
            audioAvailableFlags.append(controller?.lastTakeHasWholeAudio ?? true)
            return true
        }
        controller.historyEndsWithApp = { false }

        try await dictate(controller)

        XCTAssertEqual(archivedTexts, ["Ship it Friday."])
        XCTAssertEqual(audioAvailableFlags, [false], "History must be told whole audio is unavailable")
        let notices = await overlay.notices
        XCTAssertEqual(notices.count, 1, "Expected one quiet notice when audio could not be saved: \(notices)")
        XCTAssertEqual(notices.first?.kind, .warning)
        XCTAssertEqual(notices.first?.message, "Couldn't save the audio.")
        XCTAssertEqual(notices.first?.wordsDidNotLand, false)
    }

    func testUnwritableAudioAfterCleanupEmptyMergesIntoOneNotice() async throws {
        let capture = UnwritableAudioCapture(samples: samples)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Ship it Friday. Scratch that.", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in ASRResult(text: "Ship it Friday. Scratch that.", audioDuration: 2, processingDuration: 0.05) },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            disposer: nowhere(),
            pipeline: { _ in TextPipeline() }
        )

        var archivedTexts: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in
            archivedTexts.append(text)
            return true
        }
        controller.historyEndsWithApp = { false }

        try await dictate(controller)

        XCTAssertEqual(archivedTexts, ["Ship it Friday. Scratch that."])
        let notices = await overlay.notices
        XCTAssertEqual(notices.count, 1, "Expected one merged notice: \(notices)")
        XCTAssertEqual(notices.first?.kind, .warning)
        XCTAssertEqual(notices.first?.message, "There were no words left to type. Couldn't save the audio.")
    }

    func testUnwritableAudioWithFailedInsertionMergesIntoOneNotice() async throws {
        let capture = UnwritableAudioCapture(samples: samples)
        let inserter = FakeInserter()
        await inserter.setError(.accessibilityPermissionDenied)
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            disposer: nowhere(),
            pipeline: { _ in TextPipeline() }
        )

        var archivedTexts: [String] = []
        var audioAvailableFlags: [Bool] = []
        controller.onTakeFinished = { [weak controller] text, _, _, _, _ in
            archivedTexts.append(text)
            audioAvailableFlags.append(controller?.lastTakeHasWholeAudio ?? true)
            return true
        }
        controller.historyEndsWithApp = { false }

        try await dictate(controller)

        XCTAssertEqual(archivedTexts, ["Ship it Friday."])
        XCTAssertEqual(audioAvailableFlags, [false], "History must be told whole audio is unavailable")
        let notices = await overlay.notices
        XCTAssertEqual(notices.count, 1, "Expected one merged notice: \(notices)")
        XCTAssertEqual(notices.first?.kind, .warning)
        XCTAssertEqual(notices.first?.message, "The words couldn't be pasted. They are waiting. Couldn't save the audio.")
        XCTAssertEqual(notices.first?.wordsDidNotLand, true)
        XCTAssertEqual(notices.first?.recoverableText, "Ship it Friday.")
    }

    /// The recording (and its in-memory samples / rebuild closure) must remain
    /// owned until History has confirmed whole audio, and the file must not be
    /// submitted for disposal before `onTakeFinished` returns.
    func testSamplesStayOwnedUntilHistoryConfirmsWholeAudio() async throws {
        let gate = Gate()
        let disposed = DisposedURLs()
        let disposer = RecordingFileDisposer(
            remove: { disposed.append($0) },
            exists: { _ in false },
            intentPersistence: { $0 }
        )
        weak var weakToken: OwnershipToken?
        let capture: GatedOwnedAudioCapture = {
            let token = OwnershipToken()
            weakToken = token
            return GatedOwnedAudioCapture(samples: samples, readableGate: gate, token: token)
        }()

        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            disposer: disposer,
            pipeline: { _ in TextPipeline() }
        )

        var historyCalled = false
        var tokenAliveDuringHistory = false
        var disposedBeforeHistory: [URL] = []
        controller.onTakeFinished = { _, _, _, _, _ in
            historyCalled = true
            tokenAliveDuringHistory = weakToken != nil
            disposedBeforeHistory = disposed.all
            return true
        }
        controller.historyEndsWithApp = { false }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listenEnd = ContinuousClock.now.advanced(by: .seconds(60))
        while controller.state != .listening, ContinuousClock.now < listenEnd {
            try await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()

        // Insertion completes from RAM while the writer is still draining.
        let insertEnd = ContinuousClock.now.advanced(by: .seconds(60))
        while await inserter.insertedTexts.isEmpty, ContinuousClock.now < insertEnd {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(historyCalled, "History must wait until whole audio is readable")
        XCTAssertTrue(disposed.all.isEmpty, "Recording must not be disposed before History confirms")
        XCTAssertNotNil(weakToken, "Owned capture samples must remain alive while waiting for whole audio")

        await gate.open()
        let idleEnd = ContinuousClock.now.advanced(by: .seconds(60))
        while controller.state != .idle, ContinuousClock.now < idleEnd {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(historyCalled)
        XCTAssertTrue(tokenAliveDuringHistory, "Samples must stay owned during History confirmation")
        XCTAssertTrue(disposedBeforeHistory.isEmpty, "File must not be disposed before History returns")
        let disposeEnd = ContinuousClock.now.advanced(by: .seconds(60))
        while disposed.all.isEmpty, ContinuousClock.now < disposeEnd {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(disposed.all, [capture.url])
    }

    private func dictate(_ controller: DictationController) async throws {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let startEnd = ContinuousClock.now.advanced(by: .seconds(60))
        while controller.state != .listening, ContinuousClock.now < startEnd {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        let stopEnd = ContinuousClock.now.advanced(by: .seconds(60))
        while controller.state != .idle, ContinuousClock.now < stopEnd {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(controller.state, .idle)
        try await Task.sleep(for: .milliseconds(80))
    }
}

/// For takes whose file is only a name. `/takes` can't be written, so the
/// app's own queue would try that deletion again for the rest of the run, and
/// every later test that waits for the queue would wait with it.
private func nowhere() -> RecordingFileDisposer {
    RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 })
}

private actor UnwritableAudioCapture: AudioCapturing {
    private let url = URL(fileURLWithPath: "/takes/unwritable-take.wav")
    private let samples: [Float]

    init(samples: [Float]) { self.samples = samples }
    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("disk full")
    }
    func freezeRecording() async throws -> CapturedRecording {
        let failed = Task<URL, Error> { throw CocoaError(.fileWriteOutOfSpace) }
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            disposition: RecordingDisposition(dispose: { [disposer = nowhere()] in disposer.submit($0) }),
            readableTask: failed,
            durableTask: failed,
            materializeRecovery: { throw CocoaError(.fileWriteOutOfSpace) }
        )
    }
    func abortRecording() async {}
}

private final class OwnershipToken: @unchecked Sendable {}

private final class DisposedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func append(_ url: URL) { lock.withLock { urls.append(url) } }
    var all: [URL] { lock.withLock { urls } }
}

private actor GatedOwnedAudioCapture: AudioCapturing {
    nonisolated let url = URL(fileURLWithPath: "/takes/gated-owned-take.wav")
    private let samples: [Float]
    private let readableGate: Gate
    private var token: OwnershipToken?

    init(samples: [Float], readableGate: Gate, token: OwnershipToken) {
        self.samples = samples
        self.readableGate = readableGate
        self.token = token
    }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("file-only stop is not used")
    }
    func freezeRecording() async throws -> CapturedRecording {
        let url = url
        let gate = readableGate
        let owned = token
        // Transfer ownership of the token exclusively into CapturedRecording.
        token = nil
        let readable = Task<URL, Error> {
            await gate.pass()
            return url
        }
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            disposition: RecordingDisposition(dispose: { [disposer = nowhere()] in disposer.submit($0) }),
            readableTask: readable,
            durableTask: readable,
            materializeRecovery: {
                _ = owned
                return url
            }
        )
    }
    func abortRecording() async {}
}
