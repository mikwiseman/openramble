import CryptoKit
import DictationCore
import Foundation
import XCTest
@testable import LocalASR

final class VoicePackStoreTests: XCTestCase {
    private var workRoot: URL!
    private var modelsRoot: URL!
    private var tempDownloadDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let baseTemp = Self.writableTempBase()
        workRoot = baseTemp.appending(path: "voice-pack-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        modelsRoot = workRoot.appending(path: "Models", directoryHint: .isDirectory)
        tempDownloadDir = workRoot.appending(path: "tmp-downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: modelsRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempDownloadDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workRoot {
            try? FileManager.default.removeItem(at: workRoot)
        }
        try super.tearDownWithError()
    }

    /// Uses `TMPDIR` when set and writable so tests run cleanly inside
    /// sandboxed build environments where the Darwin temp dir is read-only.
    private static func writableTempBase() -> URL {
        if let env = ProcessInfo.processInfo.environment["TMPDIR"],
           !env.isEmpty,
           FileManager.default.isWritableFile(atPath: env) {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    private struct FixtureSet {
        let manifests: [VoiceBundleItem: ModelManifest]
        let routes: [String: LocalLoopbackHTTPServer.Route]
        let payloads: [String: Data]
    }

    private func makeFixtures(
        dropCleanerAfterBytes: Int? = nil,
        corruptEnglishVoiceLockByteIndex: Int? = nil,
        corruptLipReaderByteIndex: Int? = nil,
        delayLipsMs: Int = 0
    ) -> FixtureSet {
        func payload(seed: UInt8, size: Int) -> Data {
            var bytes = [UInt8](repeating: 0, count: size)
            for i in 0..<size {
                bytes[i] = UInt8((Int(seed) + i * 31) & 0xFF)
            }
            return Data(bytes)
        }

        func sha256(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        let cleanerBytes = payload(seed: 1, size: 48 * 1024)
        let enModelBytes = payload(seed: 2, size: 64 * 1024)
        let enLockBytes = payload(seed: 3, size: 16 * 1024)
        let ruModelBytes = payload(seed: 4, size: 56 * 1024)
        let lipsEyesBytes = payload(seed: 5, size: 24 * 1024)
        let lipsHintBytes = payload(seed: 6, size: 12 * 1024)
        let lipsMineBytes = payload(seed: 7, size: 8 * 1024)
        let lipsSyncBytes = payload(seed: 8, size: 4 * 1024)
        let readerBytes = payload(seed: 9, size: 40 * 1024)
        let layersBytes = payload(seed: 10, size: 10 * 1024)

        let rev = String(repeating: "a", count: 40)

        let cleanerManifest = ModelManifest(
            modelID: "voice-cleaner-v1-test",
            repository: "openramble/voice-cleaner-test",
            revision: rev,
            runtimeVersion: "ore-cleaner-v1",
            quantization: "8-bit",
            license: "Apache-2.0",
            files: [
                .init(path: "wesep-cleaner-8bit.bin", byteCount: Int64(cleanerBytes.count), sha256: sha256(cleanerBytes)),
            ]
        )

        let englishManifest = ModelManifest(
            modelID: "second-ear-english-v1-test",
            repository: "openramble/second-ear-english-test",
            revision: rev,
            runtimeVersion: "ore-scribe-v1",
            quantization: "Q3_K_S",
            license: "Apache-2.0",
            files: [
                .init(path: "second-ear-en-whisper-Q3_K_S.gguf", byteCount: Int64(enModelBytes.count), sha256: sha256(enModelBytes)),
                .init(path: "second-ear-en-whisper-Q3_K_S.orearlk", byteCount: Int64(enLockBytes.count), sha256: sha256(enLockBytes)),
            ]
        )

        let russianManifest = ModelManifest(
            modelID: "second-ear-russian-v1-test",
            repository: "openramble/second-ear-russian-test",
            revision: rev,
            runtimeVersion: "ore-second-ear-v1",
            quantization: "Q8_0",
            license: "Apache-2.0",
            files: [
                .init(path: "second-ear-Q8_0.gguf", byteCount: Int64(ruModelBytes.count), sha256: sha256(ruModelBytes)),
            ]
        )

        let lipsManifest = ModelManifest(
            modelID: "mouth-lips-v1-test",
            repository: "openramble/mouth-lips-test",
            revision: rev,
            runtimeVersion: "ore-eyes-v1",
            quantization: "int8",
            license: "Apache-2.0",
            files: [
                .init(path: "mouth.eyes", byteCount: Int64(lipsEyesBytes.count), sha256: sha256(lipsEyesBytes)),
                .init(path: "mouth-i8.orhint", byteCount: Int64(lipsHintBytes.count), sha256: sha256(lipsHintBytes)),
                .init(path: "mouth.ormine", byteCount: Int64(lipsMineBytes.count), sha256: sha256(lipsMineBytes)),
                .init(path: "ore_sync.bin", byteCount: Int64(lipsSyncBytes.count), sha256: sha256(lipsSyncBytes)),
            ]
        )

        let readerManifest = ModelManifest(
            modelID: "lip-reader-v1-test",
            repository: "openramble/lip-reader-test",
            revision: rev,
            runtimeVersion: "ore-lips-v1",
            quantization: "Q8_0",
            license: "MIT",
            files: [.init(path: "lips.gguf", byteCount: Int64(readerBytes.count), sha256: sha256(readerBytes))]
        )

        let layersManifest = ModelManifest(
            modelID: "seeing-layers-v1-test",
            repository: "openramble/seeing-layers-test",
            revision: rev,
            runtimeVersion: "ore-scribe-v1",
            quantization: "F16",
            license: "Apache-2.0",
            files: [.init(path: "sees.ormouth", byteCount: Int64(layersBytes.count), sha256: sha256(layersBytes))]
        )

        let manifests: [VoiceBundleItem: ModelManifest] = [
            .cleaner: cleanerManifest,
            .englishHelper: englishManifest,
            .russianHelper: russianManifest,
            .lips: lipsManifest,
            .lipReader: readerManifest,
            .seeingLayers: layersManifest,
        ]

        let routes: [String: LocalLoopbackHTTPServer.Route] = [
            "/cleaner/wesep-cleaner-8bit.bin": .init(
                data: cleanerBytes,
                etag: "\"cleaner-v1\"",
                dropFirstAttemptAfterBytes: dropCleanerAfterBytes
            ),
            "/englishHelper/second-ear-en-whisper-Q3_K_S.gguf": .init(data: enModelBytes, etag: "\"en-gguf-v1\""),
            "/englishHelper/second-ear-en-whisper-Q3_K_S.orearlk": .init(
                data: enLockBytes,
                etag: "\"en-lock-v1\"",
                corruptByteIndex: corruptEnglishVoiceLockByteIndex
            ),
            "/russianHelper/second-ear-Q8_0.gguf": .init(data: ruModelBytes, etag: "\"ru-gguf-v1\""),
            "/lips/mouth.eyes": .init(data: lipsEyesBytes, etag: "\"lips-eyes-v1\"", delayPerChunkMilliseconds: delayLipsMs),
            "/lips/mouth-i8.orhint": .init(data: lipsHintBytes, etag: "\"lips-hint-v1\"", delayPerChunkMilliseconds: delayLipsMs),
            "/lips/mouth.ormine": .init(data: lipsMineBytes, etag: "\"lips-mine-v1\"", delayPerChunkMilliseconds: delayLipsMs),
            "/lips/ore_sync.bin": .init(data: lipsSyncBytes, etag: "\"lips-sync-v1\"", delayPerChunkMilliseconds: delayLipsMs),
            "/lipReader/lips.gguf": .init(
                data: readerBytes, etag: "\"reader-v1\"", corruptByteIndex: corruptLipReaderByteIndex
            ),
            "/seeingLayers/sees.ormouth": .init(data: layersBytes, etag: "\"layers-v1\""),
        ]

        let payloads: [String: Data] = [
            "wesep-cleaner-8bit.bin": cleanerBytes,
            "second-ear-en-whisper-Q3_K_S.gguf": enModelBytes,
            "second-ear-en-whisper-Q3_K_S.orearlk": enLockBytes,
            "second-ear-Q8_0.gguf": ruModelBytes,
            "mouth.eyes": lipsEyesBytes,
            "mouth-i8.orhint": lipsHintBytes,
            "mouth.ormine": lipsMineBytes,
            "ore_sync.bin": lipsSyncBytes,
            "lips.gguf": readerBytes,
            "sees.ormouth": layersBytes,
        ]

        return FixtureSet(manifests: manifests, routes: routes, payloads: payloads)
    }

    private func makeStore(
        server: LocalLoopbackHTTPServer,
        manifests: [VoiceBundleItem: ModelManifest],
        cleanerOwnerFileURL: URL? = nil,
        freeSpaceBytes: (@Sendable (URL) -> Int64?)? = nil
    ) -> VoicePackStore {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        let downloader = URLSessionModelDownloader(
            configuration: config,
            policy: .loopbackForTesting(port: server.port),
            temporaryDirectory: tempDownloadDir
        )
        return VoicePackStore(
            modelsRoot: modelsRoot,
            manifests: manifests,
            downloader: downloader,
            retryDelay: .milliseconds(10),
            cleanerOwnerFileURL: cleanerOwnerFileURL,
            sourceURLs: { item, file in
                [server.url(for: "/\(item.rawValue)/\(file.path)")]
            },
            freeSpaceBytes: freeSpaceBytes
        )
    }

    func testFailedRemovalKeepsRemoveAvailableAndDoesNotOfferAnotherDownload() async throws {
        final class RefuseDelete: FileManager, @unchecked Sendable {
            override func removeItem(at url: URL) throws {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            }
        }
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let writer = makeStore(server: server, manifests: fixtures.manifests)
        let installed = await writer.install([.cleaner])
        XCTAssertEqual(installed, .completed)

        let store = VoicePackStore(
            modelsRoot: modelsRoot, manifests: fixtures.manifests,
            downloader: URLSessionModelDownloader(), fileManager: { RefuseDelete() }
        )
        _ = await store.refresh()
        let snapshot = await store.removeAllManaged()
        let plan = VoiceBundlePlan(onlyMyVoice: true, readsMyLips: false)
        let summary = snapshot.summary(for: plan)
        XCTAssertTrue(summary.removableItems.contains(.cleaner))
        guard case .failed(_, canRetry: false) = summary.phase else {
            return XCTFail("The failed removal disappeared")
        }
    }

    func testFailedRemovalSurvivesRefreshUntilRetrySucceeds() async throws {
        final class DeleteSwitch: @unchecked Sendable {
            private let lock = NSLock()
            private var allow = false
            var isAllowed: Bool { lock.withLock { allow } }
            func setAllowed(_ value: Bool) { lock.withLock { allow = value } }
        }
        final class ConditionalDelete: FileManager, @unchecked Sendable {
            let toggle: DeleteSwitch
            init(_ toggle: DeleteSwitch) {
                self.toggle = toggle
                super.init()
            }
            override func removeItem(at url: URL) throws {
                if !toggle.isAllowed {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
                }
                try super.removeItem(at: url)
            }
        }
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let writer = makeStore(server: server, manifests: fixtures.manifests)
        let installed = await writer.install([.cleaner])
        XCTAssertEqual(installed, .completed)

        let toggle = DeleteSwitch()
        let store = VoicePackStore(
            modelsRoot: modelsRoot, manifests: fixtures.manifests,
            downloader: URLSessionModelDownloader(), fileManager: { ConditionalDelete(toggle) }
        )
        _ = await store.refresh()
        let failed = await store.removeAllManaged()
        let plan = VoiceBundlePlan(onlyMyVoice: true, readsMyLips: false)
        guard case .failed(_, canRetry: false) = failed.summary(for: plan).phase else {
            return XCTFail("Expected removal failure")
        }

        let refreshed = await store.refresh()
        XCTAssertNotNil(refreshed.removalFailure, "refresh must keep failed removal reason while files remain")
        guard case .failed(_, canRetry: false) = refreshed.summary(for: plan).phase else {
            return XCTFail("Refresh cleared the failed removal reason")
        }

        toggle.setAllowed(true)
        let retried = await store.removeAllManaged()
        XCTAssertNil(retried.removalFailure)
        XCTAssertEqual(retried.states[.cleaner], .notInstalled)
    }

    // MARK: - Language-scoped one-click download over local loopback HTTP

    func testOneClickInstallsOnlyRequestedLanguageHelpersAndVerifiesEveryFile() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(server: server, manifests: fixtures.manifests)

        // Only my voice on, and the English model with it.
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false
        )
        let outcome = await store.install(plan.wanted + [.englishHelper])
        XCTAssertEqual(outcome, .completed)

        let snapshot = await store.currentSnapshot()
        XCTAssertEqual(snapshot.states[.cleaner], .ready(isManagedDownload: true))
        XCTAssertEqual(snapshot.states[.englishHelper], .ready(isManagedDownload: true))
        XCTAssertEqual(snapshot.states[.russianHelper], .notInstalled)
        XCTAssertEqual(snapshot.states[.lips], .notInstalled)

        let summary = snapshot.summary(for: plan)
        XCTAssertEqual(summary.phase, .ready)
        XCTAssertFalse(summary.showsQuietRow)

        // Russian and lips were never requested from the server.
        let requestedPaths = Set(server.requests.map(\.path))
        XCTAssertEqual(requestedPaths, [
            "/cleaner/wesep-cleaner-8bit.bin",
            "/englishHelper/second-ear-en-whisper-Q3_K_S.gguf",
            "/englishHelper/second-ear-en-whisper-Q3_K_S.orearlk",
        ])

        // Both the English GGUF and its Voice Lock sidecar sit verified in the same folder.
        let maybeEnDir = await store.readyEngineDirectory(for: .englishHelper)
        let enDir = try XCTUnwrap(maybeEnDir)
        let installedGGUF = try Data(contentsOf: enDir.appending(path: "second-ear-en-whisper-Q3_K_S.gguf"))
        let installedLock = try Data(contentsOf: enDir.appending(path: "second-ear-en-whisper-Q3_K_S.orearlk"))
        XCTAssertEqual(installedGGUF, fixtures.payloads["second-ear-en-whisper-Q3_K_S.gguf"])
        XCTAssertEqual(installedLock, fixtures.payloads["second-ear-en-whisper-Q3_K_S.orearlk"])
    }

    // MARK: - Resume after a dropped connection via HTTP Range + 206

    func testPreallocatedLanguageFileDoesNotPreventAWorkingInstall() async throws {
        #if arch(arm64)
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let store = makeStore(server: server, manifests: fixtures.manifests)
        let model = try XCTUnwrap(OreSecondEar.published.min { $0.byteCount < $1.byteCount })
        let folder = OreSecondEar.folder(inModels: modelsRoot)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: model.path)
        try Data("GGUF".utf8).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(model.byteCount))
        try handle.close()
        let before = await store.refresh()
        let choice = await store.readyPrimaryFile(for: .russianHelper)
        XCTAssertEqual(before.states[.russianHelper], .notInstalled)
        XCTAssertNil(choice)
        let installed = await store.install([.russianHelper])
        XCTAssertEqual(installed, .completed)
        let managed = await store.readyPrimaryFile(for: .russianHelper)
        XCTAssertNotNil(managed)
        XCTAssertNotEqual(managed, file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        #endif
    }

