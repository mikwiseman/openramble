import Foundation
import LocalASR
import Observation
import OpenRambleKit

/// The voice model, as the person sees it: absent, arriving, or ready.
///
/// A thin view of LocalASR's `ModelStore`, which does the real work exactly as
/// on the Mac: download to a staging folder, check every byte against the
/// manifest's SHA-256, then move the model into place in one step.
@MainActor
@Observable
final class ModelSetup {
    enum Phase: Equatable {
        case checking
        case absent
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready(URL)
        /// One sentence in the app's words, and what the system said, for
        /// whoever wants it.
        case failed(String, detail: String? = nil)
        case removing
    }

    private(set) var phase: Phase = .checking
    /// Human-readable model name from the bundled manifest.
    let modelName: String
    /// The speech model's size in bytes, from the manifest the app ships with:
    /// the one size the app shows, wherever it shows it.
    let byteCount: Int64
    /// The folder the engine opens: the installed revision's model folder, as
    /// on the Mac (`ModelInstallLayout.engineDirectory`).
    let engineDirectory: URL?
    private let store: ModelStore?
    private weak var companion: DiarizationSetup?
    /// Whether a download the person started is still with the system, or
    /// has finished, and only needs installing.
    private let pendingDownload: @Sendable () async -> Bool
    /// Deletes a downloaded copy that is waiting to be installed.
    private let discardArrived: @Sendable () async -> Void
    private var observation: Task<Void, Never>?
    private var install: Task<Void, Never>?
    var isInstalling: Bool { install != nil }
    private var cancelRequested = false

    init(
        store: ModelStore?,
        modelName: String = (try? ModelManifest.bundled().displayName) ?? "OpenRamble Voice",
        byteCount: Int64,
        engineDirectory: URL? = nil,
        companion: DiarizationSetup? = nil,
        pendingDownload: @escaping @Sendable () async -> Bool = { false },
        discardArrived: @escaping @Sendable () async -> Void = {}
    ) {
        self.store = store
        self.modelName = modelName
        self.companion = companion
        self.pendingDownload = pendingDownload
        self.discardArrived = discardArrived
        self.byteCount = byteCount
        self.engineDirectory = engineDirectory
        if store == nil { phase = .failed(String(localized: "The app’s model description is missing.")) }
    }

    /// The app's setup: the bundled manifest, the models folder the app
    /// shares with its keyboard, excluded from iCloud Backup, fetched by the
    /// background downloader.
    static func standard(companion: DiarizationSetup? = nil) -> ModelSetup {
        guard let manifest = try? ModelManifest.bundled() else {
            return ModelSetup(store: nil, byteCount: 0, companion: companion)
        }
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? URL.temporaryDirectory
        var own = support.appending(path: "Models", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? own.setResourceValues(values)
        let root = Self.root(for: manifest, own: own, shared: SharedModel.root())
        guard let layout = try? ModelInstallLayout(manifest: manifest, root: root) else {
            return ModelSetup(store: nil, modelName: manifest.displayName, byteCount: 0, companion: companion)
        }
        let store = ModelStore(manifest: manifest, layout: layout, downloader: BackgroundModelDownloader.shared)
        return ModelSetup(
            store: store,
            modelName: manifest.displayName,
            byteCount: manifest.files.reduce(0) { $0 + $1.byteCount },
            engineDirectory: layout.engineDirectory,
            companion: companion,
            pendingDownload: { await BackgroundModelDownloader.shared.reconnect() },
            discardArrived: { BackgroundModelDownloader.shared.discardArrived() }
        )
    }

    /// Where the model is installed: the folder shared with the keyboard,
    /// which opens the same file to write words down itself.
    ///
    /// A model that an earlier version installed in the app's own folder is
    /// moved across, a rename that takes no time and no space. If it cannot be
    /// moved it stays where it is and is used from there: the keyboard then
    /// opens the app to listen, as it did before, and nobody downloads twice.
    static func root(for manifest: ModelManifest, own: URL, shared: URL?) -> URL {
        guard let shared,
              let old = try? ModelInstallLayout(manifest: manifest, root: own).modelDirectory,
              let new = try? ModelInstallLayout(manifest: manifest, root: shared).modelDirectory
        else { return own }
        let manager = FileManager.default
        guard manager.fileExists(atPath: old.path) else { return shared }
        // Whatever is in the new place was left by a move that did not finish.
        try? manager.removeItem(at: new)
        try? manager.moveItem(at: old, to: new)
        return manager.fileExists(atPath: old.path) ? own : shared
    }

    /// Total bytes to download when installing from scratch: includes the small
    /// speaker model when it is not yet installed so the button never understates
    /// the download.
    var totalDownloadByteCount: Int64 {
        let speaker = (companion?.isReady == true) ? 0 : (companion?.byteCount ?? 0)
        return byteCount + speaker
    }

    var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    /// Reads the disk and follows the store from then on, telling `onChange`
    /// about every new phase.
    func start(onChange: @escaping @MainActor (Phase) async -> Void) {
        guard let store, observation == nil else { return }
        let pendingDownload = pendingDownload
        observation = Task { [weak self] in
            let found = await store.refreshState()
            // Reconnecting on every launch is what lets the system hand over
            // a download that went on while the app was not running. If the
            // app was ended during a download the person started, carry on
            // with it, or install the file that arrived meanwhile.
            let pending = await pendingDownload()
            if !found.isReady, pending { self?.download() }
            for await state in await store.states() {
                let phase = Self.phase(for: state, engineDirectory: self?.engineDirectory)
                guard let self, phase != self.phase || phase == .checking else { continue }
                self.phase = phase
                await onChange(phase)
            }
        }
    }

    func download() {
        guard let store, install == nil else { return }
        cancelRequested = false
        install = Task { [weak self] in
            guard let self else { return }
            // Download the small 14 MB speaker model FIRST so Voice Lock
            // teaching can begin while the larger speech model downloads.
            if !self.cancelRequested, let companion = self.companion, !companion.isReady {
                await companion.downloadAndAwait()
            }
            guard !self.cancelRequested else {
                self.install = nil
                return
            }
            await store.install()
            self.install = nil
        }
    }

    #if DEBUG
    /// Installs the model from a folder holding its file, through the same
    /// checksum check as a download: `-import-model /path/to/folder`. For the
    /// Simulator; not compiled into release builds.
    func importFromLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let store, let index = arguments.firstIndex(of: "-import-model"),
              arguments.indices.contains(index + 1) else { return }
        let folder = URL(filePath: arguments[index + 1], directoryHint: .isDirectory)
        install = Task { [weak self] in
            await store.importModel(from: folder)
            self?.install = nil
        }
    }
    #endif

