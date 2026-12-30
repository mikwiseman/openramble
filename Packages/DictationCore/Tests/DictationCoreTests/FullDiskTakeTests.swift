import XCTest
@testable import DictationCore

/// A full disk must not cost a take its only recording.
///
/// As long as the words have neither landed nor been kept, the sound stays
/// where it is, and Ramble finds it there again by itself. These tests watch
/// what the controller hands over for deletion, so they need no disk.
@MainActor
final class FullDiskTakeTests: XCTestCase {
    private var given: GivenUpFiles!
    private var inserter: FakeInserter!
    private var overlay: FakeOverlay!
    private let samples = [Float](repeating: 0.1, count: 32_000)

    override func setUp() async throws {
        given = GivenUpFiles()
        inserter = FakeInserter()
        overlay = FakeOverlay()
    }

    // MARK: The paste fails

    func testSoundStaysWhenNeitherThePasteNorHistoryTookTheWords() async throws {
        await inserter.setError(.accessibilityPermissionDenied)
        let take = FullDiskCapture(samples: samples)

        try await dictate("Ship it Friday.", capture: take, historyKeeps: false)

        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [], "the only recording was deleted while the words reached nobody")
        let said = await overlay.notices.map(\.message)
        XCTAssertEqual(said, ["The words couldn't be pasted. They are waiting."])
    }

    /// The same full disk cut the take's own file short. The whole take is
    /// still in memory, so it is written again, and only then may the shorter
    /// file go.
    func testATakeCutShortOnDiskIsWrittenAgainWhenNobodyTookItsWords() async throws {
        await inserter.setError(.accessibilityPermissionDenied)
        let take = FullDiskCapture(samples: samples, ownFileFailed: true)

        try await dictate("Ship it Friday.", capture: take, historyKeeps: false)

        try await waitUntil { take.rebuilds.value == 1 }
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [take.url], "the whole copy stays, the shorter file goes")
    }

    /// No room for a second copy either: what is on disk stays.
    func testATakeCutShortOnDiskStaysWhenItCannotBeWrittenAgain() async throws {
        await inserter.setError(.accessibilityPermissionDenied)
        let take = FullDiskCapture(samples: samples, ownFileFailed: true, rebuildFails: true)

        try await dictate("Ship it Friday.", capture: take, historyKeeps: false)

        try await waitUntil { take.rebuilds.value == 1 }
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [])
    }

    /// "Delete all" means the sound that waits as well: it must not come back.
    func testDeletingEverythingAlsoDeletesTheSoundThatWaits() async throws {
        await inserter.setError(.accessibilityPermissionDenied)
        let take = FullDiskCapture(samples: samples, disposer: given.disposer)
        let controller = try await dictate("Ship it Friday.", capture: take, historyKeeps: false)
        let before = await given.all()
        XCTAssertEqual(before, [])

        controller.deleteTakesLeftForRecovery()

        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [take.url])
    }

    func testDeleteDuringPasteIncludesTheStoppedTakeBehindItButNotAnOpenOne() async throws {
        let capture = NumberedTakes()
        let paste = HeldFailedPaste()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Ship it.", audioDuration: 2, processingDuration: 0.1) },
            inserter: paste, overlay: overlay, sounds: FakeSounds(), disposer: given.disposer,
            recoveryForegroundGrace: .seconds(20)
        )
        var finished = 0
        controller.onTakeFinished = { _, _, _, _, _ in
            finished += 1
            // The app knows about deletion during the first paste. History
            // refuses the following takes on a full disk.
            return finished == 1
        }
        controller.historyEndsWithApp = { false }
        func begin() { controller.begin(handsFree: false, isEnabled: true, isModelReady: true) }
        begin()
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .inserting }
        begin()
        try await waitForStarts(2, capture)
        controller.stop()
        begin()
        try await waitForStarts(3, capture)
        controller.deleteTakesLeftForRecovery()
        controller.stop()
        await paste.gate.open()
        try await waitUntil { controller.state == .idle }
        XCTAssertEqual(finished, 3)
        let files = await given.all()
        XCTAssertEqual(files.map(\.lastPathComponent), ["1.wav", "2.wav"], "Only the take still being spoken may come back")
    }

    private func waitForStarts(_ count: Int, _ capture: NumberedTakes) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while await capture.startCount < count, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        let starts = await capture.startCount
        XCTAssertEqual(starts, count)
    }

    func testSoundGoesWhenHistoryKeptTheWordsThatDidNotLand() async throws {
        await inserter.setError(.accessibilityPermissionDenied)
        let take = FullDiskCapture(samples: samples)
        try await dictate("Ship it Friday.", capture: take, historyKeeps: true)
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [take.url])
    }

    /// History off is the person's choice, not a failed write: nothing stays
    /// that did not stay before.
    func testSoundGoesWithHistoryOffAlthoughThePasteFailed() async throws {
        await inserter.setError(.accessibilityPermissionDenied)
        let take = FullDiskCapture(samples: samples, ownFileFailed: true)
        try await dictate("Ship it Friday.", capture: take, historyKeeps: false, historyIsOff: true)
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [take.url])
        XCTAssertEqual(take.rebuilds.value, 0, "nothing new is written")
    }

    func testSoundGoesOnceTheWordsLandedAlthoughHistoryFailed() async throws {
        let take = FullDiskCapture(samples: samples)
        try await dictate("Ship it Friday.", capture: take, historyKeeps: false)
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [take.url])
    }

    func testVoiceEditFailureKeepsTheInstructionAndTheOnlyWholeRecording() async throws {
        let take = FullDiskCapture(samples: samples, ownFileFailed: true, disposer: given.disposer)
        let controller = DictationController(
            capture: take, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "Make it shorter.", audioDuration: 2, processingDuration: 0) },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(), disposer: given.disposer,
            recoveryForegroundGrace: .seconds(20)
        )
        controller.transformBeforeInsert = { _, _ in throw OnDeviceIntelligenceError.unavailable }
        var filed: [(String, URL)] = []
        controller.onTakeFinished = { text, file, _, _, _ in filed.append((text, file)); return false }
        controller.historyEndsWithApp = { false }
        controller.begin(handsFree: true, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stopHandsFree()
        try await waitUntil { controller.state == .idle }

        XCTAssertEqual(filed.count, 1)
        XCTAssertEqual(filed.first?.0, "Make it shorter.")
        XCTAssertEqual(filed.first?.1.lastPathComponent, "memory-recovery-take.wav")
        XCTAssertTrue(controller.hasTakesLeftForRecovery)
        XCTAssertNil(controller.pendingRecovery)
        let sent = await inserter.insertedTexts
        XCTAssertTrue(sent.isEmpty)
        let removed = await given.all()
        XCTAssertEqual(removed, [take.url])
        XCTAssertEqual(take.rebuilds.value, 1)
    }

    // MARK: Cleanup leaves nothing to paste

    /// Words were heard, and History is where a take-back can be undone.
    func testSoundStaysWhenCleanupLeftNothingAndHistoryFailed() async throws {
        let take = FullDiskCapture(samples: samples)

        try await dictate("Ship it Friday. Scratch that.", capture: take, historyKeeps: false)

        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [], "the only recording was deleted while the words reached nobody")
        let said = await overlay.notices.map(\.message)
        XCTAssertEqual(said, ["There were no words left to type."])
    }

    func testSoundGoesWhenCleanupLeftNothingAndHistoryKeptWhatWasHeard() async throws {
        let take = FullDiskCapture(samples: samples)
        try await dictate("Ship it Friday. Scratch that.", capture: take, historyKeeps: true)
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [take.url])
    }

    func testSoundGoesWithHistoryOffWhenCleanupLeftNothing() async throws {
        let take = FullDiskCapture(samples: samples)
        try await dictate("Ship it Friday. Scratch that.", capture: take, historyKeeps: false, historyIsOff: true)
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [take.url])
    }

    func testDeleteAllWhileAWordlessTakeStillWaitsForItsFile() async throws {
        let file = Gate()
        let capture = MilestoneCapture(samples: samples, readable: file, durable: file)
        try Data(count: 64_044).write(to: capture.fileURL)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(), disposer: given.disposer
        )
        var archived = 0
        controller.onTakeFinished = { _, _, _, _, _ in archived += 1; return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .idle }
        XCTAssertEqual(archived, 0)
        controller.deleteTakesLeftForRecovery()
        await file.open()
        let url = capture.fileURL
        defer { try? FileManager.default.removeItem(at: url) }
        try await waitUntil { archived > 0 || !FileManager.default.fileExists(atPath: url.path) }
        XCTAssertEqual(archived, 0, "A late file must never refill History after Delete All")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDeleteWhileRecognizingPreventsALaterRecoveryCopy() async throws {
        let gate = Gate()
        let capture = FullDiskCapture(samples: samples, ownFileFailed: true, disposer: given.disposer)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                await gate.pass()
                throw ASREngineError.inferenceFailed("injected")
            },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(), disposer: given.disposer,
            recoveryForegroundGrace: .seconds(20)
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .transcribing }
        controller.deleteTakesLeftForRecovery()
        await gate.open()
        try await waitUntil { controller.state == .idle }
        XCTAssertEqual(capture.rebuilds.value, 0)
        let files = await given.all()
        XCTAssertEqual(files, [capture.url])
    }

    // MARK: Recognition fails

    /// The take was never on disk and cannot be written now, so its sound goes
    /// with the session. The person must not be sent to look for it.
    func testATakeThatReachedNoDiskIsNotCalledSaved() async throws {
        let take = FullDiskCapture(samples: samples, ownFileFailed: true, rebuildFails: true)

        try await dictate(nil, capture: take, historyKeeps: true)

        let said = await overlay.notices.map(\.message)
        XCTAssertEqual(said.count, 1)
        XCTAssertTrue(said.first?.hasSuffix(" The recording couldn’t be kept.") == true, "\(said)")
    }

    func testATakeCutShortOnDiskIsCalledSaved() async throws {
        let folder = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appending(path: "full-disk-take-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "take.wav")
        try Data(count: 44 + 32_000).write(to: url)
        let take = FullDiskCapture(url: url, samples: samples, ownFileFailed: true, rebuildFails: true)

        try await dictate(nil, capture: take, historyKeeps: true)

        let said = await overlay.notices.map(\.message)
        XCTAssertEqual(said.count, 1)
        XCTAssertTrue(
            said.first?.hasSuffix(" Your recording is saved. You’ll find it in Ramble the next time you open it.") == true,
            "\(said)"
        )
        let givenUp = await given.all()
        XCTAssertEqual(givenUp, [])
    }

    // MARK: -

    /// One whole take. `nil` is a recognizer that fails.
    @discardableResult
    private func dictate(
        _ recognized: String?,
        capture: FullDiskCapture,
        historyKeeps: Bool,
        historyIsOff: Bool = false
    ) async throws -> DictationController {
        let recognize: @Sendable () throws -> ASRResult = {
            guard let recognized else { throw ASREngineError.inferenceFailed("injected") }
            return ASRResult(text: recognized, audioDuration: 2, processingDuration: 0.1)
        }
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in try recognize() },
            transcribeSamples: { _ in try recognize() },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            disposer: given.disposer,
            pipeline: { _ in TextPipeline() },
            recoveryForegroundGrace: .seconds(20)
        )
        controller.onTakeFinished = { _, _, _, _, _ in historyKeeps }
        controller.historyEndsWithApp = { historyIsOff }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .idle }
        // A notice reaches the panel through its own queue, after idle.
        try await Task.sleep(for: .milliseconds(100))
        return controller
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while !predicate(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(predicate())
    }
}

