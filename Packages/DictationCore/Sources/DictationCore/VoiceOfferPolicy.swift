import Foundation

/// Voiced 80 ms step counts returned by the speaker model without an enrolled
/// voiceprint (`ore_speaker_count_voices`). Holds counts only — never voice
/// embeddings, audio, or words.
public struct SpeakerVoiceCounts: Codable, Sendable, Equatable {
    /// Total voiced 80 ms steps across all parts of the take.
    public let voiced: Int
    /// Voiced steps in parts matching the longest part's voice.
    public let one: Int
    /// Subset of `one` in parts whose 1-second windows disagree internally
    /// (two overlapping voices talking over each other).
    public let mixed: Int

    public init(voiced: Int, one: Int, mixed: Int) {
        let clampedVoiced = max(0, voiced)
        let clampedOne = max(0, min(clampedVoiced, one))
        let clampedMixed = max(0, min(clampedOne, mixed))
        self.voiced = clampedVoiced
        self.one = clampedOne
        self.mixed = clampedMixed
    }

    /// Voiced steps belonging to another voice speaking beside the main voice.
    public var otherVoiceSteps: Int {
        max(0, voiced - one)
    }

    /// Voiced steps with another voice either beside (`voiced - one`) or
    /// talking over (`mixed`) the main voice.
    public var otherOrMixedSteps: Int {
        otherVoiceSteps + mixed
    }

    /// Share of voiced steps containing another voice beside or over the main
    /// voice, or `nil` when nothing was voiced.
    public var otherVoiceShare: Double? {
        guard voiced > 0 else { return nil }
        return Double(otherOrMixedSteps) / Double(voiced)
    }
}

/// What Ramble can offer on its Home page after a finished dictation: a voice lesson, or the
/// download that whispers gain most from. The small window offers nothing.
public enum VoiceOfferKind: String, Codable, Sendable, Equatable, CaseIterable {
    /// No voice is taught yet, and another voice was clearly heard over or
    /// beside the person.
    case voice
    /// A voice is taught, no whispered sample exists yet, and the take sounded
    /// whispered.
    case whisper
    /// A voice is taught, everybody is written, and somebody else was clearly heard.
    case onlyMe
    /// Somebody whispered English, a second model writes it, and Ramble doesn't
    /// know their whisper. Said once, whether or not a voice is taught.
    case firstWhisper
    /// Somebody whispered English, and the better model for it isn't on this Mac.
    /// Nothing is downloaded without their click.
    case betterEnglish
    /// The same for Russian.
    case betterRussian
    /// An English whisper competing with the room or another speaker.
    case lips

    /// The better model for `language`.
    public init(better language: SecondEar.Language) {
        self = language == .english ? .betterEnglish : .betterRussian
    }

    /// The language of the model that is offered, if it is one.
    public var model: SecondEar.Language? {
        switch self {
        case .betterEnglish: .english
        case .betterRussian: .russian
        case .voice, .whisper, .onlyMe, .firstWhisper, .lips: nil
        }
    }
}

/// Pure acoustic and speaker-count gates deciding whether a finished take
/// clearly warrants offering the spoken-voice or whisper lesson.
///
/// Reuses existing measured thresholds:
/// - `ore_speaker.c` `SPK_PART_SAID` (`19` steps ≈ 1.5 s) and `VoiceCleaning`
///   (`12` steps, `0.20` other-voice share) for detecting another voice without
///   a taught voiceprint;
/// - `WhenToLook` (`voicing < 0.45`, `voiceOverRoomDB >= 11 dB`) and
///   `VoiceLockGate.isWhispered(_:besides:)` for detecting a whisper.
public enum VoiceOfferSignal {
    /// Fewest voiced 80 ms steps (~1.5 s, matching `SPK_PART_SAID`) before a
    /// take is long enough to judge whether another voice was heard.
    public static let minimumVoicedSteps = 19
    /// Fewest other-or-mixed 80 ms steps (~1.0 s, matching
    /// `VoiceCleaning.minimumVoicedSteps`).
    public static let minimumOtherVoiceSteps = VoiceCleaning.minimumVoicedSteps
    /// Minimum share of voiced steps containing another voice over or beside
    /// the main speaker (matching `VoiceCleaning.minimumOtherVoiceShare`).
    public static let minimumOtherVoiceShare = VoiceCleaning.minimumOtherVoiceShare
    /// Minimum active voiced seconds before a take counts as a whispered take.
    public static let minimumWhisperVoicedSeconds: Double = 1.0
    /// Maximum 16 kHz sample window inspected after a take (30 s) so post-take
    /// checks stay bounded even on long monologues.
    public static let maximumAnalysisSamples = 30 * 16_000

