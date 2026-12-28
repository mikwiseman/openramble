import DictationCore
import Foundation

/// Model installation status.
public enum ModelState: Sendable, Equatable {
    case notInstalled
    case downloading(receivedBytes: Int64, totalBytes: Int64)
    case verifying(checked: Int, total: Int)
    case ready(directory: URL)
    case repairRequired(String)
    case failed(ModelStoreError)
    case deleting

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var requiresRepair: Bool {
        if case .repairRequired = self { return true }
        return false
    }

    /// Percentage of completion for the indicator, if it is meaningful.
    public var progress: Double? {
        switch self {
        case let .downloading(received, total) where total > 0:
            return min(1, Double(received) / Double(total))
        case let .verifying(checked, total) where total > 0:
            return Double(checked) / Double(total)
        default:
            return nil
        }
    }
}

public enum ModelStoreError: Error, Sendable, Equatable {
    case manifest(String)
    case download(String)
    case verification(String)
    case install(String)
    case repairRequired(String)
    /// The folder from which the user asked to take the model is not suitable.
    case importSource(String)
    case notEnoughDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case cancelled
}

/// Test seam to simulate process kill between file steps promotion.
public enum ModelPromotionCheckpoint: Sendable, Equatable, CaseIterable {
    case afterBackup
    case afterStagingMove
    case afterReadyMarker
    case afterBackupRemoval
}

