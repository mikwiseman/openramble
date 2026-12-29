import Foundation
import XCTest
@testable import DictationCore

@MainActor
final class FullDiskRecordingTests: XCTestCase {
    private var directory: URL!
    private let samples = [Float](repeating: 0.1, count: 32_000)
    private var archived: [(String, URL)] = []
    private var notices: [DictationNotice] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func until(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(3))
        }
    }

    private func drainDisposer() async throws {
        let marker = directory.appending(path: "take-marker.wav")
        try Data([1]).write(to: marker)
        RecordingFileDisposer.shared.submit(marker)
        try await until { !FileManager.default.fileExists(atPath: marker.path) }
    }

    @discardableResult
    private func dictate(
        _ text: String?, _ capture: any AudioCapturing, failPaste: Bool = false,
        historyKeeps: Bool = true, off: Bool = false, failEdit: Bool = false
    ) async throws -> DictationController {
        let inserter = FakeInserter()
        if failPaste { await inserter.setError(.pasteNotRead) }
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                guard let text else { throw ASREngineError.inferenceFailed("injected") }
                return ASRResult(text: text, audioDuration: 2, processingDuration: 0.01)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }, recoveryForegroundGrace: .milliseconds(40)
        )
        controller.historyEndsWithApp = { off }
        controller.onNotice = { [weak self] in self?.notices.append($0) }
        controller.onTakeFinished = { [weak self] words, url, _, _, _ in
            self?.archived.append((words, url))
            return historyKeeps
        }
        if failEdit { controller.transformBeforeInsert = { _, _ in throw CocoaError(.fileReadUnknown) } }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        if failEdit {
            let inserted = await inserter.insertedTexts
            XCTAssertTrue(inserted.isEmpty)
            XCTAssertNil(controller.pendingRecovery)
        }
        try await drainDisposer()
        return controller
    }

    func testFailedPasteAndFailedHistoryLeaveTheOnlyFile() async throws {
        let capture = try DiskCapture(directory, samples)
        try await dictate("Ship it Friday.", capture, failPaste: true, historyKeeps: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.url.path))
    }

    func testCleanupThatLeftNoTextStillNeedsItsSoundWhenHistoryFails() async throws {
        let capture = try DiskCapture(directory, samples)
        try await dictate("Ship it Friday. Scratch that.", capture, historyKeeps: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.url.path))
    }

    func testHistoryOffStillDisposesOfTheSound() async throws {
        let capture = try DiskCapture(directory, samples)
        try await dictate("Ship it Friday.", capture, failPaste: true, historyKeeps: false, off: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.url.path))
    }

    func testHistoryGetsTheRebuiltFileEvenWhenThePasteSucceeded() async throws {
        let capture = try DiskCapture(directory, samples, failed: true)
        try await dictate("Words.", capture)
        XCTAssertEqual(archived.first?.1, capture.rebuilt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.rebuilt.path))
    }
}

private struct DiskCapture: AudioCapturing {
    let url: URL
    let rebuilt: URL
    let samples: [Float]
    let failed: Bool
    let canRebuild: Bool

    init(_ directory: URL, _ samples: [Float], failed: Bool = false, canRebuild: Bool = true) throws {
        self.samples = samples
        self.failed = failed
        self.canRebuild = canRebuild
        url = directory.appending(path: "take-source.wav")
        rebuilt = directory.appending(path: "memory-recovery-source.wav")
        if !failed || canRebuild { try Data(count: failed ? 46 : 64_044).write(to: url) }
    }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { throw CancellationError() }
    func abortRecording() async {}

    func freezeRecording() async throws -> CapturedRecording {
        let file = Task<URL, Error> {
            if failed { throw CocoaError(.fileWriteOutOfSpace) }
            return url
        }
        return CapturedRecording(
            url: url, duration: 2, samples: samples, readableTask: file, durableTask: file,
            materializeRecovery: {
                guard canRebuild else { throw CocoaError(.fileWriteOutOfSpace) }
                try Data(count: 64_044).write(to: rebuilt)
                return rebuilt
            }
        )
    }
}

