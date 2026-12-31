import DictationCore
import Foundation

/// Aggregate progress across one one-click batch installation of helper files.
public struct VoicePackBatchProgress: Sendable, Equatable {
    public let activeItem: VoiceBundleItem?
    public let receivedBytes: Int64
    public let totalBytes: Int64
    public let isVerifying: Bool

    public init(
        activeItem: VoiceBundleItem?,
        receivedBytes: Int64,
        totalBytes: Int64,
        isVerifying: Bool
    ) {
        self.activeItem = activeItem
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.isVerifying = isVerifying
    }
}

/// Complete, immutable snapshot of helper file states emitted by `VoicePackStore`.
public struct VoicePackSnapshot: Sendable, Equatable {
    public let states: [VoiceBundleItem: VoiceBundleItemState]
    public let byteCounts: [VoiceBundleItem: Int64]
    public private(set) var canDownload: [VoiceBundleItem: Bool]
    /// What lies in an item's folder and is not the version that this Ramble uses.
    public let leftovers: Set<VoiceBundleItem>
    public let activeBatchProgress: VoicePackBatchProgress?
    public let isDeleting: Bool
    public let removalFailure: String?
    public let batchFailure: String?
    public let batchFailureError: ModelStoreError?
    /// What the latest download was for. Its progress and its failure are theirs.
    public let batchItems: [VoiceBundleItem]
    /// What was removed last.
    public let removedItems: [VoiceBundleItem]

    public init(
        states: [VoiceBundleItem: VoiceBundleItemState] = [:],
        byteCounts: [VoiceBundleItem: Int64] = [:],
        canDownload: [VoiceBundleItem: Bool] = [:],
        leftovers: Set<VoiceBundleItem> = [],
        activeBatchProgress: VoicePackBatchProgress? = nil,
        isDeleting: Bool = false,
        removalFailure: String? = nil,
        batchFailure: String? = nil,
        batchFailureError: ModelStoreError? = nil,
        batchItems: [VoiceBundleItem] = [],
        removedItems: [VoiceBundleItem] = []
    ) {
        self.states = states
        self.byteCounts = byteCounts
        self.canDownload = canDownload
        self.leftovers = leftovers
        self.activeBatchProgress = activeBatchProgress
        self.isDeleting = isDeleting
        self.removalFailure = removalFailure
        self.batchFailure = batchFailure
        self.batchFailureError = batchFailureError
        self.batchItems = batchItems
        self.removedItems = removedItems
    }

    /// What it says about `items` alone.
    /// - Parameter quiet: A file that comes behind them. It counts where files are deleted, and
    ///   nothing is said while it comes or if it doesn't.
    public func only(_ items: Set<VoiceBundleItem>, beside quiet: VoiceBundleItem? = nil) -> VoicePackSnapshot {
        let both = quiet.map { items.union([$0]) } ?? items
        let isTheirBatch = !items.isDisjoint(with: batchItems), isTheirRemoval = !items.isDisjoint(with: removedItems)
        return VoicePackSnapshot(
            states: states.filter { items.contains($0.key) || $0.key == quiet && $0.value.isReady },
            byteCounts: byteCounts.filter { both.contains($0.key) },
            canDownload: canDownload.filter { both.contains($0.key) },
            leftovers: leftovers.intersection(both),
            activeBatchProgress: isTheirBatch ? activeBatchProgress : nil,
            isDeleting: isTheirRemoval && isDeleting,
            removalFailure: isTheirRemoval ? removalFailure : nil,
            batchFailure: isTheirBatch ? batchFailure : nil,
            batchFailureError: isTheirBatch ? batchFailureError : nil,
            batchItems: isTheirBatch ? batchItems : [],
            removedItems: isTheirRemoval ? removedItems : []
        )
    }

    /// The same where nobody is offered `item`.
    public func withoutOffering(_ item: VoiceBundleItem) -> VoicePackSnapshot {
        var other = self
        other.canDownload[item] = false
        return other
    }