/// Installing, checking and deleting the model.
///
/// Actor, because setting, deleting and reading state should not
/// intersect. The order is strict: download to staging → check there →
/// move in one motion → record the ready mark. Intermediate
/// the state never looks like a working setup.
public actor ModelStore {
    private let manifest: ModelManifest
    private let layout: ModelInstallLayout
    private let downloader: ModelDownloading
    /// Pause between attempts on the same source. Injected so tests do not wait.
    private let retryDelay: Duration

    /// How many times one source is tried before handing over to the mirror.
    ///
    /// Three, not more: the encoder is 92% of a 586 MB install, and a source
    /// that fails three times in a row is not blinking, it is down. The mirror
    /// is the better answer at that point.
    private static let attemptsPerSource = 3

    /// Is this failure worth trying again?
    ///
    /// Only the failures where the same request, sent again, can plausibly
    /// succeed. Everything else is a property of the address or of the user's
    /// intent, and repeating it would be either useless or wrong:
    ///
    /// - `.cancelled` — the user said stop. Retrying keeps pulling 586 MB
    ///   against a direct command.
    /// - `.unapprovedURL` — a redirect left the allowlist. Retrying knocks on a
    ///   disallowed host again, which is exactly what the policy forbids.
    /// - `.httpStatus(4xx)` — the address is wrong. No repetition fixes that.
    /// - `.unexpectedSize` — the source holds a different file than the manifest
    ///   describes. Re-pulling it cannot change what is on the other end.
    private static func isTransient(_ error: ModelDownloadError) -> Bool {
        switch error {
        case .network:
            return true
        case let .httpStatus(code):
            // 408 and 429 are explicit "ask again"; 5xx is the server's bad
            // minute rather than our bad address.
            return code == 408 || code == 429 || (500...599).contains(code)
        case .unapprovedURL, .unexpectedSize, .cancelled:
            return false
        case .localWriteFailed:
            // Every retry downloads the file again and fills the disk again.
            // The remedy is free space, and only the person can provide it.
            return false
        case .corruptContent:
            // The same source will serve the same bytes. The mirror is the
            // answer here, and the loop moves on to it.
            return false
        }
    }
    private let verifier: ModelVerifier
    private let fileManager: FileManager
    private let injectedPromotionFailure: ModelPromotionCheckpoint?
    private let sourceURLs: (@Sendable (ModelManifest.File) -> [URL])?
    private let freeSpaceBytes: (@Sendable (URL) -> Int64?)?

    private var state: ModelState = .notInstalled
    private var observers: [UUID: AsyncStream<ModelState>.Continuation] = [:]
    private var activeTask: Task<Void, Never>?

    public init(
        manifest: ModelManifest,
        layout: ModelInstallLayout,
        downloader: ModelDownloading = URLSessionModelDownloader(),
        verifier: ModelVerifier = ModelVerifier(),
        fileManager: FileManager = .default,
        retryDelay: Duration = .seconds(2),
        injectedPromotionFailure: ModelPromotionCheckpoint? = nil
    ) {
        self.manifest = manifest
        self.layout = layout
        self.downloader = downloader
        self.verifier = verifier
        self.fileManager = fileManager
        self.retryDelay = retryDelay
        self.injectedPromotionFailure = injectedPromotionFailure
        self.sourceURLs = nil
        self.freeSpaceBytes = nil
    }

    init(
        manifest: ModelManifest,
        layout: ModelInstallLayout,
        downloader: ModelDownloading,
        verifier: ModelVerifier = ModelVerifier(),
        fileManager: FileManager = .default,
        retryDelay: Duration = .seconds(2),
        injectedPromotionFailure: ModelPromotionCheckpoint? = nil,
        sourceURLs: (@Sendable (ModelManifest.File) -> [URL])? = nil,
        freeSpaceBytes: (@Sendable (URL) -> Int64?)? = nil
    ) {
        self.manifest = manifest
        self.layout = layout
        self.downloader = downloader
        self.verifier = verifier
        self.fileManager = fileManager
        self.retryDelay = retryDelay
        self.injectedPromotionFailure = injectedPromotionFailure
        self.sourceURLs = sourceURLs
        self.freeSpaceBytes = freeSpaceBytes
    }

    // MARK: - Observation

    public func currentState() -> ModelState { state }

    /// State flow for the interface. The current value comes first.
    public func states() -> AsyncStream<ModelState> {
        AsyncStream { continuation in
            let id = UUID()
            observers[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    private func setState(_ newState: ModelState) {
        state = newState
        for continuation in observers.values {
            continuation.yield(newState)
        }
    }

    // MARK: - Checking what is already installed

    /// Inspect the disk and update the state.
    ///
    /// The installation is considered ready only if the label matches the
    /// current manifest. Everything else is “not installed”, even if the files
    /// partially in place.
    @discardableResult
    public func refreshState() -> ModelState {
        do {
            try recoverInterruptedPromotion()
        } catch {
            setState(.repairRequired(L10n.tr("couldn't recover an interrupted model update")))
            return state
        }
        sweepStaleStaging()

        return inspectInstalledState(maintenance: true)
    }

    /// Read every byte of the installed model again.
    ///
    /// The look at the disk goes by sizes and times. A disk that lost a part of
    /// a file leaves both, and then the engine hears nothing, without an error.
    /// So whoever got no words where somebody spoke asks here. The label loses
    /// what it knew of the files, and until they are read and right it stays
    /// so: a damaged model is still damaged after a restart.
    @discardableResult
    public func readEveryByte() -> ModelState {
        guard activeTask == nil, state.isReady else { return state }
        do {
            try writeReadyMarker(installedFiles: nil)
        } catch {
            // A disk that can't be written says nothing about the model.
            return state
        }
        return refreshState()
    }

    /// Read-only inspection for other processes (including the CLI). Never
    /// recovers a promotion, sweeps staging, removes files or rewrites markers:
    /// another process may currently be installing the model.
    public func inspectInstalledState() -> ModelState {
        inspectInstalledState(maintenance: false)
    }

    /// The model is marked as ready, and the mark cannot be opened. On an
    /// iPhone that has not been unlocked since it started this is no damage.
    public var isLocked: Bool {
        fileManager.fileExists(atPath: layout.readyMarker.path)
            && fileManager.contents(atPath: layout.readyMarker.path) == nil
    }

    private func inspectInstalledState(maintenance: Bool) -> ModelState {

        guard fileManager.fileExists(atPath: layout.readyMarker.path) else {
            if fileManager.fileExists(atPath: layout.installedDirectory.path) {
                setState(.repairRequired(L10n.tr("the model's ready marker is missing")))
                return state
            }
            setState(.notInstalled)
            return state
        }

        let marker: ModelReadyMarker
        do {
            let data = try LocalFile.read(layout.readyMarker)
            marker = try JSONDecoder().decode(ModelReadyMarker.self, from: data)
            guard marker.describesSameFiles(manifest) else {
                throw ModelStoreError.repairRequired(L10n.tr(
                    "the model marker is incompatible with this app version"
                ))
            }
        } catch let error as ModelStoreError {
            setRefreshFailure(error)
            return state
        } catch {
            setState(.repairRequired(L10n.tr("the model marker is damaged")))
            return state
        }

        // The revision is the same, but the version of FluidAudio in the label is different - this is an update
        // applications on top of entire files, not corruption. Let's check everything again
        // checksums and rewrite the label. There is not a byte of network here:
        // exactly for this reason the check is separated from “other files”.
        let verifiedMarker = marker.matches(manifest)
            ? marker
            : ModelReadyMarker(
                revision: marker.revision,
                runtimeVersion: marker.runtimeVersion,
                fileCount: marker.fileCount,
                totalByteCount: marker.totalByteCount,
                verifiedAt: marker.verifiedAt,
                installedFiles: nil
            )

        do {
            let metadata = try validateInstalledFiles(marker: verifiedMarker, maintenance: maintenance)
            if maintenance && (marker.installedFiles != metadata || !marker.matches(manifest)) {
                try writeReadyMarker(installedFiles: metadata)
            }
        } catch let error as ModelStoreError {
            setRefreshFailure(error)
            return state
        } catch {
            setState(.repairRequired(error.localizedDescription))
            return state
        }

        setState(.ready(directory: layout.installedDirectory))
        return state
    }

    private func setRefreshFailure(_ error: ModelStoreError) {
        if case let .repairRequired(detail) = error {
            setState(.repairRequired(detail))
        } else {
            setState(.failed(error))
        }
    }

    static func inventoryValues(
        at url: URL, path: String, expected: Set<String>,
        read: (URL) throws -> URLResourceValues = {
            try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        }
    ) throws -> URLResourceValues? {
        let cache = expected.contains("mouth.eyes") && !expected.contains(path)
            && path.range(of: #"\Amouth\.eyes\.e1(?:\.[0-9a-f]{8}\.tmp)?\z"#, options: .regularExpression) != nil
        let sidecar = ScribeCafeAddon.isOptionalSidecar(path: path, expectedFiles: expected)
        func missing(_ error: Error) -> Bool {
            if let error = error as? CocoaError {
                return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
            }
            return (error as? POSIXError)?.code == .ENOENT
        }
        let values: URLResourceValues
        do {
            values = try read(url)
        } catch where cache && path.hasSuffix(".tmp") && missing(error) {
            // The encoder may have renamed it since enumeration. Check again without cached keys.
            do { values = try read(URL(fileURLWithPath: url.path)) }
            catch where missing(error) { return nil }
        }
        guard values.isSymbolicLink != true else {
            throw ModelStoreError.repairRequired(L10n.tr("%@ is a symbolic link", url.lastPathComponent))
        }
        return (cache || sidecar) ? nil : values
    }

    /// Check the exact inventory and dimensions. If the metadata has changed either this
    /// marker of the old format, SHA-256 is confirmed before Ready.
    private func validateInstalledFiles(
        marker: ModelReadyMarker,
        maintenance: Bool
    ) throws -> [ModelReadyMarker.InstalledFile] {
        let expectedPaths = Set(manifest.files.map(\.path))
        let engine = layout.engineDirectory
        guard fileManager.fileExists(atPath: engine.path) else {
            throw ModelStoreError.repairRequired(L10n.tr("the model folder is missing"))
        }

        guard let enumerator = fileManager.enumerator(
            at: engine,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            throw ModelStoreError.repairRequired(L10n.tr("couldn't read the model files"))
        }

        var actualPaths = Set<String>()
        var metadata: [ModelReadyMarker.InstalledFile] = []
        let previous = Dictionary((marker.installedFiles ?? []).map { ($0.path, $0) }) { first, _ in first }

        for case let url as URL in enumerator {
            let prefix = engine.standardizedFileURL.path + "/"
            guard url.standardizedFileURL.path.hasPrefix(prefix) else {
                throw ModelStoreError.repairRequired(L10n.tr("a model file escaped the install directory"))
            }
            let path = String(url.standardizedFileURL.path.dropFirst(prefix.count))
            guard let values = try Self.inventoryValues(at: url, path: path, expected: expectedPaths),
                  values.isRegularFile == true else { continue }

            // Finder creates `.DS_Store` when simply browsing a folder. This is his
            // garbage, not a model file: remove and continue because repair
            // here would mean transferring hundreds of megabytes due to an open window.
            if url.lastPathComponent == ".DS_Store" {
                if maintenance { try fileManager.removeItem(at: url) }
                continue
            }

            actualPaths.insert(path)

            guard let expected = manifest.files.first(where: { $0.path == path }) else {
                throw ModelStoreError.repairRequired(L10n.tr("unexpected file %@", path))
            }
            let byteCount = Int64(values.fileSize ?? -1)
            guard byteCount == expected.byteCount else {
                throw ModelStoreError.repairRequired(L10n.tr("wrong size for %@", path))
            }

            let item = ModelReadyMarker.InstalledFile(
                path: path,
                byteCount: byteCount,
                modifiedAt: values.contentModificationDate, identity: SecondEarFileStamp(of: url)
            )
            // A record from before file stamps counts as it did then and gets its stamp
            // now. Reading the whole model again would hold up the first dictation after
            // an update.
            if previous[path]?.stamped(item.identity) != item {
                do {
                    try verifier.verify(file: expected, at: url)
                } catch {
                    throw ModelStoreError.repairRequired(L10n.tr("%@ is damaged", path))
                }
            }
            metadata.append(item)
        }

        guard actualPaths == expectedPaths else {
            let missing = expectedPaths.subtracting(actualPaths).sorted().joined(separator: ", ")
            throw ModelStoreError.repairRequired(L10n.tr("missing files: %@", missing))
        }
        return metadata.sorted { $0.path < $1.path }
    }

    /// Remove abandoned staging directories from aborted attempts.
    ///
    /// While the installation is in progress, do not touch anything: disk inspection is called from
    /// interface and easily falls in the middle of the download - otherwise it would crash
    /// the folder into which the installation writes, and it would fall in the middle of the process.
    private func sweepStaleStaging() {
        guard activeTask == nil else { return }

        guard let entries = try? fileManager.contentsOfDirectory(
            at: layout.modelDirectory,
            includingPropertiesForKeys: nil
        ) else { return }

        for entry in entries where entry.lastPathComponent.hasPrefix(".staging-") {
            try? fileManager.removeItem(at: entry)
        }
    }

    /// Bring promotion to a consistent state, interrupted between rename.
    private func recoverInterruptedPromotion() throws {
        let destination = layout.installedDirectory
        let backup = layout.backupDirectory
        guard fileManager.fileExists(atPath: backup.path) else { return }

        let destinationHasMarker = fileManager.fileExists(
            atPath: destination.appending(path: ".ready.json").path
        )
        if destinationHasMarker {
            // The new model is in place and marked ready, so the backup is
            // leftover housekeeping. Failing to delete it is not a broken
            // install, and treating it as one used to offer the person exactly
            // one remedy — redownload 483 MB — which lands in the same state.
            try? fileManager.removeItem(at: backup)
        } else {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: backup, to: destination)
        }
    }

    // MARK: - Installation

    /// Download and install the model. Repeated calls during operation are ignored.
    public func install() async {
        guard activeTask == nil else { return }
        if case .ready = state { return }

        let task = Task { await performInstall() }
        activeTask = task
        await task.value
        activeTask = nil
    }

    /// Cancel installation. Anything downloaded to staging is deleted—we don’t keep untrusted remains.
    public func cancelInstall() {
        activeTask?.cancel()
    }

    /// Explicit recovery selected by the user. Unlike `install`,
    /// does not trust the previous `.ready`: Core ML warmup could detect a defect,
    /// which file inventory cannot diagnose. Old copy
    /// promotion still holds until a completely tested new one.
    public func repair() async {
        guard activeTask == nil else { return }
        let task = Task { await performInstall() }
        activeTask = task
        await task.value
        activeTask = nil
    }

    /// Take a model from a ready-made folder without going online.
    ///
    /// Second independent path to the model: a person downloaded it on another machine or
    /// received from a colleague. The check is exactly the same as after loading - everything
    /// SHA-256 sums from the manifest - so trust in the folder is not required.
    ///
    /// A folder is expected in which the paths from the manifest lie directly: `Encoder.mlmodelc/…`,
    /// `parakeet_vocab.json` and so on. This is the same folder that gives
    /// `ModelInstallLayout.engineDirectory` on the machine where the model is already installed.
    public func importModel(from directory: URL) async {
        guard activeTask == nil else { return }
        if case .ready = state { return }

        let task = Task { await performImport(from: directory) }
        activeTask = task
        await task.value
        activeTask = nil
    }

    private func performInstall() async {
        await runInstall { staging in
            try await self.downloadAll(into: staging)
        }
    }

    private func performImport(from source: URL) async {
        await runInstall { staging in
            try self.copyAll(from: source, into: staging)
        }
    }

    /// General skeleton of the installation: assemble into staging, check, move.
    ///
    /// Loading and importing differ only in where the files come from. Everything
    /// the rest - checking amounts, atomic moving, cleaning up after yourself for any
    /// error - must match, otherwise one of the paths will sooner or later
    /// weaker than the other.
    private func runInstall(collect: (URL) async throws -> Void) async {
        let attempt = UUID()
        let staging = layout.stagingDirectory(attempt: attempt)

        do {
            try preflightDiskSpace()
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)

            try await collect(staging)
            try Task.checkCancellation()
            try verifyAll(inside: staging)
            try Task.checkCancellation()
            try promote(from: staging)

            excludeFromBackup(layout.modelDirectory)
            setState(.ready(directory: layout.installedDirectory))
        } catch is CancellationError {
            do {
                try removeStaging(staging)
                setState(.notInstalled)
            } catch {
                setState(.failed(.install(L10n.tr(
                    "download cancelled, but the partial files weren't deleted: %@", error.localizedDescription
                ))))
            }
        } catch let error as ModelStoreError {
            let primary = String(describing: error)
            do {
                try removeStaging(staging)
                setState(.failed(error))
            } catch {
                setState(.failed(.install(L10n.tr(
                    "%@; staging wasn't deleted: %@", primary, error.localizedDescription
                ))))
            }
        } catch {
            let primary = error.localizedDescription
            do {
                try removeStaging(staging)
                setState(.failed(.install(primary)))
            } catch {
                setState(.failed(.install(L10n.tr(
                    "%@; staging wasn't deleted: %@", primary, error.localizedDescription
                ))))
            }
        }
    }

    private func removeStaging(_ staging: URL) throws {
        guard fileManager.fileExists(atPath: staging.path) else { return }
        try fileManager.removeItem(at: staging)
    }

    /// Copy manifest files from someone else's folder to staging.
    ///
    /// We copy, not transfer: the folder is someone else’s, you cannot take files from it.
    private func copyAll(from source: URL, into staging: URL) throws {
        let total = manifest.totalByteCount
        var completed: Int64 = 0
        setState(.downloading(receivedBytes: 0, totalBytes: total))

        for file in manifest.files {
            try Task.checkCancellation()

            // The path barrier is the same and just as strict: the file that arrived
            // outside, it has no more trust than what was downloaded. Are being checked
            // both sides: where we take it from and where we put it.
            let origin: URL
            let destination: URL
            do {
                origin = try layout.destination(for: file, inside: source)
                destination = try layout.destination(
                    for: file,
                    inside: layout.engineDirectory(inside: staging)
                )
            } catch {
                throw ModelStoreError.importSource("the path \(file.path) leads outside the folder")
            }
            try checkImportable(origin, path: file.path)

            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            do {
                try fileManager.copyItem(at: origin, to: destination)
            } catch {
                throw ModelStoreError.importSource("couldn't copy \(file.path): \(error.localizedDescription)")
            }

            completed += file.byteCount
            setState(.downloading(receivedBytes: completed, totalBytes: total))
        }
    }

    /// Is the file from someone else’s folder suitable for copying?
    ///
    /// A symbolic link is rejected separately: its content can be replaced
    /// after checking the amount, and a pointer would remain in the installed model
    /// out instead of the file.
    private func checkImportable(_ url: URL, path: String) throws {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard let values else {
            throw ModelStoreError.importSource("the folder has no file \(path)")
        }
        if values.isSymbolicLink == true {
            throw ModelStoreError.importSource("\(path) is a symbolic link, but a regular file is required")
        }
        guard values.isRegularFile == true else {
            throw ModelStoreError.importSource("\(path) is not a regular file")
        }
    }

    /// Make sure there is enough space: files are first stored in staging, then moved,
    /// therefore, the peak reserve is needed a little more than the model itself.
    private func preflightDiskSpace() throws {
        downloader.removeAbandoned()
        let required = Int64(Double(manifest.totalByteCount) * 1.2)
        let probePath = layout.root.deletingLastPathComponent()
        guard let available = freeSpaceBytes?(probePath) ?? FreeSpace.bytes(at: probePath) else { return }

        guard available > required else {
            throw ModelStoreError.notEnoughDiskSpace(
                requiredBytes: required,
                availableBytes: available
            )
        }
    }

    private func downloadAll(into staging: URL) async throws {
        let total = manifest.totalByteCount
        var completed: Int64 = 0
        setState(.downloading(receivedBytes: 0, totalBytes: total))

        for file in manifest.files {
            try Task.checkCancellation()

            let sources = sourceURLs?(file) ?? manifest.downloadURLs(for: file)
            guard !sources.isEmpty else {
                if manifest.hasPlaceholderAddress {
                    throw ModelStoreError.manifest(L10n.tr("no public address is published yet for %@", file.path))
                }
                throw ModelStoreError.manifest(L10n.tr("couldn't build a URL for %@", file.path))
            }
            let destination = try layout.destination(for: file, inside: layout.engineDirectory(inside: staging))
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            let alreadyDone = completed
            try await downloadFromAnySource(
                sources,
                file: file,
                destination: destination,
                alreadyDone: alreadyDone,
                total: total
            )
            completed += file.byteCount
            setState(.downloading(receivedBytes: completed, totalBytes: total))
        }
    }

    /// Go through the addresses from top to bottom until the file is downloaded.
    ///
    /// Source failure and user failure are two different things. No file, no
    /// access, no host - a reason to take the next address. Cancellation is a reason
    /// stop completely: going through the mirrors after pressing “cancel” means
    /// continue to download 483 MB despite a direct command.
    private func downloadFromAnySource(
        _ sources: [URL],
        file: ModelManifest.File,
        destination: URL,
        alreadyDone: Int64,
        total: Int64
    ) async throws {
        var failures: [(host: String, reason: String)] = []
        // Corruption is a different verdict from "could not download". If every
        // source hands us bad bytes, the honest word for that is a failed
        // check, not a failed transfer — and the UI tells the two apart.
        var corruptions: [String] = []

        for (index, url) in sources.enumerated() {
            var lastError: ModelDownloadError?

            for attempt in 1...Self.attemptsPerSource {
                do {
                    let temporary = try await downloader.download(
                        from: url,
                        expectedBytes: file.byteCount,
                        onProgress: { [weak self] received in
                            Task { [weak self] in
                                await self?.reportDownloadProgress(alreadyDone + received, total: total)
                            }
                        }
                    )
                    // Checked here, not only in the final pass, so that a source
                    // serving corrupt bytes hands over to the mirror. Content
                    // corruption is the one failure SHA-256 exists to catch, and
                    // before this it aborted the whole install and sent the user
                    // back to the same bad source. The manifest promises the
                    // mirror means a single source is not a single point of
                    // failure; for corrupt content it provided none.
                    // Check and place without letting go of the file in between.
                    //
                    // These used to be in different scopes, and the gap cost a
                    // whole install once on this machine: a verified temporary
                    // vanished before the caller could move it, and a four
                    // minute download died as `install(...couldn't be moved...)`
                    // with no way back. It did not reproduce, so the mechanism
                    // is unproven — but the window it needed is closed here, and
                    // a failure now falls to the mirror instead of ending
                    // everything.
                    do {
                        try verifier.verify(file: file, at: temporary)
                    } catch {
                        try? fileManager.removeItem(at: temporary)
                        throw ModelDownloadError.corruptContent(String(describing: error))
                    }
                    do {
                        if fileManager.fileExists(atPath: destination.path) {
                            try fileManager.removeItem(at: destination)
                        }
                        try fileManager.moveItem(at: temporary, to: destination)
                        return
                    } catch {
                        try? fileManager.removeItem(at: temporary)
                        if error.isLocalWriteFailure {
                            throw ModelDownloadError.localWriteFailed(error.localizedDescription)
                        }
                        // Placing it is a local operation, so a failure here is
                        // this Mac's, not the source's — but unlike a full disk
                        // it is worth one more try, because what we saw was a
                        // file going missing rather than a volume filling up.
                        throw ModelDownloadError.network(
                            L10n.tr("couldn't store %@: %@", file.path, error.localizedDescription)
                        )
                    }
                } catch ModelDownloadError.cancelled {
                    throw CancellationError()
                } catch let ModelDownloadError.localWriteFailed(reason) {
                    // The disk is full no matter which mirror the bytes come
                    // from. Walking to the next source would download the file
                    // a second time and fail in exactly the same place.
                    throw ModelStoreError.download("\(file.path): \(reason)")
                } catch let error as ModelDownloadError {
                    lastError = error
                    // Progress could go forward on an unsuccessful attempt - return
                    // it back, otherwise the indicator will move and overtake itself.
                    reportDownloadProgress(alreadyDone, total: total)

                    guard Self.isTransient(error), attempt < Self.attemptsPerSource else { break }
                    // Cancellation during the pause must still stop us: sleeping
                    // through a cancel would delay the stop by the whole delay.
                    try await Task.sleep(for: Self.retryDelay(retryDelay, attempt: attempt))
                }
            }

            if let lastError {
                failures.append((url.host() ?? url.absoluteString, "\(lastError)"))
                if case let .corruptContent(detail) = lastError { corruptions.append(detail) }
            }
            if index == sources.count - 1 {
                // Corruption outranks "could not download" because it is the
                // more specific verdict: the bytes arrived and were wrong. A
                // source that was merely absent says nothing about the file,
                // while a source that served damaged content says a great deal.
                // The full list still travels with it, so no detail is lost.
                if !corruptions.isEmpty {
                    throw ModelStoreError.verification(
                        "\(file.path): \(Self.reasons(failures))"
                    )
                }
                throw ModelStoreError.download(Self.reasons(failures))
            }
        }

        throw ModelStoreError.download("\(file.path): no sources left")
    }

    /// Each reason once, first, with the addresses that gave it: a Mac that is
    /// offline gets the same answer from both of them.
    private static func reasons(_ failures: [(host: String, reason: String)]) -> String {
        var said: [(reason: String, hosts: [String])] = []
        for failure in failures {
            if let known = said.firstIndex(where: { $0.reason == failure.reason }) {
                said[known].hosts.append(failure.host)
            } else {
                said.append((failure.reason, [failure.host]))
            }
        }
        return said.map { "\($0.reason) (\($0.hosts.joined(separator: ", ")))" }.joined(separator: "; ")
    }

    /// Backoff that grows, so a source under load is not hit at a fixed beat.
    private static func retryDelay(_ base: Duration, attempt: Int) -> Duration {
        base * attempt
    }

    private func reportDownloadProgress(_ received: Int64, total: Int64) {
        guard case let .downloading(said, _) = state, Self.isWorthSaying(received, after: said, total: total)
        else { return }
        setState(.downloading(receivedBytes: received, totalBytes: total))
    }

    /// The network hands bytes over many hundred times a second, and each word
    /// about them draws a window again. Nobody sees less than a five hundredth
    /// of the bar. A step back and the last byte are always said.
    static func isWorthSaying(_ received: Int64, after said: Int64, total: Int64) -> Bool {
        received < said || received >= total || received - said >= total / 500
    }

    private func verifyAll(inside staging: URL) throws {
        setState(.verifying(checked: 0, total: manifest.files.count))
        do {
            for (index, file) in manifest.files.enumerated() {
                try Task.checkCancellation()
                let destination = try layout.destination(for: file, inside: layout.engineDirectory(inside: staging))
                try verifier.verify(file: file, at: destination)
                setState(.verifying(checked: index + 1, total: manifest.files.count))
            }
        } catch let failure as ModelVerifier.Failure {
            throw ModelStoreError.verification(String(describing: failure))
        }
    }

    /// Crash-safe swap: the old model remains in backup until the marker of the new one.
    private func promote(from staging: URL) throws {
        let destination = layout.installedDirectory
        let backup = layout.backupDirectory
        do {
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: backup.path) {
                try fileManager.removeItem(at: backup)
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.moveItem(at: destination, to: backup)
            }
            try injectPromotionFailure(at: .afterBackup)
            try fileManager.moveItem(at: staging, to: destination)
            try injectPromotionFailure(at: .afterStagingMove)
            let metadata = try installedMetadataWithoutMarker()
            try writeReadyMarker(installedFiles: metadata)
            try injectPromotionFailure(at: .afterReadyMarker)
        } catch {
            // Errors here are Swift enums as often as they are FileManager
            // errors, and `localizedDescription` flattens an enum into
            // "The operation couldn't be completed. (LocalASR.ModelStoreError
            // error 3.)" — which tells nobody anything. FileManager errors
            // stringify fine, which is exactly why this hid.
            throw ModelStoreError.install(describe(error))
        }

        // Past this line the model IS installed: the files are in place and the
        // ready marker is written. Removing the old copy is housekeeping, and
        // failing at housekeeping must not be reported as a failed install.
        //
        // It used to be inside the `do`, so a backup that would not delete —
        // a stray lock, a permissions oddity — turned a finished install into
        // `.failed`, skipped the engine warm-up, and on the next refresh became
        // `.repairRequired`, whose only offered remedy is downloading 483 MB
        // again into the very same situation.
        do {
            try injectPromotionFailure(at: .afterBackupRemoval)
            if fileManager.fileExists(atPath: backup.path) {
                try fileManager.removeItem(at: backup)
            }
        } catch {
            // Left behind, not hidden: the next install reclaims it, and
            // `recoverInterruptedPromotion` knows how to read this state.
        }
    }

    /// A description that survives a Swift enum.
    ///
    /// `localizedDescription` turns `ModelStoreError.verification("…")` into a
    /// number. `String(describing:)` keeps the case and its payload, which is
    /// the part a person or a bug report needs.
    private func describe(_ error: any Error) -> String {
        if error is LocalizedError || error is CocoaError || error is POSIXError {
            return error.localizedDescription
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain || nsError.domain == NSPOSIXErrorDomain {
            return nsError.localizedDescription
        }
        return String(describing: error)
    }

    private func injectPromotionFailure(at checkpoint: ModelPromotionCheckpoint) throws {
        guard injectedPromotionFailure == checkpoint else { return }
        throw ModelStoreError.install("injected promotion failure: \(checkpoint)")
    }

    private func installedMetadataWithoutMarker() throws -> [ModelReadyMarker.InstalledFile] {
        try manifest.files.map { file in
            let url = try layout.destination(for: file, inside: layout.engineDirectory)
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return .init(
                path: file.path,
                byteCount: Int64(values.fileSize ?? -1),
                modifiedAt: values.contentModificationDate, identity: SecondEarFileStamp(of: url)
            )
        }.sorted { $0.path < $1.path }
    }

    private func writeReadyMarker(installedFiles: [ModelReadyMarker.InstalledFile]?) throws {
        let marker = ModelReadyMarker(
            manifest: manifest,
            verifiedAt: Date(),
            installedFiles: installedFiles
        )
        let data = try JSONEncoder().encode(marker)
        try data.write(to: layout.readyMarker, options: .atomic)
    }

    /// The model is a downloadable cache; it has no place in backups.
    private func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    // MARK: - Delete

    /// Delete the installed model.
    ///
    /// If there is a download going on at this moment, first stop it and wait
    /// end. Otherwise, deletion would remove the folder from under the live installation: that
    /// would continue to write to nowhere and would end up with a vague error instead
    /// clear “model deleted”.
    public func delete() async {
        if let activeTask {
            activeTask.cancel()
            await activeTask.value
        }

        setState(.deleting)
        do {
            if fileManager.fileExists(atPath: layout.modelDirectory.path) {
                try fileManager.removeItem(at: layout.modelDirectory)
            }
            setState(.notInstalled)
        } catch {
            setState(.failed(.install(L10n.tr("couldn't delete the model: %@", error.localizedDescription))))
        }
    }
}
