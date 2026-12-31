import CryptoKit
import DictationCore
import Foundation
import LocalASR
import OpenRambleKit
import XCTest
@testable import OpenRamble

private actor ControlledModelDownloader: ModelDownloading {
    private var contents: [String: Data]
    private var failure: ModelDownloadError?
    private(set) var requestCount = 0

    init(contents: [String: Data] = [:], failure: ModelDownloadError? = nil) {
        self.contents = contents
        self.failure = failure
    }

    func setFailure(_ error: ModelDownloadError?) {
        failure = error
    }

    func setContents(_ data: [String: Data]) {
        contents = data
    }

    func download(
        from url: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        requestCount += 1
        if let failure { throw failure }
        guard let key = contents.keys.first(where: { url.absoluteString.hasSuffix($0) }),
              let data = contents[key]
        else {
            throw ModelDownloadError.httpStatus(404)
        }
        onProgress(Int64(data.count))
        let tmp = URL.temporaryDirectory.appending(path: "ios-dl-\(UUID().uuidString)", directoryHint: .notDirectory)
        try data.write(to: tmp)
        return tmp
    }
}

@MainActor
final class ModelUpgradeFallbackTests: XCTestCase {
    // XCTest creates a fresh case per method. The synchronous setup and
    // teardown hooks can both use this immutable path off the main actor.
    nonisolated private let root = URL.temporaryDirectory.appending(
        path: "ios-fallback-\(UUID().uuidString)", directoryHint: .isDirectory
    )

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeManifest(modelID: String, revision: String, fileName: String, bytes: Data) -> ModelManifest {
        ModelManifest(
            modelID: modelID,
            repository: "mikwiseman/openramble-voice-v5-gguf",
            revision: revision,
            runtimeVersion: "ore 1.0",
            quantization: "Q4_plus_top8",
            license: "CC-BY-4.0",
            files: [.init(path: fileName, byteCount: Int64(bytes.count), sha256: sha256(bytes))]
        )
    }

