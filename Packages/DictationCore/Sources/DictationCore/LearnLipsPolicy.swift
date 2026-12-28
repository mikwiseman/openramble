import Foundation

/// Pure, I/O-free policy governing personal lip adaptation ("Ramble learns your lips").
///
/// Decides:
/// 1. Whether lip learning is active at all (requires camera switch on, learn-lips
///    switch on — defaulting on ONLY when the camera switch is on — and a valid
///    `ORMINE01` form file). When inactive, not one byte or call differs.
/// 2. Which completed takes may teach (camera was already on for that take, mouth
///    seen, quiet room measured against pauses, only the owner speaking via Voice
///    Lock's own numbers, recognizer sure of its words, mouth in time with sound
///    via `ore_sync`; normal speech only, since whispered lip models are not loaded
///    at key-down and must not be written).
/// 3. When a lesson may run (only after text has landed and the engine is idle,
///    stopping immediately on key-down).
/// 4. When a solved personal map may be applied (only when active, judged better
///    than `M0` by the form's margin, and matching the active camera).
public enum LearnLipsPolicy {
    /// Separate sums are kept for normal speech and whispered speech because
    /// whispered mouths articulate differently.
    public enum SpeechMode: String, Sendable, Equatable, Hashable, CaseIterable {
        case normal
        case whisper
    }

    /// Static/runtime switches controlling whether lip learning exists for this run.
    public struct Configuration: Sendable, Equatable {
        public let isPlatformSupported: Bool
        public let isCameraSwitchOn: Bool
        public let isLearnLipsSwitchOn: Bool
        public let isFormFilePresent: Bool

        public static let off = Configuration()

        public init(
            isPlatformSupported: Bool = false,
            isCameraSwitchOn: Bool = false,
            isLearnLipsSwitchOn: Bool = false,
            isFormFilePresent: Bool = false
        ) {
            self.isPlatformSupported = isPlatformSupported
            self.isCameraSwitchOn = isCameraSwitchOn
            self.isLearnLipsSwitchOn = isLearnLipsSwitchOn
            self.isFormFilePresent = isFormFilePresent
        }

        /// True only when every prerequisite holds. When `false`, nothing allocates,
        /// taps encoder layers, runs lessons, or modifies hints.
        public var isActive: Bool {
            isPlatformSupported && isCameraSwitchOn && isLearnLipsSwitchOn && isFormFilePresent
        }
    }

    /// Pure thresholds for deciding whether a take is clean enough to teach from.
    public struct Parameters: Sendable, Equatable {
        /// Minimum 80 ms steps (10 steps = 0.80 s) required to teach.
        public var minSteps: Int
        /// Minimum fraction of steps where the mouth was actually seen.
        public var minSeenFraction: Double
        /// Minimum speech-over-pauses SNR (dB) for normal quiet-room takes.
        public var minQuietRoomDB: Double
        /// Minimum speech-over-pauses SNR (dB) for quiet whispered takes.
        public var minQuietWhisperDB: Double
        /// Voicing threshold below which speech counts as whispered (`WhenToLook`).
        public var whisperVoicingThreshold: Double
        /// Whether Voice Lock's own numbers must confirm only the owner spoke.
        public var requireOwnerVoice: Bool
        /// Minimum share of voiced steps matching the owner.
        public var minOwnerVoiceFraction: Double
        /// Minimum owner likeness across voiced steps (matches `LipVoiceMatchGate`).
        public var minOwnerVoiceLikeness: Double
        /// Minimum recognized words for a teaching take.
        public var minWordCount: Int
        /// Minimum mean word confidence from the recognizer.
        public var minMeanWordConfidence: Double
        /// Minimum lowest single-word confidence from the recognizer.
        public var minLowestWordConfidence: Double
        /// Minimum `ore_sync` mouth-to-sound score (centered at `thr_word`, > 0).
        public var minSyncMouthMatch: Double

        public static let `default` = Parameters()

