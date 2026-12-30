import Foundation

/// One downloadable helper file set: for "Only my voice", for "Read my lips",
/// or a second model for a language the person speaks.
///
/// Every item is optional and installed atomically: while any item is missing,
/// dictation continues unchanged with the main speech model.
public enum VoiceBundleItem: String, CaseIterable, Identifiable, Sendable, Hashable, Codable {
    /// Target-speaker voice cleaner (`wesep-cleaner-8bit.bin`, ~31 MB).
    case cleaner
    /// English helper with its Voice Lock sidecar (~971 MB + ~23 MB = ~994 MB).
    case englishHelper
    /// Russian helper with its Voice Lock file (~855 MB + ~12 MB = ~867 MB).
    case russianHelper
    /// Another helper for Russian, an experiment: TheWhisper (~886 MB), which has no
    /// Voice Lock file. It never works beside `russianHelper`, only instead of it.
    case otherRussianHelper
    /// Camera lip-reading hints, adaptation form, and sync weights (~12 MB).
    case lips
    /// What "Read my lips" reads a whisper with: FLARE (`lips.gguf`, ~430 MB).
    case lipReader
    /// What lets the English helper see the lips while it listens (`sees.ormouth`, ~12 MB).
    /// It fits that one lip reader and that one English helper, and comes behind them
    /// (`SeeingLayersRule`).
    case seeingLayers

    public var id: Self { self }

    /// Language this helper serves, or `nil` when it serves every language.
    public var language: SecondEar.Language? {
        switch self {
        case .englishHelper: .english
        case .russianHelper, .otherRussianHelper: .russian
        case .cleaner, .lips, .lipReader, .seeingLayers: nil
        }
    }

    /// The model for `language`.
    public init(_ language: SecondEar.Language) {
        self = switch language {
        case .english: .englishHelper
        case .russian: .russianHelper
        }
    }

    /// Whether this item needs Apple silicon with at least 16 GB of memory. The
    /// lip reader only takes part beside the English model, and so do the layers for both.
    public var requiresLanguageHelperHardware: Bool {
        language != nil || self == .lipReader || self == .seeingLayers
    }

    /// Whether an Intel Mac is not offered this item. There the sound cleaner
    /// runs on the processor, and nobody has timed it: a dictation could wait
    /// for it and still be written without it.
    public var requiresAppleSilicon: Bool {
        self == .cleaner || requiresLanguageHelperHardware
    }
}

/// Old per-feature defaults read once from storage so upgrading never silently
/// flips a choice a person already made.
public struct VoiceLegacySettings: Sendable, Equatable {
    public let voiceLockEnabled: Bool
    public let cleansOtherVoices: Bool
    public let checksWordsTwice: Bool
    public let secondEarWritesEnglish: Bool
    public let readsMyLips: Bool
    public let learnsYourLips: Bool
    public let threeMicrophones: Bool

    public init(
        storedVoiceLock: Bool? = nil,
        storedCleansOtherVoices: Bool? = nil,
        storedChecksWordsTwice: Bool? = nil,
        storedSecondEarWritesEnglish: Bool? = nil,
        storedLipReadingEnabled: Bool? = nil,
        storedLearnsYourLips: Bool? = nil,
        storedThreeMicrophones: Bool? = nil
    ) {
        let lipsOn = storedLipReadingEnabled ?? false
        self.voiceLockEnabled = storedVoiceLock ?? false
        self.cleansOtherVoices = storedCleansOtherVoices ?? true
        self.checksWordsTwice = storedChecksWordsTwice ?? true
        self.secondEarWritesEnglish = storedSecondEarWritesEnglish ?? true
        self.readsMyLips = lipsOn
        self.learnsYourLips = LearnLipsPolicy.effectiveSwitchValue(
            cameraSwitchOn: lipsOn,
            userPreference: storedLearnsYourLips
        )
        self.threeMicrophones = storedThreeMicrophones ?? ThreeMicSettings.defaultEnabled
    }
}

/// Which files the person's choices "Only me" and "Read my lips" ask for.
///
/// The models for a language are not among them: each has a switch of its own,
/// and nobody is told that one is missing.
public struct VoiceBundlePlan: Sendable, Equatable {
    /// Ordered list of items wanted right now (never duplicates).
    public let wanted: [VoiceBundleItem]

    public init(onlyMyVoice: Bool, readsMyLips: Bool, cleansOtherVoicesAllowed: Bool = true) {
        var items: [VoiceBundleItem] = []
        if onlyMyVoice, cleansOtherVoicesAllowed {
            items.append(.cleaner)
        }
        if readsMyLips {
            items.append(.lipReader)
        }
        self.wanted = items
    }

    public init(settings: VoiceLegacySettings, knowsVoice: Bool) {
        self.init(
            onlyMyVoice: settings.voiceLockEnabled && knowsVoice,
            readsMyLips: settings.readsMyLips,
            cleansOtherVoicesAllowed: settings.cleansOtherVoices
        )
    }

    public var isEmpty: Bool { wanted.isEmpty }