    /// Pitch and room of a possible whisper. At a desk a whisper stands only 6 to 15 dB
    /// over the hiss of the microphone, so `WhenToLook`'s 11 dB, which ask whether it is
    /// loud here, miss more than half of them. Under 5 dB nothing can be told.
    public static let possibleWhisperVoicing: Double = 0.35
    public static let possibleWhisperOverRoomDB: Double = 5

    /// What the sound of one dictation says about a whisper.
    public enum WhisperSign: Sendable, Equatable {
        /// `soundsWhispered`.
        case clear
        /// Breath with a hiss close under it. An ordinary voice beside a loud fan passes
        /// for one now and then, so it counts by `WhispersHeard`.
        case possible
        /// A voice with a pitch.
        case spoken
        /// Too short, too soft, or neither one nor the other.
        case unclear
    }

    public static func whisperSign(stats: VoiceLockAudioStats, whenToLook: WhenToLook.Decision) -> WhisperSign {
        if soundsWhispered(stats: stats, whenToLook: whenToLook) { return .clear }
        guard isLongAndLoudEnough(stats), whenToLook.hasSignal, whenToLook.voicing.isFinite else { return .unclear }
        if whenToLook.voicing >= WhenToLook.defaultMinVoicing { return .spoken }
        return whenToLook.voicing < possibleWhisperVoicing && whenToLook.voiceOverRoomDB >= possibleWhisperOverRoomDB
            ? .possible : .unclear
    }

    /// The same of 16 kHz mono `samples`, of which `maximumAnalysisSamples` are looked at.
    public static func whisperSign(samples: [Float]) -> WhisperSign {
        let bounded = samples.count > maximumAnalysisSamples ? Array(samples.prefix(maximumAnalysisSamples)) : samples
        let stats = VoiceLockGate.analyzeAudio(samples: bounded)
        guard isLongAndLoudEnough(stats) else { return .unclear }
        return whisperSign(stats: stats, whenToLook: WhenToLook.evaluate(samples: bounded))
    }

    private static func isLongAndLoudEnough(_ stats: VoiceLockAudioStats) -> Bool {
        stats.voicedSeconds.isFinite && stats.voicedSeconds >= minimumWhisperVoicedSeconds
            && stats.rmsDBFS.isFinite && stats.rmsDBFS >= VoiceLockGate.defaultMinWhisperEnrollmentRMSDBFS
    }

    /// True when `counts` (produced without any taught voiceprint) show another
    /// voice clearly heard over or beside the person.
    public static func anotherVoiceClearlyHeard(_ counts: SpeakerVoiceCounts) -> Bool {
        guard counts.voiced >= minimumVoicedSteps,
              counts.otherOrMixedSteps >= minimumOtherVoiceSteps,
              let share = counts.otherVoiceShare else {
            return false
        }
        return share >= minimumOtherVoiceShare
    }