    /// The same while `items` wait for their turn.
    public func waiting(for items: [VoiceBundleItem]) -> VoicePackSnapshot {
        let bytes = items.filter { states[$0]?.isReady != true }.reduce(Int64(0)) { $0 + (byteCounts[$1] ?? 0) }
        return VoicePackSnapshot(
            states: states, byteCounts: byteCounts, canDownload: canDownload, leftovers: leftovers,
            activeBatchProgress: .init(activeItem: nil, receivedBytes: 0, totalBytes: bytes, isVerifying: false),
            batchItems: items
        )
    }

    /// Evaluates one `VoiceBundleSummary` for `plan` against this snapshot.
    public func summary(
        for plan: VoiceBundlePlan,
        formatError: ((ModelStoreError) -> String)? = nil
    ) -> VoiceBundleSummary {
        let progressTuple = activeBatchProgress.flatMap { batch -> (Int64, Int64)? in
            batch.isVerifying ? nil : (batch.receivedBytes, batch.totalBytes)
        }
        let formattedFailure = batchFailureError.flatMap { formatError?($0) } ?? batchFailure
        return VoiceBundleSummary.evaluate(
            plan: plan,
            states: states,
            byteCounts: byteCounts,
            canDownload: canDownload,
            activeBatchProgress: progressTuple,
            isBatchVerifying: activeBatchProgress?.isVerifying ?? false,
            isBatchDeleting: isDeleting,
            removalFailure: removalFailure,
            batchFailure: formattedFailure,
            leftovers: leftovers
        )
    }
}

/// Result of one `VoicePackStore.install(_:)` call.
public enum VoicePackInstallOutcome: Sendable, Equatable {
    case completed
    case nothingToInstall
    case cancelled
    case placeholderBlocked([VoiceBundleItem])
    case notEnoughDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case failed(item: VoiceBundleItem, error: ModelStoreError)
}