extension FullDiskRecordingTests {
    func testNoFileIsNotReportedAsSaved() async throws {
        try await dictate(nil, DiskCapture(directory, samples, failed: true, canRebuild: false))
        XCTAssertEqual(notices.count, 1)
        XCTAssertFalse(notices[0].message.contains("recording is saved"))
    }

    func testNoFileIsNotReportedAsSavedAfterAnEmptyResult() async throws {
        try await dictate("", DiskCapture(directory, samples, failed: true, canRebuild: false))
        XCTAssertEqual(notices.count, 1)
        XCTAssertFalse(notices[0].message.contains("recording is saved"))
    }
}

extension FullDiskRecordingTests {
    func testFailedEditWithHistoryOffKeepsOnlyTemporaryAudio() async throws {
        let capture = try DiskCapture(directory, samples, failed: true)
        try await dictate("Make it shorter.", capture, off: true, failEdit: true)
        XCTAssertEqual(archived.first?.0, "")
        XCTAssertEqual(archived.first?.1, capture.rebuilt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.rebuilt.path))
    }

    func testFailedEditKeepsTheInstructionWithoutPastingIt() async throws {
        let capture = try DiskCapture(directory, samples)
        try await dictate("Make it shorter.", capture, failEdit: true)
        XCTAssertEqual(archived.first?.0, "Make it shorter.")
        XCTAssertEqual(archived.first?.1, capture.url)
    }
}

extension FullDiskRecordingTests {
    func testDeleteAllWhileAPasteIsUnconfirmedKeepsOnlyTheWordsOnTheCard() async throws {
        let capture = try DiskCapture(directory, samples)
        let inserter = UnconfirmedPaste()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "Waiting.", audioDuration: 2, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.onTakeFinished = { [weak self, weak controller] words, url, _, _, _ in
            if controller?.isRunningTakeDeleted != true { self?.archived.append((words, url)) }
            return true
        }
        controller.onNotice = { [weak self] in self?.notices.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .inserting }
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        await inserter.gate.open()
        try await until { controller.state == .idle }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertEqual(controller.pendingRecovery?.text, "Waiting.")
        XCTAssertNil(controller.pendingRecoveryFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.url.path))
    }

    func testDeleteAllDuringSlowArchiveWaitStillPublishesWaitingWords() async throws {
        let gate = Gate()
        let capture = MilestoneCapture(samples: samples, readable: gate, durable: gate)
        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "Waiting.", audioDuration: 2, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        var archiving = false
        var noticeSawPendingRecovery: Bool?
        controller.onTakeFinished = { [weak self, weak controller] words, url, _, _, _ in
            if controller?.isRunningTakeDeleted != true { self?.archived.append((words, url)) }
            return true
        }
        controller.onNotice = { [weak self, weak controller] notice in
            noticeSawPendingRecovery = controller?.pendingRecovery?.text == "Waiting."
            self?.notices.append(notice)
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.historyEndsWithApp = { archiving = true; return false }
        controller.stop()
        try await until { archiving }
        // Paste already failed and archiveTake is suspended waiting for the WAV.
        controller.releaseDeliveredWords()
        controller.deleteTakesLeftForRecovery()
        XCTAssertNil(controller.pendingRecovery)

        await gate.open()
        try await until { controller.state == .idle }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertEqual(noticeSawPendingRecovery, true)
        XCTAssertEqual(controller.pendingRecovery?.text, "Waiting.")
        XCTAssertNil(controller.pendingRecoveryFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.fileURL.path))
    }

    func testDeleteAllCatchesAFileRefusedByHistory() async throws {
        let capture = try DiskCapture(directory, samples)
        let controller = try await dictate("Waiting.", capture, failPaste: true, historyKeeps: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.url.path))
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        try await drainDisposer()
        XCTAssertNil(controller.pendingRecovery)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.url.path))
    }
}

private actor UnconfirmedPaste: TextInserting {
    let gate = Gate()
    func insert(_ text: String, into target: TargetApplication?) async throws {
        await gate.pass()
        throw TextInsertionError.pasteNotRead
    }
    func pressReturn() async throws {}
    nonisolated func frontmostApplication() -> TargetApplication? { nil }
}