    /// Pure threshold evaluation for whether a finished take sounded whispered.
    ///
    /// Requires at least 1 s of active sound above the whisper floor and
    /// pitch periodicity strictly below `WhenToLook.defaultMinVoicing` (`0.45`,
    /// where ordinary quiet voices sit at >= 0.47 and whispers at 0.24–0.31).
    /// Outside a clean room (`voiceOverRoomDB < 11 dB`), requires confirmation
    /// against the owner's spoken profile on the same microphone so broadband
    /// room noise never triggers a whisper offer.
    public static func soundsWhispered(
        stats: VoiceLockAudioStats,
        whenToLook: WhenToLook.Decision,
        signs: VoiceLockWhisperSigns? = nil,
        profile: VoiceLockProfile? = nil,
        sameMicrophone: Bool = false
    ) -> Bool {
        guard stats.voicedSeconds.isFinite,
              stats.voicedSeconds >= minimumWhisperVoicedSeconds,
              stats.rmsDBFS.isFinite,
              stats.rmsDBFS >= VoiceLockGate.defaultMinWhisperEnrollmentRMSDBFS,
              whenToLook.hasSignal,
              whenToLook.voicing.isFinite,
              whenToLook.voicing < WhenToLook.defaultMinVoicing else {
            return false
        }
        if whenToLook.acousticCondition == .whisper {
            return true
        }
        if sameMicrophone, let profile, profile.isReady, let signs,
           signs.breathRiseDB.isFinite,
           signs.breathRiseDB >= VoiceLockGate.defaultMinWhisperBreathRiseDB {
            return VoiceLockGate().isWhispered(signs, besides: profile)
        }
        return false
    }

    /// Measures 16 kHz mono `samples` (bounded to `maximumAnalysisSamples`) and
    /// decides whether the take sounded whispered.
    public static func soundsWhispered(
        samples: [Float],
        sampleRate: Int = 16_000,
        profile: VoiceLockProfile? = nil,
        sameMicrophone: Bool = false
    ) -> Bool {
        guard !samples.isEmpty, sampleRate >= 8_000 else { return false }
        let bounded: [Float] = samples.count > maximumAnalysisSamples
            ? Array(samples.prefix(maximumAnalysisSamples))
            : samples
        let stats = VoiceLockGate.analyzeAudio(samples: bounded, sampleRate: sampleRate)
        guard stats.voicedSeconds.isFinite,
              stats.voicedSeconds >= minimumWhisperVoicedSeconds,
              stats.rmsDBFS.isFinite,
              stats.rmsDBFS >= VoiceLockGate.defaultMinWhisperEnrollmentRMSDBFS else {
            return false
        }
        let whenToLook = WhenToLook.evaluate(samples: bounded, sampleRate: sampleRate)
        guard whenToLook.hasSignal,
              whenToLook.voicing.isFinite,
              whenToLook.voicing < WhenToLook.defaultMinVoicing else {
            return false
        }
        if whenToLook.acousticCondition == .whisper {
            return true
        }
        guard sameMicrophone, let profile, profile.isReady else {
            return false
        }
        let signs = VoiceLockGate.whisperSigns(samples: bounded, sampleRate: sampleRate)
        return soundsWhispered(
            stats: stats,
            whenToLook: whenToLook,
            signs: signs,
            profile: profile,
            sameMicrophone: true
        )
    }
}

/// Whether somebody whispers to Ramble, from one dictation to the next. In memory only.
///
/// A clear whisper is one at once. A possible one counts when another came within the hour
/// and nothing was spoken aloud in between: 18 people who read ordinary sentences beside a
/// computed fan, 3 to 12 dB under them and 20 sentences an hour, passed for one now and
/// then. Two in an hour came to 10 of them within three hours, two without a spoken one in
/// between to 5, and 2 of those pass for a clear whisper anyway.
public struct WhispersHeard: Sendable, Equatable {
    private var lastTime: Date?

    public init() {}

