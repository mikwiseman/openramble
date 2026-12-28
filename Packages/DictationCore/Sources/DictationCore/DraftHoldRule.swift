import Foundation

/// Why the unified hold-for-review rule kept a recognized dictation as a
/// reviewable local draft instead of auto-pasting or silently erasing it.
///
/// Mirrors `ramble_core::draft_hold::DraftHoldReason` bit-for-bit.
public enum DraftHoldReason: String, Codable, Sendable, Equatable, CaseIterable {
    /// Speaker similarity is below the bystander floor (`< 0.28`) or an
    /// explicit bystander check (`OthersOnly` / paired silence) fired.
    case bystanderSuspect
    /// Normal-length take fell in the uncertain band `[0.28, 0.38)`.
    case borderlineSimilarity
    /// Short take (`< 5` words or `< 1.5 s` voiced) did not reach the short
    /// confirmation floor (`0.50`).
    case shortUtteranceUncertain
    /// Whisper mode or whispered acoustics lacked independent non-whisper
    /// confirmation (accepted camera or strong spoken-anchor match `>= 0.50`).
    case unverifiedWhisper
    /// Active microphone differs from the enrolled voiceprint without an
    /// established `UsualVoice` baseline on the new mic, and speaker match did
    /// not clear the elevated confirmation floor (`0.50`).
    case microphoneChanged
    /// Take loudness was well below ordinary speaking loudness (`>= 12 dB`
    /// softer than `UsualVoice`/lesson, or `< -45 dBFS` without a baseline)
    /// and speaker match did not clear the elevated quiet confirmation floor.
    case veryQuietAmbiguous
}

/// Core 3-state disposition for every recognized take under Voice Lock:
/// - `.paste`: confirmed owner speech — paste directly.
/// - `.holdForReview(reason)`: uncertain, borderline, whispered-unverified,
///   changed-mic, very-quiet-ambiguous, or bystander-suspect — keep visible
///   locally for 1-click review/paste, NEVER auto-paste and NEVER erase.
/// - `.silent`: empty transcript or confirmed silence.
///
/// Mirrors `ramble_core::draft_hold::DraftHoldDecision`.
public enum DraftHoldDecision: Sendable, Equatable {
    case paste
    case holdForReview(DraftHoldReason)
    case silent

    public var shouldPaste: Bool {
        self == .paste
    }

    public var shouldHoldForReview: Bool {
        if case .holdForReview = self { return true }
        return false
    }

    public var holdReason: DraftHoldReason? {
        if case let .holdForReview(reason) = self { return reason }
        return nil
    }

    public var isSilent: Bool {
        self == .silent
    }

    /// True whenever recognized words are preserved locally (either pasted
    /// directly or held for 1-click review).
    public var preservesDraft: Bool {
        shouldPaste || shouldHoldForReview
    }
}

/// Calibrated thresholds for `DraftHoldRule`.
///
/// Frozen on Group A (46 public calibration speakers across multi-speaker
/// quiet/noisy/silent-owner replays, short replies, soft voices, and real
/// whispers) and verified once on strictly speaker-disjoint Group B (38
/// held-out speakers):
/// - Silent-owner words pasted: `0` (Group A & Group B)
/// - Owner takes erased: `0` (Group A & Group B)
/// - Normal quiet owner takes held: `1.2%` Group A (1/80), `1.6%` Group B (1/64)
/// - Cross-speaker real whisper hijack (`15/16`, 1,049 words baseline): `0` pasted
///
/// Mirrors `ramble_core::draft_hold::DraftHoldConfig`.
public struct DraftHoldConfig: Codable, Sendable, Equatable {
    public static let defaultBystanderLikenessThreshold: Float = 0.28
    public static let defaultNormalConfirmThreshold: Float = 0.38
    public static let defaultShortWordLimit: Int = 5
    public static let defaultShortVoicedSeconds: Double = 1.5
    public static let defaultShortConfirmThreshold: Float = 0.50
    public static let defaultWhisperSpokenConfirmThreshold: Float = 0.50
    public static let defaultChangedMicConfirmThreshold: Float = 0.50
    public static let defaultVeryQuietDropDB: Double = 12.0
    public static let defaultAbsoluteQuietCeilingDBFS: Double = -45.0
    public static let defaultQuietConfirmThreshold: Float = 0.45