/// Manages optional helper downloads (voice cleaner, English helper + Voice Lock,
/// Russian helper, camera lips) behind one batch store.
///
/// Every item uses the same `ModelStore` contract as the main speech model:
/// manifests with sizes and SHA-256 checksums, resume after a break via
/// `ModelDownloading`, verification before atomic promotion (never half-installed),
/// combined free disk space preflight up front, and clean removal.
///
/// Performs zero network I/O on its own — all transfers go strictly through
/// `ModelDownloading` after an explicit `install(_:)` call.
public actor VoicePackStore {
    /// The lip reader that somebody has put into the models' folder by hand.
    public static let lipReaderFile = "LipReader/lips.gguf"
    /// And what lets the English model see the lips, beside it.
    public static let seeingLayersFile = "LipReader/sees.ormouth"

    private let modelsRoot: URL
    private var checkedHelpers: [URL: (stamp: SecondEarFileStamp, valid: Bool)] = [:]
    private let manifests: [VoiceBundleItem: ModelManifest]
    private let stores: [VoiceBundleItem: ModelStore]
    private let layouts: [VoiceBundleItem: ModelInstallLayout]
    private let fileManager: FileManager
    private let cleanerOwnerFileURL: URL?
    private let freeSpaceBytes: (@Sendable (URL) -> Int64?)?
    private let downloader: any ModelDownloading
    private let allowSourceOverride: Bool
    private let isAppleSilicon: Bool
    private let hasRoomForLanguageHelpers: Bool

    /// What this copy was built for, which is what the recognizer runs on.
    public static var runsOnAppleSilicon: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }

    private var itemStates: [VoiceBundleItem: VoiceBundleItemState] = [:]
    private var readyDirectories: [VoiceBundleItem: URL] = [:]
    private var leftovers: Set<VoiceBundleItem> = []
    private var activeBatchProgress: VoicePackBatchProgress?
    private var isDeleting = false
    private var batchItems: [VoiceBundleItem] = []
    private var removedItems: [VoiceBundleItem] = []
    private var removalFailure: String?
    private var failedRemovalItems: Set<VoiceBundleItem> = []
    private var batchFailure: String?
    private var batchFailureError: ModelStoreError?
    private var activeTask: Task<VoicePackInstallOutcome, Never>?
    private var activeItem: VoiceBundleItem?
    private var observers: [UUID: AsyncStream<VoicePackSnapshot>.Continuation] = [:]

    public init(
        modelsRoot: URL,
        manifests: [VoiceBundleItem: ModelManifest]? = nil,
        downloader: ModelDownloading = URLSessionModelDownloader(),
        verifier: ModelVerifier = ModelVerifier(),
        retryDelay: Duration = .seconds(2),
        cleanerOwnerFileURL: URL? = nil,
        memory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        self.init(
            modelsRoot: modelsRoot,
            manifests: manifests,
            downloader: downloader,
            verifier: verifier,
            retryDelay: retryDelay,
            cleanerOwnerFileURL: cleanerOwnerFileURL,
            sourceURLs: nil,
            freeSpaceBytes: nil,
            memory: memory
        )
    }

    init(
        modelsRoot: URL,
        manifests: [VoiceBundleItem: ModelManifest]? = nil,
        downloader: ModelDownloading,
        verifier: ModelVerifier = ModelVerifier(),
        retryDelay: Duration = .seconds(2),
        cleanerOwnerFileURL: URL? = nil,
        sourceURLs: (@Sendable (VoiceBundleItem, ModelManifest.File) -> [URL])? = nil,
        freeSpaceBytes: (@Sendable (URL) -> Int64?)? = nil,
        isAppleSilicon: Bool = VoicePackStore.runsOnAppleSilicon,
        memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        fileManager: @Sendable () -> FileManager = { FileManager() }
    ) {
        let resolvedManifests = manifests ?? (try? VoicePackManifests.allBundled()) ?? [:]
        self.modelsRoot = modelsRoot
        self.manifests = resolvedManifests
        self.fileManager = fileManager()
        self.cleanerOwnerFileURL = cleanerOwnerFileURL
        self.freeSpaceBytes = freeSpaceBytes
        self.downloader = downloader
        self.allowSourceOverride = sourceURLs != nil
        self.isAppleSilicon = isAppleSilicon
        self.hasRoomForLanguageHelpers = memory >= SecondEarModel.leastMemory

        var stores: [VoiceBundleItem: ModelStore] = [:]
        var layouts: [VoiceBundleItem: ModelInstallLayout] = [:]
        for item in VoiceBundleItem.allCases {
            guard let manifest = resolvedManifests[item],
                  let layout = try? ModelInstallLayout(manifest: manifest, root: modelsRoot)
            else { continue }
            let itemSources: (@Sendable (ModelManifest.File) -> [URL])?
            if let sourceURLs {
                itemSources = { file in sourceURLs(item, file) }
            } else {
                itemSources = nil
            }
            stores[item] = ModelStore(
                manifest: manifest,
                layout: layout,
                downloader: downloader,
                verifier: verifier,
                fileManager: fileManager(),
                retryDelay: retryDelay,
                sourceURLs: itemSources,
                freeSpaceBytes: freeSpaceBytes
            )
            layouts[item] = layout
            itemStates[item] = .notInstalled
        }
        self.stores = stores
        self.layouts = layouts
    }

    // MARK: - Observation

    public func currentSnapshot() -> VoicePackSnapshot {
        makeSnapshot()
    }

    public func snapshots() -> AsyncStream<VoicePackSnapshot> {
        AsyncStream { continuation in
            let id = UUID()
            observers[id] = continuation
            continuation.yield(makeSnapshot())
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    private func makeSnapshot() -> VoicePackSnapshot {
        var byteCounts: [VoiceBundleItem: Int64] = [:]
        var canDownload: [VoiceBundleItem: Bool] = [:]
        for item in VoiceBundleItem.allCases {
            if let manifest = manifests[item] {
                byteCounts[item] = manifest.totalByteCount
                canDownload[item] = (!manifest.hasPlaceholderAddress || allowSourceOverride)
                    && (isAppleSilicon || !item.requiresAppleSilicon)
                    && (hasRoomForLanguageHelpers || !item.requiresLanguageHelperHardware)
                    && (item != .otherRussianHelper || SecondEarModel.readsTheWhisper)
            } else {
                byteCounts[item] = 0
                canDownload[item] = false
            }
        }
        return VoicePackSnapshot(
            states: itemStates,
            byteCounts: byteCounts,
            canDownload: canDownload,
            leftovers: leftovers,
            activeBatchProgress: activeBatchProgress,
            isDeleting: isDeleting,
            removalFailure: removalFailure,
            batchFailure: batchFailure,
            batchFailureError: batchFailureError,
            batchItems: batchItems,
            removedItems: removedItems
        )
    }

    private func emit() {
        let snapshot = makeSnapshot()
        for continuation in observers.values {
            continuation.yield(snapshot)
        }
    }

    // MARK: - Inspection

    /// Inspects both managed `ModelStore` installs and manually placed files on
    /// disk without touching the network.
    @discardableResult
    public func refresh() async -> VoicePackSnapshot {
        guard activeTask == nil, !isDeleting else { return makeSnapshot() }
        await refreshUnlocked(clearBatchFailure: false)
        if !failedRemovalItems.isEmpty,
           !failedRemovalItems.contains(where: { hasManagedDirectory(for: $0) }) {
            removalFailure = nil
            failedRemovalItems = []
        }
        emit()
        return makeSnapshot()
    }

    /// The engine could not use an installed item that counts as whole. Every
    /// byte is read again, and a damaged one needs a repair from then on.
    public func readEveryByte(of item: VoiceBundleItem) async -> VoicePackSnapshot {
        guard activeTask == nil || !batchItems.contains(item), let store = stores[item] else { return makeSnapshot() }
        await store.readEveryByte()
        await refreshItem(item)
        emit()
        return makeSnapshot()
    }

    /// Returns the verified managed `engine/` directory for `item`, if installed
    /// through this store.
    public func readyEngineDirectory(for item: VoiceBundleItem) -> URL? {
        readyDirectories[item]
    }

    /// Returns the primary ready file for `item` (managed install first, then
    /// manual placement), or `nil` when not installed.
    public func readyPrimaryFile(for item: VoiceBundleItem) -> URL? {
        if let engineDir = readyDirectories[item], let manifest = manifests[item] {
            let primary = primaryManifestFile(for: item, in: manifest)
            if let primary {
                let url = engineDir.appending(path: primary.path, directoryHint: .notDirectory)
                if fileManager.fileExists(atPath: url.path) {
                    return url
                }
            }
        }
        return verifiedManualFile(for: item)
    }

    private func refreshUnlocked(clearBatchFailure: Bool) async {
        if clearBatchFailure {
            removalFailure = nil
            failedRemovalItems = []
            batchFailure = nil
            batchFailureError = nil
        }
        for item in VoiceBundleItem.allCases { await refreshItem(item) }
    }

    private func refreshItem(_ item: VoiceBundleItem) async {
        guard let store = stores[item], let layout = layouts[item] else {
            itemStates[item] = .notInstalled
            readyDirectories[item] = nil
            return
        }
        let modelState = await store.refreshState()
        let isUnused = !modelState.isReady && holdsFiles(layout.modelDirectory)
        if isUnused { leftovers.insert(item) } else { leftovers.remove(item) }
        switch modelState {
        case .ready:
            itemStates[item] = .ready(isManagedDownload: true)
            readyDirectories[item] = layout.engineDirectory
        case let .repairRequired(detail):
            readyDirectories[item] = nil
            itemStates[item] = .repairRequired(detail)
        case let .downloading(received, total):
            readyDirectories[item] = nil
            itemStates[item] = .downloading(receivedBytes: received, totalBytes: total)
        case .verifying:
            readyDirectories[item] = nil
            itemStates[item] = .verifying
        case .deleting:
            readyDirectories[item] = nil
            itemStates[item] = .deleting
        case let .failed(error):
            readyDirectories[item] = nil
            itemStates[item] = .failed(Self.describe(error))
        case .notInstalled:
            readyDirectories[item] = nil
            if verifiedManualFile(for: item) != nil {
                itemStates[item] = .ready(isManagedDownload: false)
            } else {
                itemStates[item] = .notInstalled
            }
        }
    }

    // MARK: - One-click batch install

    /// Downloads and installs every missing item in `requestedItems` with one
    /// combined preflight free-space check and aggregate progress.
    ///
    /// Already-ready items (managed or manually placed) are skipped. Placeholder
    /// manifests are refused cleanly before touching the network.
    @discardableResult
    public func install(_ requestedItems: [VoiceBundleItem]) async -> VoicePackInstallOutcome {
        if let existing = activeTask {
            return await existing.value
        }

        let ordered = Self.deduplicated(requestedItems)
        batchItems = ordered
        let task = Task<VoicePackInstallOutcome, Never> {
            await performInstall(ordered)
        }
        activeTask = task
        let outcome = await task.value
        activeTask = nil
        activeItem = nil
        activeBatchProgress = nil
        emit()
        return outcome
    }

    /// Cancels an active batch install. Any partial staging files are cleaned
    /// up by `ModelStore`; already-completed items remain ready.
    public func cancelInstall() async {
        activeTask?.cancel()
        if let item = activeItem, let store = stores[item] {
            await store.cancelInstall()
        }
    }

    private func performInstall(_ ordered: [VoiceBundleItem]) async -> VoicePackInstallOutcome {
        await refreshUnlocked(clearBatchFailure: true)

        let pending = ordered.filter { !(itemStates[$0]?.isReady ?? false) }
        guard !pending.isEmpty else {
            emit()
            return .nothingToInstall
        }

        if !allowSourceOverride {
            let placeholders = pending.filter { manifests[$0]?.hasPlaceholderAddress ?? true }
            if !placeholders.isEmpty {
                let err = ModelStoreError.manifest(L10n.tr("no public download address is published yet"))
                batchFailure = Self.describe(err)
                batchFailureError = err
                emit()
                return .placeholderBlocked(placeholders)
            }
        }

        let totalBytes = pending.reduce(Int64(0)) { $0 + (manifests[$1]?.totalByteCount ?? 0) }
        let requiredBytes = VoiceBundleSummary.preflightRequiredBytes(for: totalBytes)
        downloader.removeAbandoned()
        if let available = availableDiskSpaceBytes(), available <= requiredBytes {
            let err = ModelStoreError.notEnoughDiskSpace(requiredBytes: requiredBytes, availableBytes: available)
            batchFailure = Self.describe(err)
            batchFailureError = err
            emit()
            return .notEnoughDiskSpace(requiredBytes: requiredBytes, availableBytes: available)
        }

        var completedBytes: Int64 = 0
        activeBatchProgress = VoicePackBatchProgress(
            activeItem: pending.first,
            receivedBytes: 0,
            totalBytes: totalBytes,
            isVerifying: false
        )
        emit()

        for item in pending {
            if Task.isCancelled {
                activeBatchProgress = nil
                await refreshUnlocked(clearBatchFailure: true)
                emit()
                return .cancelled
            }
            guard let store = stores[item], let manifest = manifests[item], let layout = layouts[item] else {
                continue
            }

            let wasRepairRequired: Bool
            if case .repairRequired = itemStates[item] {
                wasRepairRequired = true
            } else {
                wasRepairRequired = false
            }

            activeItem = item
            let alreadyDone = completedBytes
            let stream = await store.states()
            let observerTask = Task { [weak self] in
                for await state in stream {
                    await self?.applyStoreProgress(
                        item: item,
                        modelState: state,
                        completedBefore: alreadyDone,
                        batchTotal: totalBytes
                    )
                }
            }

            await withTaskCancellationHandler {
                if wasRepairRequired {
                    await store.repair()
                } else {
                    await store.install()
                }
            } onCancel: {
                Task { await store.cancelInstall() }
            }

            observerTask.cancel()
            activeItem = nil

            let finalState = await store.currentState()
            switch finalState {
            case .ready:
                completedBytes += manifest.totalByteCount
                itemStates[item] = .ready(isManagedDownload: true)
                readyDirectories[item] = layout.engineDirectory
                activeBatchProgress = VoicePackBatchProgress(
                    activeItem: item,
                    receivedBytes: min(completedBytes, totalBytes),
                    totalBytes: totalBytes,
                    isVerifying: false
                )
                emit()
            case .notInstalled:
                // ModelStore resets to `.notInstalled` on cancellation.
                activeBatchProgress = nil
                await refreshUnlocked(clearBatchFailure: true)
                emit()
                return .cancelled
            case let .failed(error):
                activeBatchProgress = nil
                if case .cancelled = error {
                    await refreshUnlocked(clearBatchFailure: true)
                    emit()
                    return .cancelled
                }
                let description = Self.describe(error)
                itemStates[item] = .failed(description)
                batchFailure = description
                batchFailureError = error
                emit()
                return .failed(item: item, error: error)
            case let .repairRequired(detail):
                activeBatchProgress = nil
                let err = ModelStoreError.repairRequired(detail)
                itemStates[item] = .repairRequired(detail)
                batchFailure = detail
                batchFailureError = err
                emit()
                return .failed(item: item, error: err)
            default:
                if Task.isCancelled {
                    activeBatchProgress = nil
                    await refreshUnlocked(clearBatchFailure: true)
                    emit()
                    return .cancelled
                }
            }
        }

        activeBatchProgress = nil
        await refreshUnlocked(clearBatchFailure: true)
        emit()
        return .completed
    }

    private func applyStoreProgress(
        item: VoiceBundleItem,
        modelState: ModelState,
        completedBefore: Int64,
        batchTotal: Int64
    ) {
        switch modelState {
        case let .downloading(received, total):
            itemStates[item] = .downloading(receivedBytes: received, totalBytes: total)
            activeBatchProgress = VoicePackBatchProgress(
                activeItem: item,
                receivedBytes: min(batchTotal, completedBefore + max(0, received)),
                totalBytes: batchTotal,
                isVerifying: false
            )
            emit()
        case .verifying:
            itemStates[item] = .verifying
            activeBatchProgress = VoicePackBatchProgress(
                activeItem: item,
                receivedBytes: min(batchTotal, completedBefore + (manifests[item]?.totalByteCount ?? 0)),
                totalBytes: batchTotal,
                isVerifying: true
            )
            emit()
        default:
            break
        }
    }

    // MARK: - Removal

    /// Removes managed downloads for `items`. Never deletes manually placed files.
    /// A download of something else goes on.
    @discardableResult
    public func remove(_ items: [VoiceBundleItem]) async -> VoicePackSnapshot {
        let deduped = Self.deduplicated(items)
        let othersAreLoading = activeTask != nil && Set(deduped).isDisjoint(with: batchItems)
        if !othersAreLoading {
            await cancelInstall()
            if let activeTask {
                _ = await activeTask.value
            }
        }

        isDeleting = true
        removedItems = deduped
        var failure: String?
        var failedItems: Set<VoiceBundleItem> = []
        removalFailure = nil
        failedRemovalItems = []
        if !othersAreLoading {
            batchFailure = nil
            batchFailureError = nil
        }
        emit()

        for item in deduped {
            guard let store = stores[item] else { continue }
            guard hasManagedDirectory(for: item) else { continue }
            itemStates[item] = .deleting
            emit()
            await store.delete()
            if case let .failed(error) = await store.currentState() {
                failure = Self.describe(error)
                failedItems.insert(item)
            }
            readyDirectories[item] = nil
        }

        // Removing extra models also removes any cached voice-cleaner owner vector.
        if deduped.contains(.cleaner), let cleanerOwnerFileURL {
            try? VoiceCleanerOwnerStore(fileURL: cleanerOwnerFileURL).clear()
        }

        if othersAreLoading {
            for item in deduped { await refreshItem(item) }
        } else {
            await refreshUnlocked(clearBatchFailure: true)
        }
        removalFailure = failure
        failedRemovalItems = failedItems
        isDeleting = false
        emit()
        return makeSnapshot()
    }

    /// A folder alone takes no room, and a download that was stopped leaves one.
    private func holdsFiles(_ folder: URL) -> Bool {
        let all = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        return all?.contains { ($0 as? URL).map(isNonEmptyRegularFile) == true } == true
    }

    private func hasManagedDirectory(for item: VoiceBundleItem) -> Bool {
        if itemStates[item]?.isManagedReady == true { return true }
        if case .repairRequired = itemStates[item] { return true }
        return layouts[item].map { fileManager.fileExists(atPath: $0.modelDirectory.path) } == true
    }

    /// Removes every managed helper download.
    @discardableResult
    public func removeAllManaged() async -> VoicePackSnapshot {
        await remove(VoiceBundleItem.allCases)
    }

    // MARK: - Helpers

    private func availableDiskSpaceBytes() -> Int64? {
        let probe = existingAncestor(of: modelsRoot)
        return freeSpaceBytes?(probe) ?? FreeSpace.bytes(at: probe)
    }

    private func existingAncestor(of url: URL) -> URL {
        var current = url.standardizedFileURL
        while !fileManager.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return current
    }

    private func primaryManifestFile(for item: VoiceBundleItem, in manifest: ModelManifest) -> ModelManifest.File? {
        switch item {
        case .englishHelper, .russianHelper, .otherRussianHelper, .lipReader:
            return SecondEarModel.primaryModelFile(in: manifest)
        case .cleaner:
            return manifest.files.first { $0.path == OreVoiceCleaner.fileName } ?? manifest.files.first
        case .seeingLayers:
            return manifest.files.first
        case .lips:
            return manifest.files.first { $0.path.hasSuffix(".eyes") } ?? manifest.files.first
        }
    }

    private static func model(for item: VoiceBundleItem) -> SecondEarModel? {
        SecondEarModel.all(russian: item).first { $0.language == item.language }
    }

    private func verifiedManualFile(for item: VoiceBundleItem) -> URL? {
        guard let url = manualFile(for: item) else { return nil }
        guard item.language != nil else { return url }
        guard let stamp = SecondEarFileStamp(of: url) else { return nil }
        if let cached = checkedHelpers[url], cached.stamp == stamp {
            return cached.valid ? url : nil
        }
        guard let model = Self.model(for: item) else { return nil }
        let valid = model.files.contains { (try? ModelVerifier().verify(file: $0, at: url)) != nil }
        guard SecondEarFileStamp(of: url) == stamp else { return nil }
        checkedHelpers[url] = (stamp, valid)
        return valid ? url : nil
    }

    /// Checks manually placed legacy paths only (never managed `ModelInstallLayout`
    /// directories, which are handled by `ModelStore`).
    private func manualFile(for item: VoiceBundleItem) -> URL? {
        switch item {
        case .cleaner:
            let candidates = [
                modelsRoot.appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory),
                modelsRoot.appending(path: "VoiceCleaner", directoryHint: .isDirectory)
                    .appending(path: OreVoiceCleaner.fileName, directoryHint: .notDirectory),
            ]
            return candidates.first(where: isNonEmptyRegularFile)
        case .englishHelper, .russianHelper, .otherRussianHelper:
            return Self.model(for: item)?.placedFile(inModels: modelsRoot)
        case .lips:
            let candidates = [
                modelsRoot.appending(path: "Eyes", directoryHint: .isDirectory)
                    .appending(path: "mouth.eyes", directoryHint: .notDirectory),
                modelsRoot.appending(path: "mouth.eyes", directoryHint: .notDirectory),
            ]
            return candidates.first { isNonEmptyRegularFile($0) && OreAdapter.hasEyesLayout(at: $0) }
        case .lipReader:
            let file = modelsRoot.appending(path: Self.lipReaderFile, directoryHint: .notDirectory)
            return isNonEmptyRegularFile(file) ? file : nil
        case .seeingLayers:
            let file = modelsRoot.appending(path: Self.seeingLayersFile, directoryHint: .notDirectory)
            return isNonEmptyRegularFile(file) ? file : nil
        }
    }

    private func isNonEmptyRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0
        else { return false }
        return true
    }

    private static func deduplicated(_ items: [VoiceBundleItem]) -> [VoiceBundleItem] {
        var seen = Set<VoiceBundleItem>()
        return items.filter { seen.insert($0).inserted }
    }

    private static func describe(_ error: ModelStoreError) -> String {
        switch error {
        case let .manifest(reason),
             let .download(reason),
             let .verification(reason),
             let .install(reason),
             let .repairRequired(reason),
             let .importSource(reason):
            return reason
        case let .notEnoughDiskSpace(required, available):
            let reqMB = VoiceBundleSummary.megabytes(required)
            let availMB = VoiceBundleSummary.megabytes(available)
            return "Need \(reqMB) MB free on this Mac (\(availMB) MB available)."
        case .cancelled:
            return "cancelled"
        }
    }
}