    /// To be asked once about every dictation.
    public mutating func isWhisper(_ sign: VoiceOfferSignal.WhisperSign, at now: Date) -> Bool {
        switch sign {
        case .unclear:
            return false
        case .spoken:
            lastTime = nil
            return false
        case .clear, .possible:
            defer { lastTime = now }
            return sign == .clear || UntaughtWhisperTake.isAgain(at: now, lastTime: lastTime)
        }
    }
}

/// Persistent offer history kept in settings (`UserDefaults`), storing only
/// counts and last-shown timestamps — never what was said or who spoke.
public struct VoiceOfferState: Codable, Sendable, Equatable {
    public struct Counter: Codable, Sendable, Equatable {
        public var shownCount: Int
        /// "Not now" on the cards of earlier versions. Such an answer still counts.
        public var notNowCount: Int
        public var lastShownAt: Date?

        public init(shownCount: Int = 0, notNowCount: Int = 0, lastShownAt: Date? = nil) {
            self.shownCount = max(0, shownCount)
            self.notNowCount = max(0, notNowCount)
            self.lastShownAt = lastShownAt
        }

        private enum CodingKeys: String, CodingKey {
            case shownCount
            case notNowCount
            case lastShownAt
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            shownCount = max(0, try container.decodeIfPresent(Int.self, forKey: .shownCount) ?? 0)
            notNowCount = max(0, try container.decodeIfPresent(Int.self, forKey: .notNowCount) ?? 0)
            lastShownAt = try container.decodeIfPresent(Date.self, forKey: .lastShownAt)
        }
    }

    /// Update cards and the screen recording invitation use the same clock.
    public var otherHintAt: Date?
    public var lips = Counter()
    public var voice: Counter
    public var whisper: Counter
    public var onlyMe: Counter
    public var firstWhisper: Counter
    public var betterEnglish: Counter
    public var betterRussian: Counter
    /// Completed Russian dictations observed before offering the Russian model,
    /// capped at `RussianModelOfferPolicy.requiredDictations`.
    public var russianDictations: Int

    public init(
        voice: Counter = Counter(), whisper: Counter = Counter(), onlyMe: Counter = Counter(),
        firstWhisper: Counter = Counter(),
        betterEnglish: Counter = Counter(), betterRussian: Counter = Counter(),
        russianDictations: Int = 0
    ) {
        self.voice = voice
        self.whisper = whisper
        self.onlyMe = onlyMe
        self.firstWhisper = firstWhisper
        self.betterEnglish = betterEnglish
        self.betterRussian = betterRussian
        self.russianDictations = max(0, russianDictations)
    }

    private enum CodingKeys: String, CodingKey {
        case lips, otherHintAt
        case voice
        case whisper
        case onlyMe
        case firstWhisper
        case betterEnglish
        case betterRussian
        case russianDictations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        otherHintAt = try container.decodeIfPresent(Date.self, forKey: .otherHintAt)
        lips = try container.decodeIfPresent(Counter.self, forKey: .lips) ?? Counter()
        voice = try container.decodeIfPresent(Counter.self, forKey: .voice) ?? Counter()
        whisper = try container.decodeIfPresent(Counter.self, forKey: .whisper) ?? Counter()
        onlyMe = try container.decodeIfPresent(Counter.self, forKey: .onlyMe) ?? Counter()
        firstWhisper = try container.decodeIfPresent(Counter.self, forKey: .firstWhisper) ?? Counter()
        betterEnglish = try container.decodeIfPresent(Counter.self, forKey: .betterEnglish) ?? Counter()
        betterRussian = try container.decodeIfPresent(Counter.self, forKey: .betterRussian) ?? Counter()
        russianDictations = max(0, try container.decodeIfPresent(Int.self, forKey: .russianDictations) ?? 0)
    }

    public func counter(for kind: VoiceOfferKind) -> Counter {
        switch kind {
        case .lips: lips
        case .voice: voice
        case .whisper: whisper
        case .onlyMe: onlyMe
        case .firstWhisper: firstWhisper
        case .betterEnglish: betterEnglish
        case .betterRussian: betterRussian
        }
    }

