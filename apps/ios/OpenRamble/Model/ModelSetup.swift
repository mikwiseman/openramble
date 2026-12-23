import Foundation
import LocalASR
import Observation
import OpenRambleKit

/// The voice model, as the person sees it: absent, arriving, or ready.
///
/// A thin view of LocalASR's `ModelStore`, which does the real work exactly as
/// on the Mac: download to a staging folder, check every byte against the
/// manifest's SHA-256, then move the model into place in one step. When the app
/// updates to a newer manifest, an existing verified model stays ready offline
/// (governed by `ModelLineup`) until the newer model is downloaded and verified.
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

    struct FallbackSlot: Sendable {
        let manifest: ModelManifest
        let store: ModelStore
        let engineDirectory: URL
        let installedDirectory: URL
    }

    private(set) var phase: Phase = .checking
    /// Status of an optional upgrade download while a previous model keeps
    /// offline dictation working.
    private(set) var upgradePhase: Phase = .absent
    /// True while a verified predecessor model is powering dictation.
    private(set) var isUsingPreviousModel = false
    /// Human-readable name of the active model (or shipping model when none is installed).
    private(set) var modelName: String
    /// Size in bytes of the active model (or shipping model when none is installed).
    private(set) var byteCount: Int64
    /// Human-readable name of the shipping manifest.
    let currentModelName: String
    /// Size in bytes of the shipping manifest.
    let currentByteCount: Int64
    /// The folder the engine opens: the installed revision's model folder, as
    /// on the Mac (`ModelInstallLayout.engineDirectory`).
    let engineDirectory: URL?
    private let currentManifest: ModelManifest?
    private let store: ModelStore?
    private let fallbacks: [FallbackSlot]
    private var activeFallback: FallbackSlot?
    private var onChange: (@MainActor (Phase) async throws -> Void)?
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
    /// Bytes arrive many times a second. The page is told five times.
    private static let progressPause: Duration = .milliseconds(200)
    @ObservationIgnored private var progressShownAt: ContinuousClock.Instant?
    /// iOS started the app before the iPhone was first unlocked: a model is
    /// here and could not be opened.
    private var startedLocked = false

    init(
        store: ModelStore?,
        manifest: ModelManifest? = nil,
        modelName: String = (try? ModelManifest.bundled().displayName) ?? "OpenRamble Voice",
        byteCount: Int64,
        engineDirectory: URL? = nil,
        fallbacks: [FallbackSlot] = [],
        companion: DiarizationSetup? = nil,
        pendingDownload: @escaping @Sendable () async -> Bool = { false },
        discardArrived: @escaping @Sendable () async -> Void = {}
    ) {
        self.store = store
        self.currentManifest = manifest
        self.modelName = modelName
        self.currentModelName = modelName
        self.byteCount = byteCount
        self.currentByteCount = byteCount
        self.engineDirectory = engineDirectory
        self.fallbacks = fallbacks
        self.companion = companion
        self.pendingDownload = pendingDownload
        self.discardArrived = discardArrived
        if store == nil { phase = .failed(String(localized: "The app’s model description is missing.")) }
    }

    /// The app's setup: the bundled manifest, prior mobile manifests for offline
    /// upgrade fallback, the models folder the app shares with its keyboard
    /// (excluded from iCloud Backup), fetched by the background downloader.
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
        let shared = SharedModel.root()
        let root = Self.root(for: manifest, own: own, shared: shared)
        guard let layout = try? ModelInstallLayout(manifest: manifest, root: root) else {
            return ModelSetup(store: nil, manifest: manifest, modelName: manifest.displayName, byteCount: 0, companion: companion)
        }
        let store = ModelStore(manifest: manifest, layout: layout, downloader: BackgroundModelDownloader.shared)
        let previousManifests = (try? ModelManifest.bundledPreviousList()) ?? []
        let fallbacks: [FallbackSlot] = previousManifests.compactMap { prev in
            let prevRoot = Self.root(for: prev, own: own, shared: shared)
            guard let prevLayout = try? ModelInstallLayout(manifest: prev, root: prevRoot) else { return nil }
            let prevStore = ModelStore(
                manifest: prev,
                layout: prevLayout,
                downloader: BackgroundModelDownloader.shared
            )
            return FallbackSlot(
                manifest: prev,
                store: prevStore,
                engineDirectory: prevLayout.engineDirectory,
                installedDirectory: prevLayout.installedDirectory
            )
        }
        return ModelSetup(
            store: store,
            manifest: manifest,
            modelName: manifest.displayName,
            byteCount: manifest.totalByteCount,
            engineDirectory: layout.engineDirectory,
            fallbacks: fallbacks,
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
        return currentByteCount + speaker
    }

    var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    var upgradeAvailable: Bool {
        isUsingPreviousModel && isReady
    }

    /// Reads the disk and follows the store from then on, telling `onChange`
    /// about every new phase.
    func start(onChange: @escaping @MainActor (Phase) async throws -> Void) {
        guard let store, observation == nil else { return }
        self.onChange = onChange
        let pendingDownload = pendingDownload
        observation = Task { [weak self] in
            let found = await store.refreshState()
            let locked = await store.isLocked
            self?.startedLocked = locked
            await self?.refreshFallbacks(currentState: found)
            // Reconnecting on every launch is what lets the system hand over
            // a download that went on while the app was not running. If the
            // app was ended during a download the person started, carry on
            // with it, or install the file that arrived meanwhile.
            let carryOn: @MainActor () async -> Void = { [weak self] in
                let pending = await pendingDownload()
                guard let self, !found.isReady, !locked, pending, !self.cancelRequested else { return }
                self.download()
            }
            // The system can take a while to answer. A model that is here is
            // opened meanwhile; without one the page waits to know what to offer.
            if found.isReady || self?.activeFallback != nil { Task { await carryOn() } } else { await carryOn() }
            var later: Task<Void, Never>?
            for await state in await store.states() {
                // Progress that was waiting is out of date now. It is over
                // before the next state is shown, so nothing overtakes.
                later?.cancel()
                await later?.value
                later = nil
                guard let self else { return }
                if case .downloading = state {
                    if let due = self.progressShownAt.map({ $0 + Self.progressPause }), ContinuousClock.now < due {
                        later = Task { [weak self] in
                            try? await Task.sleep(until: due, clock: .continuous)
                            guard !Task.isCancelled, let self else { return }
                            self.progressShownAt = .now
                            await self.apply(storeState: state, onChange: onChange)
                        }
                        continue
                    }
                    self.progressShownAt = .now
                }
                await self.apply(storeState: state, onChange: onChange)
            }
        }
    }

    /// Looks again when the person opens an app that iOS had started before
    /// the first unlock. Until then the model only looked missing.
    func lookAgain() {
        guard startedLocked, install == nil, let onChange else { return }
        startedLocked = false
        observation?.cancel()
        observation = nil
        phase = .checking
        start(onChange: onChange)
    }

    private func refreshFallbacks(currentState: ModelState) async {
        var matched: FallbackSlot?
        for slot in fallbacks {
            let previousState = await slot.store.refreshState()
            if await slot.store.isLocked {
                startedLocked = true
                continue
            }
            if previousState.isReady, matched == nil {
                matched = slot
                continue
            }
            let lineup = ModelLineup(current: currentState, previous: previousState)
            if !previousState.isReady && lineup.removesPrevious {
                await deleteFallback(slot)
            }
        }
        activeFallback = matched
    }

    private func apply(
        storeState: ModelState,
        onChange: @escaping @MainActor (Phase) async throws -> Void
    ) async {
        let previousState: ModelState = activeFallback.map { .ready(directory: $0.installedDirectory) } ?? .notInstalled
        let lineup = ModelLineup(current: storeState, previous: previousState)

        let next = Self.phase(for: storeState, engineDirectory: engineDirectory)
        switch lineup.recognizer {
        case .current:
            // A verified file is not necessarily loadable. The native open
            // must succeed before we can retire the last working model.
            if phase != next {
                do {
                    try await onChange(next)
                } catch {
                    await useFallback(upgrade: Self.openFailure, reopen: true, onChange: onChange)
                    return
                }
            }
            isUsingPreviousModel = false
            modelName = currentModelName
            byteCount = currentByteCount
            upgradePhase = .absent
            phase = next
            if lineup.removesPrevious { await retireFallbacks() }
        case .previous:
            await useFallback(upgrade: next, reopen: false, onChange: onChange)
        case .none:
            isUsingPreviousModel = false
            modelName = currentModelName
            byteCount = currentByteCount
            upgradePhase = .absent
            if next != phase || next == .checking {
                phase = next
                try? await onChange(next)
            }
        }
    }

    private static var openFailure: Phase {
        .failed(String(localized: "The speech model could not be opened. Delete it in Settings and download it again."))
    }

    private func useFallback(
        upgrade: Phase,
        reopen: Bool,
        onChange: @escaping @MainActor (Phase) async throws -> Void
    ) async {
        if let fallback = activeFallback {
            let prior = Phase.ready(fallback.engineDirectory)
            do {
                if reopen || prior != phase { try await onChange(prior) }
                isUsingPreviousModel = true
                modelName = fallback.manifest.displayName
                byteCount = fallback.manifest.totalByteCount
                upgradePhase = reopen ? .failed(String(localized: "The model could not be installed. Try again.")) : upgrade
                phase = prior
                return
            } catch {
                activeFallback = nil
            }
        }
        isUsingPreviousModel = false
        phase = Self.openFailure
    }

    private func deleteFallback(_ slot: FallbackSlot) async {
        if let currentManifest,
           slot.manifest.modelID == currentManifest.modelID,
           slot.manifest.revision == currentManifest.revision {
            return
        }
        if let currentManifest, slot.manifest.modelID == currentManifest.modelID {
            try? FileManager.default.removeItem(at: slot.installedDirectory)
        } else {
            await slot.store.delete()
        }
    }

    /// Removes superseded model directories once the current model is verified
    /// and open, leaving speaker weights and Voice Lock profiles untouched.
    private func retireFallbacks() async {
        for slot in fallbacks {
            await deleteFallback(slot)
        }
        activeFallback = nil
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
        cancel()
        let hadFallback = activeFallback != nil
        activeFallback = nil
        isUsingPreviousModel = false
        modelName = currentModelName
        byteCount = currentByteCount
        upgradePhase = .absent
        if hadFallback {
            phase = .removing
            try? await onChange?(.removing)
        }
        await store.delete()
        await retireFallbacks()
        await discardArrived()
        if hadFallback, phase != .absent {
            phase = .absent
            try? await onChange?(.absent)
        }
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
