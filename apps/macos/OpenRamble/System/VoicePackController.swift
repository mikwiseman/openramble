import DictationCore
import Foundation
import LocalASR
import Observation

/// Bridges `VoicePackStore` to `AppState` and the Voice/Settings views.
///
/// Downloads never start automatically: `installMissing()` runs strictly in
/// response to a button click, fetches only the files wanted for this Mac and
/// the languages this person speaks, and refreshes `AppState` when files land
/// or are removed.
@MainActor
@Observable
final class VoicePackController {
    private(set) var snapshot = VoicePackSnapshot()
    private(set) var plan = VoiceBundlePlan(
        onlyMyVoice: false,
        readsMyLips: false,
        languages: [],
        canRunLanguageHelpers: false
    )
    /// Cached primary ready files per item so synchronous callers (such as
    /// `resolvedEyesModelPath()`) can read them without awaiting the actor.
    private(set) var readyFiles: [VoiceBundleItem: URL] = [:]

    var summary: VoiceBundleSummary {
        snapshot.summary(for: obtainable, formatError: ModelStatus.message(for:))
    }

    /// The plan without the files that nobody can get yet.
    private var obtainable: VoiceBundlePlan {
        plan.obtainable(states: snapshot.states, canDownload: snapshot.canDownload)
    }

    /// Whether a file is on this Mac or can be downloaded.
    func canHave(_ item: VoiceBundleItem) -> Bool {
        item.isObtainable(states: snapshot.states, canDownload: snapshot.canDownload)
    }

    /// Whether any extra model is on this Mac or can be downloaded. Where none
    /// is, no sentence in the app speaks of them.
    var canHaveAny: Bool { VoiceBundleItem.allCases.contains(where: canHave) }

    @ObservationIgnored var computePlan: @MainActor () -> VoiceBundlePlan = {
        VoiceBundlePlan(onlyMyVoice: false, readsMyLips: false, languages: [], canRunLanguageHelpers: false)
    }
    @ObservationIgnored var onExtraModelsRemoved: @MainActor () -> Void = {}
    @ObservationIgnored var onFilesChanged: @MainActor (_ lipsChanged: Bool) async -> Void = { _ in }

    @ObservationIgnored private var store: VoicePackStore?
    @ObservationIgnored private var hasLooked = false
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var activeOperation: Task<Void, Never>?

    deinit {
        watchTask?.cancel()
        activeOperation?.cancel()
    }

    func open(modelsRoot: URL, downloader: any ModelDownloading, cleanerOwnerFileURL: URL? = nil) {
        watchTask?.cancel()
        let store = VoicePackStore(
            modelsRoot: modelsRoot,
            downloader: downloader,
            cleanerOwnerFileURL: cleanerOwnerFileURL
        )
        self.store = store
        updatePlan()
        watchTask = Task { @MainActor [weak self] in
            let stream = await store.snapshots()
            for await next in stream {
                guard let self, !Task.isCancelled else { break }
                self.snapshot = next
            }
        }
    }

    func updatePlan() {
        plan = computePlan()
    }

    func refresh() async {
        updatePlan()
        guard let store else { return }
        snapshot = await store.refresh()
        // What lies there at the first look is news for the rest of the app, but
        // the engine found it by itself when it loaded.
        let isFirstLook = !hasLooked
        let beforeLips = readyFiles[.lips]
        await syncReadyFiles(from: store)
        if readyFiles[.lips] != beforeLips {
            await onFilesChanged(!isFirstLook)
        }
    }

    /// Starts one combined download for every missing item in the current plan.
    /// Must only be invoked from an explicit button press.
    func installMissing() {
        updatePlan()
        guard let store, activeOperation == nil else { return }
        let wanted = obtainable.wanted
        guard !wanted.isEmpty else { return }
        let beforeLips = readyFiles[.lips]
        activeOperation = Task { @MainActor [weak self] in
            defer { self?.activeOperation = nil }
            _ = await store.install(wanted)
            guard let self else { return }
            self.snapshot = await store.currentSnapshot()
            await self.syncReadyFiles(from: store)
            let lipsChanged = self.readyFiles[.lips] != beforeLips
            await self.onFilesChanged(lipsChanged)
        }
    }

    func cancelInstall() {
        guard let store else { return }
        Task { await store.cancelInstall() }
    }

    func removeInstalled() {
        guard let store, activeOperation == nil else { return }
        onExtraModelsRemoved()
        let beforeLips = readyFiles[.lips]
        activeOperation = Task { @MainActor [weak self] in
            defer { self?.activeOperation = nil }
            self?.snapshot = await store.removeAllManaged()
            guard let self else { return }
            self.onExtraModelsRemoved()
            await self.syncReadyFiles(from: store)
            let lipsChanged = self.readyFiles[.lips] != beforeLips
            await self.onFilesChanged(lipsChanged)
        }
    }

    private func syncReadyFiles(from store: VoicePackStore) async {
        var files: [VoiceBundleItem: URL] = [:]
        for item in VoiceBundleItem.allCases {
            if let file = await store.readyPrimaryFile(for: item) {
                files[item] = file
            }
        }
        readyFiles = files
        hasLooked = true
    }
}