    /// A lesson was read. Its own page asks for the whisper next, so Home
    /// doesn't ask again on the same day.
    public mutating func recordLesson(at now: Date) {
        voice.lastShownAt = now
    }

    /// Somebody who has just turned "Only me" off wants to write everyone.
    public mutating func recordTurnedOff(at now: Date) {
        onlyMe.lastShownAt = now
    }

    /// Most recent timestamp any voice/whisper offer was shown.
    public var lastShownAt: Date? {
        let offers = [voice, whisper, onlyMe, firstWhisper, betterEnglish, betterRussian, lips]
        return (offers.map(\.lastShownAt) + [otherHintAt]).compactMap { $0 }.max()
    }

    public func canSuggest(at now: Date) -> Bool {
        guard let lastShownAt else { return true }
        return now.timeIntervalSince(lastShownAt) >= VoiceOfferPolicy.minimumInterval
    }

    public mutating func recordShown(_ kind: VoiceOfferKind, at now: Date) {
        switch kind {
        case .lips:
            lips.shownCount += 1
            lips.lastShownAt = now
        case .voice:
            voice.shownCount += 1
            voice.lastShownAt = now
        case .whisper:
            whisper.shownCount += 1
            whisper.lastShownAt = now
        case .onlyMe:
            onlyMe.shownCount += 1
            onlyMe.lastShownAt = now
        case .firstWhisper:
            firstWhisper.shownCount += 1
            firstWhisper.lastShownAt = now
        case .betterEnglish:
            betterEnglish.shownCount += 1
            betterEnglish.lastShownAt = now
        case .betterRussian:
            betterRussian.shownCount += 1
            betterRussian.lastShownAt = now
        }
    }

    public mutating func recordRussianDictation(cap: Int = RussianModelOfferPolicy.requiredDictations) {
        guard cap > 0, russianDictations < cap else { return }
        russianDictations += 1
    }

    public mutating func recordNotNow(_ kind: VoiceOfferKind, at now: Date) {
        switch kind {
        case .lips:
            lips.notNowCount += 1
            lips.lastShownAt = now
        case .voice:
            voice.notNowCount += 1
            voice.lastShownAt = now
        case .whisper:
            whisper.notNowCount += 1
            whisper.lastShownAt = now
        case .onlyMe:
            onlyMe.notNowCount += 1
            onlyMe.lastShownAt = now
        case .firstWhisper:
            firstWhisper.notNowCount += 1
            firstWhisper.lastShownAt = now
        case .betterEnglish:
            betterEnglish.notNowCount += 1
            betterEnglish.lastShownAt = now
        case .betterRussian:
            betterRussian.notNowCount += 1
            betterRussian.lastShownAt = now
        }
    }
}

/// Pure policy deciding when Home offers to teach the person's voice or
/// whisper after a finished dictation.
///
/// Rules:
/// - Voice offer: another voice was clearly heard and no voice is taught yet.
/// - Whisper offer: the take sounded whispered, a voice is taught, and no
///   whispered sample exists yet.
/// - Only me: another voice was clearly heard, the person's own is taught, and everybody
///   is written. Not on the day on which they turned it off.
/// - First whisper: whoever has the English model and whispers English hears once
///   that Ramble can learn it. A taught whisper is followed more closely.
/// - Better English, better Russian: whoever whispers in one of them without its model is
///   asked once whether they want it, and once more on another day if they said nothing.
/// - At most once a day (`minimumInterval = 86_400` s), measured via the
///   explicit `now` clock parameter.
/// - At most three times in all per offer kind, the first whisper once.
/// - Never again for whoever answered "Not now" twice while it still was a card.
/// - Never while something records.
public enum VoiceOfferPolicy {
    /// Minimum time between any two offers (24 hours: at most once a day).
    public static let minimumInterval: TimeInterval = 86_400
    /// Lifetime display cap per offer kind.
    public static let maxTotalOffers = 3