    func testResumesMidTransferBreakWithHTTPRangeAndPassesSHA256() async throws {
        let fixtures = makeFixtures(dropCleanerAfterBytes: 16 * 1024)
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(server: server, manifests: fixtures.manifests)

        let outcome = await store.install([.cleaner])
        XCTAssertEqual(outcome, .completed)

        // Server received the initial GET (dropped at 16 KB) and then a Range continuation.
        let cleanerRequests = server.requests.filter { $0.path == "/cleaner/wesep-cleaner-8bit.bin" }
        XCTAssertEqual(cleanerRequests.count, 2)
        XCTAssertNil(cleanerRequests[0].rangeHeader)
        XCTAssertEqual(cleanerRequests[1].rangeHeader, "bytes=16384-")
        XCTAssertEqual(cleanerRequests[1].ifRangeHeader, "\"cleaner-v1\"")

        let maybeCleanerFile = await store.readyPrimaryFile(for: .cleaner)
        let cleanerFile = try XCTUnwrap(maybeCleanerFile)
        XCTAssertEqual(try Data(contentsOf: cleanerFile), fixtures.payloads["wesep-cleaner-8bit.bin"])
    }

    /// The network is away for a while: what is here stays, and the rest follows.
    func testWaitsForTheNetworkInsteadOfStartingOver() async throws {
        let bytes = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var route = LocalLoopbackHTTPServer.Route(data: bytes, dropFirstAttemptAfterBytes: 16 * 1024)
        route.silentResumes = 3
        let server = try LocalLoopbackHTTPServer(routes: ["/model": route])
        defer { server.stop() }
        func downloader(_ pauses: [Duration]) -> URLSessionModelDownloader {
            URLSessionModelDownloader(
                configuration: .ephemeral, policy: .loopbackForTesting(port: server.port),
                temporaryDirectory: tempDownloadDir, resumePauses: pauses
            )
        }
        let file = try await downloader(Array(repeating: .milliseconds(10), count: 5))
            .download(from: server.url(for: "/model"), expectedBytes: Int64(bytes.count)) { _ in }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(server.requests.map(\.rangeHeader).filter { $0 == nil }.count, 1, "It started over")
        XCTAssertGreaterThan(URLSessionModelDownloader.resumePauses.reduce(.zero, +), .seconds(60))
    }

