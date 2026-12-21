import Foundation

/// Verifiable audit summary of disk persistence while Ghost Mode is evaluated.
public struct PersistenceAuditStatus: Sendable, Equatable {
    public let isGhostModeActive: Bool
    public let historyWritesAllowed: Bool
    public let markdownVaultWritesAllowed: Bool
    public let statsWritesAllowed: Bool
    public let crashDraftWritesAllowed: Bool
    public let spotlightIndexingAllowed: Bool
    public let persistedBytesDuringSession: Int

    public init(
        isGhostModeActive: Bool,
        historyWritesAllowed: Bool,
        markdownVaultWritesAllowed: Bool,
        statsWritesAllowed: Bool,
        crashDraftWritesAllowed: Bool,
        spotlightIndexingAllowed: Bool,
        persistedBytesDuringSession: Int
    ) {
        self.isGhostModeActive = isGhostModeActive
        self.historyWritesAllowed = historyWritesAllowed
        self.markdownVaultWritesAllowed = markdownVaultWritesAllowed
        self.statsWritesAllowed = statsWritesAllowed
        self.crashDraftWritesAllowed = crashDraftWritesAllowed
        self.spotlightIndexingAllowed = spotlightIndexingAllowed
        self.persistedBytesDuringSession = max(0, persistedBytesDuringSession)
    }

    /// True only when Ghost Mode is enabled, every persistence gate is closed,
    /// and zero bytes reached disk during the session.
    public var isZeroTraceVerified: Bool {
        isGhostModeActive
            && !historyWritesAllowed
            && !markdownVaultWritesAllowed
            && !statsWritesAllowed
            && !crashDraftWritesAllowed
            && !spotlightIndexingAllowed
            && persistedBytesDuringSession == 0
    }
}

/// RAM-only zero-trace flag gating history, markdown vault, crash-recovery
/// drafts, Spotlight indexing, and numeric stats disk writes.
public struct GhostModePolicy: Codable, Sendable, Equatable {
    public enum WriteTarget: String, Sendable, Equatable, CaseIterable {
        case history
        case markdownVault
        case stats
        case crashRecoveryDraft
        case spotlight
    }

    public var isEnabled: Bool

    public static let inactive = GhostModePolicy(isEnabled: false)
    public static let active = GhostModePolicy(isEnabled: true)

    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    public var allowsHistoryStoreWrite: Bool { !isEnabled }
    public var allowsMarkdownVaultWrite: Bool { !isEnabled }
    public var allowsStatsStoreWrite: Bool { !isEnabled }
    public var allowsCrashRecoveryDraftWrite: Bool { !isEnabled }
    public var allowsSpotlightIndexing: Bool { !isEnabled }
    public var allowsAnyDiskPersistence: Bool { !isEnabled }

    public func allowsWrite(to target: WriteTarget) -> Bool {
        switch target {
        case .history:
            return allowsHistoryStoreWrite
        case .markdownVault:
            return allowsMarkdownVaultWrite
        case .stats:
            return allowsStatsStoreWrite
        case .crashRecoveryDraft:
            return allowsCrashRecoveryDraftWrite
        case .spotlight:
            return allowsSpotlightIndexing
        }
    }

    public func auditStatus(persistedBytesDuringSession: Int = 0) -> PersistenceAuditStatus {
        PersistenceAuditStatus(
            isGhostModeActive: isEnabled,
            historyWritesAllowed: allowsHistoryStoreWrite,
            markdownVaultWritesAllowed: allowsMarkdownVaultWrite,
            statsWritesAllowed: allowsStatsStoreWrite,
            crashDraftWritesAllowed: allowsCrashRecoveryDraftWrite,
            spotlightIndexingAllowed: allowsSpotlightIndexing,
            persistedBytesDuringSession: persistedBytesDuringSession
        )
    }
}