    public static func maxTotalOffers(of kind: VoiceOfferKind) -> Int {
        switch kind {
        case .firstWhisper: 1
        case .betterEnglish, .betterRussian: 2
        case .voice, .whisper, .onlyMe, .lips: maxTotalOffers
        }
    }

    /// The sound comes from the finished take. No picture is needed to decide.
    public static func mayOfferLips(
        english: Bool, whispered: Bool, noisy: Bool, anotherVoice: Bool, canReadLips: Bool, used: Bool
    ) -> Bool {
        english && whispered && (noisy || anotherVoice) && canReadLips && !used
    }

    /// Whether a whisper would be worth a word at all, before any sound is looked at.
    /// `writesEnglish`: a second model wrote this take, and it was English. With a
    /// taught voice and "Everyone" chosen the lesson would change nothing.
    public static func mayOfferFirstWhisper(
        canTellVoices: Bool, hasTaughtVoice: Bool, hasWhisperedSample: Bool, isOnlyMe: Bool, writesEnglish: Bool
    ) -> Bool {
        canTellVoices && writesEnglish && !hasWhisperedSample && (!hasTaughtVoice || isOnlyMe)
    }
    /// Number of "Not now" clicks after which that offer never returns.
    public static let maxNotNowDismissals = 2

    /// About a download one "Not now" is an answer, and about a switch that is always in sight.
    public static func maxNotNowDismissals(of kind: VoiceOfferKind) -> Int {
        kind.model != nil || kind == .onlyMe ? 1 : maxNotNowDismissals
    }

    public struct Context: Sendable, Equatable {
        public var canTellVoices: Bool
        public var hasTaughtVoice: Bool
        public var hasWhisperedSample: Bool
        public var anotherVoiceHeard: Bool
        public var soundsWhispered: Bool
        public var isRecording: Bool
        /// The take passed `mayOfferFirstWhisper`.
        public var isFirstWhisper: Bool
        /// Whether only the person's own voice is written.
        public var isOnlyMe: Bool
        /// The language of the take, where the better model for it can be had and isn't here.
        public var lacksModel: SecondEar.Language?

        public init(
            canTellVoices: Bool,
            hasTaughtVoice: Bool,
            hasWhisperedSample: Bool,
            anotherVoiceHeard: Bool,
            soundsWhispered: Bool,
            isRecording: Bool,
            isFirstWhisper: Bool = false,
            isOnlyMe: Bool = true,
            lacksModel: SecondEar.Language? = nil
        ) {
            self.canTellVoices = canTellVoices
            self.hasTaughtVoice = hasTaughtVoice
            self.hasWhisperedSample = hasWhisperedSample
            self.anotherVoiceHeard = anotherVoiceHeard
            self.soundsWhispered = soundsWhispered
            self.isRecording = isRecording
            self.isFirstWhisper = isFirstWhisper
            self.isOnlyMe = isOnlyMe
            self.lacksModel = lacksModel
        }
    }

    public enum SuppressionReason: String, Sendable, Equatable {
        case cannotTellVoices
        case alreadyTaught
        case noSignal
        case recording
        case rateLimitedToday
        case maxOffersReached
        case dismissedTwice
    }

    public enum Decision: Sendable, Equatable {
        case offer(VoiceOfferKind)
        case suppress(SuppressionReason)
    }

    /// Which offer kind could apply given the user's current voice profile state,
    /// before inspecting any audio.
    public static func eligibleKind(
        canTellVoices: Bool,
        hasTaughtVoice: Bool,
        hasWhisperedSample: Bool
    ) -> VoiceOfferKind? {
        guard canTellVoices else { return nil }
        if !hasTaughtVoice { return .voice }
        if !hasWhisperedSample { return .whisper }
        return nil
    }