        public init(
            minSteps: Int = 10,
            minSeenFraction: Double = 0.50,
            minQuietRoomDB: Double = 14.0,
            minQuietWhisperDB: Double = 8.0,
            whisperVoicingThreshold: Double = WhenToLook.defaultMinVoicing,
            requireOwnerVoice: Bool = true,
            minOwnerVoiceFraction: Double = 0.85,
            minOwnerVoiceLikeness: Double = LipVoiceMatchGate.Parameters.default.minOwnerVoiceLikeness,
            minWordCount: Int = 1,
            minMeanWordConfidence: Double = 0.90,
            minLowestWordConfidence: Double = 0.75,
            minSyncMouthMatch: Double = 0.0
        ) {
            self.minSteps = minSteps
            self.minSeenFraction = minSeenFraction
            self.minQuietRoomDB = minQuietRoomDB
            self.minQuietWhisperDB = minQuietWhisperDB
            self.whisperVoicingThreshold = whisperVoicingThreshold
            self.requireOwnerVoice = requireOwnerVoice
            self.minOwnerVoiceFraction = minOwnerVoiceFraction
            self.minOwnerVoiceLikeness = minOwnerVoiceLikeness
            self.minWordCount = minWordCount
            self.minMeanWordConfidence = minMeanWordConfidence
            self.minLowestWordConfidence = minLowestWordConfidence
            self.minSyncMouthMatch = minSyncMouthMatch
        }
    }

    /// Numeric signals observed from one finished dictation take.
    /// Carries counts and scores only — never dictated words, pictures, or sound.
    public struct TakeSignals: Sendable, Equatable {
        public let textLanded: Bool
        public let cameraWasOnForTake: Bool
        public let cameraUID: String?
        public let isSingleSegment: Bool
        public let hadTimeStretch: Bool
        public let hasRawEyesVectors: Bool
        public let stepCount: Int
        public let seenStepCount: Int
        public let totalSteps: Int
        public let voiceOverRoomDB: Double
        public let voicing: Double
        public let hasAudioSignal: Bool
        public let wordCount: Int
        public let meanWordConfidence: Double?
        public let minWordConfidence: Double?
        public let ownerVoiceFraction: Double?
        public let minOwnerVoiceLikeness: Double?
        public let strangerVoiceDetected: Bool
        public let syncAvailable: Bool
        public let syncMouthMatchScore: Double?
        public let syncAcousticCondition: LipReadingPolicy.AcousticCondition?

        public init(
            textLanded: Bool,
            cameraWasOnForTake: Bool,
            cameraUID: String?,
            isSingleSegment: Bool,
            hadTimeStretch: Bool,
            hasRawEyesVectors: Bool,
            stepCount: Int,
            seenStepCount: Int,
            totalSteps: Int,
            voiceOverRoomDB: Double,
            voicing: Double,
            hasAudioSignal: Bool,
            wordCount: Int,
            meanWordConfidence: Double?,
            minWordConfidence: Double?,
            ownerVoiceFraction: Double?,
            minOwnerVoiceLikeness: Double?,
            strangerVoiceDetected: Bool,
            syncAvailable: Bool,
            syncMouthMatchScore: Double?,
            syncAcousticCondition: LipReadingPolicy.AcousticCondition?
        ) {
            self.textLanded = textLanded
            self.cameraWasOnForTake = cameraWasOnForTake
            self.cameraUID = cameraUID
            self.isSingleSegment = isSingleSegment
            self.hadTimeStretch = hadTimeStretch
            self.hasRawEyesVectors = hasRawEyesVectors
            self.stepCount = stepCount
            self.seenStepCount = seenStepCount
            self.totalSteps = totalSteps
            self.voiceOverRoomDB = voiceOverRoomDB
            self.voicing = voicing
            self.hasAudioSignal = hasAudioSignal
            self.wordCount = wordCount
            self.meanWordConfidence = meanWordConfidence
            self.minWordConfidence = minWordConfidence
            self.ownerVoiceFraction = ownerVoiceFraction
            self.minOwnerVoiceLikeness = minOwnerVoiceLikeness
            self.strangerVoiceDetected = strangerVoiceDetected
            self.syncAvailable = syncAvailable
            self.syncMouthMatchScore = syncMouthMatchScore
            self.syncAcousticCondition = syncAcousticCondition
        }
    }