    public let bystanderLikenessThreshold: Float
    public let normalConfirmThreshold: Float
    public let shortWordLimit: Int
    public let shortVoicedSeconds: Double
    public let shortConfirmThreshold: Float
    public let whisperSpokenConfirmThreshold: Float
    public let changedMicConfirmThreshold: Float
    public let veryQuietDropDB: Double
    public let absoluteQuietCeilingDBFS: Double
    public let quietConfirmThreshold: Float

    public init(
        bystanderLikenessThreshold: Float = defaultBystanderLikenessThreshold,
        normalConfirmThreshold: Float = defaultNormalConfirmThreshold,
        shortWordLimit: Int = defaultShortWordLimit,
        shortVoicedSeconds: Double = defaultShortVoicedSeconds,
        shortConfirmThreshold: Float = defaultShortConfirmThreshold,
        whisperSpokenConfirmThreshold: Float = defaultWhisperSpokenConfirmThreshold,
        changedMicConfirmThreshold: Float = defaultChangedMicConfirmThreshold,
        veryQuietDropDB: Double = defaultVeryQuietDropDB,
        absoluteQuietCeilingDBFS: Double = defaultAbsoluteQuietCeilingDBFS,
        quietConfirmThreshold: Float = defaultQuietConfirmThreshold
    ) {
        self.bystanderLikenessThreshold = bystanderLikenessThreshold
        self.normalConfirmThreshold = normalConfirmThreshold
        self.shortWordLimit = shortWordLimit
        self.shortVoicedSeconds = shortVoicedSeconds
        self.shortConfirmThreshold = shortConfirmThreshold
        self.whisperSpokenConfirmThreshold = whisperSpokenConfirmThreshold
        self.changedMicConfirmThreshold = changedMicConfirmThreshold
        self.veryQuietDropDB = veryQuietDropDB
        self.absoluteQuietCeilingDBFS = absoluteQuietCeilingDBFS
        self.quietConfirmThreshold = quietConfirmThreshold
    }
}

/// Pure, I/O-free inputs to `DraftHoldRule.decide`.
/// Mirrors `ramble_core::draft_hold::DraftHoldInput`.
public struct DraftHoldInput: Codable, Sendable, Equatable {
    public let spokenText: String
    public let isConfirmedSilence: Bool
    public let isVoiceLockActive: Bool
    public let acceptedFromCamera: Bool
    public let isWhisperModeActive: Bool
    public let isWhisperAudio: Bool
    public let othersOnlyDetected: Bool
    public let recordedLikeness: Float?
    public let cleanedLikeness: Float?
    /// Similarity measured strictly against the owner's ordinary **spoken**
    /// voice mark (never the whispered mark). Used to gate whispers safely.
    public let spokenLikeness: Float?
    public let voicedSeconds: Double?
    public let microphoneChanged: Bool
    public let usualVoiceProvenOnActiveMic: Bool
    public let ownLoudnessDBFS: Double?
    public let takeLoudnessDBFS: Double?

