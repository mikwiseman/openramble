import AVFoundation
import CryptoKit
import DictationCore
import LocalASR
import Observation
import OpenRambleKit
import XCTest
@testable import OpenRamble

/// What must never hold the page again while a dictation is made, brought in,
/// kept or deleted. Counts, not milliseconds, wherever a count says it; and
/// each time the outcome is compared with the plain way of doing it.
@MainActor
final class StaysFastDictationTests: XCTestCase {

    // MARK: - Opening the model

    /// An hour-long file whose writing was interrupted takes minutes. The page
    /// must not say "One download to go" until it is written.
    func testTheModelIsReadyWhileAnInterruptedFileIsStillBeingWritten() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let id = try unfinished(in: rig.store)
        let model = try await TinyModel(in: rig.root.appending(path: "models", directoryHint: .isDirectory))
        await rig.engine.hold()

        model.setup.start { phase in try await AppModel.follow(phase, dictation: rig.dictation) }
        try await until { await rig.engine.isHeld }
        try await until { model.setup.isReady }

        XCTAssertTrue(model.setup.isReady, "a model that is open is ready, whatever it is busy with")
        XCTAssertTrue(rig.dictation.isModelOpen)
        XCTAssertEqual(rig.store.take(id)?.state, .writing)

        await rig.engine.letGo()
        try await until { rig.store.take(id)?.state == .written }
        XCTAssertEqual(rig.store.take(id)?.state, .written)
        let runs = await rig.engine.runs
        XCTAssertEqual(runs, 1, "written once")
    }

    // MARK: - Helpers

    /// Waits for something that happens by itself, and gives up in the end.
    private func until(_ patience: Duration = .seconds(5), _ happened: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + patience
        while await !happened(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A recording whose words never arrived: the app was closed meanwhile.
    @discardableResult
    private func unfinished(in store: TakeStore, recordedAt: Date = .now) throws -> Take.ID {
        let id = UUID()
        let audio = store.newAudioURL(for: id)
        try writeTone(to: audio, seconds: 1)
        store.insert(Take(id: id, recordedAt: recordedAt, duration: 1, audioFileName: audio.lastPathComponent))
        return id
    }
}

/// A few bytes that are installed as the voice model is, checksum and all.
@MainActor
private struct TinyModel {
    let setup: ModelSetup

    init(in root: URL, pendingDownload: @escaping @Sendable () async -> Bool = { false }) async throws {
        let bytes = Data("GGUF tiny".utf8)
        let manifest = ModelManifest(
            modelID: "tiny", repository: "openramble/tiny", revision: String(repeating: "1", count: 40),
            runtimeVersion: "test", quantization: "Q4", license: "MIT",
            files: [.init(
                path: "tiny.gguf", byteCount: Int64(bytes.count),
                sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            )]
        )
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        let store = ModelStore(manifest: manifest, layout: layout, downloader: Delivery(bytes: bytes), retryDelay: .zero)
        await store.install()
        let state = await store.currentState()
        XCTAssertTrue(state.isReady, "the tiny model should be installed, got \(state)")
        setup = ModelSetup(
            store: store, manifest: manifest, byteCount: manifest.totalByteCount,
            engineDirectory: layout.engineDirectory, pendingDownload: pendingDownload
        )
    }
}

/// Hands over the same bytes, whatever is asked for.
private struct Delivery: ModelDownloading {
    let bytes: Data

    func download(
        from url: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        onProgress(Int64(bytes.count))
        let file = URL.temporaryDirectory.appending(path: "delivery-\(UUID().uuidString)")
        try bytes.write(to: file)
        return file
    }
}
