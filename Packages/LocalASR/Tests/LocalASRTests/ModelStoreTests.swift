import CryptoKit
import XCTest
@testable import LocalASR

/// Fake loader: gives predefined content, counts calls
/// and knows how to fall. The real network is not involved in the tests.
actor FakeDownloader: ModelDownloading {
    private var contents: [String: Data]
    private var contentsByHost: [String: [String: Data]] = [:]
    private var failure: ModelDownloadError?
    private var failuresByHost: [String: ModelDownloadError] = [:]
    /// How many more times this host should fail before it starts working.
    ///
    /// A flaky network is not "the mirror is down", it is "the mirror answers
    /// on the second try". Without this the retry path cannot be tested at all.
    private var transientFailuresByHost: [String: (remaining: Int, error: ModelDownloadError)] = [:]
    private(set) var attemptsByHost: [String: Int] = [:]
    private(set) var requestedPaths: [String] = []
    /// Hosts are in order of access - they show whether it has reached the backup address.
    private(set) var requestedHosts: [String] = []

    init(contents: [String: Data]) {
        self.contents = contents
    }

    func setFailure(_ error: ModelDownloadError?) { failure = error }

    /// Force a specific source to fail: this is how the transition to the next one is checked.
    func setFailure(_ error: ModelDownloadError, forHost host: String) {
        failuresByHost[host] = error
    }

    /// Fail `times` in a row on this host, then behave normally.
    func setTransientFailures(
        _ times: Int,
        error: ModelDownloadError = .network("A TLS error caused the secure connection to fail."),
        forHost host: String
    ) {
        transientFailuresByHost[host] = (remaining: times, error: error)
    }

    /// Slip other content to the source: the amounts are required to catch it regardless
    /// from where the file came from.
    func setContents(_ contents: [String: Data], forHost host: String) {
        contentsByHost[host] = contents
    }

    func download(
        from url: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        requestedPaths.append(url.lastPathComponent)
        let host = url.host() ?? ""
        requestedHosts.append(host)
        attemptsByHost[host, default: 0] += 1
        if let failure { throw failure }
        if let hostFailure = failuresByHost[host] { throw hostFailure }
        if var transient = transientFailuresByHost[host], transient.remaining > 0 {
            transient.remaining -= 1
            transientFailuresByHost[host] = transient
            throw transient.error
        }

        // We look for the key at the tail of the address - this way the test does not depend on the form of the link.
        // Both shapes are real: the origin keeps the repository path, while a
        // GitHub release asset cannot contain slashes and arrives flattened.
        let table = contentsByHost[host] ?? contents
        let key = table.keys.first { candidate in
            url.absoluteString.hasSuffix(candidate)
                || url.absoluteString.hasSuffix(
                    candidate.replacingOccurrences(of: "/", with: "__")
                )
        }
        guard let key, let data = table[key] else {
            throw ModelDownloadError.httpStatus(404)
        }

        onProgress(Int64(data.count))
        let temporary = FileManager.default.temporaryDirectory
            .appending(path: "fake-\(UUID().uuidString)", directoryHint: .notDirectory)
        try data.write(to: temporary)
        return temporary
    }
}

final class ModelStoreTests: XCTestCase {
    private var root: URL!