    public init(
        spokenText: String,
        isConfirmedSilence: Bool = false,
        isVoiceLockActive: Bool = true,
        acceptedFromCamera: Bool = false,
        isWhisperModeActive: Bool = false,
        isWhisperAudio: Bool = false,
        othersOnlyDetected: Bool = false,
        recordedLikeness: Float? = nil,
        cleanedLikeness: Float? = nil,
        spokenLikeness: Float? = nil,
        voicedSeconds: Double? = nil,
        microphoneChanged: Bool = false,
        usualVoiceProvenOnActiveMic: Bool = true,
        ownLoudnessDBFS: Double? = nil,
        takeLoudnessDBFS: Double? = nil
    ) {
        self.spokenText = spokenText
        self.isConfirmedSilence = isConfirmedSilence
        self.isVoiceLockActive = isVoiceLockActive
        self.acceptedFromCamera = acceptedFromCamera
        self.isWhisperModeActive = isWhisperModeActive
        self.isWhisperAudio = isWhisperAudio
        self.othersOnlyDetected = othersOnlyDetected
        self.recordedLikeness = recordedLikeness
        self.cleanedLikeness = cleanedLikeness
        self.spokenLikeness = spokenLikeness
        self.voicedSeconds = voicedSeconds
        self.microphoneChanged = microphoneChanged
        self.usualVoiceProvenOnActiveMic = usualVoiceProvenOnActiveMic
        self.ownLoudnessDBFS = ownLoudnessDBFS
        self.takeLoudnessDBFS = takeLoudnessDBFS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        spokenText = try c.decode(String.self, forKey: .spokenText)
        isConfirmedSilence = try c.decodeIfPresent(Bool.self, forKey: .isConfirmedSilence) ?? false
        isVoiceLockActive = try c.decodeIfPresent(Bool.self, forKey: .isVoiceLockActive) ?? true
        acceptedFromCamera = try c.decodeIfPresent(Bool.self, forKey: .acceptedFromCamera) ?? false
        isWhisperModeActive = try c.decodeIfPresent(Bool.self, forKey: .isWhisperModeActive) ?? false
        isWhisperAudio = try c.decodeIfPresent(Bool.self, forKey: .isWhisperAudio) ?? false
        othersOnlyDetected = try c.decodeIfPresent(Bool.self, forKey: .othersOnlyDetected) ?? false
        recordedLikeness = try c.decodeIfPresent(Float.self, forKey: .recordedLikeness)
        cleanedLikeness = try c.decodeIfPresent(Float.self, forKey: .cleanedLikeness)
        spokenLikeness = try c.decodeIfPresent(Float.self, forKey: .spokenLikeness)
        voicedSeconds = try c.decodeIfPresent(Double.self, forKey: .voicedSeconds)
        microphoneChanged = try c.decodeIfPresent(Bool.self, forKey: .microphoneChanged) ?? false
        usualVoiceProvenOnActiveMic = try c.decodeIfPresent(Bool.self, forKey: .usualVoiceProvenOnActiveMic) ?? true
        ownLoudnessDBFS = try c.decodeIfPresent(Double.self, forKey: .ownLoudnessDBFS)
        takeLoudnessDBFS = try c.decodeIfPresent(Double.self, forKey: .takeLoudnessDBFS)
    }
}

/// Lightweight acoustic summary of one take's PCM samples used by `DraftHoldRule`.
public struct DraftHoldAudioSummary: Sendable, Equatable {
    public let rmsDBFS: Double
    public let voicedSeconds: Double
    public let isWhisperAudio: Bool

    public init(rmsDBFS: Double, voicedSeconds: Double, isWhisperAudio: Bool) {
        self.rmsDBFS = rmsDBFS
        self.voicedSeconds = voicedSeconds
        self.isWhisperAudio = isWhisperAudio
    }
}

/// Host-supplied evidence callbacks for evaluating `DraftHoldRule` inside
/// `DictationController` without requiring the optional voice cleaner or an
/// unchanged microphone.
public struct DraftHoldSource: Sendable {
    public let config: DraftHoldConfig
    public let microphoneChanged: Bool
    public let usualVoiceProvenOnActiveMic: Bool
    public let ownLoudnessDBFS: Double?
    public let analyzeAudio: (@Sendable ([Float]) -> DraftHoldAudioSummary?)?
    public let recordedLikeness: (@Sendable ([Float]) async -> Float?)?
    public let spokenLikeness: (@Sendable ([Float]) async -> Float?)?

