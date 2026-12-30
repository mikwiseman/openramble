import XCTest
@testable import DictationCore

@MainActor
final class TakeOwnershipTests: XCTestCase {
    private func until(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func testLateWordlessFileOfTakeADoesNotFinishTakeBCrashDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CrashRecoveryDraftStore(indexURL: root.appending(path: "drafts.json"))
        let file = Gate()
        let controller = DictationController(
            capture: TwoTakeDelayedFileCapture(directory: root, firstFileGate: file),
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recoveryForegroundGrace: .milliseconds(20)
        )
        var active = UUID()
        var archived = false
        controller.onStateChange = { [weak controller] state in
            if state == .listening { active = controller?.currentSessionID?.rawValue ?? UUID() }
        }
        controller.onFinishedTake = { take in
            XCTAssertTrue(take.isLate)
            XCTAssertNotEqual(take.session.rawValue, active)
            try? store.markCleanFinish(id: take.session.rawValue)
            archived = true
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        XCTAssertFalse(archived)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        try store.saveCheckpoint(.init(
            id: active, startedAt: Date(), lastCheckpointAt: Date(),
            activeSpeechDuration: 1, partialTranscript: "second preview"
        ))
        XCTAssertEqual(store.loadAll().count, 1)
        await file.open()
        try await until { archived }
        XCTAssertEqual(store.pendingRecoveryDrafts().map(\.partialTranscript), ["second preview"])
        controller.cancel()
    }
}

private actor TwoTakeDelayedFileCapture: AudioCapturing {
    private let directory: URL
    private let firstFileGate: Gate
    private var starts = 0
    private var currentURL: URL?
    private let audible = [Float](repeating: 0.1, count: 32_000)

    init(directory: URL, firstFileGate: Gate) {
        self.directory = directory
        self.firstFileGate = firstFileGate
    }

    func startRecording() async throws -> URL {
        starts += 1
        let url = directory.appending(path: "take-\(starts).wav")
        _ = FileManager.default.createFile(atPath: url.path, contents: Data(count: 64_044))
        currentURL = url
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        (currentURL ?? directory.appending(path: "take.wav"), 2.0)
    }

    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        let isFirst = starts == 1
        let gate = firstFileGate
        let url = expectedURL
        let readableTask = Task<URL, Error> {
            if isFirst { await gate.pass() }
            return url
        }
        return CapturedRecording(
            url: url,
            duration: 2.0,
            samples: audible,
            readableTask: readableTask,
            durableTask: readableTask
        )
    }

    func abortRecording() async {}
}