extension FullDiskRecordingTests {
    func testDeleteAllBeforeTheWordlessFileArrives() async throws {
        let gate = Gate()
        let capture = MilestoneCapture(samples: samples, readable: gate, durable: gate)
        let controller = try await dictate("", capture)
        XCTAssertTrue(archived.isEmpty)
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.fileURL.path))
    }

    func testDeleteWhileRecognizingDoesNotRecreateHistory() async throws {
        let gate = Gate()
        let capture = try DiskCapture(directory, samples)
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                await gate.pass()
                return ASRResult(text: "Waiting.", audioDuration: 2, processingDuration: 0)
            }, inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.onTakeFinished = { [weak self, weak controller] words, url, _, _, _ in
            if controller?.isRunningTakeDeleted != true { self?.archived.append((words, url)) }
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .transcribing }
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        await gate.open()
        try await until { controller.state == .idle }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.url.path))
    }
}

extension FullDiskRecordingTests {
    func testDeleteAllBeforeTheWordlessFileArrivesInTemporaryHistory() async throws {
        let gate = Gate()
        let capture = MilestoneCapture(samples: samples, readable: gate, durable: gate)
        let controller = try await dictate("", capture, off: true)
        XCTAssertTrue(archived.isEmpty)
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.fileURL.path))
    }
}

extension FullDiskRecordingTests {
    func testManualPasteRetiresSoundMovedBeforeTheFailureNotice() async throws {
        let storeURL = directory.appending(path: "RecoveredAudio")
        let store = RecordingRecoveryStore(directory: storeURL)
        let capture = try DiskCapture(directory, samples)
        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                _ = try await store.preserve(capture.url)
                return ASRResult(text: "Waiting.", audioDuration: 2, processingDuration: 0)
            }, inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.historyEndsWithApp = { false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        let words = try XCTUnwrap(controller.pendingRecovery?.text)
        let unpasted = try await store.recordings()
        XCTAssertEqual(unpasted.count, 1)
        let retry = try XCTUnwrap(controller.pendingRecoveryFile)
        XCTAssertTrue(retry.owns(try XCTUnwrap(unpasted.first)))
        await inserter.setError(nil)
        try await inserter.insert(words, into: nil)
        controller.retryLanded(retry)
        try await until { !controller.hasUnfinishedTakes }
        try await drainDisposer()
        let nextLaunch = try await RecordingRecoveryStore(directory: storeURL).recordings()
        XCTAssertTrue(nextLaunch.isEmpty)
    }
}

extension FullDiskRecordingTests {
    @MainActor
    private func waiting(_ capture: DiskCapture, store: RecordingRecoveryStore) async throws -> DictationController {
        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "Same words.", audioDuration: 2, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        return controller
    }

    func testTwoIdenticalRetriesRetireIndependentlyEvenWhenTheSourceNameWasReused() async throws {
        let folder = directory.appending(path: "RecoveredAudio")
        let store = RecordingRecoveryStore(directory: folder)
        let first = try DiskCapture(directory, samples)
        let one = try await waiting(first, store: store)
        let firstFile = try XCTUnwrap(one.pendingRecoveryFile)
        let moved = try await store.preserve(first.url)
        XCTAssertTrue(firstFile.owns(try XCTUnwrap(moved)))
        let second = try DiskCapture(directory, samples)
        let two = try await waiting(second, store: store)
        let next = try await store.preserve(second.url)
        let other = try XCTUnwrap(next)
        let secondFile = try XCTUnwrap(two.pendingRecoveryFile)
        XCTAssertTrue(secondFile.owns(other))
        XCTAssertFalse(firstFile.owns(other))
        one.retryLanded(firstFile)
        try await until { !one.hasUnfinishedTakes }
        try await drainDisposer()
        let afterRestart = try await RecordingRecoveryStore(directory: folder).recordings()
        XCTAssertEqual(afterRestart.map(\.lastPathComponent), [other.lastPathComponent])
        two.retryLanded(secondFile)
        try await until { !two.hasUnfinishedTakes }
        try await drainDisposer()
        let empty = try await RecordingRecoveryStore(directory: folder).recordings()
        XCTAssertTrue(empty.isEmpty)
    }

