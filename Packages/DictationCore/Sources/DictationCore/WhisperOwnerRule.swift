import Foundation

/// Answer from the three-microphone whisper owner judge (`ore_whisper_owner_judge`).
public struct WhisperOwnerAnswer: Sendable, Equatable {
    /// True when the judge says this whisper belongs to the owner.
    public let lands: Bool
    /// Confidence score in 0...1.
    public let score: Float
    /// True when this take is ordinary speech, not a whisper: today's way decides.
    public let spoken: Bool
    /// Confidence score for `spoken`.
    public let spokenScore: Float
    /// Which sound won (`ORE_WHISPER_SOUND_...`).
    public let clearestKind: Int
    /// Clearest 16 kHz mono sound, already raised to normal take loudness.
    public let clearest: [Float]

    public init(
        lands: Bool,
        score: Float = 0,
        spoken: Bool = false,
        spokenScore: Float = 0,
        clearestKind: Int = 0,
        clearest: [Float] = []
    ) {
        self.lands = lands
        self.score = score
        self.spoken = spoken
        self.spokenScore = spokenScore
        self.clearestKind = clearestKind
        self.clearest = clearest
    }

    /// Clearest 16 kHz audio when non-empty and all samples are finite; `nil` otherwise.
    public var usableClearest: [Float]? {
        guard !clearest.isEmpty, clearest.allSatisfy(\.isFinite) else { return nil }
        return clearest
    }
}

/// Raw 48 kHz three-microphone audio of one take, kept only in memory up to 30 s.
/// Never written to disk. Freed at once after the judge answers, on cancel, on
/// "Delete all", or on "Delete my voice".
public final class WhisperOwnerRawAudio: @unchecked Sendable {
    public static let sampleRate = 48_000
    public static let channelCount = 3
    public static let maxSeconds: Double = 30.0
    public static let maxFrames = Int(maxSeconds) * sampleRate

    private let lock = NSLock()
    private var channels: [[Float]]?
    public let isQuietRoom: Bool

    public init?(
        channels: [[Float]],
        sampleRate: Int = WhisperOwnerRawAudio.sampleRate,
        isQuietRoom: Bool = false
    ) {
        guard sampleRate == Self.sampleRate,
              channels.count == Self.channelCount,
              let frames = channels.first?.count,
              frames > 0,
              frames <= Self.maxFrames,
              channels.allSatisfy({ $0.count == frames }) else {
            return nil
        }
        self.channels = channels
        self.isQuietRoom = isQuietRoom
    }

    /// Number of 48 kHz frames still retained per channel, or 0 once taken/freed.
    public var frameCount: Int {
        lock.withLock { channels?.first?.count ?? 0 }
    }

    /// True once the raw audio has been taken or discarded.
    public var isEmpty: Bool {
        lock.withLock { channels == nil }
    }

    /// Moves the three raw 48 kHz channels out and frees them here at once.
    public func take() -> [[Float]]? {
        lock.withLock {
            defer { channels = nil }
            return channels
        }
    }

    /// Frees the raw channels immediately without using them.
    public func discard() {
        lock.withLock { channels = nil }
    }
}

/// Thread-safe one-way stop flag passed into a running whisper judge so cancel,
/// timeout, "Delete all", or "Delete my voice" stops C work right away.
public final class WhisperOwnerStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    public init() {}

    public var isStopped: Bool {
        lock.withLock { stopped }
    }

    public func stop() {
        lock.withLock { stopped = true }
    }
}

/// Boundary for the three-microphone whisper owner judge.
/// Implemented in `LocalASR` (`OreWhisperOwner.swift`) so `DictationCore`
/// never imports `ORE`.
public protocol WhisperOwnerJudging: Sendable {
    /// True only when `whisper-owner.bin` loaded and a place has been learned.
    var isReady: Bool { get }

    /// Evaluates raw 48 kHz three-channel audio. Returns `nil` on failure,
    /// abort, missing model, or missing learned place.
    func judge(
        raw48: [[Float]],
        shouldStop: @escaping @Sendable () -> Bool
    ) async -> WhisperOwnerAnswer?
}

/// Per-take source supplied by the app layer or tests for `WhisperOwnerRule`.
public struct WhisperOwnerSource: Sendable {
    public let judge: any WhisperOwnerJudging
    public let timeout: Duration
    public let microphoneChanged: Bool
    public let usualVoiceProvenOnActiveMic: Bool
    public let isOwnerValid: @MainActor @Sendable () -> Bool

    public init(
        judge: any WhisperOwnerJudging,
        timeout: Duration = WhisperOwnerRule.judgeTimeout,
        microphoneChanged: Bool = false,
        usualVoiceProvenOnActiveMic: Bool = true,
        isOwnerValid: @escaping @MainActor @Sendable () -> Bool = { true }
    ) {
        self.judge = judge
        self.timeout = timeout
        self.microphoneChanged = microphoneChanged
        self.usualVoiceProvenOnActiveMic = usualVoiceProvenOnActiveMic
        self.isOwnerValid = isOwnerValid
    }
}