    private let fileA = Data("\u{0441}\u{043E}\u{0434}\u{0435}\u{0440}\u{0436}\u{0438}\u{043C}\u{043E}\u{0435} \u{043F}\u{0435}\u{0440}\u{0432}\u{043E}\u{0433}\u{043E} \u{0444}\u{0430}\u{0439}\u{043B}\u{0430}".utf8)
    private let fileB = Data("\u{0441}\u{043E}\u{0434}\u{0435}\u{0440}\u{0436}\u{0438}\u{043C}\u{043E}\u{0435} \u{0432}\u{0442}\u{043E}\u{0440}\u{043E}\u{0433}\u{043E} \u{0444}\u{0430}\u{0439}\u{043B}\u{0430}".utf8)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "store-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeManifest(corruptChecksumForB: Bool = false) -> ModelManifest {
        ModelManifest(
            modelID: "test-model",
            repository: "acme/test",
            revision: String(repeating: "a", count: 40),
            runtimeVersion: "0.15.5",
            quantization: "test",
            license: "CC-BY-4.0",
            files: [
                .init(path: "Encoder.mlmodelc/weight.bin", byteCount: Int64(fileA.count), sha256: sha256(fileA)),
                .init(
                    path: "vocab.json",
                    byteCount: Int64(fileB.count),
                    sha256: corruptChecksumForB ? String(repeating: "b", count: 64) : sha256(fileB)
                ),
            ]
        )
    }

    private func makeStore(manifest: ModelManifest, downloader: ModelDownloading) -> (ModelStore, ModelInstallLayout) {
        let layout = ModelInstallLayout(root: root, modelID: manifest.modelID, revision: manifest.revision, engineFolderName: "repo")
        let store = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
        return (store, layout)
    }

    func testProgressIsSaidInStepsAPersonCanSee() {
        let total: Int64 = 483_000_000
        var said: Int64 = 0, times = 0
        for received in stride(from: Int64(16_384), through: total, by: 16_384)
        where ModelStore.isWorthSaying(received, after: said, total: total) {
            said = received
            times += 1
        }
        XCTAssertLessThanOrEqual(times, 500)
        XCTAssertGreaterThan(times, 450)
        XCTAssertTrue(ModelStore.isWorthSaying(total, after: total - 1, total: total), "The end is said")
        XCTAssertTrue(ModelStore.isWorthSaying(100, after: 200, total: total), "A failed attempt goes back")
        XCTAssertTrue(ModelStore.isWorthSaying(1, after: 0, total: 10), "A tiny file has no steps to skip")
    }

    func testInstallsAndBecomesReady() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)

        await store.install()

        let state = await store.currentState()
        XCTAssertTrue(state.isReady, "\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{043E}\u{0441}\u{044C} \u{0433}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}\u{0435} \u{0441}\u{043E}\u{0441}\u{0442}\u{043E}\u{044F}\u{043D}\u{0438}\u{0435}, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: layout.readyMarker.path))
        // The files are located inside a folder whose name the library loader expects.
        let encoder = layout.engineDirectory.appending(path: "Encoder.mlmodelc/weight.bin")
        XCTAssertEqual(try Data(contentsOf: encoder), fileA)
    }

    func testAModelLargerThanTheDiskIsRefusedBeforeDownloading() async throws {
        let small = makeManifest()
        let manifest = ModelManifest(
            modelID: small.modelID, repository: small.repository, revision: small.revision,
            runtimeVersion: small.runtimeVersion, quantization: small.quantization, license: small.license,
            files: [.init(path: "vocab.json", byteCount: 1 << 55, sha256: sha256(fileB))]
        )
        let (store, _) = makeStore(manifest: manifest, downloader: FakeDownloader(contents: ["vocab.json": fileB]))

        await store.install()

        guard case let .failed(.notEnoughDiskSpace(required, available)) = await store.currentState() else {
            return XCTFail("a model that cannot fit was not refused")
        }
        XCTAssertGreaterThan(required, available)
        XCTAssertGreaterThan(available, 0, "this disk has room, only not that much")
    }

    func testInspectionDoesNotTouchAnotherProcessesInstallation() async throws {
        let manifest = makeManifest()
        let (gui, layout) = makeStore(manifest: manifest, downloader: FakeDownloader(
            contents: ["weight.bin": fileA, "vocab.json": fileB]
        ))
        await gui.install()
        let staging = layout.modelDirectory.appending(path: ".staging-active/partial")
        try FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileA.write(to: staging)
        try FileManager.default.copyItem(at: layout.installedDirectory, to: layout.backupDirectory)
        let finderFile = layout.engineDirectory.appending(path: ".DS_Store")
        try fileB.write(to: finderFile)
        let marker = try Data(contentsOf: layout.readyMarker)

        let cli = ModelStore(manifest: manifest, layout: layout)
        let state = await cli.inspectInstalledState()

        XCTAssertTrue(state.isReady)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: layout.backupDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: finderFile.path))
        XCTAssertEqual(try Data(contentsOf: layout.readyMarker), marker)
    }

    func testInspectionDoesNotPromoteBackupDuringAnotherProcessesUpdate() async throws {
        let manifest = makeManifest()
        let (gui, layout) = makeStore(manifest: manifest, downloader: FakeDownloader(
            contents: ["weight.bin": fileA, "vocab.json": fileB]
        ))
        await gui.install()
        try FileManager.default.moveItem(at: layout.installedDirectory, to: layout.backupDirectory)
        try FileManager.default.createDirectory(at: layout.engineDirectory, withIntermediateDirectories: true)
        let partial = layout.engineDirectory.appending(path: "partial")
        try fileA.write(to: partial)

        let cli = ModelStore(manifest: manifest, layout: layout)
        let state = await cli.inspectInstalledState()

        XCTAssertTrue(state.requiresRepair)
        XCTAssertTrue(FileManager.default.fileExists(atPath: layout.backupDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.readyMarker.path))
    }

    func testCorruptedFileLeavesNothingInstalled() async throws {
        // The sum of the second file in the manifest will certainly not add up.
        let manifest = makeManifest(corruptChecksumForB: true)
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)

        await store.install()

        let state = await store.currentState()
        guard case let .failed(error) = state else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} \u{043F}\u{0440}\u{043E}\u{0432}\u{0430}\u{043B} \u{0443}\u{0441}\u{0442}\u{0430}\u{043D}\u{043E}\u{0432}\u{043A}\u{0438}, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
        guard case .verification = error else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0430}\u{0441}\u{044C} \u{043E}\u{0448}\u{0438}\u{0431}\u{043A}\u{0430} \u{043F}\u{0440}\u{043E}\u{0432}\u{0435}\u{0440}\u{043A}\u{0438}, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(error)")
        }
        // The main thing: there is no half-installed model left.
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.installedDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.readyMarker.path))
    }

    func testNetworkFailureLeavesNoStagingBehind() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: [:])
        await downloader.setFailure(.network("\u{0441}\u{0435}\u{0442}\u{044C} \u{043D}\u{0435}\u{0434}\u{043E}\u{0441}\u{0442}\u{0443}\u{043F}\u{043D}\u{0430}"))
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)

        await store.install()

        let state = await store.currentState()
        guard case .failed = state else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} \u{043F}\u{0440}\u{043E}\u{0432}\u{0430}\u{043B}, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(
            at: layout.modelDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(
            leftovers.allSatisfy { !$0.lastPathComponent.hasPrefix(".staging-") },
            "\u{041F}\u{043E}\u{0441}\u{043B}\u{0435} \u{043F}\u{0440}\u{043E}\u{0432}\u{0430}\u{043B}\u{0430} \u{043D}\u{0435} \u{0434}\u{043E}\u{043B}\u{0436}\u{043D}\u{043E} \u{043E}\u{0441}\u{0442}\u{0430}\u{0432}\u{0430}\u{0442}\u{044C}\u{0441}\u{044F} staging-\u{0434}\u{0438}\u{0440}\u{0435}\u{043A}\u{0442}\u{043E}\u{0440}\u{0438}\u{0439}: \(leftovers)"
        )
    }

    func testRefreshRejectsMarkerFromAnotherRevision() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()

        // Add a label from another revision - the installation should stop
        // be considered suitable, not “probably suitable”.
        let alien = ModelReadyMarker(
            revision: String(repeating: "f", count: 40),
            runtimeVersion: "0.15.5",
            fileCount: manifest.files.count,
            totalByteCount: manifest.totalByteCount,
            verifiedAt: Date()
        )
        try JSONEncoder().encode(alien).write(to: layout.readyMarker)

        let state = await store.refreshState()

        guard case .repairRequired = state else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} repairRequired, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
    }

    func testRefreshRequiresReadyMarkerWhenModelDirectoryExists() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        try FileManager.default.removeItem(at: layout.readyMarker)

        let state = await store.refreshState()

        guard case .repairRequired = state else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} repairRequired, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
    }

    func testRefreshRejectsCorruptedReadyMarker() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        try Data("not-json".utf8).write(to: layout.readyMarker)

        let state = await store.refreshState()

        guard case .repairRequired = state else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} repairRequired, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
    }

    func testRefreshRequiresEveryInstalledFile() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        try FileManager.default.removeItem(at: layout.engineDirectory.appending(path: "vocab.json"))

        let state = await store.refreshState()

        guard case .repairRequired = state else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} repairRequired, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
    }

    func testRefreshRejectsHiddenFileOutsideManifestInventory() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        try Data("unexpected".utf8).write(to: layout.engineDirectory.appending(path: ".hidden"))

        let state = await store.refreshState()

        guard case .repairRequired = state else {
            return XCTFail("Exact inventory \u{043E}\u{0431}\u{044F}\u{0437}\u{0430}\u{043D} \u{043E}\u{0442}\u{0432}\u{0435}\u{0440}\u{0433}\u{0430}\u{0442}\u{044C} hidden-\u{0444}\u{0430}\u{0439}\u{043B}: \(state)")
        }
    }

    /// Finder creates `.DS_Store` when simply browsing a folder. This is trash, not
    /// damage: it is impossible to declare repair and transfer 483 MB because of it.
    func testScenario001() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        let dsStore = layout.engineDirectory.appending(path: ".DS_Store")
        try Data([0x00, 0x00, 0x00, 0x01]).write(to: dsStore)

        let state = await store.refreshState()

        guard case .ready = state else {
            return XCTFail("\u{041F}\u{0440}\u{043E}\u{0441}\u{043C}\u{043E}\u{0442}\u{0440} \u{043F}\u{0430}\u{043F}\u{043A}\u{0438} \u{0432} Finder \u{043D}\u{0435} \u{043F}\u{043E}\u{0432}\u{043E}\u{0434} \u{043F}\u{0435}\u{0440}\u{0435}\u{043A}\u{0430}\u{0447}\u{0438}\u{0432}\u{0430}\u{0442}\u{044C} \u{043C}\u{043E}\u{0434}\u{0435}\u{043B}\u{044C}: \(state)")
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dsStore.path),
            "\u{041C}\u{0443}\u{0441}\u{043E}\u{0440} Finder \u{0434}\u{043E}\u{043B}\u{0436}\u{0435}\u{043D} \u{0431}\u{044B}\u{0442}\u{044C} \u{0443}\u{0431}\u{0440}\u{0430}\u{043D}, \u{0438}\u{043D}\u{0430}\u{0447}\u{0435} \u{043E}\u{043D} \u{0432}\u{0435}\u{0440}\u{043D}\u{0451}\u{0442} repair \u{043F}\u{0440}\u{0438} \u{0441}\u{043B}\u{0435}\u{0434}\u{0443}\u{044E}\u{0449}\u{0435}\u{043C} \u{043E}\u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0435}"
        )
    }

    func testRefreshDetectsSameSizeMutation() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        let target = layout.engineDirectory.appending(path: "vocab.json")
        let corrupt = Data(repeating: 0x78, count: fileB.count)
        try corrupt.write(to: target)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: target.path)

        let state = await store.refreshState()

        guard case .repairRequired = state else {
            return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} repairRequired, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
    }

    /// Somebody put another file there, or wrote into it, and set its old date.
    func testAnotherFileOfTheSameSizeAndDateIsFoundAtOnce() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        let target = layout.engineDirectory.appending(path: "vocab.json")
        let date = try FileManager.default.attributesOfItem(atPath: target.path)[.modificationDate]
        try Data(repeating: 0x78, count: fileB.count).write(to: target)
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(date)], ofItemAtPath: target.path)
        let state = await store.refreshState()
        XCTAssertTrue(state.requiresRepair, "\(state)")
    }

    /// A disk that lost a part of the file leaves its size and its time.
    func testDamageThatKeepsSizeAndTimeIsFoundWhenEveryByteIsRead() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        let target = layout.engineDirectory.appending(path: "vocab.json")
        // A whole second comes back from every disk as it went there.
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)
        let whole = await store.readEveryByte()
        XCTAssertTrue(whole.isReady, "nothing is wrong: \(whole)")

        try Data(repeating: 0x78, count: fileB.count).write(to: target)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)
        // Writing leaves a new change time. A disk that rots leaves none.
        let marker = try JSONDecoder().decode(ModelReadyMarker.self, from: Data(contentsOf: layout.readyMarker))
        let untouched = marker.installedFiles?.map {
            ModelReadyMarker.InstalledFile(
                path: $0.path, byteCount: $0.byteCount, modifiedAt: $0.modifiedAt,
                identity: SecondEarFileStamp(of: layout.engineDirectory.appending(path: $0.path))
            )
        }
        try JSONEncoder().encode(ModelReadyMarker(
            revision: marker.revision, runtimeVersion: marker.runtimeVersion, fileCount: marker.fileCount,
            totalByteCount: marker.totalByteCount, verifiedAt: marker.verifiedAt, installedFiles: untouched
        )).write(to: layout.readyMarker)
        let looked = await store.refreshState()
        XCTAssertTrue(looked.isReady, "the size and the time tell nothing")

        let read = await store.readEveryByte()
        XCTAssertTrue(read.requiresRepair, "\(read)")
        let after = await ModelStore(manifest: manifest, layout: layout, downloader: downloader).refreshState()
        XCTAssertTrue(after.requiresRepair, "still damaged after a restart: \(after)")

        await store.repair()
        let repaired = await store.readEveryByte()
        XCTAssertTrue(repaired.isReady, "\(repaired)")
    }

    func testRefreshRestoresInterruptedPromotionBackup() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        try FileManager.default.moveItem(at: layout.installedDirectory, to: layout.backupDirectory)

        let state = await store.refreshState()

        XCTAssertTrue(state.isReady)
        XCTAssertTrue(FileManager.default.fileExists(atPath: layout.readyMarker.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.backupDirectory.path))
    }

    func testEveryPromotionInterruptionRecoversOldOrNewReadyModel() async throws {
        for checkpoint in ModelPromotionCheckpoint.allCases {
            let caseRoot = root.appending(path: String(describing: checkpoint))
            try FileManager.default.createDirectory(at: caseRoot, withIntermediateDirectories: true)
            let manifest = makeManifest()
            let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
            let layout = ModelInstallLayout(
                root: caseRoot,
                modelID: manifest.modelID,
                revision: manifest.revision,
                engineFolderName: "repo"
            )

            let baseline = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
            await baseline.install()
            let baselineState = await baseline.currentState()
            XCTAssertTrue(baselineState.isReady, "baseline \(checkpoint)")

            let interrupted = ModelStore(
                manifest: manifest,
                layout: layout,
                downloader: downloader,
                injectedPromotionFailure: checkpoint
            )
            await interrupted.install()
            let interruptedState = await interrupted.currentState()
            switch checkpoint {
            case .afterBackupRemoval:
                // Past this point the model is installed and marked ready, and
                // only the old copy is left to sweep up. A sweep that fails is
                // not a failed install: reporting it as one skipped the engine
                // warm-up and, on the next launch, offered redownloading 483 MB
                // as the sole remedy for a model that was already working.
                XCTAssertTrue(
                    interruptedState.isReady,
                    "housekeeping after the ready marker must not fail the install: \(interruptedState)"
                )
            default:
                guard case .failed = interruptedState else {
                    return XCTFail("\u{041E}\u{0436}\u{0438}\u{0434}\u{0430}\u{043B}\u{0441}\u{044F} injected failure \u{043D}\u{0430} \(checkpoint)")
                }
            }

            let relaunched = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
            let recovered = await relaunched.refreshState()
            XCTAssertTrue(recovered.isReady, "\u{041F}\u{043E}\u{0441}\u{043B}\u{0435} \(checkpoint) \u{0434}\u{043E}\u{043B}\u{0436}\u{043D}\u{0430} \u{0431}\u{044B}\u{0442}\u{044C} \u{0433}\u{043E}\u{0442}\u{043E}\u{0432}\u{0430} \u{0441}\u{0442}\u{0430}\u{0440}\u{0430}\u{044F} \u{043B}\u{0438}\u{0431}\u{043E} \u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{043C}\u{043E}\u{0434}\u{0435}\u{043B}\u{044C}: \(recovered)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: layout.backupDirectory.path))
        }
    }

    func testDeleteRemovesEverything() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        let installedState = await store.currentState()
        XCTAssertTrue(installedState.isReady)

        await store.delete()

        let finalState = await store.currentState()
        XCTAssertEqual(finalState, .notInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.modelDirectory.path))
    }

    func testInstallIsSkippedWhenAlreadyReady() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, _) = makeStore(manifest: manifest, downloader: downloader)

        await store.install()
        let firstRoundRequests = await downloader.requestedPaths.count

        await store.install()
        let secondRoundRequests = await downloader.requestedPaths.count

        XCTAssertEqual(
            secondRoundRequests,
            firstRoundRequests,
            "\u{041F}\u{043E}\u{0432}\u{0442}\u{043E}\u{0440}\u{043D}\u{0430}\u{044F} \u{0443}\u{0441}\u{0442}\u{0430}\u{043D}\u{043E}\u{0432}\u{043A}\u{0430} \u{0433}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}\u{0439} \u{043C}\u{043E}\u{0434}\u{0435}\u{043B}\u{0438} \u{043D}\u{0435} \u{0434}\u{043E}\u{043B}\u{0436}\u{043D}\u{0430} \u{043D}\u{0438}\u{0447}\u{0435}\u{0433}\u{043E} \u{043A}\u{0430}\u{0447}\u{0430}\u{0442}\u{044C}"
        )
    }

    func testExplicitRepairReinstallsEvenWhenStoreWasReady() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, _) = makeStore(manifest: manifest, downloader: downloader)
        await store.install()
        let firstRoundRequests = await downloader.requestedPaths.count

        await store.repair()

        let repairedState = await store.currentState()
        let repairedRequests = await downloader.requestedPaths.count
        XCTAssertTrue(repairedState.isReady)
        XCTAssertEqual(repairedRequests, firstRoundRequests * 2)
    }

    /// Updating FluidAudio should not cost the user to download the model.
    ///
    /// Model revision - the committed SHA of the commit; if it hasn't changed, to
    /// The disk contains exactly the same bytes that the new manifest requests. Previously label
    /// was checked together with the library version, and the dependency patch turned into
    /// “the model is damaged, download 483 MB again” for everyone who updated
    /// application. Now this is a recheck of the amounts on the spot and a rewritten label.
    func testFluidAudioBumpRevalidatesLocallyWithoutDownloading() async throws {
        let installed = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: installed, downloader: downloader)
        await store.install()
        let installedState = await store.currentState()
        XCTAssertTrue(installedState.isReady)
        let requestsAfterInstall = await downloader.requestedPaths.count

        // The library was updated, the weights were not touched: the same revision, the same set
        // files, another version of FluidAudio.
        let bumped = ModelManifest(
            modelID: installed.modelID,
            repository: installed.repository,
            revision: installed.revision,
            runtimeVersion: "0.15.6",
            quantization: installed.quantization,
            license: installed.license,
            files: installed.files
        )
        let upgraded = ModelStore(manifest: bumped, layout: layout, downloader: downloader)

        let state = await upgraded.refreshState()

        XCTAssertTrue(state.isReady, "\u{0426}\u{0435}\u{043B}\u{044B}\u{0435} \u{0444}\u{0430}\u{0439}\u{043B}\u{044B} \u{043F}\u{043E}\u{0441}\u{043B}\u{0435} \u{0431}\u{0430}\u{043C}\u{043F}\u{0430} \u{0431}\u{0438}\u{0431}\u{043B}\u{0438}\u{043E}\u{0442}\u{0435}\u{043A}\u{0438} — \u{044D}\u{0442}\u{043E} Ready, \u{0430} \u{043D}\u{0435} repair. \u{041F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        let requestsAfterRefresh = await downloader.requestedPaths.count
        XCTAssertEqual(
            requestsAfterRefresh,
            requestsAfterInstall,
            "\u{041D}\u{0438} \u{043E}\u{0434}\u{043D}\u{043E}\u{0433}\u{043E} \u{0431}\u{0430}\u{0439}\u{0442}\u{0430} \u{0438}\u{0437} \u{0441}\u{0435}\u{0442}\u{0438} \u{0441}\u{043A}\u{0430}\u{0447}\u{0430}\u{043D}\u{043E} \u{0431}\u{044B}\u{0442}\u{044C} \u{043D}\u{0435} \u{0434}\u{043E}\u{043B}\u{0436}\u{043D}\u{043E}"
        )
        // The label has been rewritten for the new version - otherwise, complete reconciliation of amounts
        // would be repeated every time the application is launched.
        let marker = try JSONDecoder().decode(
            ModelReadyMarker.self,
            from: Data(contentsOf: layout.readyMarker)
        )
        XCTAssertEqual(marker.runtimeVersion, "0.15.6")
        XCTAssertTrue(marker.matches(bumped))
    }

    /// The other side of the same edit: changing the revision means different weights, and so
    /// here pumping must happen, and not quietly pass for a suitable installation.
    func testDifferentRevisionStillNeedsInstall() async throws {
        let installed = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, _) = makeStore(manifest: installed, downloader: downloader)
        await store.install()

        let newRevision = ModelManifest(
            modelID: installed.modelID,
            repository: installed.repository,
            revision: String(repeating: "c", count: 40),
            runtimeVersion: installed.runtimeVersion,
            quantization: installed.quantization,
            license: installed.license,
            files: installed.files
        )
        let layout = ModelInstallLayout(
            root: root,
            modelID: newRevision.modelID,
            revision: newRevision.revision,
            engineFolderName: "repo"
        )
        let other = ModelStore(manifest: newRevision, layout: layout, downloader: downloader)

        let state = await other.refreshState()

        guard case .notInstalled = state else {
            return XCTFail("\u{0414}\u{0440}\u{0443}\u{0433}\u{0430}\u{044F} \u{0440}\u{0435}\u{0432}\u{0438}\u{0437}\u{0438}\u{044F} — \u{044D}\u{0442}\u{043E} \u{043D}\u{0435} \u{0443}\u{0441}\u{0442}\u{0430}\u{043D}\u{043E}\u{0432}\u{043B}\u{0435}\u{043D}\u{043D}\u{0430}\u{044F} \u{043C}\u{043E}\u{0434}\u{0435}\u{043B}\u{044C}, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
    }

    /// Damage remains corruption: a version bump should not turn into
    /// “We won’t check, and it will do.”
    func testFluidAudioBumpStillCatchesDamagedFile() async throws {
        let installed = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let (store, layout) = makeStore(manifest: installed, downloader: downloader)
        await store.install()

        // The file has been replaced after installation - the same size, different content.
        let victim = layout.engineDirectory.appending(path: "Encoder.mlmodelc/weight.bin")
        try Data("\u{0441}\u{043E}\u{0434}\u{0435}\u{0440}\u{0436}\u{0438}\u{043C}\u{043E}\u{0435} \u{041F}\u{0415}\u{0420}\u{0412}\u{041E}\u{0413}\u{041E} \u{0444}\u{0430}\u{0439}\u{043B}\u{0430}".utf8).write(to: victim)

        let bumped = ModelManifest(
            modelID: installed.modelID,
            repository: installed.repository,
            revision: installed.revision,
            runtimeVersion: "0.15.6",
            quantization: installed.quantization,
            license: installed.license,
            files: installed.files
        )
        let upgraded = ModelStore(manifest: bumped, layout: layout, downloader: downloader)

        let state = await upgraded.refreshState()

        guard case .repairRequired = state else {
            return XCTFail("\u{041F}\u{043E}\u{0434}\u{043C}\u{0435}\u{043D}\u{0451}\u{043D}\u{043D}\u{044B}\u{0439} \u{0444}\u{0430}\u{0439}\u{043B} \u{043E}\u{0431}\u{044F}\u{0437}\u{0430}\u{043D} \u{0442}\u{0440}\u{0435}\u{0431}\u{043E}\u{0432}\u{0430}\u{0442}\u{044C} \u{0432}\u{043E}\u{0441}\u{0441}\u{0442}\u{0430}\u{043D}\u{043E}\u{0432}\u{043B}\u{0435}\u{043D}\u{0438}\u{044F}, \u{043F}\u{043E}\u{043B}\u{0443}\u{0447}\u{0435}\u{043D}\u{043E}: \(state)")
        }
    }

    /// After an update nobody waits until the whole model is read again. The record
    /// written before file numbers counts, and from then on a replaced file is noticed.
    func testARecordWithoutFileNumbersCountsAndGetsThem() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        let store = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
        await store.install()
        let target = layout.engineDirectory.appending(path: "vocab.json")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        let installed = await store.refreshState()
        XCTAssertTrue(installed.isReady)
        var record = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: layout.readyMarker)) as? [String: Any]
        )
        let files = try XCTUnwrap(record["installedFiles"] as? [[String: Any]])
        XCTAssertTrue(files.allSatisfy { $0["identity"] != nil })
        record["installedFiles"] = files.map { $0.filter { $0.key != "identity" } }
        try JSONSerialization.data(withJSONObject: record).write(to: layout.readyMarker)
        // Written in place with the same size and date: only reading it would show it.
        let handle = try FileHandle(forWritingTo: target)
        try handle.write(contentsOf: Data(repeating: 0x78, count: fileB.count))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path)

        let updated = await store.refreshState()
        XCTAssertTrue(updated.isReady, "the model was read again")
        let renewed = try JSONDecoder().decode(
            ModelReadyMarker.self, from: Data(contentsOf: layout.readyMarker)
        )
        XCTAssertEqual(renewed.installedFiles?.contains { $0.identity == nil }, false)

        try Data(repeating: 0x79, count: fileB.count).write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        let replaced = await store.refreshState()
        XCTAssertTrue(replaced.requiresRepair)
    }

    func testAtomicReplacementOfTheSameSizeAndDateIsRecheckedBeforeUse() async throws {
        let manifest = makeManifest()
        let downloader = FakeDownloader(contents: ["weight.bin": fileA, "vocab.json": fileB])
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        let store = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
        await store.install()
        let target = layout.engineDirectory.appending(path: "vocab.json")
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)
        let good = await store.refreshState()
        XCTAssertTrue(good.isReady)
        XCTAssertNotNil(ModelInstallLayout.readyEngineDirectory(manifests: [manifest], root: root))
        try Data(repeating: 0x78, count: fileB.count).write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)
        let changed = await store.refreshState()
        XCTAssertTrue(changed.requiresRepair)
        XCTAssertNil(ModelInstallLayout.readyEngineDirectory(manifests: [manifest], root: root))
    }

    /// Public 0.70.3 wrote `fileNumber` instead of `identity`. Upgrading over a
    /// replaced GGUF with the same size, modification date and header must catch
    /// the changed file number instead of trusting it.
    func testLegacyFileNumberMarkerCatchesDamagedReplacementWithSameSizeDateAndHeader() async throws {
        let gguf = Data("GGUF".utf8) + Data(repeating: 0x01, count: 60)
        let manifest = ModelManifest(
            modelID: "test-model",
            repository: "acme/test",
            revision: String(repeating: "a", count: 40),
            runtimeVersion: "0.15.5",
            quantization: "test",
            license: "CC-BY-4.0",
            files: [
                .init(path: "model.gguf", byteCount: Int64(gguf.count), sha256: sha256(gguf)),
            ]
        )
        let downloader = FakeDownloader(contents: ["model.gguf": gguf])
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        let store = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
        await store.install()

        let target = layout.engineDirectory.appending(path: "model.gguf")
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)
        let ready = await store.refreshState()
        XCTAssertTrue(ready.isReady)

        let originalAttributes = try FileManager.default.attributesOfItem(atPath: target.path)
        let originalNumber = try XCTUnwrap(
            (originalAttributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
        var record = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: layout.readyMarker)) as? [String: Any]
        )
        let files = try XCTUnwrap(record["installedFiles"] as? [[String: Any]])
        record["installedFiles"] = files.map { entry in
            var legacy = entry.filter { $0.key != "identity" }
            legacy["fileNumber"] = NSNumber(value: originalNumber)
            return legacy
        }
        try JSONSerialization.data(withJSONObject: record).write(to: layout.readyMarker)

        let damaged = Data("GGUF".utf8) + Data(repeating: 0x02, count: 60)
        XCTAssertEqual(damaged.count, gguf.count)
        try damaged.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)
        let replacedAttributes = try FileManager.default.attributesOfItem(atPath: target.path)
        let replacedNumber = try XCTUnwrap(
            (replacedAttributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
        XCTAssertNotEqual(replacedNumber, originalNumber)

        XCTAssertNil(ModelInstallLayout.readyEngineDirectory(manifests: [manifest], root: root))
        let inspected = await store.inspectInstalledState()
        XCTAssertTrue(inspected.requiresRepair, "\(inspected)")
        let refreshed = await store.refreshState()
        XCTAssertTrue(refreshed.requiresRepair, "\(refreshed)")
    }

    /// An honest upgrade from a public 0.70.3 `fileNumber` marker accepts an
    /// untouched file without rehashing it and rewrites the marker with `identity`.
    func testLegacyFileNumberMarkerUpgradesWithoutRehashingUnchangedFile() async throws {
        let gguf = Data("GGUF".utf8) + Data(repeating: 0x01, count: 60)
        let manifest = ModelManifest(
            modelID: "test-model",
            repository: "acme/test",
            revision: String(repeating: "a", count: 40),
            runtimeVersion: "0.15.5",
            quantization: "test",
            license: "CC-BY-4.0",
            files: [
                .init(path: "model.gguf", byteCount: Int64(gguf.count), sha256: sha256(gguf)),
            ]
        )
        let downloader = FakeDownloader(contents: ["model.gguf": gguf])
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        let store = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
        await store.install()

        let target = layout.engineDirectory.appending(path: "model.gguf")
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)
        let ready = await store.refreshState()
        XCTAssertTrue(ready.isReady)

        let originalAttributes = try FileManager.default.attributesOfItem(atPath: target.path)
        let originalNumber = try XCTUnwrap(
            (originalAttributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
        var record = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: layout.readyMarker)) as? [String: Any]
        )
        let files = try XCTUnwrap(record["installedFiles"] as? [[String: Any]])
        record["installedFiles"] = files.map { entry in
            var legacy = entry.filter { $0.key != "identity" }
            legacy["fileNumber"] = NSNumber(value: originalNumber)
            return legacy
        }
        try JSONSerialization.data(withJSONObject: record).write(to: layout.readyMarker)

        // Keeping the same file number, size and date proves refresh migrates
        // without reading the whole file again.
        let handle = try FileHandle(forWritingTo: target)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Data(repeating: 0x03, count: 60))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: target.path)

        XCTAssertNotNil(ModelInstallLayout.readyEngineDirectory(manifests: [manifest], root: root))
        let upgraded = await store.refreshState()
        XCTAssertTrue(upgraded.isReady, "matching fileNumber must not rehash on upgrade: \(upgraded)")
        let renewed = try JSONDecoder().decode(
            ModelReadyMarker.self, from: Data(contentsOf: layout.readyMarker)
        )
        XCTAssertEqual(renewed.installedFiles?.contains { $0.identity == nil }, false)
        XCTAssertEqual(renewed.installedFiles?.contains { $0.fileNumber != nil }, false)
    }

    func testProgressIsReportedWhileDownloading() {
        XCTAssertEqual(ModelState.downloading(receivedBytes: 50, totalBytes: 200).progress, 0.25)
        XCTAssertEqual(ModelState.verifying(checked: 1, total: 4).progress, 0.25)
        XCTAssertNil(ModelState.notInstalled.progress)
    }
}