    func testPasteDuringMoveEvenAfterTheCallerForgetsTheFile() async throws {
        let folder = directory.appending(path: "RecoveredAudio")
        let move = MoveGate()
        let store = RecordingRecoveryStore(directory: folder, fileManager: DelayedMove(move))
        let capture = try DiskCapture(directory, samples)
        let controller = try await waiting(capture, store: store)
        let copying = Task.detached { try await store.preserve(capture.url) }
        defer { move.resume.signal() }
        let entered = await Task.detached { move.waitForMove() }.value
        XCTAssertEqual(entered, .success)
        controller.retryLanded(try XCTUnwrap(controller.pendingRecoveryFile))
        XCTAssertNil(controller.pendingRecoveryFile)
        move.resume.signal()
        _ = try await copying.value
        try await until { !controller.hasUnfinishedTakes }
        try await drainDisposer()
        let afterRestart = try await RecordingRecoveryStore(directory: folder).recordings()
        XCTAssertTrue(afterRestart.isEmpty)
    }
}

private final class MoveGate: Sendable {
    let moved = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    func waitForMove() -> DispatchTimeoutResult { moved.wait(timeout: .now() + 5) }
}

private final class DelayedMove: FileManager, @unchecked Sendable {
    private let gate: MoveGate

    init(_ gate: MoveGate) {
        self.gate = gate
        super.init()
    }

    override func moveItem(at src: URL, to dst: URL) throws {
        try super.moveItem(at: src, to: dst)
        gate.moved.signal()
        _ = gate.resume.wait(timeout: .now() + 10)
    }
}

extension FullDiskRecordingTests {
    func testLateRebuildStaysOnlyWhenTheWordsAreLost() async throws {
        enum Outcome { case saved, deleted, failed }
        for outcome in [Outcome.saved, .deleted, .failed] {
            let capture = LateRebuild(directory: directory)
            let inserter = FakeInserter()
            if outcome == .failed { await inserter.setError(.pasteNotRead) }
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in ASRResult(text: "Bring the lantern.", audioDuration: 2, processingDuration: 0) },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                recordingPreserveDeadline: .milliseconds(100)
            )
            var copies = 0
            controller.historyEndsWithApp = { false }
            controller.onFinishedTake = { [weak controller] take in
                if controller?.isRunningTakeDeleted == true { return true }
                XCTAssertFalse(take.hasWholeAudio)
                copies += 1
                return outcome == .saved
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await until { controller.state == .listening }
            controller.stop()
            try await until { capture.writing.get() == true }
            if outcome == .deleted { controller.deleteTakesLeftForRecovery() }
            try await until { controller.state == .idle }
            XCTAssertEqual(copies, outcome == .deleted ? 0 : 1)
            await capture.gate.open()
            try await until { !controller.hasUnfinishedTakes }
            try await drainDisposer()
            XCTAssertEqual(FileManager.default.fileExists(atPath: capture.rebuilt.path), outcome == .failed, "\(outcome)")
            XCTAssertEqual(controller.hasStoppedTakes, outcome == .failed, "\(outcome)")
        }
    }
}

private struct LateRebuild: AudioCapturing {
    let directory: URL
    let gate = Gate()
    let writing = MeasurementBox<Bool>()
    private let name = UUID().uuidString
    var url: URL { directory.appending(path: "take-\(name).wav") }
    var rebuilt: URL { directory.appending(path: "memory-recovery-\(name).wav") }
    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { throw AudioCaptureError.notRecording }
    func abortRecording() async {}
    func freezeRecording() async throws -> CapturedRecording {
        let failed = Task<URL, Error> { throw CocoaError(.fileWriteOutOfSpace) }
        return CapturedRecording(
            url: url, duration: 2, samples: Array(repeating: 0.1, count: 32_000),
            readableTask: failed, durableTask: failed,
            materializeRecovery: {
                writing.set(true)
                await gate.pass()
                try Data(count: 64_044).write(to: rebuilt)
                return rebuilt
            }
        )
    }
}
