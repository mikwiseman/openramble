import Foundation

/// On-disk checkpoint entry for an active or interrupted ramble so relaunching
/// after a crash or accidental Esc offers instant recovery.
public struct CrashRecoveryDraft: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public enum Status: String, Codable, Sendable, Equatable {
        case inProgress
        case interrupted
        case canceledRecoverable
        case recovered
    }

    public var schemaVersion: Int
    public var id: UUID
    public var rambleID: UUID?
    public var startedAt: Date
    public var lastCheckpointAt: Date
    public var activeSpeechDuration: TimeInterval
    public var pauseSpans: [PauseSpan]
    public var audioRelativePath: String?
    public var partialTranscript: String
    public var targetBundleIdentifier: String?
    public var status: Status

    public init(
        id: UUID = UUID(),
        rambleID: UUID? = nil,
        startedAt: Date,
        lastCheckpointAt: Date,
        activeSpeechDuration: TimeInterval,
        pauseSpans: [PauseSpan] = [],
        audioRelativePath: String? = nil,
        partialTranscript: String = "",
        targetBundleIdentifier: String? = nil,
        status: Status = .inProgress
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.rambleID = rambleID
        self.startedAt = startedAt
        self.lastCheckpointAt = lastCheckpointAt
        self.activeSpeechDuration = max(0, activeSpeechDuration)
        self.pauseSpans = pauseSpans
        self.audioRelativePath = audioRelativePath
        self.partialTranscript = partialTranscript
        self.targetBundleIdentifier = targetBundleIdentifier
        self.status = status
    }

    /// Neither words nor sound: nothing a person could get back from it.
    public var isEmpty: Bool {
        audioRelativePath == nil
            && partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try c.decode(UUID.self, forKey: .id)
        rambleID = try c.decodeIfPresent(UUID.self, forKey: .rambleID)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        lastCheckpointAt = try c.decodeIfPresent(Date.self, forKey: .lastCheckpointAt) ?? startedAt
        activeSpeechDuration = max(0, try c.decodeIfPresent(TimeInterval.self, forKey: .activeSpeechDuration) ?? 0)
        pauseSpans = try c.decodeIfPresent([PauseSpan].self, forKey: .pauseSpans) ?? []
        audioRelativePath = try c.decodeIfPresent(String.self, forKey: .audioRelativePath)
        partialTranscript = try c.decodeIfPresent(String.self, forKey: .partialTranscript) ?? ""
        targetBundleIdentifier = try c.decodeIfPresent(String.self, forKey: .targetBundleIdentifier)
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .inProgress
    }
}

/// Strictly local file-backed index of active and interrupted ramble drafts.
///
/// Uses `FileManager` (never `Data(contentsOf:)`) and marks the folder and file
/// excluded from cloud backups.
public struct CrashRecoveryDraftStore: Sendable {
    public let indexURL: URL

    // A second store can open the same index. Serialize the full read/change/
    // replace with cleanup so an earlier read cannot write erased words back.
    private static let writes = NSLock()

    public init(indexURL: URL) {
        self.indexURL = indexURL
    }

    public func loadAll() -> [CrashRecoveryDraft] {
        guard indexURL.isFileURL,
              let data = FileManager.default.contents(atPath: indexURL.path) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CrashRecoveryDraft].self, from: data)) ?? []
    }

    public func saveCheckpoint(_ draft: CrashRecoveryDraft) throws {
        Self.writes.lock()
        defer { Self.writes.unlock() }
        var drafts = loadAll()
        if let index = drafts.firstIndex(where: { $0.id == draft.id }) {
            drafts[index] = draft
        } else {
            drafts.append(draft)
        }
        drafts.sort { $0.lastCheckpointAt > $1.lastCheckpointAt }
        try persist(drafts)
    }

    public func markCleanFinish(id: UUID) throws {
        try remove(id: id)
    }

    public func markCanceledRecoverable(id: UUID, at now: Date) throws {
        Self.writes.lock()
        defer { Self.writes.unlock() }
        var drafts = loadAll()
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[index].status = .canceledRecoverable
        drafts[index].lastCheckpointAt = now
        drafts.sort { $0.lastCheckpointAt > $1.lastCheckpointAt }
        try persist(drafts)
    }

    /// Returns drafts interrupted by an unexpected exit (and optionally Esc-canceled
    /// recoverable drafts), excluding any sessions currently running in this process.
    public func pendingRecoveryDrafts(
        excludingActiveIDs: Set<UUID> = [],
        includeCanceled: Bool = false
    ) -> [CrashRecoveryDraft] {
        loadAll().filter { draft in
            guard !excludingActiveIDs.contains(draft.id) else { return false }
            switch draft.status {
            case .inProgress, .interrupted:
                return true
            case .canceledRecoverable:
                return includeCanceled
            case .recovered:
                return false
            }
        }
    }

    public func remove(id: UUID) throws {
        Self.writes.lock()
        defer { Self.writes.unlock() }
        var drafts = loadAll()
        let before = drafts.count
        drafts.removeAll { $0.id == id }
        guard drafts.count != before else { return }
        try persist(drafts)
    }

    /// At launch keep the last committed checkpoint available for recovery.
    public func removeAbandonedWrites() throws {
        try Self.writes.withLock { try LocalFile.removeAbandonedWrites(to: indexURL) }
    }

    /// Attempt both removals even if one fails. Either failure must reach Settings.
    /// - Parameter open: the take that is still being said keeps its draft: a crash
    ///   before the next checkpoint must not cost its words.
    public func removeAll(except open: UUID? = nil) throws {
        guard indexURL.isFileURL else { throw LocalFile.Failure.notAFileURL(indexURL.scheme ?? "no scheme") }
        try Self.writes.withLock {
            var failure: Error?
            if FileManager.default.fileExists(atPath: indexURL.path) {
                do {
                    let kept = open == nil ? [] : loadAll().filter { $0.id == open }
                    if kept.isEmpty { try FileManager.default.removeItem(at: indexURL) } else { try persist(kept) }
                } catch { failure = error }
            }
            try LocalFile.removeAbandonedWrites(to: indexURL)
            if let failure { throw failure }
        }
    }

    /// Drafts with nothing in them, left by takes that ended without words.
    public func removeEmpty() throws {
        Self.writes.lock()
        defer { Self.writes.unlock() }
        let drafts = loadAll()
        let kept = drafts.filter { !$0.isEmpty }
        guard kept.count != drafts.count else { return }
        try persist(kept)
    }

    public func prune(olderThan cutoff: Date) throws {
        Self.writes.lock()
        defer { Self.writes.unlock() }
        var drafts = loadAll()
        let before = drafts.count
        drafts.removeAll { $0.lastCheckpointAt < cutoff }
        guard drafts.count != before else { return }
        try persist(drafts)
    }

    private func persist(_ drafts: [CrashRecoveryDraft]) throws {
        guard indexURL.isFileURL else {
            throw LocalFile.Failure.notAFileURL(indexURL.scheme ?? "no scheme")
        }
        let folder = indexURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(drafts), to: indexURL)
    }
}
