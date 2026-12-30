import XCTest
@testable import DictationCore

@MainActor
final class QuitDuringTakeTests: XCTestCase {
    private func until(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Quit did not reach the expected stage")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(3))
        }
    }

    /// "Delete all" leaves this one's draft alone, and no other.
    func testATakeIsBeingSaidUntilItsKeyComesUp() async throws {
        let gate = Gate()
        let controller = DictationController(
            capture: FakeCapture(), transcribe: { _ in
                await gate.pass()
                return ASRResult(text: "Done.", audioDuration: 2, processingDuration: 0.1)
            }, inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        XCTAssertNil(controller.takeBeingSaid)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        XCTAssertNotNil(controller.takeBeingSaid)
        XCTAssertEqual(controller.takeBeingSaid, controller.currentSessionID)
        controller.stop()
        XCTAssertNil(controller.takeBeingSaid)
        try await until { controller.state == .transcribing }
        XCTAssertNil(controller.takeBeingSaid)
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
    }

    func testADeclinedQuitBelongsOnlyToTheSameUnfinishedTakes() async throws {
        let gate = Gate()
        let controller = DictationController(
            capture: FakeCapture(), transcribe: { _ in
                await gate.pass()
                return ASRResult(text: "Done.", audioDuration: 2, processingDuration: 0.1)
            }, inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.isQuitting = true
        let now = ContinuousClock.now
        let refusal = DictationController.DeclinedQuit(controller: controller, at: now)
        controller.isQuitting = false
        XCTAssertTrue(refusal.allowsRepeat(controller: controller, meetingPending: false, at: now + .seconds(59)))
        XCTAssertFalse(refusal.allowsRepeat(controller: controller, meetingPending: false, at: now + .seconds(60)))
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        XCTAssertTrue(controller.isTakeWaiting)
        XCTAssertFalse(refusal.allowsRepeat(controller: controller, meetingPending: false))
        let both = DictationController.DeclinedQuit(controller: controller)
        await gate.open()
        controller.stop()
        try await until { !controller.hasUnfinishedTakes }
        XCTAssertFalse(both.allowsRepeat(controller: controller, meetingPending: false))
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        XCTAssertFalse(both.allowsRepeat(controller: controller, meetingPending: false))
        controller.cancel()
    }

    func testQuitStopsHandsFreeAndBlocksPressesThroughIdle() async throws {
        let gate = Gate()
        let capture = FakeCapture()
        let controller = DictationController(
            capture: capture, transcribe: { _ in
                await gate.pass()
                return ASRResult(text: "Done.", audioDuration: 2, processingDuration: 0.1)
            }, inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        var saved = 0
        controller.onTakeFinished = { _, _, _, _, _ in saved += 1; return true }
        controller.begin(handsFree: true, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.isQuitting = true
        XCTAssertEqual(controller.state, .transcribing)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        XCTAssertFalse(controller.isTakeWaiting)
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        XCTAssertEqual(saved, 1)
        controller.begin(handsFree: true, isEnabled: true, isModelReady: true)
        XCTAssertEqual(controller.state, .idle)
        controller.isQuitting = false
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        XCTAssertEqual(controller.state, .preparing)
        controller.cancel()
    }

    func testQuitDuringOpeningSurvivesLatePromotion() async throws {
        let gate = Gate()
        let capture = TrackedCapture()
        await capture.setStartGate(gate)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Done.", audioDuration: 2, processingDuration: 0.1) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        var filed = 0
        controller.onTakeFinished = { _, _, _, _, _ in filed += 1; return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { await capture.inFlight == 1 }
        controller.isQuitting = true
        controller.promoteToHandsFree()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        let stillRecording = await capture.isRecording
        let stops = await capture.stopCount
        XCTAssertFalse(stillRecording)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(filed, 1)
    }

    func testIdleDoesNotMeanTheLateHistoryCopyOrWriterFinished() async throws {
        let readable = Gate()
        let durable = Gate()
        let capture = MilestoneCapture(samples: [0.2], readable: readable, durable: durable)
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0.1) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recoveryForegroundGrace: .milliseconds(5)
        )
        var saved = false
        controller.onTakeFinished = { _, _, _, _, _ in saved = true; return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        controller.isQuitting = true
        XCTAssertFalse(saved)
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await readable.open()
        try await until { saved }
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await durable.open()
        try await until { !controller.hasUnfinishedTakes }
    }

    func testQuitCountsMemoryRebuildAfterBothDeadlines() async throws {
        let capture = StalledMemoryRebuild()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0.1) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingPreserveDeadline: .milliseconds(50), recoveryForegroundGrace: .milliseconds(5)
        )
        var timedOut = false
        controller.onStageFailure = { stage, _, timeout in
            if stage == .readableFile { timedOut = timeout }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { await capture.writing }
        try await until { controller.state == .idle && timedOut }
        controller.isQuitting = true
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await capture.gate.open()
        try await until { !controller.hasUnfinishedTakes }
        let writing = await capture.writing
        XCTAssertFalse(writing)
    }

    func testTimedOutRecoveryMoveStillOwnsTheTake() async throws {
        let gate = Gate()
        let controller = DictationController(
            capture: FakeCapture(), transcribe: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingRecovery: StalledRecoveryStore(gate: gate),
            recordingPreserveDeadline: .milliseconds(10)
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        controller.isQuitting = true
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
    }
}

private actor StalledMemoryRebuild: AudioCapturing {
    let gate = Gate()
    private(set) var writing = false
    private let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}

    func freezeRecording() async throws -> CapturedRecording {
        let failed = Task<URL, Error> { throw AudioCaptureError.writeFailed("no disk writer") }
        return CapturedRecording(
            url: url, duration: 2, samples: [Float](repeating: 0.2, count: 32_000),
            readableTask: failed, durableTask: failed, materializeRecovery: { await self.rebuild() }
        )
    }

    private func rebuild() async -> URL {
        writing = true
        await gate.pass()
        writing = false
        return url
    }
}

extension QuitDuringTakeTests {
    func testFailedRecognitionStillCountsARebuildAfterTheRecoveryDeadline() async throws {
        let capture = StalledMemoryRebuild()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingPreserveDeadline: .milliseconds(50), recoveryForegroundGrace: .milliseconds(5)
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { await capture.writing }
        try await until { controller.state == .idle }
        try await Task.sleep(for: .milliseconds(100))
        controller.isQuitting = true
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await capture.gate.open()
        try await until { !controller.hasUnfinishedTakes }
    }
}

extension QuitDuringTakeTests {
    func testCancellingANewTakeDoesNotReinstateAnOlderQuit() async throws {
        let gate = Gate()
        let controller = DictationController(
            capture: FakeCapture(), transcribe: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingRecovery: StalledRecoveryStore(gate: gate), recoveryForegroundGrace: .milliseconds(5)
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.isQuitting = true
        try await until { controller.state == .idle }
        let refusal = DictationController.DeclinedQuit(controller: controller)
        controller.isQuitting = false
        XCTAssertTrue(refusal.allowsRepeat(controller: controller, meetingPending: false))
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.cancel()
        try await until { controller.state == .idle }
        XCTAssertTrue(controller.hasUnfinishedTakes)
        XCTAssertFalse(refusal.allowsRepeat(controller: controller, meetingPending: false))
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
    }
}

extension QuitDuringTakeTests {
    func testQuitFollowsInterruptedAudioPastContainment() async throws {
        let capture = InterruptedCapture()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.interrupt(reason: "Disconnected")
        try await until { controller.state == .idle }
        controller.isQuitting = true
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await capture.gate.open()
        try await until { capture.hasPendingPreservation }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(controller.hasUnfinishedTakes)
        capture.writing.set(false)
        try await until { !controller.hasUnfinishedTakes }
    }

    func testQuitWaitsForFirstSweepAndNewDeletionNeedsItsOwnRefusal() async throws {
        let store = PausedDeletion()
        let controller = DictationController(
            capture: FakeCapture(), transcribe: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.deleteTakesLeftForRecovery()
        controller.isQuitting = true
        XCTAssertTrue(controller.hasUnfinishedTakes)
        let refusal = DictationController.DeclinedQuit(controller: controller)
        controller.isQuitting = false
        XCTAssertTrue(refusal.allowsRepeat(controller: controller, meetingPending: false))
        controller.deleteTakesLeftForRecovery()
        XCTAssertFalse(refusal.allowsRepeat(controller: controller, meetingPending: false))
        await store.gate.open()
        try await until { !controller.isDeletingRecovery }
        XCTAssertFalse(controller.hasUnfinishedTakes)
    }
}

private struct InterruptedCapture: AudioCapturing {
    let gate = Gate()
    let writing = MeasurementBox<Bool>()
    var hasPendingPreservation: Bool { writing.get() == true }
    func startRecording() async throws -> URL { URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav") }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { throw AudioCaptureError.notRecording }
    func abortRecording() async {}
    func containRecording(session: DictationSessionID, expectedURL: URL?) async {
        await gate.pass()
        writing.set(true)
    }
}

private struct PausedDeletion: RecordingRecoveryStoring {
    let gate = Gate()
    func preserve(_ source: URL) async throws -> URL? { nil }
    func deleteWaiting(before: Date, excluding: Set<URL>) async -> Bool {
        await gate.pass()
        return true
    }
}

extension QuitDuringTakeTests {
    /// The sound of a deleted take may not come back at the next start. Until that is
    /// written down, Quit has something to wait for.
    func testQuitWaitsUntilADeletionIsWrittenDown() async throws {
        let written = DispatchSemaphore(value: 0)
        defer { written.signal() }
        let removed = MeasurementBox<[URL]>()
        let capture = ClosingCapture()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            disposer: RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { files in
                removed.set((removed.get() ?? []) + files)
                _ = written.wait(timeout: .now() + 8)
                return files
            }),
            recordingReadableDeadline: .milliseconds(100)
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { capture.isFrozen.get() == true }
        var hasSwept = false
        controller.deleteTakesLeftForRecovery { _ in hasSwept = true }
        try await until { hasSwept }
        controller.isQuitting = true
        try await until { controller.state == .idle }
        await capture.closing.open()
        try await until { removed.get()?.contains(capture.url) == true }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(controller.hasUnfinishedTakes)
        XCTAssertTrue(DictationController.DeclinedQuit(controller: controller)
            .allowsRepeat(controller: controller, meetingPending: false), "a second Quit still goes")
        for _ in 0..<4 { written.signal() }
        try await until { !controller.hasUnfinishedTakes }
    }
}

/// Its file is still being closed when the take is over.
private struct ClosingCapture: AudioCapturing {
    let url = URL.temporaryDirectory.appending(path: "take-" + UUID().uuidString + ".wav")
    let closing = Gate()
    let isFrozen = MeasurementBox<Bool>()
    private let file = MeasurementBox<RecordingDisposition>()

    func startRecording() async throws -> URL { url }
    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        disposition.register([url])
        file.set(disposition)
        return url
    }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}
    func freezeRecording() async throws -> CapturedRecording {
        let closed = Task<URL, Error> { await closing.pass(); return url }
        isFrozen.set(true)
        return CapturedRecording(
            url: url, duration: 2, samples: nil, disposition: file.get() ?? RecordingDisposition(),
            readableTask: closed, durableTask: closed
        )
    }
}

extension QuitDuringTakeTests {
    func testALatePromotionWhileQuittingStillFilesTheTakeOnce() async throws {
        let gate = Gate()
        let capture = TrackedCapture()
        await capture.setStartGate(gate)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Done.", audioDuration: 2, processingDuration: 0.1) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        var filed = 0
        controller.onTakeFinished = { _, _, _, _, _ in filed += 1; return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { await capture.inFlight == 1 }
        controller.isQuitting = true
        controller.promoteToHandsFree()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        let stillRecording = await capture.isRecording
        XCTAssertFalse(stillRecording)
        XCTAssertEqual(filed, 1)
    }

    func testAnOverdueCopyFromMemoryStillBlocksQuit() async throws {
        let capture = SuspendedRebuild()
        defer { try? FileManager.default.removeItem(at: capture.file) }
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 1, processingDuration: 0) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingPreserveDeadline: .milliseconds(10)
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        controller.isQuitting = true
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await capture.gate.open()
        try await until { !controller.hasUnfinishedTakes }
    }

    func testDeleteAfterTheRecoveryDeadlineAlsoDeletesTheLateRebuild() async throws {
        let capture = SuspendedRebuild()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingPreserveDeadline: .milliseconds(10)
        )
        controller.historyEndsWithApp = { false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        let file = capture.file
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(controller.hasUnfinishedTakes)
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        await capture.gate.open()
        try await until { !controller.hasUnfinishedTakes }
        let marker = file.appendingPathExtension("marker")
        try Data([1]).write(to: marker)
        RecordingFileDisposer.shared.submit(marker)
        try await until { !FileManager.default.fileExists(atPath: marker.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testDeleteAllAfterAWriterTimedOutRemovesTheUnpublishedRecording() async throws {
        let gate = Gate()
        let capture = MilestoneCapture(samples: nil, readable: gate, durable: gate)
        let url = capture.fileURL
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingReadableDeadline: .milliseconds(20)
        )
        var notice: DictationNotice?
        controller.onNotice = { notice = $0 }
        controller.historyEndsWithApp = { false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        XCTAssertEqual(notice?.reason, .recordingFinishTimedOut)
        XCTAssertFalse(try XCTUnwrap(notice).message.contains("recording is saved"))
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        let marker = url.appendingPathExtension("marker")
        try Data([1]).write(to: marker)
        RecordingFileDisposer.shared.submit(marker)
        try await until { !FileManager.default.fileExists(atPath: marker.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDeleteAllReachesTheWriterThroughAStalledStopOrInterruption() async throws {
        for stage in StalledCapture.Stage.allCases {
            let capture = StalledCapture(stage: stage)
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
                microphoneStartDeadline: stage == .start ? .milliseconds(150) : .seconds(5)
            )
            controller.historyEndsWithApp = { false }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await until { capture.file.get() != nil }
            let file = try XCTUnwrap(capture.file.get())
            if stage != .start { try await until { controller.state == .listening } }
            if stage == .interrupted { controller.interrupt(reason: "Disconnected") }
            if stage == .failed { controller.stop() }
            if stage == .preserve { controller.preserveActiveRecording(reason: "Disconnected") }
            if stage != .freeze && stage != .readable {
                try await until { controller.state == .idle }
                XCTAssertEqual(file.state, .keepInBackground)
            } else {
                controller.stop()
                try await until { capture.stalled.get() == true }
            }
            controller.deleteTakesLeftForRecovery()
            await capture.gate.open()
            try await until { !controller.hasUnfinishedTakes }
            XCTAssertEqual(file.state, .deleteRequested, "\(stage)")
            XCTAssertFalse(controller.hasStoppedTakes, "\(stage)")
        }
    }
}

private actor SuspendedRebuild: AudioCapturing {
    let gate = Gate()
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    func startRecording() async throws -> URL { file }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 1) }
    func abortRecording() async {}
    func freezeRecording() async throws -> CapturedRecording {
        let failed = Task<URL, Error> { throw CocoaError(.fileWriteOutOfSpace) }
        return CapturedRecording(
            url: file, duration: 1, samples: [0.1], readableTask: failed, durableTask: failed,
            materializeRecovery: { [gate, file] in
                await gate.pass()
                try Data(count: 32_044).write(to: file)
                return file
            }
        )
    }
}

private struct StalledCapture: AudioCapturing {
    enum Stage: CaseIterable { case freeze, readable, interrupted, start, failed, preserve }
    let stage: Stage
    let gate = Gate()
    let file = MeasurementBox<RecordingDisposition>()
    let stalled = MeasurementBox<Bool>()
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")

    func startRecording() async throws -> URL { url }
    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        disposition.register([url])
        file.set(disposition)
        if stage == .start { await gate.pass() }
        return url
    }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}
    func containRecording(session: DictationSessionID, expectedURL: URL?) async { await gate.pass() }
    func freezeRecording() async throws -> CapturedRecording {
        if stage == .failed || stage == .preserve {
            file.get()?.keepInBackground()
            throw AudioCaptureError.deviceDisconnected
        }
        if stage == .freeze {
            stalled.set(true)
            await gate.pass()
        }
        let writer = Task<URL, Error> {
            stalled.set(true)
            await gate.pass()
            return url
        }
        return CapturedRecording(
            url: url, duration: 2, samples: nil, disposition: try XCTUnwrap(file.get()),
            readableTask: writer, durableTask: writer
        )
    }
}