    /// Checks lifetime, "Not now", and once-a-day caps for `kind` at `now`.
    /// Returns `nil` when `kind` is allowed to appear.
    public static func canOffer(
        _ kind: VoiceOfferKind,
        state: VoiceOfferState,
        now: Date
    ) -> SuppressionReason? {
        let counter = state.counter(for: kind)
        if kind == .whisper || kind == .firstWhisper {
            if state.whisper.notNowCount >= maxNotNowDismissals - state.firstWhisper.notNowCount {
                return .dismissedTwice
            }
        }
        if counter.notNowCount >= maxNotNowDismissals(of: kind) {
            return .dismissedTwice
        }
        if counter.shownCount >= maxTotalOffers(of: kind) {
            return .maxOffersReached
        }
        if !state.canSuggest(at: now) {
            return .rateLimitedToday
        }
        return nil
    }

    /// Pure decision without mutating `state`.
    public static func decide(
        context: Context,
        state: VoiceOfferState,
        now: Date
    ) -> Decision {
        let model = context.soundsWhispered ? context.lacksModel.map(VoiceOfferKind.init(better:)) : nil
        guard context.canTellVoices || model != nil else { return .suppress(.cannotTellVoices) }
        guard !context.isRecording else { return .suppress(.recording) }
        // First the model that hears whispers better, and then the lesson that it learns from.
        if let model {
            return canOffer(model, state: state, now: now).map(Decision.suppress) ?? .offer(model)
        }
        if context.isFirstWhisper, context.soundsWhispered, !context.hasWhisperedSample {
            return canOffer(.firstWhisper, state: state, now: now).map(Decision.suppress) ?? .offer(.firstWhisper)
        }
        if context.hasTaughtVoice, !context.isOnlyMe, context.anotherVoiceHeard {
            return canOffer(.onlyMe, state: state, now: now).map(Decision.suppress) ?? .offer(.onlyMe)
        }
        guard let kind = eligibleKind(
            canTellVoices: context.canTellVoices,
            hasTaughtVoice: context.hasTaughtVoice,
            hasWhisperedSample: context.hasWhisperedSample
        ) else {
            return .suppress(.alreadyTaught)
        }
        switch kind {
        case .voice:
            guard context.anotherVoiceHeard else { return .suppress(.noSignal) }
        case .whisper, .onlyMe, .firstWhisper, .betterEnglish, .betterRussian, .lips:
            guard context.soundsWhispered else { return .suppress(.noSignal) }
        }
        if let suppression = canOffer(kind, state: state, now: now) {
            return .suppress(suppression)
        }
        return .offer(kind)
    }

    /// Evaluates the offer policy and records the impression in `state` only
    /// when the decision is `.offer`.
    public static func evaluateAndRecord(
        context: Context,
        state: inout VoiceOfferState,
        now: Date
    ) -> Decision {
        let decision = decide(context: context, state: state, now: now)
        if case let .offer(kind) = decision {
            state.recordShown(kind, at: now)
        }
        return decision
    }
}

/// Visible offer sentences, in all 26 languages via `Localizable.strings`.
public enum VoiceOfferCopy {
    public static func message(
        for kind: VoiceOfferKind,
        language: AppLanguage = L10n.shared.language
    ) -> String {
        switch kind {
        case .voice, .onlyMe:
            return L10n.tr("Someone else was talking. Keep just your words?", language: language)
        case .lips:
            return L10n.tr("It was noisy. Try lip reading for English whispers?", language: language)
        case .whisper, .firstWhisper:
            return L10n.tr("Whispering? Ramble makes fewer mistakes once it knows your whisper.", language: language)
        case .betterEnglish:
            return L10n.tr("Whispering in English? A better speech model makes fewer mistakes.", language: language)
        case .betterRussian:
            return L10n.tr(
                "Dictating in Russian? Try a more accurate model.",
                language: language
            )
        }
    }
}
