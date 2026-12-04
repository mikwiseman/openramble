import DictationCore
import LocalASR
import XCTest

/// Moving from v3 to Parakeet Ultra without a moment of broken dictation.
///
/// The person who updates keeps dictating with the model already on their Mac.
/// The new model is offered, downloaded on request, and used once it verifies
/// and loads; only then is the old one deleted.
@MainActor
final class ModelUpgradeTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    func testAnUpdatedMacKeepsDictatingWithItsModelAndIsOfferedUltra() async throws {
        try harness.installPreviousModelMarker()
        let state = harness.makeState()

        await state.refreshModelState()

        XCTAssertTrue(state.modelState.isReady, "the model already on disk keeps dictation working")
        XCTAssertEqual(state.upgradeState, .notInstalled, "the new model is offered, not imposed")
        XCTAssertEqual(state.remainingDownloadMegabytes, 500, "the offer names the unified Voice + Speaker ID download size")
    }

    func testAFreshMacIsAskedForUltraAndNoUpgradeIsShown() async throws {
        let state = harness.makeState()

        await state.refreshModelState()

        XCTAssertEqual(state.modelState, .notInstalled)
        XCTAssertNil(state.upgradeState)
    }

    func testOnceUltraIsInstalledItServesAndTheOldModelIsDeletedAfterItLoads() async throws {
        try harness.installPreviousModelMarker()
        try harness.installModelMarker()
        let engine = DirectoryRecordingEngine()
        harness.warmUpEngine = engine
        let state = harness.makeState()

        await state.refreshModelState()
        for _ in 0..<500 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)
        XCTAssertNil(state.upgradeState)
        let loaded = engine.loadedDirectories
        XCTAssertTrue(loaded.allSatisfy { $0.path.contains("openramble-voice-v3") }, "only Voice v3 was loaded: \(loaded)")

        let previous = try harness.previousModelDirectory()
        for _ in 0..<500 where FileManager.default.fileExists(atPath: previous.path) {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path), "the replaced model is removed after Voice v3 loads")
    }

    func testTheOldModelServesWhileUltraIsOnOfferAndIsKeptUntilThen() async throws {
        try harness.installPreviousModelMarker()
        let engine = DirectoryRecordingEngine()
        harness.warmUpEngine = engine
        let state = harness.makeState()

        await state.refreshModelState()
        for _ in 0..<500 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)
        let loaded = engine.loadedDirectories
        XCTAssertTrue(loaded.allSatisfy { $0.path.contains("openramble-voice-v2") }, "Voice v2 serves until Voice v3 is ready: \(loaded)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try harness.previousModelDirectory().path))
    }

    func testDeletingTheModelRemovesBothCopies() async throws {
        try harness.installPreviousModelMarker()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        state.deleteModel()
        for _ in 0..<500 where state.modelState != .notInstalled {
            try await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertEqual(state.modelState, .notInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try harness.previousModelDirectory().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try harness.diarizationModelDirectory().path))
    }

    func testAFreshInstallNamesTheUnified500MBVoiceBundle() async throws {
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertEqual(state.fullModelDownloadMegabytes, 500)
        XCTAssertEqual(state.remainingDownloadMegabytes, 500)
    }

    func testExistingVoiceV2WithoutSpeakerIDKeepsDictationReadyAndOffers14MB() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertTrue(state.modelState.isReady)
        XCTAssertFalse(state.diarizationModelState.isReady)
        XCTAssertEqual(state.remainingDownloadMegabytes, 14)

        state.installModel()
        for _ in 0..<500 where !harness.downloader.hasStarted {
            try await Task.sleep(for: .milliseconds(2))
        }
        let url = try XCTUnwrap(harness.downloader.requestedURLs.first)
        XCTAssertTrue(url.path.contains("speaker-diarization-coreml") || url.path.contains("pyannote"), "\(url)")
        harness.downloader.release(throwing: .cancelled)
        for _ in 0..<500 {
            if case .downloading = state.diarizationModelState { try await Task.sleep(for: .milliseconds(2)) } else { break }
        }
    }

    func testPreHuggingFaceVoiceV3StaysReadyWithoutRedownloadOrUpgradePrompt() async throws {
        try harness.installEquivalentModelMarker()
        let engine = DirectoryRecordingEngine()
        harness.warmUpEngine = engine
        let state = harness.makeState()

        await state.refreshModelState()
        for _ in 0..<500 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertTrue(state.modelState.isReady, "existing Voice v3 stays ready without re-downloading")
        XCTAssertNil(state.upgradeState, "identical weights must not prompt an upgrade")
        XCTAssertFalse(state.isUsingPreviousModel)
        XCTAssertEqual(state.activeModelName, "OpenRamble Voice v3")
        let loaded = engine.loadedDirectories
        XCTAssertTrue(
            loaded.allSatisfy { $0.path.contains("08b5323757a4626772606265d04564639a031084") },
            "engine should load the already-verified Voice v3 copy: \(loaded)"
        )

        state.deleteModel()
        for _ in 0..<500 where state.modelState != .notInstalled {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(state.modelState, .notInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try harness.equivalentModelDirectory().path))
    }

    func testTheUpgradeCardSaysDictationKeepsWorking() {
        let offer = ModelStatus.upgrade(state: .notInstalled, downloadMegabytes: 500)
        XCTAssertEqual(offer.actions, [.upgrade])
        XCTAssertEqual(offer.title(for: .upgrade), "Update Voice")
        XCTAssertTrue(offer.detail?.contains("500 MB") == true)

        let failed = ModelStatus.upgrade(state: .failed(.download("offline")), downloadMegabytes: 500)
        XCTAssertEqual(failed.actions, [.retry])
        XCTAssertEqual(failed.tone, .failure)
        XCTAssertTrue(failed.detail?.contains("current model") == true)
    }
}

/// An engine that loads anything and remembers which folders it was given.
final class DirectoryRecordingEngine: ASREngineAdapting, @unchecked Sendable {
    private let lock = NSLock()
    private var directories: [URL] = []

    var loadedDirectories: [URL] { lock.withLock { directories } }

    func loadModels(from directory: URL) async throws {
        lock.withLock { directories.append(directory) }
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func unload() async {}
}