    private init(wanted: [VoiceBundleItem]) { self.wanted = wanted }

    /// Leaves out what this Mac doesn't have and nobody can download yet, so
    /// that no row names a file without a way to get it, and none takes the
    /// button for the others away. The row of the lips says by itself that
    /// their reader is missing.
    public func obtainable(
        states: [VoiceBundleItem: VoiceBundleItemState], canDownload: [VoiceBundleItem: Bool]
    ) -> VoiceBundlePlan {
        VoiceBundlePlan(wanted: wanted.filter { $0.isObtainable(states: states, canDownload: canDownload) })
    }
}

extension VoiceBundleItem {
    /// Whether something of it is on this Mac, or it has a public address.
    public func isObtainable(
        states: [VoiceBundleItem: VoiceBundleItemState], canDownload: [VoiceBundleItem: Bool]
    ) -> Bool {
        canDownload[self] == true || (states[self] ?? .notInstalled) != .notInstalled
    }
}

/// When the layers come that let the English model see the lips.
///
/// They follow "Read my lips" by themselves and in silence: no plan wants them, so no row
/// says that they are missing or that they failed. Without them the lips are read as before.
public enum SeeingLayersRule {
    /// The two models that they fit. Beside one of them alone they do nothing.
    public static let models: [VoiceBundleItem] = [.lipReader, .englishHelper]

    /// Whether the click that turns the lips on brings them along, now or behind the models.
    /// - Parameter here: What is on this Mac, whole and checked.
    public static func comeAlong(here: Set<VoiceBundleItem>, canDownload: [VoiceBundleItem: Bool]) -> Bool {
        canDownload[.seeingLayers] == true && !here.contains(.seeingLayers)
            && models.allSatisfy { here.contains($0) || canDownload[$0] == true }
    }

    /// Whether they may be fetched now: the lips are on, and both models are here.
    public static func isTheirTurn(
        in plan: VoiceBundlePlan, here: Set<VoiceBundleItem>, canDownload: [VoiceBundleItem: Bool]
    ) -> Bool {
        plan.wanted.contains(.lipReader) && here.isSuperset(of: models) && comeAlong(here: here, canDownload: canDownload)
    }
}

/// Pure, platform-independent install state for one `VoiceBundleItem`.
public enum VoiceBundleItemState: Sendable, Equatable {
    case notInstalled
    case downloading(receivedBytes: Int64, totalBytes: Int64)
    case verifying
    /// `isManagedDownload`: installed through Ramble's download store (and
    /// therefore removable and re-downloadable), rather than placed by hand.
    case ready(isManagedDownload: Bool)
    case repairRequired(String)
    case failed(String)
    case deleting

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isManagedReady: Bool {
        if case .ready(true) = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .deleting: true
        case .notInstalled, .ready, .repairRequired, .failed: false
        }
    }

    public var isFailure: Bool {
        switch self {
        case .failed, .repairRequired: true
        case .notInstalled, .downloading, .verifying, .ready, .deleting: false
        }
    }
}