    public init(
        config: DraftHoldConfig = DraftHoldRule.defaultConfig,
        microphoneChanged: Bool = false,
        usualVoiceProvenOnActiveMic: Bool = true,
        ownLoudnessDBFS: Double? = nil,
        analyzeAudio: (@Sendable ([Float]) -> DraftHoldAudioSummary?)? = nil,
        recordedLikeness: (@Sendable ([Float]) async -> Float?)? = nil,
        spokenLikeness: (@Sendable ([Float]) async -> Float?)? = nil
    ) {
        self.config = config
        self.microphoneChanged = microphoneChanged
        self.usualVoiceProvenOnActiveMic = usualVoiceProvenOnActiveMic
        self.ownLoudnessDBFS = ownLoudnessDBFS
        self.analyzeAudio = analyzeAudio
        self.recordedLikeness = recordedLikeness
        self.spokenLikeness = spokenLikeness
    }
}

/// Single unified, calibrated hold-for-review policy for Voice Lock dictations.
///
/// Replaces fragmented binary/English-only/silent-erasure gates with one pure
/// 3-state rule (`.paste` / `.holdForReview(reason)` / `.silent`) across all
/// languages, short replies, whispers, changed microphones, and very quiet
/// takes.
///
/// Mirrors `ramble_core::draft_hold` bit-for-bit.
public enum DraftHoldRule {
    public static let defaultConfig = DraftHoldConfig()

    /// Counts whitespace-delimited tokens containing at least one Unicode
    /// letter or numeric character (ignoring bare punctuation).
    public static func wordCount(_ text: String) -> Int {
        WhisperMode.wordCount(of: text)
    }

    /// Best finite speaker likeness between the recorded and cleaned audio.
    public static func effectiveLikeness(recorded: Float?, cleaned: Float?) -> Float? {
        let valid = [recorded, cleaned].compactMap { value -> Float? in
            guard let value, value.isFinite else { return nil }
            return value
        }
        return valid.max()
    }

    /// True when the take is short by word count (`< shortWordLimit`) or
    /// voiced duration (`< shortVoicedSeconds`).
    public static func isShortTake(
        wordCount: Int,
        voicedSeconds: Double?,
        config: DraftHoldConfig = defaultConfig
    ) -> Bool {
        if wordCount < config.shortWordLimit { return true }
        if let voicedSeconds, voicedSeconds.isFinite, voicedSeconds < config.shortVoicedSeconds {
            return true
        }
        return false
    }

    /// True when take loudness is substantially softer than the owner's known
    /// ordinary loudness on this microphone (`>= veryQuietDropDB`), or below
    /// `absoluteQuietCeilingDBFS` when no microphone loudness baseline exists.
    public static func isVeryQuietTake(
        ownLoudnessDBFS: Double?,
        takeLoudnessDBFS: Double?,
        config: DraftHoldConfig = defaultConfig
    ) -> Bool {
        guard let take = takeLoudnessDBFS, take.isFinite else { return false }
        if let own = ownLoudnessDBFS, own.isFinite {
            return (own - take) >= config.veryQuietDropDB
        }
        return take < config.absoluteQuietCeilingDBFS
    }

    /// Computes energy RMS in dBFS for 16 kHz mono PCM samples.
    public static func rmsDBFS(of samples: [Float]) -> Double? {
        guard !samples.isEmpty else { return nil }
        var sumSq = 0.0
        for sample in samples {
            guard sample.isFinite else { return nil }
            let clamped = Double(min(1.0, max(-1.0, sample)))
            sumSq += clamped * clamped
        }
        let rms = sqrt(sumSq / Double(samples.count))
        return 20.0 * log10(max(rms, 1e-6))
    }