    func cancel() {
        guard let store else { return }
        cancelRequested = true
        Task { await store.cancelInstall() }
        companion?.cancel()
    }

    /// Deletes the model, and any downloaded copy still waiting to be
    /// installed: the person removes it to have the space back, and a copy
    /// left in Caches would keep the space and install itself at next launch.
    func remove() async {
        guard let store else { return }
        await store.delete()
        await discardArrived()
        await companion?.remove()
    }

    /// The store's states, in the words the person reads.
    static func phase(for state: ModelState, engineDirectory: URL? = nil) -> Phase {
        switch state {
        case .notInstalled:
            return .absent
        case let .downloading(received, total):
            return .downloading(received: received, total: total)
        case .verifying:
            return .verifying
        case let .ready(directory):
            return .ready(engineDirectory ?? directory)
        case .repairRequired:
            // An install that was interrupted: downloading again repairs it.
            return .absent
        case let .failed(error):
            return error == .cancelled ? .absent : .failed(describe(error), detail: detail(error))
        case .deleting:
            return .removing
        }
    }

    /// What happened, in one sentence the person can act on. The system's own
    /// words never stand here; they are the detail.
    static func describe(_ error: ModelStoreError) -> String {
        switch error {
        case .notEnoughDiskSpace(let required, let available):
            let format = ByteCountFormatStyle(style: .file)
            let needed = required.formatted(format), free = available.formatted(format)
            return String(localized: "There isn’t enough free space. The speech model needs \(needed), and this \(DeviceName.current) has \(free) free.")
        case .download:
            return String(localized: "The download stopped. Try again when you’re online.")
        case .verification:
            return String(localized: "The download was damaged. Download the model again.")
        case .manifest, .install, .repairRequired, .importSource:
            return String(localized: "The model could not be installed. Try again.")
        case .cancelled:
            return String(localized: "The download was cancelled.")
        }
    }

    /// The system's words behind a failure, kept for whoever asks.
    static func detail(_ error: ModelStoreError) -> String? {
        switch error {
        case let .download(reason), let .verification(reason), let .manifest(reason),
             let .install(reason), let .repairRequired(reason), let .importSource(reason):
            reason.isEmpty ? nil : reason
        case .notEnoughDiskSpace, .cancelled:
            nil
        }
    }
}
