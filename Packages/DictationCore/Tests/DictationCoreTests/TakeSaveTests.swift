import XCTest
@testable import DictationCore

@MainActor
final class TakeSaveTests: XCTestCase {
    private var notices: [DictationNotice] = []
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func run(
        wordless: Bool = false, gate: Gate? = nil, writes: Bool = false, freeze: Gate? = nil, move: Gate? = nil
    ) async throws -> DictationController {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let capture = SaveCapture(url: folder.appending(path: "take.wav"), gate: gate, writes: writes, freeze: freeze)
        let recovery: any RecordingRecoveryStoring
        if let move { recovery = StalledRecoveryStore(gate: move) }
        else { recovery = RecordingRecoveryStore(directory: folder.appending(path: "Recovered")) }
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.inferenceFailed("injected") },
            transcribeSamples: { _ in
                if wordless { return ASRResult(text: "", audioDuration: 2, processingDuration: 0) }
                throw ASREngineError.inferenceFailed("injected")
            },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingRecovery: recovery,
            captureFreezeDeadline: freeze == nil ? .seconds(2) : .milliseconds(50),
            recordingPreserveDeadline: .milliseconds(250),
            recoveryForegroundGrace: move == nil ? .milliseconds(60) : .seconds(1)
        )
        controller.historyEndsWithApp = { false }
        controller.onNotice = { [weak self] notice in self?.notices.append(notice) }
        controller.onFinishedTake = { take in
            XCTAssertTrue(FileManager.default.fileExists(atPath: take.audio.path))
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        return controller
    }

    private func until(_ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done())
    }

    private func checkPending() {
        XCTAssertEqual(notices.count, 1)
        XCTAssertNil(notices.first?.recoveryAudio)
        XCTAssertTrue(notices.first?.message.contains("Saving recording") == true)
        XCTAssertFalse(notices.contains { $0.message.contains("is saved") || $0.message.contains("was kept") })
    }

    func testWordlessWriteAndRebuildFailImmediately() async throws {
        _ = try await run(wordless: true)
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices.first?.message.contains("The recording couldn’t be kept.") == true)
        XCTAssertFalse(notices.contains { $0.message.contains("is saved") })
    }

    func testRecognitionFailureThenDiskFull() async throws {
        let gate = Gate()
        let controller = try await run(gate: gate)
        checkPending()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes && self.notices.count == 2 }
        XCTAssertTrue(notices.last?.message.contains("The recording couldn’t be kept.") == true)
        XCTAssertNil(notices.last?.recoveryAudio)
    }

    func testRecognitionFailureOnlyOffersCommittedFile() async throws {
        let gate = Gate()
        let controller = try await run(gate: gate, writes: true)
        checkPending()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes && self.notices.count == 2 }
        let url = try XCTUnwrap(notices.last?.recoveryAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(notices.last?.message.contains("in your list") == true)
    }

    func testWordlessFailureAfterGraceIsReported() async throws {
        let gate = Gate()
        let controller = try await run(wordless: true, gate: gate)
        checkPending()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes && self.notices.count == 2 }
        XCTAssertTrue(notices.last?.message.contains("The recording couldn’t be kept.") == true)
    }

    func testWordlessSuccessAfterGraceIsReported() async throws {
        let gate = Gate()
        let controller = try await run(wordless: true, gate: gate, writes: true)
        checkPending()
        await gate.open()
        try await until { !controller.hasUnfinishedTakes && self.notices.count == 2 }
        XCTAssertTrue(notices.last?.message.contains("in Ramble") == true)
    }

    func testLateResultDoesNotInterruptAnotherTake() async throws {
        let gate = Gate()
        let controller = try await run(gate: gate)
        checkPending()
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        await gate.open()
        try await Task.sleep(for: .milliseconds(100))
        controller.cancel()
        try await until { !controller.hasUnfinishedTakes }
        XCTAssertEqual(notices.count, 1)
    }

    func testFreezeTimeoutDoesNotPromiseAFile() async throws {
        let gate = Gate()
        _ = try await run(freeze: gate)
        await gate.open()
        XCTAssertEqual(notices.first?.reason, .stopTimedOut)
        XCTAssertFalse(notices.contains { $0.message.contains("is saved") })
    }

    func testRecoveryMoveCommitsAfterItsDeadline() async throws {
        let move = Gate()
        let controller = try await run(writes: true, move: move)
        checkPending()
        await move.open()
        try await until { !controller.hasUnfinishedTakes && self.notices.count == 2 }
        XCTAssertEqual(notices.last?.recoveryAudio, folder.appending(path: "take.wav"))
    }

    func testDeleteAllDuringPendingMovePreventsLateNotice() async throws {
        let move = Gate()
        let controller = try await run(writes: true, move: move)
        checkPending()
        controller.deleteTakesLeftForRecovery()
        await move.open()
        let path = folder.appending(path: "take.wav").path
        try await until { !controller.hasUnfinishedTakes && !FileManager.default.fileExists(atPath: path) }
        XCTAssertEqual(notices.count, 1)
    }
}

private struct SaveCapture: AudioCapturing {
    let url: URL
    let gate: Gate?
    let writes: Bool
    let freeze: Gate?

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}
    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        await freeze?.pass()
        try Task.checkCancellation()
        let writer = Task<URL, Error> {
            await gate?.pass()
            guard writes else { throw CocoaError(.fileWriteOutOfSpace) }
            try Data(count: 64_044).write(to: url)
            return url
        }
        return CapturedRecording(
            url: url, duration: 2, samples: Array(repeating: 0.2, count: 32_000),
            readableTask: writer, durableTask: writer, materializeRecovery: { throw CocoaError(.fileWriteOutOfSpace) }
        )
    }
}