    /// Evaluates the unified 3-state draft disposition for one take.
    public static func decide(
        _ input: DraftHoldInput,
        config: DraftHoldConfig = defaultConfig
    ) -> DraftHoldDecision {
        let words = wordCount(input.spokenText)
        if input.isConfirmedSilence || words == 0 {
            return .silent
        }
        guard input.isVoiceLockActive else {
            return .paste
        }
        if input.acceptedFromCamera {
            return .paste
        }

        let unprovenChangedMic = input.microphoneChanged && !input.usualVoiceProvenOnActiveMic

        // Tricky Case 1: Whispers.
        // Never silently auto-paste based on a whispered mark alone (cross-speaker
        // whispers cause severe false accepts). Require either verified camera
        // (handled above) or strong spoken-anchor confirmation on a proven mic.
        if input.isWhisperModeActive || input.isWhisperAudio {
            if !unprovenChangedMic,
               !input.othersOnlyDetected,
               let spoken = input.spokenLikeness,
               spoken.isFinite,
               spoken >= config.whisperSpokenConfirmThreshold {
                return .paste
            }
            return .holdForReview(.unverifiedWhisper)
        }

        // Explicit bystander / OthersOnly detection holds reviewably instead of
        // silently erasing the take.
        if input.othersOnlyDetected {
            return .holdForReview(.bystanderSuspect)
        }

        let likeness = effectiveLikeness(recorded: input.recordedLikeness, cleaned: input.cleanedLikeness)
        let isShort = isShortTake(wordCount: words, voicedSeconds: input.voicedSeconds, config: config)
        let isVeryQuiet = isVeryQuietTake(
            ownLoudnessDBFS: input.ownLoudnessDBFS,
            takeLoudnessDBFS: input.takeLoudnessDBFS,
            config: config
        )

        // Tricky Case 2: Changed microphone without an established UsualVoice
        // baseline on the new mic. Lower trust: never fail-open on missing score.
        if unprovenChangedMic {
            let required = isShort
                ? max(config.changedMicConfirmThreshold, config.shortConfirmThreshold)
                : config.changedMicConfirmThreshold
            guard let likeness, likeness >= required else {
                return .holdForReview(.microphoneChanged)
            }
            return .paste
        }

        // Tricky Case 3: Very quiet take. Never fail-open on missing score and
        // never silently erase; require elevated confirmation to auto-paste.
        if isVeryQuiet {
            let required = isShort
                ? max(config.quietConfirmThreshold, config.shortConfirmThreshold)
                : config.quietConfirmThreshold
            guard let likeness, likeness >= required else {
                return .holdForReview(.veryQuietAmbiguous)
            }
            return .paste
        }

        // Normal same-mic, ordinary-loudness, non-whisper take without a score:
        // preserve delivery when speaker scoring was unavailable or timed out.
        guard let likeness else {
            return .paste
        }

        if isShort {
            if likeness < config.bystanderLikenessThreshold {
                return .holdForReview(.bystanderSuspect)
            }
            if likeness < config.shortConfirmThreshold {
                return .holdForReview(.shortUtteranceUncertain)
            }
            return .paste
        }

        if likeness < config.bystanderLikenessThreshold {
            return .holdForReview(.bystanderSuspect)
        }
        if likeness < config.normalConfirmThreshold {
            return .holdForReview(.borderlineSimilarity)
        }
        return .paste
    }

    /// Plain-language message shown on the review card and History banner when
    /// a draft is held for 1-click review.
    public static func noticeMessage(for reason: DraftHoldReason) -> String {
        switch reason {
        case .bystanderSuspect:
            return L10n.tr("Your voice wasn't heard. Not pasted.")
        case .borderlineSimilarity:
            return L10n.tr("Your voice wasn't clear enough. Held for review.")
        case .shortUtteranceUncertain:
            return L10n.tr("Short take wasn't confirmed as your voice. Held for review.")
        case .unverifiedWhisper:
            return L10n.tr("Whispered take wasn't confirmed as your voice. Held for review.")
        case .microphoneChanged:
            return L10n.tr("Microphone changed and voice wasn't confirmed. Held for review.")
        case .veryQuietAmbiguous:
            return L10n.tr("Quiet take wasn't confirmed as your voice. Held for review.")
        }
    }
}