/// One combined status across all helper files for the quiet row and the
/// single-click download button.
public struct VoiceBundleSummary: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Nothing is wanted and nothing is installed or running.
        case idle
        /// Every wanted helper file is verified and ready.
        case ready
        /// One or more wanted files are missing; dictation keeps working.
        case missing(megabytes: Int, canDownload: Bool)
        /// One-click bundle download in progress across all missing items.
        case downloading(receivedBytes: Int64, totalBytes: Int64)
        /// Verifying downloaded checksums before promoting files.
        case verifying
        /// Download or verification failed; nothing half-installed was kept.
        case failed(reason: String, canRetry: Bool)
        /// Removing downloaded helper files.
        case deleting
    }

    public let wanted: [VoiceBundleItem]
    public let missingItems: [VoiceBundleItem]
    public let missingBytes: Int64
    public let downloadableMissingItems: [VoiceBundleItem]
    public let removableItems: [VoiceBundleItem]
    /// Whether some of the removable ones work. The others only take up room:
    /// they are damaged, or left over from another version of Ramble.
    public let someRemovableWorks: Bool
    /// Whether all of the removable ones could be downloaded again.
    public let removableComesBack: Bool
    public let removableBytes: Int64
    public let phase: Phase

    public var missingMegabytes: Int {
        Self.megabytes(missingBytes)
    }

    public var removableMegabytes: Int {
        Self.megabytes(removableBytes)
    }

    public var canDownloadMissing: Bool {
        !missingItems.isEmpty && downloadableMissingItems.count == missingItems.count
    }

    /// Whether any quiet status row should appear on the Voice page or Settings.
    public var showsQuietRow: Bool {
        switch phase {
        case .idle, .ready: false
        case .missing, .downloading, .verifying, .failed, .deleting: true
        }
    }

    /// Whether Settings -> Speech model should show the extra files row (either
    /// because files are wanted, active, failed, or removable on disk).
    public var showsInModelsList: Bool {
        showsQuietRow || !removableItems.isEmpty || !wanted.isEmpty
    }

    public var progress: Double? {
        switch phase {
        case let .downloading(received, total) where total > 0:
            return min(1, max(0, Double(received) / Double(total)))
        default:
            return nil
        }
    }

    /// Free disk space needed before starting a batch download of `totalBytes`
    /// (matches `ModelStore`'s 1.2x staging headroom).
    public static func preflightRequiredBytes(for totalBytes: Int64) -> Int64 {
        guard totalBytes > 0 else { return 0 }
        return Int64(Double(totalBytes) * 1.2)
    }

    /// Bytes rounded to Finder-style decimal megabytes, matching `ModelStatus`.
    public static func megabytes(_ bytes: Int64) -> Int {
        guard bytes > 0 else { return 0 }
        return max(1, Int((bytes + 500_000) / 1_000_000))
    }

    /// Builds one summary from the wanted plan and current per-item states.
    ///
    /// - Parameters:
    ///   - activeBatchProgress: When a one-click batch download is running,
    ///     provides aggregate `(receivedBytes, totalBytes)` across all items
    ///     in that batch so the progress bar moves smoothly from 0% to 100%.
    ///   - batchFailure: When the latest batch failed before touching individual
    ///     stores (for example, insufficient disk space), surfaces that error.
    public static func evaluate(
        plan: VoiceBundlePlan,
        states: [VoiceBundleItem: VoiceBundleItemState],
        byteCounts: [VoiceBundleItem: Int64],
        canDownload: [VoiceBundleItem: Bool],
        activeBatchProgress: (receivedBytes: Int64, totalBytes: Int64)? = nil,
        isBatchVerifying: Bool = false,
        isBatchDeleting: Bool = false,
        removalFailure: String? = nil,
        batchFailure: String? = nil,
        leftovers: Set<VoiceBundleItem> = []
    ) -> VoiceBundleSummary {
        let wanted = plan.wanted
        let missing = wanted.filter { !(states[$0]?.isReady ?? false) }
        let missingBytes = missing.reduce(Int64(0)) { $0 + max(0, byteCounts[$1] ?? 0) }
        let downloadableMissing = missing.filter { canDownload[$0] == true }

        let removable = VoiceBundleItem.allCases.filter { item in
            switch states[item] {
            case .ready(true): return true
            case .repairRequired where canDownload[item] == true: return true
            default: return leftovers.contains(item)
            }
        }
        let removableBytes = removable.reduce(Int64(0)) { $0 + max(0, byteCounts[$1] ?? 0) }

        let phase: Phase
        if isBatchDeleting || VoiceBundleItem.allCases.contains(where: { states[$0] == .deleting }) {
            phase = .deleting
        } else if let removalFailure {
            phase = .failed(reason: removalFailure, canRetry: false)
        } else if let progress = activeBatchProgress {
            phase = .downloading(receivedBytes: progress.receivedBytes, totalBytes: progress.totalBytes)
        } else if isBatchVerifying || VoiceBundleItem.allCases.contains(where: { states[$0] == .verifying }) {
            phase = .verifying
        } else if let activeDownload = Self.aggregateDownloading(states: states) {
            phase = .downloading(receivedBytes: activeDownload.received, totalBytes: activeDownload.total)
        } else if let batchFailure, !missing.isEmpty {
            let canRetry = !missing.isEmpty && downloadableMissing.count == missing.count
            phase = .failed(reason: batchFailure, canRetry: canRetry)
        } else if let failure = Self.firstFailure(in: wanted, states: states) {
            let canRetry = !missing.isEmpty && downloadableMissing.count == missing.count
            phase = .failed(reason: failure, canRetry: canRetry)
        } else if !missing.isEmpty {
            let canFetch = downloadableMissing.count == missing.count
            phase = .missing(megabytes: Self.megabytes(missingBytes), canDownload: canFetch)
        } else if !wanted.isEmpty {
            phase = .ready
        } else {
            phase = .idle
        }

        return VoiceBundleSummary(
            wanted: wanted,
            missingItems: missing,
            missingBytes: missingBytes,
            downloadableMissingItems: downloadableMissing,
            removableItems: removable,
            someRemovableWorks: !removable.allSatisfy(leftovers.contains),
            removableComesBack: removable.allSatisfy { canDownload[$0] == true },
            removableBytes: removableBytes,
            phase: phase
        )
    }

    private static func aggregateDownloading(
        states: [VoiceBundleItem: VoiceBundleItemState]
    ) -> (received: Int64, total: Int64)? {
        var found = false
        var received: Int64 = 0
        var total: Int64 = 0
        for item in VoiceBundleItem.allCases {
            if case let .downloading(r, t) = states[item] {
                found = true
                received += max(0, r)
                total += max(0, t)
            }
        }
        return found ? (received, total) : nil
    }

    private static func firstFailure(
        in items: [VoiceBundleItem],
        states: [VoiceBundleItem: VoiceBundleItemState]
    ) -> String? {
        for item in items {
            switch states[item] {
            case let .failed(reason): return reason
            case let .repairRequired(reason): return reason
            default: continue
            }
        }
        return nil
    }
}
