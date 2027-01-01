import Foundation

/// Pure policy deciding when Ramble quietly offers the optional Russian speech
/// model on Home after ordinary Russian dictations.
///
/// Rules:
/// - Offered once after `requiredDictations` (3) Russian dictations on a Mac
///   that can run and download the model (Apple silicon, >= 16 GB RAM).
/// - Never offered while dictating or recording, while another offer is active
///   on Home, or within `minimumInterval` (24 hours) of any other offer.
/// - Never offered if the model is already installed (downloaded or placed by
///   hand), on its way (queued, downloading, verifying, removing), damaged, or
///   failed.
/// - Never offered if the models volume is short of free disk space (requires
///   strictly more than `minimumFreeBytes(forModelBytes:)` free).
/// - Respects "Not now" permanently (`betterRussian.notNowCount >= 1`) and
///   never repeats once seen (`betterRussian.shownCount >= 1`).
public enum RussianModelOfferPolicy {
    /// Russian dictations required before offering the Russian model.
    public static let requiredDictations = 3
    /// Fewest Russian letters needed for a take to count as Russian speech.
    public static let minimumRussianLetters = 4
    /// Extra free disk space kept beyond the download itself (1 GB).
    public static let freeSpaceHeadroomBytes: Int64 = 1_000_000_000
    /// Minimum time between any two Home offers (24 hours).
    public static let minimumInterval: TimeInterval = VoiceOfferPolicy.minimumInterval
    /// Offered at most once from ordinary Russian dictations.
    public static let maxOffers = 1
    /// One "Not now" permanently suppresses future Russian model offers.
    public static let maxNotNowDismissals = 1

    public enum ModelStatus: Sendable, Equatable {
        case notInstalled
        case onItsWay
        case installed
        case failedOrDamaged

        public init(
            itemState: VoiceBundleItemState,
            isQueued: Bool = false,
            isReadyInEngine: Bool = false,
            hasProblem: Bool = false
        ) {
            if isReadyInEngine || itemState.isReady {
                self = .installed
            } else if isQueued || itemState.isBusy {
                self = .onItsWay
            } else if itemState.isFailure || hasProblem {
                self = .failedOrDamaged
            } else {
                self = .notInstalled
            }
        }
    }

    public struct Context: Sendable, Equatable {
        public var isRussianTake: Bool
        public var canRunModel: Bool
        public var modelStatus: ModelStatus
        public var availableDiskBytes: Int64?
        public var modelBytes: Int64
        public var isRecording: Bool
        public var hasActiveOffer: Bool

        public init(
            isRussianTake: Bool = true,
            canRunModel: Bool = true,
            modelStatus: ModelStatus = .notInstalled,
            availableDiskBytes: Int64? = 10_000_000_000,
            modelBytes: Int64 = 866_813_760,
            isRecording: Bool = false,
            hasActiveOffer: Bool = false
        ) {
            self.isRussianTake = isRussianTake
            self.canRunModel = canRunModel
            self.modelStatus = modelStatus
            self.availableDiskBytes = availableDiskBytes
            self.modelBytes = modelBytes
            self.isRecording = isRecording
            self.hasActiveOffer = hasActiveOffer
        }
    }

    public enum SuppressionReason: String, Sendable, Equatable {
        case notRussian
        case recording
        case anotherOfferActive
        case alreadyInstalled
        case onItsWay
        case failedOrDamaged
        case unsupportedMac
        case dismissed
        case alreadyOffered
        case rateLimitedToday
        case tooFewRussianDictations
        case notEnoughDiskSpace
    }

    public enum Decision: Sendable, Equatable {
        case offer
        case suppress(SuppressionReason)
    }

    /// True when `text` is clearly Russian rather than English, Ukrainian,
    /// Bulgarian, another Cyrillic language, or a very short interjection.
    public static func isRussianDictation(_ text: String) -> Bool {
        guard SecondEar.language(of: text, isEnglish: { _ in false }) == .russian else { return false }
        var russianLetters = 0
        var totalLetters = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            totalLetters += 1
            if CyrillicLanguage.isRussianLetter(scalar) { russianLetters += 1 }
        }
        return russianLetters >= minimumRussianLetters && russianLetters * 2 >= totalLetters
    }

    /// Minimum free bytes required before suggesting a download of `modelBytes`.
    /// Exceeds `VoiceBundleSummary.preflightRequiredBytes` and keeps at least
    /// `freeSpaceHeadroomBytes` free beyond the model itself.
    public static func minimumFreeBytes(forModelBytes modelBytes: Int64) -> Int64 {
        guard modelBytes > 0 else { return 0 }
        return max(
            VoiceBundleSummary.preflightRequiredBytes(for: modelBytes),
            modelBytes + freeSpaceHeadroomBytes
        )
    }

    /// True when free disk space is known and strictly exceeds the required room.
    public static func hasEnoughDiskSpace(availableBytes: Int64?, modelBytes: Int64) -> Bool {
        guard modelBytes > 0, let availableBytes else { return false }
        return availableBytes > minimumFreeBytes(forModelBytes: modelBytes)
    }

    /// Records one completed Russian dictation when the person could still be
    /// offered the Russian model. Capped at `requiredDictations` so no unbounded
    /// usage count is stored.
    public static func recordRussianDictation(
        text: String,
        canRunModel: Bool,
        modelStatus: ModelStatus,
        state: inout VoiceOfferState
    ) {
        guard canRunModel,
              modelStatus == .notInstalled,
              state.betterRussian.shownCount < maxOffers,
              state.betterRussian.notNowCount < maxNotNowDismissals,
              isRussianDictation(text)
        else { return }
        state.recordRussianDictation(cap: requiredDictations)
    }

    /// Fast preflight check before querying free disk space off the main actor.
    public static func isEligibleBeforeDiskCheck(
        context: Context,
        state: VoiceOfferState,
        now: Date
    ) -> Bool {
        preDiskSuppression(context: context, state: state, now: now) == nil
    }

    /// Pure decision without mutating `state`.
    public static func decide(
        context: Context,
        state: VoiceOfferState,
        now: Date
    ) -> Decision {
        if let suppression = preDiskSuppression(context: context, state: state, now: now) {
            return .suppress(suppression)
        }
        guard hasEnoughDiskSpace(availableBytes: context.availableDiskBytes, modelBytes: context.modelBytes) else {
            return .suppress(.notEnoughDiskSpace)
        }
        return .offer
    }

    private static func preDiskSuppression(
        context: Context,
        state: VoiceOfferState,
        now: Date
    ) -> SuppressionReason? {
        guard context.isRussianTake else { return .notRussian }
        guard !context.isRecording else { return .recording }
        guard !context.hasActiveOffer else { return .anotherOfferActive }
        switch context.modelStatus {
        case .installed: return .alreadyInstalled
        case .onItsWay: return .onItsWay
        case .failedOrDamaged: return .failedOrDamaged
        case .notInstalled: break
        }
        guard context.canRunModel else { return .unsupportedMac }
        if state.betterRussian.notNowCount >= maxNotNowDismissals { return .dismissed }
        if state.betterRussian.shownCount >= maxOffers { return .alreadyOffered }
        if let lastShown = state.lastShownAt, now.timeIntervalSince(lastShown) < minimumInterval {
            return .rateLimitedToday
        }
        guard state.russianDictations >= requiredDictations else { return .tooFewRussianDictations }
        return nil
    }
}