    private func installVerified(
        manifest: ModelManifest,
        bytes: Data,
        into modelsRoot: URL
    ) async throws -> (ModelStore, ModelInstallLayout) {
        let layout = try ModelInstallLayout(manifest: manifest, root: modelsRoot)
        let downloader = ControlledModelDownloader(contents: [manifest.files[0].path: bytes])
        let store = ModelStore(manifest: manifest, layout: layout, downloader: downloader, retryDelay: .zero)
        await store.install()
        let state = await store.currentState()
        XCTAssertTrue(state.isReady, "fixture install should be ready, got \(state)")
        return (store, layout)
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testBundledIOSPreviousManifestsAreAvailableAndValid() throws {
        let current = try ModelManifest.bundled()
        XCTAssertEqual(current.modelID, "openramble-voice-v5-1-gguf")
        XCTAssertEqual(current.revision, "60f0d246238d17cdecf32f12d2dc17c2b669bdc3")
        XCTAssertEqual(current.quantization, "Q4_careful")
        XCTAssertEqual(current.files.map(\.path), ["openramble-voice-v5-Q4_careful.gguf"])
        XCTAssertEqual(current.totalByteCount, 489_487_844)

        // What every iPhone holds before this update: it goes on working.
        let previous = try XCTUnwrap(try ModelManifest.bundledPrevious())
        XCTAssertEqual(previous.modelID, "openramble-voice-v5-gguf")
        XCTAssertEqual(previous.revision, "69945daa93523cc4b9fef3c1ef3be64fad6e7467")
        XCTAssertEqual(previous.quantization, "Q4_plus_heads")
        XCTAssertEqual(previous.totalByteCount, 489_487_844)

        let list = try ModelManifest.bundledPreviousList()
        XCTAssertGreaterThanOrEqual(list.count, 4)
        XCTAssertEqual(list.first, previous)
        XCTAssertTrue(list.contains { $0.modelID == "openramble-voice-v5-2-gguf" })
        XCTAssertFalse(list.contains { $0.modelID == current.modelID })
    }

    /// Settings names both files in one row under the other, so their names differ.
    func testTheNewFileHasItsOwnNumberInSettings() throws {
        let previous = try XCTUnwrap(try ModelManifest.bundledPrevious())
        XCTAssertEqual(SettingsView.modelVersion(from: previous.displayName), "v5")
        XCTAssertEqual(SettingsView.modelVersion(from: try ModelManifest.bundled().displayName), "v5.1")
        XCTAssertEqual(SettingsView.modelVersion(from: "OpenRamble Voice v4"), "v4")
    }

    /// iOS can start the app before the iPhone is first unlocked. A model that
    /// cannot be opened then is not missing, and none of it is deleted.
    func testAModelLockedAtStartIsFoundAfterTheFirstUnlock() async throws {
        let old = Data("GGUF-ios-old-weights".utf8), new = Data("GGUF-ios-new-weights".utf8)
        let previous = makeManifest(
            modelID: "voice-old", revision: String(repeating: "1", count: 40), fileName: "old.gguf", bytes: old
        )
        let current = makeManifest(
            modelID: "voice-new", revision: String(repeating: "2", count: 40), fileName: "new.gguf", bytes: new
        )
        let (oldStore, oldLayout) = try await installVerified(manifest: previous, bytes: old, into: root)
        let newLayout = try ModelInstallLayout(manifest: current, root: root)
        let downloader = ControlledModelDownloader(failure: .network("offline"))
        let setup = ModelSetup(
            store: ModelStore(manifest: current, layout: newLayout, downloader: downloader, retryDelay: .zero),
            manifest: current, modelName: current.displayName, byteCount: current.totalByteCount,
            engineDirectory: newLayout.engineDirectory,
            fallbacks: [ModelSetup.FallbackSlot(
                manifest: previous, store: oldStore,
                engineDirectory: oldLayout.engineDirectory, installedDirectory: oldLayout.installedDirectory
            )]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: oldLayout.readyMarker.path)
        setup.start { _ in }
        try await waitUntil { setup.phase == .absent }
        XCTAssertEqual(setup.phase, .absent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldLayout.engineDirectory.appending(path: "old.gguf").path))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: oldLayout.readyMarker.path)
        setup.lookAgain()
        try await waitUntil { setup.isReady }
        XCTAssertEqual(setup.phase, .ready(oldLayout.engineDirectory))
        XCTAssertTrue(setup.isUsingPreviousModel)
    }

    func testOfflineUpgradeFromV51KeepsExistingModelReadyWithoutRedownload() async throws {
        let v51Bytes = Data("GGUF-ios-v51-weights".utf8)
        let v52Bytes = Data("GGUF-ios-v52-weights-newer".utf8)
        let v51 = makeManifest(
            modelID: "openramble-voice-v5-gguf",
            revision: String(repeating: "1", count: 40),
            fileName: "openramble-voice-v5-Q4_plus_heads.gguf",
            bytes: v51Bytes
        )
        let v52 = makeManifest(
            modelID: "openramble-voice-v5-2-gguf",
            revision: String(repeating: "2", count: 40),
            fileName: "openramble-voice-v5.2-Q4_plus_top8.gguf",
            bytes: v52Bytes
        )

        let (v51Store, v51Layout) = try await installVerified(manifest: v51, bytes: v51Bytes, into: root)
        let v52Layout = try ModelInstallLayout(manifest: v52, root: root)
        let offlineDownloader = ControlledModelDownloader(failure: .network("offline"))
        let v52Store = ModelStore(manifest: v52, layout: v52Layout, downloader: offlineDownloader, retryDelay: .zero)

        let setup = ModelSetup(
            store: v52Store,
            manifest: v52,
            modelName: v52.displayName,
            byteCount: v52.totalByteCount,
            engineDirectory: v52Layout.engineDirectory,
            fallbacks: [
                ModelSetup.FallbackSlot(
                    manifest: v51,
                    store: v51Store,
                    engineDirectory: v51Layout.engineDirectory,
                    installedDirectory: v51Layout.installedDirectory
                ),
            ]
        )

        var phases: [ModelSetup.Phase] = []
        setup.start { phase in phases.append(phase) }
        try await waitUntil { setup.phase == .ready(v51Layout.engineDirectory) }

        XCTAssertEqual(setup.phase, .ready(v51Layout.engineDirectory))
        XCTAssertTrue(setup.isReady)
        XCTAssertTrue(setup.isUsingPreviousModel)
        XCTAssertTrue(setup.upgradeAvailable)
        XCTAssertEqual(setup.modelName, "OpenRamble Voice v5")
        XCTAssertEqual(setup.byteCount, v51.totalByteCount)
        XCTAssertEqual(phases, [.ready(v51Layout.engineDirectory)])
        let requests = await offlineDownloader.requestCount
        XCTAssertEqual(requests, 0, "offline launch with v5.1 on disk must not request any download")
    }

    func testV52IsPreferredWhenInstalledAndRetiresPreviousFilesAfterOpening() async throws {
        let v51Bytes = Data("GGUF-ios-v51-weights".utf8)
        let v52Bytes = Data("GGUF-ios-v52-weights-newer".utf8)
        let v51 = makeManifest(
            modelID: "openramble-voice-v5-gguf",
            revision: String(repeating: "1", count: 40),
            fileName: "openramble-voice-v5-Q4_plus_heads.gguf",
            bytes: v51Bytes
        )
        let v52 = makeManifest(
            modelID: "openramble-voice-v5-2-gguf",
            revision: String(repeating: "2", count: 40),
            fileName: "openramble-voice-v5.2-Q4_plus_top8.gguf",
            bytes: v52Bytes
        )

        let (v51Store, v51Layout) = try await installVerified(manifest: v51, bytes: v51Bytes, into: root)
        let (v52Store, v52Layout) = try await installVerified(manifest: v52, bytes: v52Bytes, into: root)

        let setup = ModelSetup(
            store: v52Store,
            manifest: v52,
            modelName: v52.displayName,
            byteCount: v52.totalByteCount,
            engineDirectory: v52Layout.engineDirectory,
            fallbacks: [
                ModelSetup.FallbackSlot(
                    manifest: v51,
                    store: v51Store,
                    engineDirectory: v51Layout.engineDirectory,
                    installedDirectory: v51Layout.installedDirectory
                ),
            ]
        )

        var v51ExistedDuringV52Open = false
        setup.start { phase in
            if phase == .ready(v52Layout.engineDirectory) {
                v51ExistedDuringV52Open = FileManager.default.fileExists(atPath: v51Layout.modelDirectory.path)
            }
        }
        try await waitUntil {
            setup.phase == .ready(v52Layout.engineDirectory)
                && !FileManager.default.fileExists(atPath: v51Layout.modelDirectory.path)
        }

        XCTAssertEqual(setup.phase, .ready(v52Layout.engineDirectory))
        XCTAssertFalse(setup.isUsingPreviousModel)
        XCTAssertFalse(setup.upgradeAvailable)
        XCTAssertEqual(setup.modelName, "OpenRamble Voice v5.2")
        XCTAssertTrue(v51ExistedDuringV52Open, "old files must stay until v5.2 finishes opening")
        XCTAssertFalse(FileManager.default.fileExists(atPath: v51Layout.modelDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: v52Layout.readyMarker.path))
    }

    func testKeyboardCanOpenTheOlderModelWhenTheFirstOneFails() async throws {
        let broken = root.appending(path: "new")
        let prior = root.appending(path: "working")
        let writer = Writer(transcriber: LocalTranscriber(engine: SelectiveEngine(unsupported: broken)))
        do {
            try await writer.prepareFirstAvailable([broken])
            XCTFail("A rejected model must not report ready")
        } catch Writer.Failure.notReady {}
        try await writer.prepareFirstAvailable([broken, prior])
        let ready = await writer.isReady
        XCTAssertTrue(ready)
    }

    func testRejectedReplacementKeepsThePreviousVoiceOpenAndOnDisk() async throws {
        let oldBytes = Data("GGUF working model".utf8)
        let nextBytes = Data("GGUF verified but unsupported".utf8)
        let old = makeManifest(
            modelID: "working", revision: String(repeating: "1", count: 40),
            fileName: "old.gguf", bytes: oldBytes
        )
        let next = makeManifest(
            modelID: "replacement", revision: String(repeating: "2", count: 40),
            fileName: "next.gguf", bytes: nextBytes
        )
        let (priorStore, prior) = try await installVerified(manifest: old, bytes: oldBytes, into: root)
        let (newStore, newer) = try await installVerified(manifest: next, bytes: nextBytes, into: root)
        let setup = ModelSetup(
            store: newStore, manifest: next, modelName: next.displayName,
            byteCount: next.totalByteCount, engineDirectory: newer.engineDirectory,
            fallbacks: [.init(
                manifest: old, store: priorStore, engineDirectory: prior.engineDirectory,
                installedDirectory: prior.installedDirectory
            )]
        )
        let engine = SelectiveEngine(unsupported: newer.engineDirectory)
        let rig = await Rig(modelReady: false, engine: engine)
        defer { rig.clean() }
        setup.start { phase in
            try await AppModel.follow(phase, dictation: rig.dictation)
        }
        try await waitUntil {
            setup.phase == .ready(prior.engineDirectory)
                || !FileManager.default.fileExists(atPath: prior.readyMarker.path)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: prior.readyMarker.path))
        XCTAssertEqual(setup.phase, .ready(prior.engineDirectory))
        XCTAssertTrue(rig.dictation.isModelOpen)
        XCTAssertTrue(setup.upgradeAvailable)
        if case .failed = setup.upgradePhase {} else { XCTFail("Offer retry") }
    }

    func testCorruptedPreviousWeightsAreRejectedNeverLoaded() async throws {
        let v51Bytes = Data("GGUF-ios-v51-weights".utf8)
        let v52Bytes = Data("GGUF-ios-v52-weights-newer".utf8)
        let v51 = makeManifest(
            modelID: "openramble-voice-v5-gguf",
            revision: String(repeating: "1", count: 40),
            fileName: "openramble-voice-v5-Q4_plus_heads.gguf",
            bytes: v51Bytes
        )
        let v52 = makeManifest(
            modelID: "openramble-voice-v5-2-gguf",
            revision: String(repeating: "2", count: 40),
            fileName: "openramble-voice-v5.2-Q4_plus_top8.gguf",
            bytes: v52Bytes
        )

        let (v51Store, v51Layout) = try await installVerified(manifest: v51, bytes: v51Bytes, into: root)
        // Corrupt the installed v5.1 weights on disk (same size, mutated bytes + newer mtime).
        let target = try v51Layout.destination(for: v51.files[0], inside: v51Layout.engineDirectory)
        try Data(repeating: 0x58, count: v51Bytes.count).write(to: target)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(10)],
            ofItemAtPath: target.path
        )

        let v52Layout = try ModelInstallLayout(manifest: v52, root: root)
        let v52Store = ModelStore(
            manifest: v52,
            layout: v52Layout,
            downloader: ControlledModelDownloader(failure: .network("offline")),
            retryDelay: .zero
        )

        let setup = ModelSetup(
            store: v52Store,
            manifest: v52,
            modelName: v52.displayName,
            byteCount: v52.totalByteCount,
            engineDirectory: v52Layout.engineDirectory,
            fallbacks: [
                ModelSetup.FallbackSlot(
                    manifest: v51,
                    store: v51Store,
                    engineDirectory: v51Layout.engineDirectory,
                    installedDirectory: v51Layout.installedDirectory
                ),
            ]
        )

        var phases: [ModelSetup.Phase] = []
        setup.start { phases.append($0) }
        try await waitUntil { setup.phase == .absent }

        XCTAssertEqual(setup.phase, .absent)
        XCTAssertFalse(setup.isReady)
        XCTAssertFalse(setup.isUsingPreviousModel)
        XCTAssertFalse(phases.contains { if case .ready = $0 { return true }; return false })
    }

    func testFailedUpgradeKeepsPreviousModelWorkingOfflineAndRetrySwitchesCleanly() async throws {
        let v51Bytes = Data("GGUF-ios-v51-weights".utf8)
        let v52Bytes = Data("GGUF-ios-v52-weights-newer".utf8)
        let v51 = makeManifest(
            modelID: "openramble-voice-v5-gguf",
            revision: String(repeating: "1", count: 40),
            fileName: "openramble-voice-v5-Q4_plus_heads.gguf",
            bytes: v51Bytes
        )
        let v52 = makeManifest(
            modelID: "openramble-voice-v5-2-gguf",
            revision: String(repeating: "2", count: 40),
            fileName: "openramble-voice-v5.2-Q4_plus_top8.gguf",
            bytes: v52Bytes
        )

        let (v51Store, v51Layout) = try await installVerified(manifest: v51, bytes: v51Bytes, into: root)
        let v52Layout = try ModelInstallLayout(manifest: v52, root: root)
        let downloader = ControlledModelDownloader(failure: .network("offline"))
        let v52Store = ModelStore(manifest: v52, layout: v52Layout, downloader: downloader, retryDelay: .zero)

        let setup = ModelSetup(
            store: v52Store,
            manifest: v52,
            modelName: v52.displayName,
            byteCount: v52.totalByteCount,
            engineDirectory: v52Layout.engineDirectory,
            fallbacks: [
                ModelSetup.FallbackSlot(
                    manifest: v51,
                    store: v51Store,
                    engineDirectory: v51Layout.engineDirectory,
                    installedDirectory: v51Layout.installedDirectory
                ),
            ]
        )

        setup.start { _ in }
        try await waitUntil { setup.phase == .ready(v51Layout.engineDirectory) }

        // 1. Offline upgrade failure leaves v5.1 ready and active while upgradePhase reports failure.
        setup.download()
        try await waitUntil {
            if case .failed = setup.upgradePhase, !setup.isInstalling { return true }
            return false
        }
        XCTAssertEqual(setup.phase, .ready(v51Layout.engineDirectory))
        XCTAssertTrue(setup.isReady)
        XCTAssertTrue(setup.upgradeAvailable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: v51Layout.readyMarker.path))

        // 2. Retry once online succeeds, switches to v5.2, and retires v5.1.
        await downloader.setFailure(nil)
        await downloader.setContents([v52.files[0].path: v52Bytes])
        setup.download()
        try await waitUntil {
            setup.phase == .ready(v52Layout.engineDirectory)
                && !FileManager.default.fileExists(atPath: v51Layout.modelDirectory.path)
        }
        XCTAssertEqual(setup.phase, .ready(v52Layout.engineDirectory))
        XCTAssertFalse(setup.isUsingPreviousModel)
        XCTAssertFalse(setup.upgradeAvailable)
        XCTAssertEqual(setup.modelName, "OpenRamble Voice v5.2")
        XCTAssertFalse(FileManager.default.fileExists(atPath: v51Layout.modelDirectory.path))
    }

    func testKeyboardFallbackFindsInstalledPreviousMobileModelInSharedContainer() async throws {
        let shared = try XCTUnwrap(SharedModel.root(container: root))
        let v51Bytes = Data("GGUF-ios-v51-shared".utf8)
        let v52Bytes = Data("GGUF-ios-v52-shared-newer".utf8)
        let v51 = makeManifest(
            modelID: "openramble-voice-v5-gguf",
            revision: String(repeating: "1", count: 40),
            fileName: "openramble-voice-v5-Q4_plus_heads.gguf",
            bytes: v51Bytes
        )
        let v52 = makeManifest(
            modelID: "openramble-voice-v5-2-gguf",
            revision: String(repeating: "2", count: 40),
            fileName: "openramble-voice-v5.2-Q4_plus_top8.gguf",
            bytes: v52Bytes
        )

        let (_, v51Layout) = try await installVerified(manifest: v51, bytes: v51Bytes, into: shared)
        XCTAssertEqual(
            ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: shared),
            v51Layout.engineDirectory,
            "keyboard must keep using v5.1 offline when v5.2 is not yet installed"
        )

        let (_, v52Layout) = try await installVerified(manifest: v52, bytes: v52Bytes, into: shared)
        XCTAssertEqual(
            ModelInstallLayout.readyEngineDirectory(manifests: [v52, v51], root: shared),
            v52Layout.engineDirectory,
            "keyboard must prefer v5.2 once installed"
        )
    }

    func testVoiceLockProfileAndSpeakerDirectorySurviveFallbackUpgradeAndRetirement() async throws {
        let modelsRoot = root.appending(path: "Models", directoryHint: .isDirectory)
        let profileURL = root.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        let profileStore = VoiceLockProfileStore(fileURL: profileURL)
        var emb = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        emb[0] = 1.0
        let savedProfile = VoiceLockProfile(
            embedding: emb,
            enrolledSeconds: 13.0,
            sampleCount: 4,
            enrolledDeviceUID: "ios-builtin-mic"
        )
        try profileStore.save(savedProfile)

        let speakerMarker = modelsRoot
            .appending(path: "speaker-diarization-coreml/7eab74f3463c736418d0eb10296261ae581146c9/.ready.json")
        try FileManager.default.createDirectory(
            at: speakerMarker.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: speakerMarker)

        let v51Bytes = Data("GGUF-ios-v51-weights".utf8)
        let v52Bytes = Data("GGUF-ios-v52-weights-newer".utf8)
        let v51 = makeManifest(
            modelID: "openramble-voice-v5-gguf",
            revision: String(repeating: "1", count: 40),
            fileName: "openramble-voice-v5-Q4_plus_heads.gguf",
            bytes: v51Bytes
        )
        let v52 = makeManifest(
            modelID: "openramble-voice-v5-2-gguf",
            revision: String(repeating: "2", count: 40),
            fileName: "openramble-voice-v5.2-Q4_plus_top8.gguf",
            bytes: v52Bytes
        )

        let (v51Store, v51Layout) = try await installVerified(manifest: v51, bytes: v51Bytes, into: modelsRoot)
        let v52Layout = try ModelInstallLayout(manifest: v52, root: modelsRoot)
        let downloader = ControlledModelDownloader(contents: [v52.files[0].path: v52Bytes])
        let v52Store = ModelStore(manifest: v52, layout: v52Layout, downloader: downloader, retryDelay: .zero)

        let setup = ModelSetup(
            store: v52Store,
            manifest: v52,
            modelName: v52.displayName,
            byteCount: v52.totalByteCount,
            engineDirectory: v52Layout.engineDirectory,
            fallbacks: [
                ModelSetup.FallbackSlot(
                    manifest: v51,
                    store: v51Store,
                    engineDirectory: v51Layout.engineDirectory,
                    installedDirectory: v51Layout.installedDirectory
                ),
            ]
        )

        setup.start { _ in }
        try await waitUntil { setup.phase == .ready(v51Layout.engineDirectory) }

        setup.download()
        try await waitUntil {
            setup.phase == .ready(v52Layout.engineDirectory)
                && !FileManager.default.fileExists(atPath: v51Layout.modelDirectory.path)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: speakerMarker.path))
        let reloaded = profileStore.load(forDeviceUID: "ios-builtin-mic")
        XCTAssertEqual(reloaded?.enrolledDeviceUID, "ios-builtin-mic")
        XCTAssertTrue(reloaded?.isReady == true)
    }
}

private actor SelectiveEngine: ASREngineAdapting {
    let unsupported: URL

    init(unsupported: URL) { self.unsupported = unsupported }

    func loadModels(from directory: URL) async throws {
        if directory == unsupported { throw CocoaError(.fileReadUnsupportedScheme) }
    }

    func unload() async {}

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "ready", audioDuration: 1, processingDuration: 0)
    }
}
