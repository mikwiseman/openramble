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
            // Only what a test holds back is late, never a file that a busy Mac writes slowly.
            captureFreezeDeadline: freeze == nil ? .seconds(30) : .milliseconds(50),
            recordingPreserveDeadline: .seconds(60),
            recoveryForegroundGrace: gate == nil && move == nil ? .seconds(20) : .milliseconds(60)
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
        while gate == nil, let move, await !move.isWaitedAt { try await Task.sleep(for: .milliseconds(5)) }
        return controller
    }

    private func until(_ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done())
    }

    /// One take, one message: nothing is said before it is known where the sound is.
    private func checkPending() { XCTAssertEqual(notices, []) }

    private func untilItIsSaid(_ controller: DictationController) async throws -> DictationNotice {
        try await until { !controller.hasUnfinishedTakes && !self.notices.isEmpty }
        XCTAssertEqual(notices.count, 1)
        return try XCTUnwrap(notices.first)
    }

    func testWordlessWriteAndRebuildFailImmediately() async throws {
        _ = try await run(wordless: true)
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized])
    }

    func testRecognitionFailureThenDiskFull() async throws {
        let gate = Gate()
        let controller = try await run(gate: gate)
        checkPending()
        await gate.open()
        let notice = try await untilItIsSaid(controller)
        XCTAssertEqual(notice.topic, .speechIsLost)
        XCTAssertNil(notice.recoveryAudio)
    }

    func testRecognitionFailureOnlyOffersCommittedFile() async throws {
        let gate = Gate()
        let controller = try await run(gate: gate, writes: true)
        checkPending()
        await gate.open()
        let notice = try await untilItIsSaid(controller), url = try XCTUnwrap(notice.recoveryAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(notice.topic, .notWrittenDown)
    }

    func testWordlessFailureAfterGraceIsReported() async throws {
        let gate = Gate()
        let controller = try await run(wordless: true, gate: gate)
        checkPending()
        await gate.open()
        let said = try await untilItIsSaid(controller)
        XCTAssertEqual(said.topic, .nothingRecognized)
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
        // Its words exist nowhere now, so it is still said once, after that one.
        XCTAssertEqual(notices.map(\.topic), [.speechIsLost])
    }

    func testFreezeTimeoutDoesNotPromiseAFile() async throws {
        let gate = Gate()
        _ = try await run(freeze: gate)
        await gate.open()
        XCTAssertEqual(notices.first?.reason, .stopTimedOut)
        XCTAssertEqual(notices.map(\.topic), [.microphoneStopped])
    }

    /// The disk is so slow that the take's own file comes only after "Delete all".
    func testDeleteAllBeforeTheFileIsWrittenLeavesNothing() async throws {
        let write = Gate(), move = Gate()
        let controller = try await run(gate: write, writes: true, move: move)
        checkPending()
        controller.deleteTakesLeftForRecovery()
        // The first look finds no file yet and leaves a mark.
        try await until { (try? FileManager.default.contentsOfDirectory(atPath: self.folder.path))?.isEmpty == false }
        try await Task.sleep(for: .milliseconds(50))
        await write.open()
        await move.open()
        try await until { !controller.hasUnfinishedTakes }
        try await until { self.wavs().isEmpty }
        XCTAssertEqual(notices, [], "whoever deletes all needs no word about it")
    }

    /// A wordless take with Never belongs in the temporary list, even if Quit
    /// was requested while its only copy was still being written.
    func testQuitWithHistoryOffWaitsForALateWordlessTakeToReachTemporaryHistory() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let gate = Gate()
        let controller = DictationController(
            capture: LateCopyCapture(folder: folder, gate: gate, ownFile: nil),
            transcribe: { _ in throw ASREngineError.inferenceFailed("injected") },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingReadableDeadline: .milliseconds(30), recordingPreserveDeadline: .milliseconds(30),
            recoveryForegroundGrace: .milliseconds(250)
        )
        controller.historyEndsWithApp = { true }
        var filed = 0
        controller.onFinishedTake = { take in
            XCTAssertTrue(take.text.isEmpty && take.hasWholeAudio)
            XCTAssertTrue(FileManager.default.fileExists(atPath: take.audio.path))
            filed += 1
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
        controller.isQuitting = true
        XCTAssertTrue(controller.hasUnfinishedTakes)
        await gate.open()
        try await until { !controller.hasUnfinishedTakes }
        XCTAssertEqual(filed, 1)
        XCTAssertFalse(controller.hasTakesLeftForRecovery)
        // Quit waits for the deletion intent. The actual unlink can finish later.
        await RecordingFileDisposer.shared.waitUntilIdle()
        XCTAssertEqual(wavs(), [])
    }

    func testRecoveryMoveCommitsAfterItsDeadline() async throws {
        let move = Gate()
        let controller = try await run(writes: true, move: move)
        checkPending()
        await move.open()
        let notice = try await untilItIsSaid(controller)
        XCTAssertEqual(notice.recoveryAudio, folder.appending(path: "take.wav"))
    }

    func testDeleteAllDuringPendingMovePreventsLateNotice() async throws {
        let move = Gate()
        let controller = try await run(writes: true, move: move)
        checkPending()
        controller.deleteTakesLeftForRecovery()
        await move.open()
        let path = folder.appending(path: "take.wav").path
        try await until { !controller.hasUnfinishedTakes && !FileManager.default.fileExists(atPath: path) }
        XCTAssertEqual(notices, [])
    }

    /// The disk stood still until nobody waited any more. Then the take's own file is written
    /// and the copy from memory, too, and automatic recovery would bring both back.
    func testACopyThatComesTooLateDoesNotBringTheTakeBackTwice() async throws {
        let left = try await leftOnDisk(ownFile: 64_044)
        XCTAssertEqual(left, ["take.wav"])
    }

    func testACopyThatComesTooLateReplacesDamagedSoundOfTheSameLength() async throws {
        let left = try await leftOnDisk(ownFile: 64_044, damaged: true)
        XCTAssertEqual(left, ["memory-recovery-late.wav"])
    }

    func testACopyThatComesTooLateReplacesHalfAFile() async throws {
        let left = try await leftOnDisk(ownFile: 32_044)
        XCTAssertEqual(left, ["memory-recovery-late.wav"])
    }

    func testACopyThatComesTooLateStaysWhereThereIsNoOtherFile() async throws {
        let left = try await leftOnDisk(ownFile: nil)
        XCTAssertEqual(left, ["memory-recovery-late.wav"])
    }

    /// The words are there and only the sound comes too late. They never point at a file that goes:
    /// History gets the words alone, and an edit that failed waits with the file that stays.
    func testWordsWhoseSoundComesTooLateDoNotPointAtAFileThatGoes() async throws {
        for editFails in [false, true] {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Its file was begun with the take, and its writer never finishes it.
            try Data(count: 32_044).write(to: folder.appending(path: "take.wav"))
            let gate = Gate()
            let controller = DictationController(
                capture: LateCopyCapture(folder: folder, gate: gate, ownFile: nil),
                transcribe: { _ in throw ASREngineError.inferenceFailed("injected") },
                transcribeSamples: { _ in ASRResult(text: "Make it shorter.", audioDuration: 2, processingDuration: 0) },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
                recordingReadableDeadline: .milliseconds(30), recordingPreserveDeadline: .milliseconds(30)
            )
            if editFails {
                controller.transformBeforeInsert = { _, _ in throw ASREngineError.inferenceFailed("injected") }
            }
            var taken: [FinishedTake] = [], waiting: [RecordingDisposition] = []
            controller.onTakeLeftForRecovery = { waiting.append($1) }
            controller.onFinishedTake = {
                taken.append($0)
                return !editFails
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await until { controller.state == .listening }
            controller.stop()
            try await until { controller.state == .idle && !taken.isEmpty }
            await gate.open()
            try await until { !controller.hasUnfinishedTakes }
            try await until { self.wavs() == (editFails ? ["memory-recovery-late.wav"] : []) }

            XCTAssertEqual(taken.map(\.text), ["Make it shorter."])
            XCTAssertEqual(taken.map(\.hasWholeAudio), [false])
            XCTAssertEqual(waiting.count, editFails ? 1 : 0)
            if let file = waiting.first {
                XCTAssertTrue(file.owns(folder.appending(path: "memory-recovery-late.wav")))
                file.requestDelete()
            }
            try await until { self.wavs().isEmpty }
        }
    }

    private func wavs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".wav") }
    }

    private func leftOnDisk(ownFile: Int?, damaged: Bool = false) async throws -> [String] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let gate = Gate()
        let controller = DictationController(
            capture: LateCopyCapture(folder: folder, gate: gate, ownFile: ownFile, damaged: damaged),
            transcribe: { _ in throw ASREngineError.inferenceFailed("injected") },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingReadableDeadline: .milliseconds(30), recordingPreserveDeadline: .milliseconds(30),
            recoveryForegroundGrace: .milliseconds(5)
        )
        var gaveUp = false
        controller.onStageFailure = { stage, _, _ in gaveUp = gaveUp || stage == .readableFile }
        controller.onFinishedTake = { _ in
            XCTFail("nobody waited for it")
            return false
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle && gaveUp }
        await gate.open()
        // A mark that says what is to be deleted stays where that file was never there.
        let files = {
            ((try? FileManager.default.contentsOfDirectory(atPath: self.folder.path)) ?? [])
                .filter { $0.hasSuffix(".wav") }
        }
        try await until { !controller.hasUnfinishedTakes && files().count == 1 }
        return files()
    }
}

/// Neither file is written before the gate opens.
private struct LateCopyCapture: AudioCapturing {
    let folder: URL
    let gate: Gate
    let ownFile: Int?
    var damaged = false

    private var url: URL { folder.appending(path: "take.wav") }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}
    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        let writer = Task<URL, Error> { [gate, ownFile, damaged, url] in
            await gate.pass()
            guard let ownFile else { throw CocoaError(.fileWriteOutOfSpace) }
            var data = Data(count: ownFile)
            if damaged { data[44] = 1 }
            try data.write(to: url)
            return url
        }
        return CapturedRecording(
            url: url, duration: 2, samples: Array(repeating: 0.2, count: 32_000),
            readableTask: writer, durableTask: writer,
            materializeRecovery: { [folder] in
                _ = await writer.result
                let copy = folder.appending(path: "memory-recovery-late.wav")
                try Data(count: 64_044).write(to: copy)
                return copy
            }
        )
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