/// Everything handed over for deletion, in order. Nothing is touched on disk.
private final class GivenUpFiles: @unchecked Sendable {
    private static let marker = URL(fileURLWithPath: "/takes/marker.wav")
    private let removed = Locked<[URL]>([])
    let disposer: RecordingFileDisposer

    init() {
        let removed = removed
        disposer = RecordingFileDisposer(
            remove: { url in removed.update { $0.append(url) } },
            exists: { _ in false },
            intentPersistence: { $0 }
        )
    }

    /// The disposer works in order: once a marker handed over now has come
    /// through, so has everything before it. What a take still does on its
    /// own after it ended gets a moment first.
    func all() async -> [URL] {
        try? await Task.sleep(for: .milliseconds(100))
        let markers = removed.value.filter { $0 == Self.marker }.count
        disposer.submit(Self.marker)
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while removed.value.filter({ $0 == Self.marker }).count == markers, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return removed.value.filter { $0 != Self.marker }
    }
}

private final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}

/// A finished take of two seconds, whole in memory. Its own file is whole too,
/// or was cut short by a full disk; then a copy can be written from memory, or
/// that fails as well.
private actor FullDiskCapture: AudioCapturing {
    nonisolated let url: URL
    nonisolated let rebuilds = Locked(0)
    private let samples: [Float]
    private let ownFileFailed: Bool
    private let rebuildFails: Bool
    private let disposition: RecordingDisposition

    init(
        url: URL = URL(fileURLWithPath: "/takes/take.wav"),
        samples: [Float],
        ownFileFailed: Bool = false,
        rebuildFails: Bool = false,
        // Never the app's own queue: it could not write in `/takes` and would try for ever.
        disposer: RecordingFileDisposer = RecordingFileDisposer(
            remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 }
        )
    ) {
        self.url = url
        disposition = RecordingDisposition(dispose: { disposer.submit($0) })
        self.samples = samples
        self.ownFileFailed = ownFileFailed
        self.rebuildFails = rebuildFails
    }

    func startRecording() async throws -> URL { url }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("file-only stop is not used")
    }

    func freezeRecording() async throws -> CapturedRecording {
        let url = url
        let ownFileFailed = ownFileFailed
        let rebuildFails = rebuildFails
        let rebuilds = rebuilds
        let file = Task<URL, Error> {
            if ownFileFailed { throw CocoaError(.fileWriteOutOfSpace) }
            return url
        }
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            disposition: disposition,
            readableTask: file,
            durableTask: file,
            materializeRecovery: {
                rebuilds.update { $0 += 1 }
                if rebuildFails { throw CocoaError(.fileWriteOutOfSpace) }
                return url.deletingLastPathComponent().appending(path: "memory-recovery-take.wav")
            }
        )
    }

    func abortRecording() async {}
}

private struct HeldFailedPaste: TextInserting {
    let gate = Gate()

    func insert(_ text: String, into target: TargetApplication?) async throws {
        await gate.pass()
        throw TextInsertionError.pasteNotRead
    }

    func pressReturn() async throws {}
    func frontmostApplication() -> TargetApplication? { nil }
}

private actor NumberedTakes: AudioCapturing {
    private(set) var startCount = 0
    private var url: URL { URL(fileURLWithPath: "/takes/\(startCount).wav") }
    func startRecording() async throws -> URL {
        startCount += 1
        return url
    }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}
}