    public enum SkipReason: String, Sendable, Equatable {
        case disabled
        case textDidNotLand
        case cameraWasOff
        case noCameraIdentity
        case notSingleSegment
        case timeStretched
        case noEyesVectors
        case tooShort
        case mouthNotSeenEnough
        case noAudioSignal
        case silentMouthing
        case whisperNotLearned
        case roomNotQuiet
        case strangerSpeaking
        case ownerVoiceNotConfirmed
        case recognizerNotSure
        case mouthNotInSync
    }

    public enum TeachDecision: Sendable, Equatable {
        case teach(mode: SpeechMode, cameraKey: String)
        case skip(SkipReason)
    }

    /// "Learn my lips" stays OFF by default until the person turns it on.
    /// Turning the camera switch off disables lip learning regardless of preference;
    /// an explicit stored `true` keeps its meaning when the camera switch is on.
    public static func effectiveSwitchValue(cameraSwitchOn: Bool, userPreference: Bool?) -> Bool {
        guard cameraSwitchOn else { return false }
        return userPreference ?? false
    }

    /// Normalizes a camera identifier so each physical camera keeps its own sums.
    public static func cameraKey(for rawUID: String?) -> String? {
        guard let rawUID else { return nil }
        let trimmed = rawUID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Pure integer UTC calendar day (days since 1970-01-01). Cannot store time of day.
    public static func utcCalendarDay(for date: Date = Date()) -> Int32 {
        let secs = date.timeIntervalSince1970
        guard secs.isFinite, secs >= 0 else { return 0 }
        return Int32(floor(secs / 86_400.0))
    }

    /// Whole minutes learned, formatted for the Settings row.
    public static func learnedMinutes(from seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(floor(seconds / 60.0))
    }

    /// Teaching changes future dictations. Require both time windows to support
    /// the owner, even though a single strong window can help during dictation.
    public static func ownerVoiceSummary(
        from likeness: LipVoiceMatchGate.VoiceLikeness?,
        minLikeness: Double = Parameters.default.minOwnerVoiceLikeness
    ) -> (fraction: Double, minLikeness: Double, hasOtherVoice: Bool)? {
        guard let likeness, minLikeness.isFinite, likeness.stepSeconds.isFinite, likeness.stepSeconds > 0 else { return nil }
        let count = likeness.shortWindow.count
        guard count > 0, count == likeness.longWindow.count,
              (likeness.voiced?.count ?? count) == count else { return nil }
        var scores: [Double] = []
        scores.reserveCapacity(count)
        var weak = 0
        var hasOtherVoice = false
        for i in 0..<count {
            let short = Double(likeness.shortWindow[i])
            let long = Double(likeness.longWindow[i])
            guard short.isFinite, long.isFinite else { return nil }
            guard likeness.voiced?[i] != false else {
                weak = 0
                continue
            }
            scores.append(min(short, long))
            // A sustained disagreement in both windows can disappear in the
            // average of a long take. Pauses break the run.
            weak = max(short, long) < minLikeness ? weak + 1 : 0
            if Double(weak) * likeness.stepSeconds >= 0.24 { hasOtherVoice = true }
        }
        guard !scores.isEmpty else { return nil }
        let matched = scores.filter { $0 >= minLikeness }.count
        let sorted = scores.sorted()
        return (Double(matched) / Double(scores.count), sorted[sorted.count / 10], hasOtherVoice)
    }

    /// Omitting uncertain words from the denominator could turn a partial
    /// reading into a perfect lesson.
    public static func confidenceForLearning(_ words: [ASRResult.Word]) -> (mean: Double, least: Double)? {
        guard !words.isEmpty else { return nil }
        var sum = 0.0
        var least = 1.0
        for word in words {
            guard let confidence = word.confidence, confidence.isFinite, (0...1).contains(confidence) else { return nil }
            sum += confidence
            least = min(least, confidence)
        }
        return (sum / Double(words.count), least)
    }

    /// Evaluates whether one completed take qualifies to teach the personal lip map.
    public static func shouldLearn(
        config: Configuration,
        signals: TakeSignals,
        parameters: Parameters = .default
    ) -> TeachDecision {
        guard config.isActive else { return .skip(.disabled) }
        guard signals.textLanded else { return .skip(.textDidNotLand) }
        guard signals.cameraWasOnForTake else { return .skip(.cameraWasOff) }
        guard let cameraKey = cameraKey(for: signals.cameraUID) else {
            return .skip(.noCameraIdentity)
        }
        guard signals.isSingleSegment else { return .skip(.notSingleSegment) }
        guard !signals.hadTimeStretch else { return .skip(.timeStretched) }
        guard signals.hasRawEyesVectors else { return .skip(.noEyesVectors) }
        guard signals.stepCount >= parameters.minSteps,
              signals.totalSteps >= parameters.minSteps else {
            return .skip(.tooShort)
        }
        let seenFraction = Double(signals.seenStepCount) / Double(max(1, signals.totalSteps))
        guard signals.seenStepCount >= parameters.minSteps,
              seenFraction >= parameters.minSeenFraction else {
            return .skip(.mouthNotSeenEnough)
        }
        guard signals.hasAudioSignal,
              signals.voiceOverRoomDB.isFinite,
              signals.voicing.isFinite else {
            return .skip(.noAudioSignal)
        }
        if signals.syncAcousticCondition == .silentMouthing {
            return .skip(.silentMouthing)
        }

        let isWhisper = signals.syncAcousticCondition == .whisper
            || signals.voicing < parameters.whisperVoicingThreshold
        if isWhisper {
            return .skip(.whisperNotLearned)
        }
        guard signals.voiceOverRoomDB >= parameters.minQuietRoomDB else {
            return .skip(.roomNotQuiet)
        }

        if signals.strangerVoiceDetected {
            return .skip(.strangerSpeaking)
        }
        if parameters.requireOwnerVoice {
            guard let frac = signals.ownerVoiceFraction,
                  let floorLike = signals.minOwnerVoiceLikeness,
                  frac.isFinite, floorLike.isFinite,
                  frac >= parameters.minOwnerVoiceFraction,
                  floorLike >= parameters.minOwnerVoiceLikeness else {
                return .skip(.ownerVoiceNotConfirmed)
            }
        }

        guard signals.wordCount >= parameters.minWordCount,
              let meanConf = signals.meanWordConfidence,
              let minConf = signals.minWordConfidence,
              meanConf.isFinite, minConf.isFinite,
              meanConf >= parameters.minMeanWordConfidence,
              minConf >= parameters.minLowestWordConfidence else {
            return .skip(.recognizerNotSure)
        }

        guard signals.syncAvailable,
              let syncScore = signals.syncMouthMatchScore,
              syncScore.isFinite,
              syncScore > parameters.minSyncMouthMatch else {
            return .skip(.mouthNotInSync)
        }

        return .teach(mode: .normal, cameraKey: cameraKey)
    }

    /// Lessons run ONLY after text has landed, when the engine is idle and no
    /// dictation key is pressed.
    public static func shouldStartLesson(
        isEngineIdle: Bool,
        isKeyDown: Bool,
        isDictationActive: Bool,
        isShuttingDown: Bool
    ) -> Bool {
        isEngineIdle && !isKeyDown && !isDictationActive && !isShuttingDown
    }

    /// Applies the personal map ONLY when active, judged better than `M0` by the
    /// form's margin, and matching the current camera.
    public static func shouldApplyMap(
        config: Configuration,
        isPersonalMapActive: Bool,
        mapCameraKey: String?,
        activeCameraKey: String?
    ) -> Bool {
        guard config.isActive, isPersonalMapActive else { return false }
        guard let mapKey = cameraKey(for: mapCameraKey),
              let activeKey = cameraKey(for: activeCameraKey) else {
            return false
        }
        return mapKey == activeKey
    }
}
