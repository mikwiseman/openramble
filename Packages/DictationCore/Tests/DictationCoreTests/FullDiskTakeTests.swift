import XCTest
@testable import DictationCore

@MainActor
final class FullDiskTakeTests: XCTestCase {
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

    func testFailedHistoryCopyLeavesRebuiltSoundEvenAfterPaste() async throws {
        let capture = try DiskCapture(directory, samples, failed: true)
        try await dictate("Words.", capture, historyKeeps: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.rebuilt.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.url.path))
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

extension FullDiskTakeTests {
    func testNoFileIsNotReportedAsSaved() async throws {
        try await dictate(nil, DiskCapture(directory, samples, failed: true, canRebuild: false))
        XCTAssertEqual(notices.count, 1)
        XCTAssertFalse(notices[0].message.contains("audio is saved"))
    }

    func testNoFileIsNotReportedAsSavedAfterAnEmptyResult() async throws {
        try await dictate("", DiskCapture(directory, samples, failed: true, canRebuild: false))
        XCTAssertEqual(notices.count, 1)
        XCTAssertFalse(notices[0].message.contains("audio is saved"))
    }
}

extension FullDiskTakeTests {
    func testFailedEditKeepsTheInstructionWithoutPastingIt() async throws {
        let capture = try DiskCapture(directory, samples)
        try await dictate("Make it shorter.", capture, failEdit: true)
        XCTAssertEqual(archived.first?.0, "Make it shorter.")
        XCTAssertEqual(archived.first?.1, capture.url)
    }
}

extension FullDiskTakeTests {
    func testDeleteAllWhileAPasteIsUnconfirmedDiscardsTheFailure() async throws {
        let capture = try DiskCapture(directory, samples)
        let inserter = UnconfirmedPaste()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "Waiting.", audioDuration: 2, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.onTakeFinished = { [weak self] words, url, _, _, _ in
            self?.archived.append((words, url))
            return true
        }
        controller.onNotice = { [weak self] in self?.notices.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .inserting }
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteStoppedTakes()
        await inserter.gate.open()
        try await until { controller.state == .idle }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertNil(controller.pendingRecovery)
        XCTAssertTrue(notices.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.url.path))
    }

    func testDeleteAllCatchesAFileRefusedByHistory() async throws {
        let capture = try DiskCapture(directory, samples)
        let controller = try await dictate("Waiting.", capture, failPaste: true, historyKeeps: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.url.path))
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteStoppedTakes()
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

extension FullDiskTakeTests {
    func testDeleteAllBeforeTheWordlessFileArrives() async throws {
        let gate = Gate()
        let capture = MilestoneCapture(samples: samples, readable: gate, durable: gate)
        let controller = try await dictate("", capture)
        XCTAssertTrue(archived.isEmpty)
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteStoppedTakes()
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
        controller.onTakeFinished = { [weak self] words, url, _, _, _ in
            self?.archived.append((words, url))
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .transcribing }
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteStoppedTakes()
        await gate.open()
        try await until { controller.state == .idle }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.url.path))
    }
}

extension FullDiskTakeTests {
    func testDeleteAllBeforeTheWordlessFileArrivesInTemporaryHistory() async throws {
        let gate = Gate()
        let capture = MilestoneCapture(samples: samples, readable: gate, durable: gate)
        let controller = try await dictate("", capture, off: true)
        XCTAssertTrue(archived.isEmpty)
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteStoppedTakes()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        try await drainDisposer()
        XCTAssertTrue(archived.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.fileURL.path))
    }
}