    /// A download that a quit cut off must not take the space its next try needs.
    func testWhatAQuitLeftBehindMakesRoomForTheNextTry() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        // No program has this number. The others: this one's, and two without a number.
        let id = UUID().uuidString
        let left = tempDownloadDir.appending(path: "wai-model-99999999-\(id)")
        let running = tempDownloadDir.appending(path: "wai-model-\(getpid())-\(id)")
        let old = tempDownloadDir.appending(path: "wai-model-\(id)")
        let new = tempDownloadDir.appending(path: "wai-model-\(UUID().uuidString)")
        for file in [left, running, old, new] { try Data([1]).write(to: file) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: old.path)
        let store = makeStore(server: server, manifests: fixtures.manifests, freeSpaceBytes: { _ in
            FileManager.default.fileExists(atPath: left.path) ? 0 : 1 << 40
        })
        let outcome = await store.install([.russianHelper])
        XCTAssertEqual(outcome, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: running.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
    }

    // MARK: - Checksum mismatch leaves nothing half-installed

    func testOpeningTheCameraDoesNotMakeThePackNeedRepair() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let store = makeStore(server: server, manifests: fixtures.manifests)
        let installed = await store.install([.lips])
        XCTAssertEqual(installed, .completed)
        let file = await store.readyPrimaryFile(for: .lips)
        let eyes = try XCTUnwrap(file)
        let temp = URL(fileURLWithPath: eyes.path + ".e1.0123abcd.tmp")
        try Data("cache".utf8).write(to: temp)
        let writing = await store.refresh()
        XCTAssertEqual(writing.states[.lips], .ready(isManagedDownload: true))
        try FileManager.default.moveItem(at: temp, to: URL(fileURLWithPath: eyes.path + ".e1"))
        let opened = await store.refresh()
        XCTAssertEqual(opened.states[.lips], .ready(isManagedDownload: true))
        let retry = await store.install([.lips])
        XCTAssertEqual(retry, .nothingToInstall)
        try Data([1]).write(to: URL(fileURLWithPath: eyes.path + ".e1.extra"))
        let changed = await store.refresh()
        guard case .repairRequired = changed.states[.lips] else { return XCTFail("unexpected file was ignored") }
    }

    func testCorruptCompanionFileFailsVerificationAndLeavesNothingHalfInstalled() async throws {
        let fixtures = makeFixtures(corruptEnglishVoiceLockByteIndex: 123)
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(server: server, manifests: fixtures.manifests)

        let outcome = await store.install([.englishHelper])
        guard case let .failed(item, error) = outcome else {
            return XCTFail("Expected verification failure, got \(outcome)")
        }
        XCTAssertEqual(item, .englishHelper)
        guard case .verification = error else {
            return XCTFail("Expected .verification error, got \(error)")
        }

        // Neither the installed directory nor any staging folder remains on disk.
        let enLayout = try ModelInstallLayout(manifest: fixtures.manifests[.englishHelper]!, root: modelsRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: enLayout.installedDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: enLayout.readyMarker.path))
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: enLayout.modelDirectory.path)) ?? []
        XCTAssertTrue(entries.filter { $0.hasPrefix(".staging-") }.isEmpty)

        // Refreshing confirms clean `.notInstalled`, never half-installed.
        let refreshed = await store.refresh()
        XCTAssertEqual(refreshed.states[.englishHelper], .notInstalled)
    }

    // MARK: - Free disk space is checked BEFORE the first HTTP request

    func testSameLengthAndDateCannotHideAChangedHelper() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let pack = makeStore(server: server, manifests: fixtures.manifests)
        let outcome = await pack.install([.cleaner])
        XCTAssertEqual(outcome, .completed)
        let manifest = try XCTUnwrap(fixtures.manifests[.cleaner])
        let layout = try ModelInstallLayout(manifest: manifest, root: modelsRoot)
        let url = layout.engineDirectory.appending(path: OreVoiceCleaner.fileName)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let good = await pack.refresh()
        XCTAssertEqual(good.states[.cleaner], .ready(isManagedDownload: true))
        var bytes = try XCTUnwrap(fixtures.payloads[OreVoiceCleaner.fileName])
        bytes[0] ^= 1
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let changed = await pack.refresh()
        guard case .repairRequired = changed.states[.cleaner] else { return XCTFail("damaged helper is ready") }
        XCTAssertNil(ModelInstallLayout.readyEngineDirectory(manifests: [manifest], root: modelsRoot))
    }

    func testInsufficientDiskSpaceFailsBeforeAnyNetworkRequest() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(
            server: server,
            manifests: fixtures.manifests,
            freeSpaceBytes: { _ in 10_000 } // Far below combined ~128 KB * 1.2
        )

        let outcome = await store.install([.cleaner, .englishHelper])
        guard case .notEnoughDiskSpace = outcome else {
            return XCTFail("Expected notEnoughDiskSpace, got \(outcome)")
        }
        XCTAssertEqual(server.requestCount, 0, "Free space must be checked before hitting the server")
    }

    // MARK: - Cancel cleans partial state; retry finishes remaining items

    func testCancelLeavesNoHalfInstallAndRetrySkipsAlreadyInstalledItems() async throws {
        let fixtures = makeFixtures(delayLipsMs: 25)
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(server: server, manifests: fixtures.manifests)

        // Install cleaner first, then start lips and cancel mid-stream.
        let first = await store.install([.cleaner])
        XCTAssertEqual(first, .completed)

        let lipsTask = Task {
            await store.install([.cleaner, .lips])
        }
        try await Task.sleep(for: .milliseconds(40))
        await store.cancelInstall()

        let cancelledOutcome = await lipsTask.value
        XCTAssertEqual(cancelledOutcome, .cancelled)

        // Cleaner stayed ready; lips is cleanly notInstalled (no half-install).
        let afterCancel = await store.refresh()
        XCTAssertEqual(afterCancel.states[.cleaner], .ready(isManagedDownload: true))
        XCTAssertEqual(afterCancel.states[.lips], .notInstalled)

        let cleanerRequestsBeforeRetry = server.requests.filter { $0.path.hasPrefix("/cleaner/") }.count
        XCTAssertEqual(cleanerRequestsBeforeRetry, 1)

        // Retrying the same combined request skips cleaner and finishes lips cleanly.
        let fastFixtures = makeFixtures(delayLipsMs: 0)
        let fastServer = try LocalLoopbackHTTPServer(routes: fastFixtures.routes)
        defer { fastServer.stop() }
        let fastStore = makeStore(server: fastServer, manifests: fastFixtures.manifests)

        let retryOutcome = await fastStore.install([.cleaner, .lips])
        XCTAssertEqual(retryOutcome, .completed)
        let finalSnapshot = await fastStore.currentSnapshot()
        XCTAssertEqual(finalSnapshot.states[.cleaner], .ready(isManagedDownload: true))
        XCTAssertEqual(finalSnapshot.states[.lips], .ready(isManagedDownload: true))
        XCTAssertTrue(fastServer.requests.filter { $0.path.hasPrefix("/cleaner/") }.isEmpty)
    }

    // MARK: - Removable managed files

    func testPartialEyesFileDoesNotBlockAnInstall() async throws {
        let path = modelsRoot.appending(path: "mouth.eyes")
        let partial = Data("EYES0001".utf8)
        try partial.write(to: path)
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let store = makeStore(server: server, manifests: fixtures.manifests)
        let first = await store.refresh()
        let chosen = await store.readyPrimaryFile(for: .lips)
        XCTAssertEqual(first.states[.lips], .notInstalled)
        XCTAssertNil(chosen)
        let result = await store.install([.lips])
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(try Data(contentsOf: path), partial)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path + ".e1"))
    }

    func testRemoveDeletesManagedFilesAndReturnsToNotInstalled() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(server: server, manifests: fixtures.manifests)
        let outcome = await store.install([.cleaner, .russianHelper, .lips])
        XCTAssertEqual(outcome, .completed)

        let before = await store.currentSnapshot()
        XCTAssertEqual(before.states[.cleaner], .ready(isManagedDownload: true))
        XCTAssertEqual(before.states[.russianHelper], .ready(isManagedDownload: true))
        XCTAssertEqual(before.states[.lips], .ready(isManagedDownload: true))

        let after = await store.removeAllManaged()
        XCTAssertEqual(after.states[.cleaner], .notInstalled)
        XCTAssertEqual(after.states[.russianHelper], .notInstalled)
        XCTAssertEqual(after.states[.lips], .notInstalled)
        let readyCleaner = await store.readyEngineDirectory(for: .cleaner)
        XCTAssertNil(readyCleaner)
    }

    // MARK: - Placeholder bundled manifests never touch the network

    func testBundledPlaceholderManifestsRefuseDownloadWithoutTouchingNetwork() async throws {
        let server = try LocalLoopbackHTTPServer(routes: [:])
        defer { server.stop() }

        let config = URLSessionConfiguration.ephemeral
        let downloader = URLSessionModelDownloader(
            configuration: config,
            policy: .loopbackForTesting(port: server.port),
            temporaryDirectory: tempDownloadDir
        )
        let store = VoicePackStore(
            modelsRoot: modelsRoot,
            manifests: try VoicePackManifests.allBundled(),
            downloader: downloader
        )

        let outcome = await store.install([.lips])
        XCTAssertEqual(outcome, .placeholderBlocked([.lips]))
        XCTAssertEqual(server.requestCount, 0)
    }

    /// On an Intel Mac nobody has timed the cleaner, so it is not offered
    /// there. A file that is already in place still counts.
    func testAnIntelMacIsNotOfferedTheCleaner() async throws {
        let fixtures = makeFixtures()
        for isAppleSilicon in [true, false] {
            let store = VoicePackStore(
                modelsRoot: modelsRoot, manifests: fixtures.manifests,
                downloader: URLSessionModelDownloader(), isAppleSilicon: isAppleSilicon
            )
            let snapshot = await store.currentSnapshot()
            XCTAssertEqual(snapshot.canDownload[.cleaner], isAppleSilicon)
            XCTAssertEqual(
                VoiceBundleItem.cleaner.isObtainable(states: snapshot.states, canDownload: snapshot.canDownload),
                isAppleSilicon
            )
        }
        try Data("manual-cleaner".utf8).write(
            to: modelsRoot.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        )
        let store = VoicePackStore(
            modelsRoot: modelsRoot, manifests: fixtures.manifests,
            downloader: URLSessionModelDownloader(), isAppleSilicon: false
        )
        let placed = await store.refresh()
        XCTAssertTrue(VoiceBundleItem.cleaner.isObtainable(states: placed.states, canDownload: placed.canDownload))
    }

    /// With less than 16 GB the English model has no room beside the first one,
    /// so nothing in the app may speak of a download. The small cleaner stays.
    func testASmallMacIsNotOfferedTheEnglishModel() async {
        let fixtures = makeFixtures()
        for (memory, has) in [(UInt64(8) << 30, false), (16 << 30, true)] {
            let store = VoicePackStore(
                modelsRoot: modelsRoot, manifests: fixtures.manifests,
                downloader: URLSessionModelDownloader(), isAppleSilicon: true, memory: memory
            )
            let snapshot = await store.currentSnapshot()
            XCTAssertEqual(snapshot.canDownload[.englishHelper], has)
            XCTAssertEqual(snapshot.canDownload[.cleaner], true)
        }
    }

    /// The other model for Russian has its address, and runs on a library that only early
    /// versions carry. So it is offered in a copy that can read it, and nowhere else.
    func testTheOtherModelForRussianIsOfferedWhereThisCopyReadsIt() async throws {
        let store = VoicePackStore(
            modelsRoot: modelsRoot, manifests: try VoicePackManifests.allBundled(),
            downloader: URLSessionModelDownloader(), isAppleSilicon: true, memory: 16 << 30
        )
        let snapshot = await store.currentSnapshot()
        XCTAssertEqual(snapshot.canDownload[.otherRussianHelper], SecondEarModel.readsTheWhisper)
        XCTAssertEqual(snapshot.canDownload[.russianHelper], true)
        let model = SecondEarModel.all(russian: .otherRussianHelper).first { $0.language == .russian }
        XCTAssertEqual(model?.canDownload, true)
    }

    // MARK: - Manually placed files are recognized as ready and never deleted by remove

    func testManuallyPlacedCleanerCountsAsReadyAndIsPreservedByRemove() async throws {
        let manualURL = modelsRoot.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory)
        try Data("manual-cleaner".utf8).write(to: manualURL)

        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(server: server, manifests: fixtures.manifests)
        let snapshot = await store.refresh()
        XCTAssertEqual(snapshot.states[.cleaner], .ready(isManagedDownload: false))

        // Installing [.cleaner] skips download completely.
        let outcome = await store.install([.cleaner])
        XCTAssertEqual(outcome, .nothingToInstall)
        XCTAssertEqual(server.requestCount, 0)

        // Removing managed downloads leaves the user's manually placed file untouched.
        _ = await store.removeAllManaged()
        XCTAssertTrue(FileManager.default.fileExists(atPath: manualURL.path))
    }

    /// Loaded once, checked, and deleted again without a trace.
    func testTheLipReaderComesWholeAndGoesWhole() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let store = makeStore(server: server, manifests: fixtures.manifests)
        let before = await store.refresh()
        XCTAssertEqual(before.states[.lipReader], .notInstalled)
        XCTAssertEqual(server.requestCount, 0, "nothing comes before somebody presses Download")

        let outcome = await store.install([.lipReader])
        XCTAssertEqual(outcome, .completed)
        let ready = await store.readyPrimaryFile(for: .lipReader)
        let file = try XCTUnwrap(ready)
        XCTAssertEqual(file.lastPathComponent, "lips.gguf")
        XCTAssertEqual(try Data(contentsOf: file), fixtures.payloads["lips.gguf"])
        let after = await store.refresh()
        XCTAssertEqual(after.states[.lipReader], .ready(isManagedDownload: true))

        _ = await store.remove([.lipReader])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let gone = await store.refresh()
        XCTAssertEqual(gone.states[.lipReader], .notInstalled)
    }

    /// The next version may have no public address again. Its Ramble doesn't use what
    /// the last one loaded, and still finds it and can delete it.
    func testALipReaderOfAnotherVersionIsFoundAndCanBeDeleted() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let store = makeStore(server: server, manifests: fixtures.manifests)
        _ = await store.install([.lipReader])
        let ready = await store.readyPrimaryFile(for: .lipReader)
        let file = try XCTUnwrap(ready)
        let working = await store.currentSnapshot()
        XCTAssertEqual(working.leftovers, [])

        let old = try XCTUnwrap(fixtures.manifests[.lipReader])
        var manifests = fixtures.manifests
        manifests[.lipReader] = ModelManifest(
            modelID: old.modelID, repository: old.repository, revision: String(repeating: "0", count: 40),
            runtimeVersion: old.runtimeVersion, quantization: old.quantization, license: old.license,
            files: old.files, isPlaceholder: true
        )
        let next = makeStore(server: server, manifests: manifests)
        let found = await next.refresh()
        XCTAssertEqual(found.states[.lipReader], .notInstalled)
        XCTAssertEqual(found.leftovers, [.lipReader])
        let plan = VoiceBundlePlan(onlyMyVoice: false, readsMyLips: false)
        XCTAssertEqual(found.summary(for: plan).removableItems, [.lipReader])
        XCTAssertFalse(found.summary(for: plan).someRemovableWorks)

        let gone = await next.remove([.lipReader])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(gone.leftovers, [])
        XCTAssertEqual(gone.summary(for: plan).removableItems, [])
    }

    func testAWrongLipReaderIsNotKept() async throws {
        let fixtures = makeFixtures(corruptLipReaderByteIndex: 100)
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let store = makeStore(server: server, manifests: fixtures.manifests)
        let outcome = await store.install([.lipReader])
        XCTAssertNotEqual(outcome, .completed)
        let ready = await store.readyPrimaryFile(for: .lipReader)
        XCTAssertNil(ready)
    }

    /// Whoever has the file already doesn't load 430 MB again, and Ramble doesn't delete what it didn't bring.
    func testALipReaderPutThereByHandStaysAndIsNotLoadedAgain() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let mine = modelsRoot.appending(path: VoicePackStore.lipReaderFile, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: mine)
        let store = makeStore(server: server, manifests: fixtures.manifests)
        let empty = await store.refresh()
        XCTAssertEqual(empty.states[.lipReader], .notInstalled, "an empty file reads no lips")

        try Data("lips".utf8).write(to: mine)
        let found = await store.refresh()
        XCTAssertEqual(found.states[.lipReader], .ready(isManagedDownload: false))
        let file = await store.readyPrimaryFile(for: .lipReader)
        XCTAssertEqual(file?.path, mine.path)
        let outcome = await store.install([.lipReader])
        XCTAssertEqual(outcome, .nothingToInstall)
        XCTAssertEqual(server.requestCount, 0)
        _ = await store.remove([.lipReader])
        _ = await store.removeAllManaged()
        XCTAssertEqual(try Data(contentsOf: mine), Data("lips".utf8))
    }

    /// What lets the English model see the lips. Whoever has the lip reader loads these alone.
    func testTheSeeingLayersComeAloneAndGoWithTheLipReader() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let store = makeStore(server: server, manifests: fixtures.manifests)
        _ = await store.install([.lipReader])
        XCTAssertEqual(server.requests.map(\.path), ["/lipReader/lips.gguf"], "they aren't in the same download")

        let outcome = await store.install([.lipReader, .seeingLayers])
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(server.requests.map(\.path), ["/lipReader/lips.gguf", "/seeingLayers/sees.ormouth"])
        let ready = await store.readyPrimaryFile(for: .seeingLayers)
        let file = try XCTUnwrap(ready)
        XCTAssertEqual(file.lastPathComponent, "sees.ormouth")
        XCTAssertEqual(try Data(contentsOf: file), fixtures.payloads["sees.ormouth"])

        let gone = await store.remove([.lipReader, .seeingLayers])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(gone.states[.seeingLayers], .notInstalled)
        XCTAssertEqual(gone.leftovers, [])
    }

    func testSeeingLayersPutThereByHandStayAndAreNotLoadedAgain() async throws {
        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }
        let mine = modelsRoot.appending(path: VoicePackStore.seeingLayersFile, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("layers".utf8).write(to: mine)
        let store = makeStore(server: server, manifests: fixtures.manifests)
        let found = await store.refresh()
        XCTAssertEqual(found.states[.seeingLayers], .ready(isManagedDownload: false))
        let file = await store.readyPrimaryFile(for: .seeingLayers)
        XCTAssertEqual(file?.path, mine.path)
        let outcome = await store.install([.seeingLayers])
        XCTAssertEqual(outcome, .nothingToInstall)
        XCTAssertEqual(server.requestCount, 0)
        _ = await store.remove([.lipReader, .seeingLayers])
        _ = await store.removeAllManaged()
        XCTAssertEqual(try Data(contentsOf: mine), Data("layers".utf8))
    }

    /// The row of the lips counts them where something is deleted. It says nothing while they come, and
    /// nothing if they don't.
    func testARowKeepsQuietAboutWhatLiesBesideIt() {
        func row(
            _ state: VoiceBundleItemState, _ batch: VoicePackBatchProgress? = nil, failure: String? = nil
        ) -> VoiceBundleSummary {
            VoicePackSnapshot(
                states: [.lipReader: .ready(isManagedDownload: true), .seeingLayers: state],
                byteCounts: [.lipReader: 430_000_000, .seeingLayers: 12_000_000],
                canDownload: [.lipReader: true, .seeingLayers: true],
                activeBatchProgress: batch, batchFailure: failure, batchItems: [.seeingLayers]
            )
            .only([.lipReader], beside: .seeingLayers)
            .summary(for: VoiceBundlePlan(onlyMyVoice: false, readsMyLips: true))
        }
        func batch(isVerifying: Bool) -> VoicePackBatchProgress {
            VoicePackBatchProgress(activeItem: .seeingLayers, receivedBytes: 1, totalBytes: 12_000_000, isVerifying: isVerifying)
        }
        for quiet in [
            row(.notInstalled), row(.downloading(receivedBytes: 1, totalBytes: 12_000_000), batch(isVerifying: false)),
            row(.verifying, batch(isVerifying: true)), row(.failed("No internet"), failure: "No internet"),
            row(.notInstalled, failure: "No internet"), row(.repairRequired("bad"), failure: "bad"),
            row(.ready(isManagedDownload: false)),
        ] {
            XCTAssertEqual(quiet.phase, .ready)
            XCTAssertFalse(quiet.showsQuietRow)
            XCTAssertEqual(quiet.removableItems, [.lipReader])
            XCTAssertEqual(quiet.removableMegabytes, 430)
        }
        let here = row(.ready(isManagedDownload: true))
        XCTAssertEqual(here.phase, .ready)
        XCTAssertEqual(here.removableItems, [.lipReader, .seeingLayers])
        XCTAssertEqual(here.removableMegabytes, 442)
        XCTAssertTrue(here.removableComesBack)
    }

    func testRemoveExtraModelsAlsoDeletesVoiceCleanerOwnerFile() async throws {
        let ownerURL = workRoot.appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
        let ownerStore = VoiceCleanerOwnerStore(fileURL: ownerURL)
        let profile = VoiceLockProfile(
            embedding: [Float](repeating: 0.2, count: 256),
            enrolledSeconds: 15,
            sampleCount: 1,
            enrolledDeviceUID: "mic-1"
        )
        let owner = try XCTUnwrap(VoiceCleanerOwner(
            embedding: [Float](repeating: 0.3, count: VoiceCleanerOwner.dimension),
            of: profile
        ))
        try ownerStore.save(owner)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownerURL.path))

        let fixtures = makeFixtures()
        let server = try LocalLoopbackHTTPServer(routes: fixtures.routes)
        defer { server.stop() }

        let store = makeStore(server: server, manifests: fixtures.manifests, cleanerOwnerFileURL: ownerURL)
        let outcome = await store.install([.cleaner])
        XCTAssertEqual(outcome, .completed)

        _ = await store.removeAllManaged()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownerURL.path))
        XCTAssertNil(ownerStore.load())
    }
}