/// Pure policy for the three-microphone whisper owner rule.
///
/// Decides when a take may be a whisper, when to ask the judge, how the judge's
/// answer steers pasting or holding, and when a finished spoken take may teach
/// the owner's place (`ore_place_add`).
public enum WhisperOwnerRule {
    /// Maximum wait after key release for the whisper owner judge.
    public static let judgeTimeout: Duration = .milliseconds(400)
    /// Maximum take length (in seconds) kept in memory and eligible for the judge.
    public static let maxTakeSeconds: Double = WhisperOwnerRawAudio.maxSeconds
    /// Maximum 48 kHz frames per channel eligible for the judge.
    public static let maxFrames48k: Int = WhisperOwnerRawAudio.maxFrames

    /// How the whisper owner judge steers one take.
    public enum Outcome: Sendable, Equatable {
        /// Today's rules decide unchanged.
        case today
        /// Owner's whisper: read from `clearest` (falling back to today's text if empty)
        /// and paste without a click. Beats today's "others only" finding.
        case pasteFromClearest
        /// Not the owner's whisper: keep today's text (or the reading of `clearest` if
        /// today's text is empty) and hold for 1-click review as `.unverifiedWhisper`.
        case holdUnverifiedWhisper
    }

    /// Pure inputs to `WhisperOwnerRule.decide`.
    public struct DecisionInput: Sendable, Equatable {
        public let answer: WhisperOwnerAnswer?
        public let isVoiceLockActive: Bool
        public let acceptedFromCamera: Bool
        public let isOwnerValid: Bool
        public let isTakeDeleted: Bool
        public let microphoneChanged: Bool
        public let usualVoiceProvenOnActiveMic: Bool

        public init(
            answer: WhisperOwnerAnswer?,
            isVoiceLockActive: Bool = true,
            acceptedFromCamera: Bool = false,
            isOwnerValid: Bool = true,
            isTakeDeleted: Bool = false,
            microphoneChanged: Bool = false,
            usualVoiceProvenOnActiveMic: Bool = true
        ) {
            self.answer = answer
            self.isVoiceLockActive = isVoiceLockActive
            self.acceptedFromCamera = acceptedFromCamera
            self.isOwnerValid = isOwnerValid
            self.isTakeDeleted = isTakeDeleted
            self.microphoneChanged = microphoneChanged
            self.usualVoiceProvenOnActiveMic = usualVoiceProvenOnActiveMic
        }
    }

    /// True when today's signs say a take may be a whisper.
    public static func mayBeWhisper(
        isWhisperModeActive: Bool,
        isWhisperAudio: Bool,
        firstReadingEmptyWithVoiceLock: Bool
    ) -> Bool {
        isWhisperModeActive || isWhisperAudio || firstReadingEmptyWithVoiceLock
    }

    /// True when the judge should be asked once for this take.
    public static func shouldAskJudge(
        isEnabled: Bool,
        isBuiltInMicrophone: Bool,
        isVoiceLockActive: Bool,
        hasTaughtWhisper: Bool,
        hasLearnedPlace: Bool,
        acceptedFromCamera: Bool,
        isOwnerValid: Bool,
        isTakeDeleted: Bool,
        microphoneChanged: Bool,
        usualVoiceProvenOnActiveMic: Bool,
        raw48FrameCount: Int?,
        mayBeWhisper: Bool
    ) -> Bool {
        let unprovenChangedMic = microphoneChanged && !usualVoiceProvenOnActiveMic
        guard isEnabled,
              isBuiltInMicrophone,
              isVoiceLockActive,
              hasTaughtWhisper,
              hasLearnedPlace,
              !acceptedFromCamera,
              isOwnerValid,
              !isTakeDeleted,
              !unprovenChangedMic,
              mayBeWhisper,
              let frames = raw48FrameCount,
              frames > 0,
              frames <= maxFrames48k else {
            return false
        }
        return true
    }

    /// Applies the whisper owner rule to a judge answer while preserving today's
    /// authority for camera acceptance, revoked owner, changed microphone,
    /// Voice Lock off, "Delete all", and `spoken` answers.
    public static func decide(_ input: DecisionInput) -> Outcome {
        let unprovenChangedMic = input.microphoneChanged && !input.usualVoiceProvenOnActiveMic
        guard input.isVoiceLockActive,
              !input.acceptedFromCamera,
              input.isOwnerValid,
              !input.isTakeDeleted,
              !unprovenChangedMic,
              let answer = input.answer,
              !answer.spoken else {
            return .today
        }
        return answer.lands ? .pasteFromClearest : .holdUnverifiedWhisper
    }

    /// True when a finished spoken take may teach the owner's place (`ore_place_add`).
    /// Mirrors the exact gates of `quietThreeMicDirection`, plus not whispered.
    public static func shouldLearnPlace(
        isEnabled: Bool,
        usedSpeakerConditioning: Bool,
        hasText: Bool,
        primaryIntact: Bool,
        suppressedByVoiceLock: Bool,
        usedCleanedReading: Bool,
        isBuiltInMicrophone: Bool,
        isVerifiedSoloOwner: Bool,
        isQuietRoom: Bool,
        isWhispered: Bool,
        isTakeDeleted: Bool
    ) -> Bool {
        isEnabled
            && usedSpeakerConditioning
            && hasText
            && primaryIntact
            && !suppressedByVoiceLock
            && !usedCleanedReading
            && isBuiltInMicrophone
            && isVerifiedSoloOwner
            && isQuietRoom
            && !isWhispered
            && !isTakeDeleted
    }
}
