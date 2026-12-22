import DictationCore
import Foundation
import LocalASR
import Observation

/// Manages the optional 14 MB on-device CoreML speaker diarization bundle on iPhone.
///
/// Uses `LocalASR.ModelStore` with `URLSessionModelDownloader` (pinned SHA-256
/// verification, excluded from iCloud Backup). Never touches the network unless
/// the user explicitly taps Download in Settings.
@MainActor
@Observable
final class DiarizationSetup {
    enum Phase: Equatable {
        case checking
        case absent
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready(URL)
        case failed(String)
        case removing
    }

    private(set) var phase: Phase = .checking
    let byteCount: Int64
    let modelDirectory: URL?
    private let store: ModelStore?
    private let diarizer = CoreMLSpeakerDiarizer()
    private var observation: Task<Void, Never>?
    private var install: Task<Void, Never>?
    /// iOS started the app before the iPhone was first unlocked: the model is
    /// here and could not be opened.
    private var startedLocked = false

    init(store: ModelStore?, byteCount: Int64, modelDirectory: URL? = nil) {
        self.store = store
        self.byteCount = byteCount
        self.modelDirectory = modelDirectory
        if store == nil { phase = .absent }
    }

    static func standard() -> DiarizationSetup {
        guard let manifest = try? ModelManifest.bundledDiarization() else {
            return DiarizationSetup(store: nil, byteCount: 0)
        }
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? URL.temporaryDirectory
        var root = support.appending(path: "Models", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        guard let layout = try? ModelInstallLayout(manifest: manifest, root: root) else {
            return DiarizationSetup(store: nil, byteCount: 0)
        }
        let store = ModelStore(manifest: manifest, layout: layout, downloader: URLSessionModelDownloader())
        return DiarizationSetup(
            store: store,
            byteCount: manifest.totalByteCount,
            modelDirectory: layout.engineDirectory
        )
    }

    var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    func start() {
        guard let store, observation == nil else { return }
        observation = Task { [weak self] in
            _ = await store.refreshState()
            let locked = await store.isLocked
            self?.startedLocked = locked
            for await state in await store.states() {
                guard let self else { return }
                self.phase = Self.phase(for: state, directory: self.modelDirectory)
            }
        }
    }

    /// Looks again when the person opens an app that iOS had started before
    /// the first unlock. Until then the model only looked missing.
    func lookAgain() {
        guard startedLocked, install == nil else { return }
        startedLocked = false
        observation?.cancel()
        observation = nil
        phase = .checking
        start()
    }

    func download() {
        guard store != nil, install == nil else { return }
        install = Task { [weak self] in
            await self?.downloadAndAwait()
            self?.install = nil
        }
    }

    func downloadAndAwait() async {
        guard let store else { return }
        await store.install()
    }

    func cancel() {
        guard let store else { return }
        Task { await store.cancelInstall() }
    }

    func remove() async {
        guard let store else { return }
        await diarizer.unload()
        await store.delete()
    }

    func diarize(fileURL: URL) async throws -> DiarizationResult {
        guard case let .ready(dir) = phase else {
            throw CoreMLSpeakerDiarizer.Failure.modelMissing("Speaker model not installed")
        }
        return try await diarizer.diarize(fileURL: fileURL, modelDirectory: dir)
    }

    /// Pre-loads `wespeaker_v2.mlmodelc` in the background for main-app Voice Lock.
    func warmVoiceLockModel() {
        guard case let .ready(dir) = phase else { return }
        let diarizer = diarizer
        Task.detached(priority: .utility) {
            await diarizer.warmEmbeddingModel(modelDirectory: dir)
        }
    }

    /// Extracts one L2-normalized 256-dim WeSpeaker embedding from 16 kHz mono PCM.
    /// Fails open (`nil`) if `wespeaker_v2.mlmodelc` is not installed yet.
    func voiceEmbedding(samples: [Float]) async -> [Float]? {
        guard case let .ready(dir) = phase else { return nil }
        return await diarizer.voiceEmbedding(samples: samples, modelDirectory: dir)
    }

    /// Computes whole-clip and max 2.0 s sub-window cosine similarity against the
    /// locally enrolled voiceprint.
    func voiceSimilarity(samples: [Float], against voiceprint: [Float]) async -> (whole: Float, maxSubWindow: Float)? {
        guard case let .ready(dir) = phase else { return nil }
        return await diarizer.voiceSimilarity(samples: samples, against: voiceprint, modelDirectory: dir)
    }

    /// Runs ONE variable-length `ore_speaker.c` pass with 2.0 s sliding-window
    /// CMVN and returns whole-clip similarity plus the dense 80 ms owner curve.
    func voiceScan(samples: [Float], against voiceprint: [Float]) async -> VoiceLockSpeakerScan? {
        guard case let .ready(dir) = phase else { return nil }
        return await diarizer.voiceScan(samples: samples, against: voiceprint, modelDirectory: dir)
    }

    /// Runs ONE variable-length `ore_speaker.c` pass and returns row-major
    /// `[T * 4]` 80 ms FDDT features for native `TS-FastConformer` conditioning.
    func voiceFDDT(samples: [Float], against voiceprint: [Float]) async -> [Float]? {
        guard case let .ready(dir) = phase else { return nil }
        return await diarizer.voiceFDDT(samples: samples, against: voiceprint, modelDirectory: dir)
    }

    private static func phase(for state: ModelState, directory: URL?) -> Phase {
        switch state {
        case .notInstalled, .repairRequired:
            return .absent
        case let .downloading(received, total):
            return .downloading(received: received, total: total)
        case .verifying:
            return .verifying
        case let .ready(dir):
            return .ready(directory ?? dir)
        case let .failed(error):
            return error == .cancelled ? .absent : .failed(String(localized: "The speaker model could not be downloaded."))
        case .deleting:
            return .removing
        }
    }
}
