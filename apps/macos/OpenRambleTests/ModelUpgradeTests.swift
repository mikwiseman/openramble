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
        XCTAssertEqual(state.remainingDownloadMegabytes, 908, "the offer names the unified Voice + Speaker ID download size")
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
        for _ in 0..<30_000 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)
        XCTAssertNil(state.upgradeState)
        let loaded = engine.loadedDirectories
        XCTAssertTrue(loaded.allSatisfy { $0.path.contains("openramble-voice-v5") }, "only Voice v5 was loaded: \(loaded)")

        let previous = try harness.previousModelDirectory()
        for _ in 0..<30_000 where FileManager.default.fileExists(atPath: previous.path) {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path), "the replaced model is removed after Voice v5 loads")
    }

    func testTheOldModelServesWhileUltraIsOnOfferAndIsKeptUntilThen() async throws {
        try harness.installPreviousModelMarker()
        let engine = DirectoryRecordingEngine()
        harness.warmUpEngine = engine
        let state = harness.makeState()

        await state.refreshModelState()
        for _ in 0..<30_000 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)
        let loaded = engine.loadedDirectories
        XCTAssertTrue(loaded.allSatisfy { $0.path.contains("openramble-voice-v4") }, "Voice v4 serves until Voice v5 is ready: \(loaded)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try harness.previousModelDirectory().path))
    }

    func testDeletingTheModelRemovesBothCopies() async throws {
        try harness.installPreviousModelMarker()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        state.deleteModel()
        for _ in 0..<30_000 where state.modelState != .notInstalled {
            try await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertEqual(state.modelState, .notInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try harness.previousModelDirectory().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try harness.diarizationModelDirectory().path))
    }

    func testAFreshInstallNamesTheUnifiedVoiceBundle() async throws {
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertEqual(state.fullModelDownloadMegabytes, 908)
        XCTAssertEqual(state.remainingDownloadMegabytes, 908)
    }

    func testExistingVoiceV2WithoutSpeakerIDKeepsDictationReadyAndOffers14MB() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertTrue(state.modelState.isReady)
        XCTAssertFalse(state.diarizationModelState.isReady)
        XCTAssertEqual(state.remainingDownloadMegabytes, 14)

        state.installModel()
        for _ in 0..<30_000 where !harness.downloader.hasStarted {
            try await Task.sleep(for: .milliseconds(2))
        }
        let url = try XCTUnwrap(harness.downloader.requestedURLs.first)
        XCTAssertTrue(url.path.contains("speaker-diarization-coreml") || url.path.contains("pyannote"), "\(url)")
        harness.downloader.release(throwing: .cancelled)
        for _ in 0..<500 {
            if case .downloading = state.diarizationModelState { try await Task.sleep(for: .milliseconds(2)) } else { break }
        }
    }

    /// "Show who said what" sent people to Settings to look for a model that has another
    /// name there. Its menu names the download now, so the click brings it.
    func testTellingVoicesApartFetchesWhatItTakes() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        let recording = UUID()
        state.diarizeRecording(recording)
        XCTAssertEqual(state.recordingWaitingForVoices, recording)
        for _ in 0..<30_000 where !harness.downloader.hasStarted { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(harness.downloader.hasStarted)
        XCTAssertNil(state.lastNotice, "nobody has to look for anything")

        harness.downloader.release(throwing: .httpStatus(404))
        for _ in 0..<30_000 where state.recordingWaitingForVoices != nil { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertNil(state.recordingWaitingForVoices)
        XCTAssertEqual(state.lastNotice?.message, L10n.mac("The download to tell voices apart failed"))
    }

    /// The menu's line about a failed update opens Settings, and the
    /// look at the disk there used to erase the reason.
    func testAFailedUpdateKeepsItsReasonInSettings() async throws {
        try harness.installPreviousModelMarker()
        try harness.installDiarizationModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        state.installModel()
        for _ in 0..<30_000 where !harness.downloader.hasStarted { try await Task.sleep(for: .milliseconds(2)) }

        harness.downloader.release(throwing: .httpStatus(404))
        for _ in 0..<30_000 {
            if case .failed? = state.upgradeState { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        try await Task.sleep(for: .milliseconds(100))
        await state.refreshModelState()

        guard case .failed(.download)? = state.upgradeState else {
            return XCTFail("the reason is gone: \(String(describing: state.upgradeState))")
        }
        XCTAssertTrue(state.modelState.isReady, "the previous model still serves")
    }

    func testVoiceV5HasNoLegacyEquivalentPackagingAndHonorsVoiceV4UntilUpgraded() async throws {
        XCTAssertNil(try ModelManifest.bundledEquivalentCurrent())

        try harness.installPreviousModelMarker()
        let engine = DirectoryRecordingEngine()
        harness.warmUpEngine = engine
        let state = harness.makeState()

        await state.refreshModelState()
        for _ in 0..<30_000 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertTrue(state.modelState.isReady, "existing Voice v4 stays ready while Voice v5 is offered")
        XCTAssertEqual(state.upgradeState, .notInstalled)
        XCTAssertEqual(state.activeModelName, "OpenRamble Voice v4")
        XCTAssertEqual(state.availableUpgradeName, "OpenRamble Voice v5")
        let loaded = engine.loadedDirectories
        XCTAssertTrue(
            loaded.allSatisfy {
                $0.path.contains("openramble-voice-v4-gguf") &&
                    $0.path.contains("06d480a594c22ec6234c2b89b4ba62a7862016c7")
            },
            "engine should load the installed Voice v4 copy: \(loaded)"
        )
    }

    func testTheUpgradeCardSaysDictationKeepsWorking() {
        let offer = ModelStatus.upgrade(state: .notInstalled, downloadMegabytes: 500)
        XCTAssertEqual(offer.actions, [.upgrade])
        XCTAssertEqual(offer.title(for: .upgrade), "Update speech model")
        XCTAssertTrue(offer.detail?.contains("500 MB") == true)

        let failed = ModelStatus.upgrade(state: .failed(.download("offline")), downloadMegabytes: 500)
        XCTAssertEqual(failed.actions, [.retry])
        XCTAssertEqual(failed.tone, .failure)
        XCTAssertTrue(failed.detail?.contains("current model") == true)
    }

    /// Voice Lock asked for its files, and the card in About shows the same
    /// download: its Cancel stops it there too, not only on Voice Lock's page.
    func testCancelInAboutStopsAVoiceDownloadThatCameAlone() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        state.installDiarizationModel()
        for _ in 0..<30_000 where !harness.downloader.hasStarted { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(harness.downloader.hasStarted)

        state.cancelModelInstall()
        for _ in 0..<500 {
            if case .downloading = state.diarizationModelState { try await Task.sleep(for: .milliseconds(2)) } else { break }
        }
        if case .downloading = state.diarizationModelState { XCTFail("the download went on") }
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
