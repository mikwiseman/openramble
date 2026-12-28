import Foundation

/// Finds stretches of a take where the owner most likely spoke and nothing was
/// written, picks at most one stretch for one extra reading (with 0.5 s of
/// sound on both sides), and joins its words cleanly at their times.
///
/// Pure policy, no I/O, no clock, no audio hardware, no logging of text.
/// Behind `DictationController.findsLostWords` (off by default).
///
/// Invariants:
/// - Never detects, reads, or inserts words inside `RefusedSound`.
/// - Never asks for more than one extra reading per take (`maximumExtraReadings == 1`).
/// - Never asks for more than `SecondEarSource.longestTake` (30 s) of audio.
/// - Weights long stretches (`>= 3.0 s`) inside a Russian take highest and allows
///   reading them from the raw sound instead of the cleaned one.
/// - Covers missing leading words (up to 10+ words) after a change of language,
///   English to Russian and back, both mid-take and across consecutive takes.
/// - Deduplicates both joins (including clipped boundary words and digit/word or
///   punctuation code spellings) and leaves existing numbers and codes untouched.
public enum LostWords {
    /// Sample rate shared across the dictation pipeline.
    public static let sampleRate = 16_000
    /// Shortest uncovered owner-speech stretch worth one extra reading (seconds).
    public static let minimumDuration: TimeInterval = 0.8
    /// Shortest stretch the app reads once more (seconds). Shorter ones brought
    /// as many added words as found ones on the practice takes.
    public static let minimumDurationToRead: TimeInterval = 1.2
    /// Words in Latin letters a take has to have before anything is read again.
    /// In a purely Russian take the second reading mostly wrote what a stranger
    /// said into a pause; between two languages it finds the clause that the
    /// recognizer of the other language left out.
    public static let minimumEnglishWords = 2
    /// Sound included on each side of the missing stretch for context (seconds).
    public static let contextPadding: TimeInterval = 0.5
    /// Longest audio slice handed to a single extra reading (30 s).
    public static let maximumReadDuration: TimeInterval = Double(SecondEarSource.longestTake) / Double(sampleRate)
    /// Hard cap on extra readings per take.
    public static let maximumExtraReadings = 1
    /// Leading words after a change of language explicitly covered when missing.
    public static let languageChangeWordWindow = 10
    /// Threshold for a long missing stretch inside a Russian take (seconds),
    /// weighted highest and allowed to read raw sound instead of cleaned sound.
    public static let longRussianInteriorDuration: TimeInterval = 3.0
    /// Duration of one loudness envelope frame (20 ms, `LoudnessEnvelope.frame`).
    public static let loudnessStep: TimeInterval = Double(LoudnessEnvelope.frame) / Double(sampleRate)
    /// Duration of one Voice Lock FDDT mark row (80 ms, `LeadingEarSource.step`).
    public static let markStep: TimeInterval = Double(LeadingEarSource.step) / Double(sampleRate)

    // MARK: - Acoustic & voice-mark thresholds

    /// Minimum 20 ms high-passed RMS above digital floor (~ -54 dBFS), keeping
    /// quiet owner speech while rejecting silence.
    public static let minimumSpeechRMS: Float = 0.002
    /// Minimum mean voiced owner likeness `(sim_short + sim_long) / 2` on recorded FDDT rows.
    public static let minimumRecordedMeanLikeness: Double = 0.18
    /// Minimum peak/loudest voiced owner likeness on recorded FDDT rows (`VoiceLockGate.theta`).
    public static let minimumRecordedPeakLikeness: Float = 0.20
    /// Minimum cleaned-mix loudest-fifth owner likeness (`LoudEmptyTake.leastLoudest`).
    public static let minimumCleanedLoudestLikeness: Float = LoudEmptyTake.leastLoudest
    /// Minimum cleaned-mix mean voiced owner likeness (`LoudEmptyTake.leastLikeness`).
    public static let minimumCleanedMeanLikeness: Double = LoudEmptyTake.leastLikeness
    /// Short-window likeness strictly below this marks another voice intruding on a step.
    public static let otherVoiceStepLikeness: Float = 0.18
    /// Maximum unvoiced dip (0.24 s = 3 FDDT rows) bridged inside one continuous speech stretch.
    public static let maximumBridgeDip: TimeInterval = 0.24
    /// Minimum fraction of voiced time inside a detected stretch (excludes breath and choppy laughter).
    public static let minimumVoicedShare: Double = 0.50
    /// Minimum longest contiguous voiced run inside a stretch (0.24 s; excludes staccato laughter).
    public static let minimumContiguousVoiced: TimeInterval = 0.24
    /// Minimum envelope modulation (coefficient of variation) when judging speech
    /// from loudness alone without voice marks (excludes steady music and breath).
    public static let minimumUnlockedModulationCV: Double = 0.18
    /// Minimum 90th-to-10th-percentile loudness spread in dB without voice marks.
    public static let minimumUnlockedSpreadDB: Double = 4.5
    /// Minimum active-frame share without voice marks (excludes staccato laughter).
    public static let minimumUnlockedActiveShare: Double = 0.50
    /// Minimum longest contiguous active loudness run without voice marks.
    public static let minimumUnlockedContiguousActive: TimeInterval = 0.24

    private static let durationEpsilon: TimeInterval = 1e-6

    // MARK: - Public Types

    /// What Voice Lock decided about whose voice is in this take.
    public enum LockJudgement: Sendable, Equatable {
        /// Voice Lock is off for this take.
        case unlocked
        /// Voice Lock is active and did not judge the take to be a stranger only.
        case lockedOwnerAllowed
        /// Voice Lock judged the take to be a stranger only (`suppressAll` / `suppressStranger`).
        case strangerOnly
        /// Voice Lock could not check the voice (missing/damaged speaker model).
        case unavailable
        /// Per-word Voice Lock filter ran (removed words' spans must also be in `refused`).
        case filteredWords(removedAny: Bool)

        public var isLocked: Bool {
            switch self {
            case .unlocked: return false
            case .lockedOwnerAllowed, .strangerOnly, .unavailable, .filteredWords: return true
            }
        }
    }

    /// Why a missing stretch was flagged.
    public enum Cause: Sendable, Equatable {
        /// Whole take came out without a word while the owner likely spoke.
        case emptyTake
        /// A stretch of >= 0.8 s vanished inside, before, or after written words.
        case missingSpeech
        /// First words (up to 10+) right after a change of language (EN <-> RU) are missing.
        case afterLanguageChange(from: SecondEar.Language, to: SecondEar.Language)
    }

    /// Which audio buffer the extra reading should read.
    public enum AudioSource: String, Sendable, Equatable {
        /// Recorded (raw) 16 kHz microphone audio.
        case raw
        /// Half-cleaned mix (`HalfCleaned`).
        case cleaned
    }

    /// Which reader should perform the single extra reading for a stretch.
    public enum ReaderChoice: Sendable, Equatable {
        /// Voice-taught Russian helper (`LeadingEarSource`), timed & Voice-Lock-conditioned.
        case russianTaughtHelper(audio: AudioSource)
        /// Voice-taught English helper (`LeadingEnglishSource` with voice), Voice-Lock-conditioned.
        case englishTaughtHelper(audio: AudioSource)
        /// Plain helper for `language` (`SecondEarSource.readers[language]`), untimed.
        case languageHelper(SecondEar.Language, audio: AudioSource)
        /// Voice 5.1 (timed & bilingual) on either cleaned sound or raw sound.
        case voice51(audio: AudioSource)
    }

    /// Which readers are available for this take.
    public struct AvailableReaders: Sendable, Equatable {
        public let hasRussianTaughtHelper: Bool
        public let hasEnglishTaughtHelper: Bool
        public let helperLanguages: Set<SecondEar.Language>
        public let hasCleanedVoice51: Bool
        public let hasRawVoice51: Bool

        public init(
            hasRussianTaughtHelper: Bool = false,
            hasEnglishTaughtHelper: Bool = false,
            helperLanguages: Set<SecondEar.Language> = [],
            hasCleanedVoice51: Bool = false,
            hasRawVoice51: Bool = false
        ) {
            self.hasRussianTaughtHelper = hasRussianTaughtHelper
            self.hasEnglishTaughtHelper = hasEnglishTaughtHelper
            self.helperLanguages = helperLanguages
            self.hasCleanedVoice51 = hasCleanedVoice51
            self.hasRawVoice51 = hasRawVoice51
        }
    }

    /// Pure inputs describing one take after initial recognition.
    public struct Input: Sendable, Equatable {
        public let words: [ASRResult.Word]
        public let duration: TimeInterval
        public let loudness: [Float]
        public let voiceMarks: [Float]
        public let cleanedVoiceMarks: [Float]
        public let whisperSteps: [WhisperMode.Step]
        public let lockJudgement: LockJudgement
        public let refused: RefusedSound
        public let previousLanguage: SecondEar.Language?

        public init(
            words: [ASRResult.Word],
            duration: TimeInterval,
            loudness: [Float] = [],
            voiceMarks: [Float] = [],
            cleanedVoiceMarks: [Float] = [],
            whisperSteps: [WhisperMode.Step] = [],
            lockJudgement: LockJudgement,
            refused: RefusedSound = .none,
            previousLanguage: SecondEar.Language? = nil
        ) {
            self.words = words
            self.duration = duration
            self.loudness = loudness
            self.voiceMarks = voiceMarks
            self.cleanedVoiceMarks = cleanedVoiceMarks
            self.whisperSteps = whisperSteps
            self.lockJudgement = lockJudgement
            self.refused = refused
            self.previousLanguage = previousLanguage
        }
    }

    /// One detected stretch of missing owner speech.
    public struct Stretch: Sendable, Equatable {
        /// The missing speech interval in seconds from take start (`>= 0.8 s`).
        public let time: Range<TimeInterval>
        /// Audio interval to read: `time` padded by 0.5 s on both sides,
        /// clamped to `[0, duration]` and `<= 30 s`.
        public let readTime: Range<TimeInterval>
        /// Exact 16 kHz sample range corresponding to `readTime`.
        public let readSamples: Range<Int>
        /// Expected language of the missing words, when known.
        public let language: SecondEar.Language?
        /// Why this stretch was flagged.
        public let cause: Cause
        /// Whether another voice is also heard in this stretch ("both at once").
        public let hasOtherVoice: Bool
        /// Whether written words exist on both sides of this stretch.
        public let isInterior: Bool
        /// Owner likeness / confidence score (higher = stronger evidence).
        public let ownerScore: Double

        public init(
            time: Range<TimeInterval>,
            readTime: Range<TimeInterval>,
            readSamples: Range<Int>,
            language: SecondEar.Language?,
            cause: Cause,
            hasOtherVoice: Bool,
            isInterior: Bool = false,
            ownerScore: Double
        ) {
            self.time = time
            self.readTime = readTime
            self.readSamples = readSamples
            self.language = language
            self.cause = cause
            self.hasOtherVoice = hasOtherVoice
            self.isInterior = isInterior
            self.ownerScore = ownerScore
        }

        /// Duration of the missing stretch in seconds.
        public var duration: TimeInterval { time.upperBound - time.lowerBound }

        /// Long stretch (`>= 3.0 s`) inside a non-empty Russian take: weighted highest
        /// and allowed to use the raw sound instead of the cleaned one.
        public var isLongRussianInterior: Bool {
            cause != .emptyTake
                && language == .russian
                && duration + LostWords.durationEpsilon >= LostWords.longRussianInteriorDuration
        }

        public var isAfterLanguageChange: Bool {
            if case .afterLanguageChange = cause { return true }
            return false
        }
    }

    /// What one extra reading returned.
    public enum Reading: Sendable, Equatable {
        /// Timed words on the take's clock.
        case timed([ASRResult.Word])
        /// Untimed text read from `stretch.readSamples`.
        case untimed(String)
    }

    /// Result of joining an extra reading into the existing take.
    public struct Joined: Sendable, Equatable {
        public let text: String
        public let words: [ASRResult.Word]
        public let insertedWords: [ASRResult.Word]
        public let didChange: Bool

        public init(text: String, words: [ASRResult.Word], insertedWords: [ASRResult.Word], didChange: Bool) {
            self.text = text
            self.words = words
            self.insertedWords = insertedWords
            self.didChange = didChange
        }
    }

    // MARK: - Loudness helper

    /// Computes 20 ms high-passed RMS frames (`LoudnessEnvelope`) from 16 kHz mono samples.
    public static func loudnessFrames(of samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        var envelope = LoudnessEnvelope()
        for sample in samples {
            envelope.push(sample.isFinite ? sample : 0)
        }
        return envelope.finish()
    }

    // MARK: - Finding missing stretches

    /// Finds all stretches of >= 0.8 s where the owner most likely spoke and
    /// nothing was written, strictly excluding `RefusedSound`.
    public static func find(_ input: Input) -> [Stretch] {
        guard input.duration.isFinite, input.duration + durationEpsilon >= minimumDuration else { return [] }
        switch input.lockJudgement {
        case .strangerOnly, .unavailable:
            return []
        case .unlocked, .lockedOwnerAllowed, .filteredWords:
            break
        }

        let duration = input.duration
        let totalSamples = max(0, Int((duration * Double(sampleRate)).rounded()))
        let validWords = sanitizedWords(input.words, duration: duration)

        let recordedRows = parseMarks(input.voiceMarks)
        let cleanedRows = parseMarks(input.cleanedVoiceMarks)
        let whisperSteps = input.whisperSteps.filter {
            $0.spokenLong.isFinite && $0.whisperedLong.isFinite && $0.loudness.isFinite
        }
        let hasVoiceMarks = !recordedRows.isEmpty || !cleanedRows.isEmpty || !whisperSteps.isEmpty
        if input.lockJudgement.isLocked, !hasVoiceMarks {
            // Locked takes fail closed without positive voice-mark evidence.
            return []
        }

        let loudness = input.loudness.map { $0.isFinite && $0 >= 0 ? $0 : 0 }
        if !hasVoiceMarks, loudness.isEmpty {
            return []
        }

        let uncovered = uncoveredIntervals(
            duration: duration,
            words: validWords,
            refused: input.refused
        )
        guard !uncovered.isEmpty else { return [] }

        let roomStats = unlockedRoomStats(loudness: loudness)
        var results: [Stretch] = []

        for gap in uncovered {
            let candidates: [(range: Range<TimeInterval>, hasOtherVoice: Bool, ownerScore: Double)]
            if hasVoiceMarks {
                candidates = detectFromVoiceMarks(
                    in: gap,
                    recorded: recordedRows,
                    cleaned: cleanedRows,
                    whisper: whisperSteps,
                    loudness: loudness,
                    isLocked: input.lockJudgement.isLocked
                )
            } else {
                candidates = detectFromLoudnessOnly(
                    in: gap,
                    loudness: loudness,
                    roomStats: roomStats
                )
            }

            for candidate in candidates {
                let (stretchTime, readTime, readSamples) = paddedWindow(
                    for: candidate.range,
                    duration: duration,
                    totalSamples: totalSamples,
                    recorded: recordedRows,
                    cleaned: cleanedRows,
                    loudness: loudness
                )
                guard stretchTime.upperBound - stretchTime.lowerBound + durationEpsilon >= minimumDuration,
                      !readSamples.isEmpty else { continue }

                let (cause, language, isInterior) = classifyStretch(
                    stretchTime,
                    words: validWords,
                    previousLanguage: input.previousLanguage
                )
                results.append(Stretch(
                    time: stretchTime,
                    readTime: readTime,
                    readSamples: readSamples,
                    language: language,
                    cause: cause,
                    hasOtherVoice: candidate.hasOtherVoice,
                    isInterior: isInterior,
                    ownerScore: candidate.ownerScore
                ))
            }
        }

        return results.sorted { $0.time.lowerBound < $1.time.lowerBound }
    }

    /// Selects at most ONE stretch for the single extra reading allowed per take.
    ///
    /// Priority order:
    /// 1. Long stretches (`>= 3.0 s`) inside a non-empty Russian take.
    /// 2. Missing stretches right after a change of language (EN <-> RU).
    /// 3. Interior missing speech stretches (`words` on both sides).
    /// 4. Remaining missing stretches and empty takes.
    /// Within each tier, prefers the longest stretch, then highest owner score, then earliest start.
    public static func select(_ input: Input) -> Stretch? {
        let found = find(input)
        return found.max { lhs, rhs in
            let lTier = selectionTier(lhs)
            let rTier = selectionTier(rhs)
            if lTier != rTier { return lTier < rTier }
            if abs(lhs.duration - rhs.duration) > 0.05 { return lhs.duration < rhs.duration }
            if abs(lhs.ownerScore - rhs.ownerScore) > 0.02 { return lhs.ownerScore < rhs.ownerScore }
            return lhs.time.lowerBound > rhs.time.lowerBound
        }
    }

    private static func selectionTier(_ stretch: Stretch) -> Int {
        if stretch.isLongRussianInterior { return stretch.isInterior ? 4 : 3 }
        if stretch.isAfterLanguageChange { return 2 }
        if stretch.isInterior { return 1 }
        return 0
    }

    // MARK: - What the app reads again

    /// Who may fill a gap, and in which takes.
    public enum Filling: Sendable, Equatable {
        /// The counted form, which the app uses: a take with English in it
        /// (`isWorthALook`), a stretch of at least `minimumDurationToRead`, the
        /// Russian helper alone (`readerInTheApp`), and in a take without a
        /// Russian word only what brings one.
        case russianHelperBetweenLanguages
        /// Every reader of `chooseReader`, in every take. It put more words in
        /// than it found, so only tests use it.
        case everyReader
    }

    /// Whether a second look at a take is worth its time at all: something in
    /// English is written.
    public static func isWorthALook(_ words: [ASRResult.Word]) -> Bool {
        var found = 0
        for word in words {
            let letters = word.text.unicodeScalars.filter { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
            if letters.count >= 2 { found += 1 }
            if found >= minimumEnglishWords { return true }
        }
        return false
    }

    /// Whether a word in Cyrillic letters stands there.
    public static func hasRussian(_ words: [ASRResult.Word]) -> Bool {
        words.contains { word in
            word.text.unicodeScalars.count { ("а"..."я").contains($0) || ("А"..."Я").contains($0) || $0 == "ё" || $0 == "Ё" } >= 2
        }
    }

    /// The one reader the app uses for a missing stretch: the Russian helper
    /// with the person's voice. It writes both languages and keeps silent where
    /// somebody else speaks; the English helper and Voice 5.1 filled gaps with
    /// other people's words (counted on 1,199 practice takes, 26 December 2026).
    public static func readerInTheApp(
        for stretch: Stretch,
        lockJudgement: LockJudgement,
        available: AvailableReaders
    ) -> ReaderChoice? {
        guard lockJudgement != .strangerOnly, lockJudgement != .unavailable, available.hasRussianTaughtHelper,
              stretch.time.upperBound - stretch.time.lowerBound + durationEpsilon >= minimumDurationToRead
        else { return nil }
        return .russianTaughtHelper(audio: stretch.hasOtherVoice && !stretch.isLongRussianInterior ? .cleaned : .raw)
    }

    // MARK: - Choosing the single reader

    /// Chooses the one reader (if any) permitted for `stretch`, honoring
    /// `RefusedSound`, Voice Lock safety, and raw-sound permission for long
    /// interior Russian stretches.
    public static func chooseReader(
        for stretch: Stretch,
        lockJudgement: LockJudgement,
        refused: RefusedSound,
        available: AvailableReaders,
        fallbackLanguage: SecondEar.Language? = nil
    ) -> ReaderChoice? {
        guard lockJudgement != .strangerOnly, lockJudgement != .unavailable else { return nil }
        let untimedOK = refused.allowsUntimed(stretch.readSamples)
        let targetLanguage = stretch.language ?? fallbackLanguage

        // Long stretches (>= 3.0 s) inside a Russian take: allow raw sound
        // instead of waiting for or distorting through the cleaner.
        if stretch.isLongRussianInterior {
            if available.hasRussianTaughtHelper {
                return .russianTaughtHelper(audio: .raw)
            }
            if !lockJudgement.isLocked || !stretch.hasOtherVoice {
                if available.helperLanguages.contains(.russian), untimedOK {
                    return .languageHelper(.russian, audio: .raw)
                }
            }
            if available.hasRawVoice51 {
                return .voice51(audio: .raw)
            }
            if available.hasCleanedVoice51 {
                return .voice51(audio: .cleaned)
            }
            return nil
        }

        if lockJudgement.isLocked {
            // Empty take without a known written language: prefer bilingual
            // Voice 5.1 on the cleaned sound so both English and Russian work in one pass.
            if stretch.cause == .emptyTake, stretch.language == nil {
                if available.hasCleanedVoice51 {
                    return .voice51(audio: .cleaned)
                }
                if targetLanguage == .english, available.hasEnglishTaughtHelper, untimedOK {
                    return .englishTaughtHelper(audio: stretch.hasOtherVoice ? .cleaned : .raw)
                }
                if available.hasRussianTaughtHelper {
                    return .russianTaughtHelper(audio: stretch.hasOtherVoice ? .cleaned : .raw)
                }
                if available.hasEnglishTaughtHelper, untimedOK {
                    return .englishTaughtHelper(audio: stretch.hasOtherVoice ? .cleaned : .raw)
                }
                if !stretch.hasOtherVoice, untimedOK, let lang = targetLanguage, available.helperLanguages.contains(lang) {
                    return .languageHelper(lang, audio: .raw)
                }
                return nil
            }

            switch targetLanguage {
            case .russian:
                if available.hasRussianTaughtHelper {
                    return .russianTaughtHelper(audio: stretch.hasOtherVoice ? .cleaned : .raw)
                }
                if available.hasCleanedVoice51 {
                    return .voice51(audio: .cleaned)
                }
                if !stretch.hasOtherVoice, available.helperLanguages.contains(.russian), untimedOK {
                    return .languageHelper(.russian, audio: .raw)
                }
                if stretch.isAfterLanguageChange, available.hasRawVoice51 {
                    return .voice51(audio: .raw)
                }
                return nil

            case .english:
                if available.hasEnglishTaughtHelper, untimedOK {
                    return .englishTaughtHelper(audio: stretch.hasOtherVoice ? .cleaned : .raw)
                }
                if available.hasCleanedVoice51 {
                    return .voice51(audio: .cleaned)
                }
                if !stretch.hasOtherVoice, available.helperLanguages.contains(.english), untimedOK {
                    return .languageHelper(.english, audio: .raw)
                }
                if stretch.isAfterLanguageChange, available.hasRawVoice51 {
                    return .voice51(audio: .raw)
                }
                return nil

            case nil:
                if available.hasCleanedVoice51 {
                    return .voice51(audio: .cleaned)
                }
                if available.hasRussianTaughtHelper {
                    return .russianTaughtHelper(audio: stretch.hasOtherVoice ? .cleaned : .raw)
                }
                if available.hasEnglishTaughtHelper, untimedOK {
                    return .englishTaughtHelper(audio: stretch.hasOtherVoice ? .cleaned : .raw)
                }
                return nil
            }
        }

        // Voice Lock is off: prefer the helper for the language, else cleaned/raw Voice 5.1.
        if let lang = targetLanguage, available.helperLanguages.contains(lang), untimedOK {
            return .languageHelper(lang, audio: .raw)
        }
        if available.hasCleanedVoice51 {
            return .voice51(audio: .cleaned)
        }
        if untimedOK {
            if available.helperLanguages.contains(.russian) {
                return .languageHelper(.russian, audio: .raw)
            }
            if available.helperLanguages.contains(.english) {
                return .languageHelper(.english, audio: .raw)
            }
        }
        if stretch.isAfterLanguageChange, available.hasRawVoice51 {
            return .voice51(audio: .raw)
        }
        return nil
    }

    // MARK: - Joining words cleanly at their times

    /// Joins one extra reading for `stretch` into `original`, honoring
    /// `RefusedSound`, preventing doubling at either join, and leaving existing
    /// numbers and codes untouched.
    public static func join(
        _ reading: Reading,
        for stretch: Stretch,
        into original: [ASRResult.Word],
        refused: RefusedSound = .none
    ) -> Joined {
        let unchanged = Joined(
            text: original.map(\.text).joined(separator: " "),
            words: original,
            insertedWords: [],
            didChange: false
        )

        // Split existing words around the stretch without altering any original word.
        let orderedOriginal = original.enumerated().sorted { lhs, rhs in
            let lMid = wordMidpoint(lhs.element)
            let rMid = wordMidpoint(rhs.element)
            return lMid == rMid ? lhs.offset < rhs.offset : lMid < rMid
        }.map(\.element)

        let leftWords = orderedOriginal.filter { wordMidpoint($0) < stretch.time.lowerBound }
        let rightWords = orderedOriginal.filter { wordMidpoint($0) >= stretch.time.upperBound }
        // Never overwrite or drop any existing word that already lies inside `stretch.time`.
        guard leftWords.count + rightWords.count == orderedOriginal.count else { return unchanged }

        var candidates: [ASRResult.Word]
        let isTimed: Bool
        switch reading {
        case let .untimed(rawText):
            guard refused.allowsUntimed(stretch.readSamples) else { return unchanged }
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard EmptyTakeFallback.hasSpokenContent(trimmed) else { return unchanged }
            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            candidates = tokens.map { ASRResult.Word(text: $0, start: stretch.time.lowerBound, end: stretch.time.upperBound) }
            isTimed = false

        case let .timed(rawWords):
            let normalized = rawWords.compactMap { word -> ASRResult.Word? in
                guard word.start.isFinite, word.end.isFinite,
                      !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let s = max(0, word.start)
                let e = max(s, word.end)
                return ASRResult.Word(text: word.text, start: s, end: e, confidence: word.confidence)
            }
            let allowed = refused.allowedWords(normalized)
                .enumerated()
                .sorted { lhs, rhs in
                    let lMid = wordMidpoint(lhs.element)
                    let rMid = wordMidpoint(rhs.element)
                    return lMid == rMid ? lhs.offset < rhs.offset : lMid < rMid
                }
                .map(\.element)
            guard !allowed.isEmpty else { return unchanged }
            // Clip out words clearly inside the left/right context pads or overlapping existing words.
            candidates = allowed.filter { word in
                let mid = (word.start + word.end) / 2
                if !leftWords.isEmpty, mid < stretch.time.lowerBound - 0.05 { return false }
                if !rightWords.isEmpty, mid >= stretch.time.upperBound + 0.05 { return false }
                if orderedOriginal.contains(where: { overlapsSignificantly(word, $0) }) { return false }
                return true
            }
            isTimed = true
        }

        guard !candidates.isEmpty else { return unchanged }

        let leftPadWords = leftWords.filter { $0.end >= stretch.readTime.lowerBound - 0.1 }
        let rightPadWords = rightWords.filter { $0.start <= stretch.readTime.upperBound + 0.1 }

        // Strip overlapping boundary tokens on the left join, then on the right join.
        candidates = stripLeftBoundary(
            candidates,
            leftWords: leftWords,
            leftPadCount: leftPadWords.count,
            cause: stretch.cause,
            isTimed: isTimed
        )
        candidates = stripRightBoundary(
            candidates,
            rightWords: rightWords,
            rightPadCount: rightPadWords.count,
            isTimed: isTimed
        )

        // Drop bare punctuation-only remnants after boundary stripping.
        guard candidates.contains(where: { EmptyTakeFallback.hasSpokenContent($0.text) }) else {
            return unchanged
        }

        // Guard against fusing a boundary number fragment into a neighboring original number.
        if createsInventedBoundaryNumber(left: leftWords, inserted: candidates, right: rightWords) {
            return unchanged
        }

        // Clean join capitalization & spurious slice-ending period without touching numbers or codes.
        candidates = polishJoinEdges(candidates, leftWords: leftWords, rightWords: rightWords)

        // Assign monotonic timestamps inside the stretch (or preserve/clamp timed words).
        let timedInserted = assignTimings(
            candidates,
            isTimed: isTimed,
            stretch: stretch.time,
            leftEnd: leftWords.last?.end,
            rightStart: rightWords.first?.start
        )

        // Final RefusedSound check on timed words (belt and suspenders).
        let safeInserted = refused.allowedWords(timedInserted)
        guard !safeInserted.isEmpty,
              safeInserted.contains(where: { EmptyTakeFallback.hasSpokenContent($0.text) }) else {
            return unchanged
        }

        let merged = leftWords + safeInserted + rightWords
        let text = merged.map(\.text).joined(separator: " ")
        return Joined(text: text, words: merged, insertedWords: safeInserted, didChange: true)
    }

    // MARK: - Language Helpers

    /// Dominant language (Russian vs English) of a sequence of words, ignoring
    /// neutral numbers/punctuation and non-Russian Cyrillic (Ukrainian/Bulgarian).
    public static func dominantLanguage(of words: [ASRResult.Word]) -> SecondEar.Language? {
        let joined = words.map(\.text).joined(separator: " ")
        if CyrillicLanguage.isNotRussian(joined) { return nil }
        var ru = 0
        var en = 0
        for word in words {
            switch wordLanguage(word.text) {
            case .russian: ru += 1
            case .english: en += 1
            case nil: break
            }
        }
        if ru == 0 && en == 0 { return nil }
        return ru >= en ? .russian : .english
    }

    static func wordLanguage(_ word: String) -> SecondEar.Language? {
        let hasRussian = word.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter)
        let hasLatin = word.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
        if hasRussian == hasLatin { return nil }
        return hasRussian ? .russian : .english
    }

    // MARK: - Internal: FDDT / Voice Mark Detection

    private struct MarkRow {
        let short: Float
        let long: Float
        let energy: Float
        let voiced: Bool
    }

    private struct LikenessStats {
        let mean: Double
        let loudest: Float
        let topLikeness: Float
        let otherVoiceShare: Double
        let voicedCount: Int
    }

    private static func parseMarks(_ raw: [Float]) -> [MarkRow] {
        guard !raw.isEmpty, raw.count.isMultiple(of: VoiceCleaning.markStride) else { return [] }
        let count = raw.count / VoiceCleaning.markStride
        var rows: [MarkRow] = []
        rows.reserveCapacity(count)
        for idx in 0..<count {
            let base = idx * VoiceCleaning.markStride
            let s = raw[base], l = raw[base + 1], e = raw[base + 2], v = raw[base + 3]
            if s.isFinite, l.isFinite, e.isFinite, v.isFinite {
                rows.append(MarkRow(short: s, long: l, energy: e, voiced: v > VoiceCleaning.voicedThreshold))
            } else {
                rows.append(MarkRow(short: 0, long: 0, energy: -10, voiced: false))
            }
        }
        return rows
    }

    private static func detectFromVoiceMarks(
        in gap: Range<TimeInterval>,
        recorded: [MarkRow],
        cleaned: [MarkRow],
        whisper: [WhisperMode.Step],
        loudness: [Float],
        isLocked: Bool
    ) -> [(range: Range<TimeInterval>, hasOtherVoice: Bool, ownerScore: Double)] {
        let totalRows = max(recorded.count, max(cleaned.count, whisper.count))
        guard totalRows > 0 else { return [] }

        let firstRow = max(0, Int(floor((gap.lowerBound + durationEpsilon) / markStep)))
        let lastRow = min(totalRows, Int(ceil((gap.upperBound - durationEpsilon) / markStep)))
        guard firstRow < lastRow else { return [] }

        func isRowVoiced(_ row: Int) -> Bool {
            if row < recorded.count, recorded[row].voiced { return true }
            if row < cleaned.count, cleaned[row].voiced { return true }
            if row < whisper.count, whisper[row].isVoiced { return true }
            return false
        }

        // Collect contiguous voiced sub-runs inside `gap`, then bridge short unvoiced
        // dips (<= maximumBridgeDip) only between real voiced sub-runs (>= 1 full
        // row = 80 ms), so a < 80 ms trailing/leading sliver of a neighboring word
        // is never bridged across silence into a missing stretch.
        var subRuns: [Range<Int>] = []
        var subStart: Int?
        for row in firstRow..<lastRow {
            if isRowVoiced(row) {
                if subStart == nil { subStart = row }
            } else if let start = subStart {
                subRuns.append(start..<row)
                subStart = nil
            }
        }
        if let start = subStart { subRuns.append(start..<lastRow) }

        func clampedDuration(_ range: Range<Int>) -> TimeInterval {
            let s = max(gap.lowerBound, Double(range.lowerBound) * markStep)
            let e = min(gap.upperBound, Double(range.upperBound) * markStep)
            return max(0, e - s)
        }

        let maxBridgeRows = Int((maximumBridgeDip / markStep).rounded())
        var runs: [Range<Int>] = []
        for sub in subRuns {
            let subDur = clampedDuration(sub)
            if let prev = runs.last,
               sub.lowerBound - prev.upperBound <= maxBridgeRows,
               clampedDuration(prev) + durationEpsilon >= markStep,
               subDur + durationEpsilon >= markStep {
                runs[runs.count - 1] = prev.lowerBound..<sub.upperBound
            } else {
                runs.append(sub)
            }
        }

        var accepted: [(range: Range<TimeInterval>, hasOtherVoice: Bool, ownerScore: Double)] = []
        for rowRange in runs {
            let start = max(gap.lowerBound, Double(rowRange.lowerBound) * markStep)
            let end = min(gap.upperBound, Double(rowRange.upperBound) * markStep)
            let span = end - start
            guard span + durationEpsilon >= minimumDuration else { continue }

            // Measure exact clamped voiced duration and longest contiguous voiced burst.
            var voicedDuration = 0.0
            var longestVoiced = 0.0
            var currentVoiced = 0.0
            for row in rowRange {
                let rStart = max(start, Double(row) * markStep)
                let rEnd = min(end, Double(row + 1) * markStep)
                let piece = max(0, rEnd - rStart)
                if isRowVoiced(row) {
                    voicedDuration += piece
                    currentVoiced += piece
                    if currentVoiced > longestVoiced { longestVoiced = currentVoiced }
                } else {
                    currentVoiced = 0
                }
            }
            guard voicedDuration / max(span, durationEpsilon) + 1e-6 >= minimumVoicedShare,
                  longestVoiced + durationEpsilon >= minimumContiguousVoiced else {
                continue
            }

            // If loudness is supplied, verify the stretch is not digital silence.
            if !loudness.isEmpty, !hasSpeechLevel(in: start..<end, loudness: loudness) {
                continue
            }

            let recStats = likenessStats(in: rowRange, rows: recorded)
            let clnStats = likenessStats(in: rowRange, rows: cleaned)

            let recordedOK: Bool = {
                guard let s = recStats else { return false }
                return s.mean >= minimumRecordedMeanLikeness
                    && max(s.loudest, s.topLikeness) >= minimumRecordedPeakLikeness
            }()
            let cleanedOK: Bool = {
                guard let s = clnStats else { return false }
                return s.loudest >= minimumCleanedLoudestLikeness
                    && s.mean >= minimumCleanedMeanLikeness
            }()
            let whisperScore: Double? = {
                guard !whisper.isEmpty else { return nil }
                let lo = min(rowRange.lowerBound, whisper.count)
                let hi = min(rowRange.upperBound, whisper.count)
                guard lo < hi else { return nil }
                let assessment = WhisperMode.assess(hasWhisperedMark: true, steps: Array(whisper[lo..<hi]))
                return assessment.isActive ? assessment.meanWhisperedLong : nil
            }()

            if isLocked {
                guard recordedOK || cleanedOK || whisperScore != nil else { continue }
            }

            let hasOtherVoice: Bool
            if let s = recStats {
                hasOtherVoice = s.otherVoiceShare >= VoiceCleaning.minimumOtherVoiceShare
                    || (cleanedOK && !recordedOK)
            } else {
                hasOtherVoice = cleanedOK && !recordedOK
            }

            let score = max(
                recStats?.mean ?? 0,
                max(clnStats?.mean ?? 0, whisperScore ?? 0)
            )
            accepted.append((start..<end, hasOtherVoice, score))
        }

        return accepted
    }

    private static func likenessStats(in rowRange: Range<Int>, rows: [MarkRow]) -> LikenessStats? {
        let lo = max(0, min(rowRange.lowerBound, rows.count))
        let hi = max(lo, min(rowRange.upperBound, rows.count))
        guard lo < hi else { return nil }

        var voiced: [MarkRow] = []
        for idx in lo..<hi where rows[idx].voiced {
            voiced.append(rows[idx])
        }
        guard !voiced.isEmpty else { return nil }

        let mean = voiced.reduce(0.0) { $0 + (Double($1.short) + Double($1.long)) / 2.0 } / Double(voiced.count)
        let energies = voiced.map { Double($0.energy) }
        let loudBorder = EyesDoor.quantile(0.8, of: energies) ?? energies[0]
        let loudSteps = voiced.filter { Double($0.energy) >= loudBorder }
        let loudest = Float(loudSteps.reduce(0.0) { $0 + Double($1.long) } / Double(max(1, loudSteps.count)))

        let combined = voiced.map { (Double($0.short) + Double($0.long)) / 2.0 }.sorted()
        let topBorder = EyesDoor.quantile(0.8, of: combined) ?? combined[0]
        let topSteps = combined.filter { $0 >= topBorder }
        let topLikeness = Float(topSteps.reduce(0.0, +) / Double(max(1, topSteps.count)))

        let otherCount = voiced.count { $0.short < otherVoiceStepLikeness }
        let otherShare = Double(otherCount) / Double(voiced.count)

        return LikenessStats(
            mean: mean,
            loudest: loudest,
            topLikeness: topLikeness,
            otherVoiceShare: otherShare,
            voicedCount: voiced.count
        )
    }

    // MARK: - Internal: Loudness-Only Detection (Unlocked Takes)

    private struct RoomStats {
        let floor: Float
        let activeThreshold: Float
    }

    private static func unlockedRoomStats(loudness: [Float]) -> RoomStats {
        guard !loudness.isEmpty else { return RoomStats(floor: 0, activeThreshold: minimumSpeechRMS) }
        let sorted = loudness.map(Double.init).sorted()
        let p05 = Float(EyesDoor.quantile(0.05, of: sorted) ?? 0)
        let p90 = Float(EyesDoor.quantile(0.90, of: sorted) ?? 0)
        let threshold = max(minimumSpeechRMS, min(p05 * 1.5, p90 * 0.22))
        return RoomStats(floor: p05, activeThreshold: threshold)
    }

    private static func hasSpeechLevel(in range: Range<TimeInterval>, loudness: [Float]) -> Bool {
        let lo = max(0, Int(floor((range.lowerBound + durationEpsilon) / loudnessStep)))
        let hi = min(loudness.count, Int(ceil((range.upperBound - durationEpsilon) / loudnessStep)))
        guard lo < hi else { return true }
        var peak: Float = 0
        for idx in lo..<hi where loudness[idx] > peak { peak = loudness[idx] }
        return peak >= minimumSpeechRMS
    }

    private static func detectFromLoudnessOnly(
        in gap: Range<TimeInterval>,
        loudness: [Float],
        roomStats: RoomStats
    ) -> [(range: Range<TimeInterval>, hasOtherVoice: Bool, ownerScore: Double)] {
        let firstFrame = max(0, Int(floor((gap.lowerBound + durationEpsilon) / loudnessStep)))
        let lastFrame = min(loudness.count, Int(ceil((gap.upperBound - durationEpsilon) / loudnessStep)))
        guard firstFrame < lastFrame else { return [] }

        let threshold = roomStats.activeThreshold
        let maxBridgeFrames = Int((maximumBridgeDip / loudnessStep).rounded())
        var runs: [Range<Int>] = []
        var runStart: Int?
        var lastActive: Int?

        for frame in firstFrame..<lastFrame {
            if loudness[frame] >= threshold {
                if let prev = lastActive, frame - prev - 1 > maxBridgeFrames {
                    if let start = runStart { runs.append(start..<(prev + 1)) }
                    runStart = frame
                } else if runStart == nil {
                    runStart = frame
                }
                lastActive = frame
            }
        }
        if let start = runStart, let end = lastActive {
            runs.append(start..<(end + 1))
        }

        var accepted: [(range: Range<TimeInterval>, hasOtherVoice: Bool, ownerScore: Double)] = []
        for frameRange in runs {
            let start = max(gap.lowerBound, Double(frameRange.lowerBound) * loudnessStep)
            let end = min(gap.upperBound, Double(frameRange.upperBound) * loudnessStep)
            let span = end - start
            guard span + durationEpsilon >= minimumDuration else { continue }

            var activeDuration = 0.0
            var longestActive = 0.0
            var currentActive = 0.0
            var values: [Double] = []
            values.reserveCapacity(frameRange.count)

            for frame in frameRange {
                let fStart = max(start, Double(frame) * loudnessStep)
                let fEnd = min(end, Double(frame + 1) * loudnessStep)
                let piece = max(0, fEnd - fStart)
                let rms = loudness[frame]
                values.append(Double(rms))
                if rms >= threshold {
                    activeDuration += piece
                    currentActive += piece
                    if currentActive > longestActive { longestActive = currentActive }
                } else {
                    currentActive = 0
                }
            }

            // Exclude choppy staccato bursts (e.g. laughter).
            guard activeDuration / max(span, durationEpsilon) + 1e-6 >= minimumUnlockedActiveShare,
                  longestActive + durationEpsilon >= minimumUnlockedContiguousActive else {
                continue
            }

            // Exclude steady flat envelopes (e.g. music, fan, steady breath).
            let mean = values.reduce(0, +) / Double(values.count)
            guard mean > 0 else { continue }
            let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
            let cv = variance.squareRoot() / mean
            let sorted = values.sorted()
            let p10 = max(EyesDoor.quantile(0.10, of: sorted) ?? 0, 1e-6)
            let p90 = max(EyesDoor.quantile(0.90, of: sorted) ?? 0, p10)
            let spreadDB = 20.0 * log10(p90 / p10)
            guard cv >= minimumUnlockedModulationCV || spreadDB >= minimumUnlockedSpreadDB else {
                continue
            }

            accepted.append((start..<end, false, min(1.0, mean * 10.0)))
        }

        return accepted
    }

    // MARK: - Internal: Interval & Window Geometry

    private static func sanitizedWords(_ words: [ASRResult.Word], duration: TimeInterval) -> [ASRResult.Word] {
        words.compactMap { word in
            guard word.start.isFinite, word.end.isFinite,
                  EmptyTakeFallback.hasSpokenContent(word.text) else { return nil }
            let start = max(0, min(duration, word.start))
            let end = max(start, min(duration, word.end))
            return ASRResult.Word(text: word.text, start: start, end: end, confidence: word.confidence)
        }.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start
        }
    }

    private static func uncoveredIntervals(
        duration: TimeInterval,
        words: [ASRResult.Word],
        refused: RefusedSound
    ) -> [Range<TimeInterval>] {
        var blocked: [Range<TimeInterval>] = []
        blocked.reserveCapacity(words.count + refused.stretches.count)
        for word in words where word.end > word.start {
            blocked.append(word.start..<word.end)
        }
        for stretch in refused.stretches {
            let start = max(0, min(duration, Double(stretch.lowerBound) / Double(sampleRate)))
            let end = max(start, min(duration, Double(stretch.upperBound) / Double(sampleRate)))
            if end > start { blocked.append(start..<end) }
        }
        blocked.sort { $0.lowerBound < $1.lowerBound }

        var merged: [Range<TimeInterval>] = []
        for range in blocked {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }

        var gaps: [Range<TimeInterval>] = []
        var cursor = 0.0
        for block in merged {
            if block.lowerBound - cursor + durationEpsilon >= minimumDuration {
                gaps.append(cursor..<block.lowerBound)
            }
            cursor = max(cursor, block.upperBound)
        }
        if duration - cursor + durationEpsilon >= minimumDuration {
            gaps.append(cursor..<duration)
        }
        return gaps
    }

    private static func paddedWindow(
        for rawStretch: Range<TimeInterval>,
        duration: TimeInterval,
        totalSamples: Int,
        recorded: [MarkRow],
        cleaned: [MarkRow],
        loudness: [Float]
    ) -> (stretch: Range<TimeInterval>, readTime: Range<TimeInterval>, readSamples: Range<Int>) {
        var stretch = rawStretch
        let maxCore = max(minimumDuration, maximumReadDuration - 2 * contextPadding)
        if stretch.upperBound - stretch.lowerBound > maximumReadDuration {
            // Bound extremely long empty stretches (e.g. 60 s empty take) to the
            // strongest 29 s core window so padded readTime stays <= 30 s.
            let bestStart = bestSubWindowStart(
                in: stretch,
                windowLength: maxCore,
                recorded: recorded,
                cleaned: cleaned,
                loudness: loudness
            )
            stretch = bestStart..<min(stretch.upperBound, bestStart + maxCore)
        }

        var readStart = max(0, stretch.lowerBound - contextPadding)
        var readEnd = min(duration, stretch.upperBound + contextPadding)
        if readEnd - readStart > maximumReadDuration {
            let excess = (readEnd - readStart) - maximumReadDuration
            readStart = min(stretch.lowerBound, readStart + excess / 2)
            readEnd = max(stretch.upperBound, readStart + maximumReadDuration)
            if readEnd > duration {
                readEnd = duration
                readStart = max(0, readEnd - maximumReadDuration)
            }
            if readEnd - readStart > maximumReadDuration {
                readEnd = readStart + maximumReadDuration
            }
        }

        let sampleStart = max(0, min(totalSamples, Int((readStart * Double(sampleRate)).rounded())))
        var sampleEnd = max(sampleStart, min(totalSamples, Int((readEnd * Double(sampleRate)).rounded())))
        if sampleEnd - sampleStart > SecondEarSource.longestTake {
            sampleEnd = sampleStart + SecondEarSource.longestTake
            readEnd = Double(sampleEnd) / Double(sampleRate)
        }
        let clampedStretch = max(readStart, stretch.lowerBound)..<min(readEnd, stretch.upperBound)
        return (clampedStretch, readStart..<readEnd, sampleStart..<sampleEnd)
    }

    private static func bestSubWindowStart(
        in range: Range<TimeInterval>,
        windowLength: TimeInterval,
        recorded: [MarkRow],
        cleaned: [MarkRow],
        loudness: [Float]
    ) -> TimeInterval {
        let maxStart = range.upperBound - windowLength
        guard maxStart > range.lowerBound else { return range.lowerBound }
        var bestStart = range.lowerBound
        var bestScore = -Double.infinity
        var cursor = range.lowerBound
        while cursor <= maxStart + durationEpsilon {
            let winEnd = min(range.upperBound, cursor + windowLength)
            let score: Double
            let loRow = Int(cursor / markStep)
            let hiRow = Int(ceil(winEnd / markStep))
            if let cln = likenessStats(in: loRow..<hiRow, rows: cleaned) {
                score = cln.mean
            } else if let rec = likenessStats(in: loRow..<hiRow, rows: recorded) {
                score = rec.mean
            } else if !loudness.isEmpty {
                let loF = max(0, min(loudness.count, Int(cursor / loudnessStep)))
                let hiF = max(loF, min(loudness.count, Int(ceil(winEnd / loudnessStep))))
                let slice = loudness[loF..<hiF]
                score = slice.isEmpty ? 0 : slice.reduce(0.0) { $0 + Double($1) } / Double(slice.count)
            } else {
                score = 0
            }
            if score > bestScore {
                bestScore = score
                bestStart = cursor
            }
            cursor += 1.0
        }
        return bestStart
    }

    private static func classifyStretch(
        _ time: Range<TimeInterval>,
        words: [ASRResult.Word],
        previousLanguage: SecondEar.Language?
    ) -> (cause: Cause, language: SecondEar.Language?, isInterior: Bool) {
        guard !words.isEmpty else {
            return (.emptyTake, nil, false)
        }
        let leftWords = words.filter { wordMidpoint($0) < time.lowerBound }
        let rightWords = words.filter { wordMidpoint($0) >= time.upperBound }
        let isInterior = !leftWords.isEmpty && !rightWords.isEmpty

        let leftLang = dominantLanguage(of: Array(leftWords.suffix(6)))
        let rightLang = dominantLanguage(of: Array(rightWords.prefix(6)))

        // Mid-take language switch: L1 before gap, L2 after gap -> missing words are L2.
        if let from = leftLang, let to = rightLang, from != to {
            return (.afterLanguageChange(from: from, to: to), to, isInterior)
        }
        // Take-to-take language switch: opening gap before L2 words after previous take in L1.
        if leftWords.isEmpty, let to = rightLang, let from = previousLanguage, from != to {
            return (.afterLanguageChange(from: from, to: to), to, false)
        }

        let language = rightLang ?? leftLang ?? previousLanguage
        return (.missingSpeech, language, isInterior)
    }

    // MARK: - Internal: Join Deduplication & Number/Code Protection

    private static func wordMidpoint(_ word: ASRResult.Word) -> TimeInterval {
        let start = word.start.isFinite ? word.start : 0
        let end = word.end.isFinite ? word.end : start
        return (start + end) / 2
    }

    private static func overlapsSignificantly(_ a: ASRResult.Word, _ b: ASRResult.Word) -> Bool {
        let dur = max(0, a.end - a.start)
        guard dur > 0 else { return false }
        let shared = min(a.end, b.end) - max(a.start, b.start)
        return shared > 0.3 * dur
    }

    private static func stripLeftBoundary(
        _ words: [ASRResult.Word],
        leftWords: [ASRResult.Word],
        leftPadCount: Int,
        cause: Cause,
        isTimed: Bool
    ) -> [ASRResult.Word] {
        guard !words.isEmpty, !leftWords.isEmpty else { return words }
        var rest = words
        let tail = Array(leftWords.suffix(6))
        let tailKeys = tail.map { LeadingEar.letters(of: $0.text) }

        // 1. Exact/clipped anchor match against a suffix of `leftWords` (handles mid-word
        //    cut bleed at offset 1..2 inside the 0.5 s left pad as well as offset 0).
        let maxOffset = min(max(2, leftPadCount), max(0, rest.count - 1))
        var bestDrop = 0
        for offset in 0...maxOffset {
            let maxLen = min(tailKeys.count, rest.count - offset)
            for length in stride(from: maxLen, through: 1, by: -1) {
                let candidateSlice = rest[offset..<(offset + length)].map { LeadingEar.letters(of: $0.text) }
                let tailSlice = Array(tailKeys.suffix(length))
                guard !candidateSlice.contains(where: \.isEmpty), candidateSlice == tailSlice else { continue }
                if offset == 0 {
                    bestDrop = max(bestDrop, length)
                    break
                } else if length >= 2 {
                    bestDrop = max(bestDrop, offset + length)
                    break
                } else if offset == 1, tailKeys.count >= length + 1 {
                    // Single word after a clipped fragment of the preceding original word.
                    let fragment = LeadingEar.letters(of: rest[0].text)
                    let prevOriginal = tailKeys[tailKeys.count - length - 1]
                    if !fragment.isEmpty, prevOriginal.count > fragment.count,
                       Array(prevOriginal.suffix(fragment.count)) == fragment {
                        bestDrop = max(bestDrop, offset + length)
                        break
                    }
                }
            }
        }
        if bestDrop > 0 {
            rest.removeFirst(min(bestDrop, rest.count))
        }

        // 2. Number / code equivalent match at the left seam (e.g. "2026" vs "twenty twenty six",
        //    "25" vs "двадцать пять", "NW-4-4729" vs "NW 4 4729", "15%" vs "fifteen percent").
        if !rest.isEmpty {
            let numDrop = matchingLeftNumberOrCodeTokens(rest, against: tail)
            if numDrop > 0 {
                rest.removeFirst(min(numDrop, rest.count))
            }
        }

        // 3. Untimed language-change seam: strip stray leading L1 pad words before L2 begins.
        if !isTimed, !rest.isEmpty, case let .afterLanguageChange(from: fromLang, to: toLang) = cause {
            let maxBleed = min(max(2, leftPadCount), rest.count)
            var lead = 0
            while lead < maxBleed, wordLanguage(rest[lead].text) == fromLang {
                lead += 1
            }
            if lead > 0, lead < rest.count, wordLanguage(rest[lead].text) == toLang {
                rest.removeFirst(lead)
            }
        }

        // 4. Final single-word seam echo check.
        if let first = rest.first, let lastLeft = leftWords.last {
            let sameLetters = !LeadingEar.letters(of: first.text).isEmpty
                && LeadingEar.letters(of: first.text) == LeadingEar.letters(of: lastLeft.text)
            let sameCode = isEquivalentNumberOrCode([first.text], [lastLeft.text])
            let closeInTime = !isTimed || (first.start - lastLeft.end) < 0.6
            if (sameLetters || sameCode), closeInTime {
                rest.removeFirst()
            }
        }

        return rest
    }

    private static func stripRightBoundary(
        _ words: [ASRResult.Word],
        rightWords: [ASRResult.Word],
        rightPadCount: Int,
        isTimed: Bool
    ) -> [ASRResult.Word] {
        guard !words.isEmpty, !rightWords.isEmpty else { return words }
        var rest = words
        let head = Array(rightWords.prefix(6))
        let headKeys = head.map { LeadingEar.letters(of: $0.text) }

        // 1. Exact/clipped anchor match against a prefix of `rightWords`.
        let maxTrailing = min(max(2, rightPadCount), max(0, rest.count - 1))
        var bestDrop = 0
        for trailing in 0...maxTrailing {
            let endIdx = rest.count - trailing
            let maxLen = min(headKeys.count, endIdx)
            for length in stride(from: maxLen, through: 1, by: -1) {
                let startIdx = endIdx - length
                let candidateSlice = rest[startIdx..<endIdx].map { LeadingEar.letters(of: $0.text) }
                let headSlice = Array(headKeys.prefix(length))
                guard !candidateSlice.contains(where: \.isEmpty), candidateSlice == headSlice else { continue }
                if trailing == 0 {
                    bestDrop = max(bestDrop, length)
                    break
                } else if length >= 2 {
                    bestDrop = max(bestDrop, length + trailing)
                    break
                } else if trailing == 1, headKeys.count >= length + 1 {
                    let fragment = LeadingEar.letters(of: rest[rest.count - 1].text)
                    let nextOriginal = headKeys[length]
                    if !fragment.isEmpty, nextOriginal.count > fragment.count, nextOriginal.starts(with: fragment) {
                        bestDrop = max(bestDrop, length + trailing)
                        break
                    }
                }
            }
        }
        if bestDrop > 0 {
            rest.removeLast(min(bestDrop, rest.count))
        }

        // 2. Number / code equivalent match at the right seam.
        if !rest.isEmpty {
            let numDrop = matchingRightNumberOrCodeTokens(rest, against: head)
            if numDrop > 0 {
                rest.removeLast(min(numDrop, rest.count))
            }
        }

        // 3. Final single-word seam echo check.
        if let last = rest.last, let firstRight = rightWords.first {
            let sameLetters = !LeadingEar.letters(of: last.text).isEmpty
                && LeadingEar.letters(of: last.text) == LeadingEar.letters(of: firstRight.text)
            let sameCode = isEquivalentNumberOrCode([last.text], [firstRight.text])
            let closeInTime = !isTimed || (firstRight.start - last.end) < 0.6
            if (sameLetters || sameCode), closeInTime {
                rest.removeLast()
            }
        }

        return rest
    }

    private static func matchingLeftNumberOrCodeTokens(_ words: [ASRResult.Word], against tail: [ASRResult.Word]) -> Int {
        let maxCand = min(5, words.count)
        let maxTail = min(4, tail.count)
        for tLen in stride(from: maxTail, through: 1, by: -1) {
            let tailTexts = tail.suffix(tLen).map(\.text)
            guard tailTexts.contains(where: isNumberOrCodeToken) else { continue }
            for cLen in stride(from: maxCand, through: 1, by: -1) {
                let candTexts = words.prefix(cLen).map(\.text)
                if isEquivalentNumberOrCode(candTexts, tailTexts) {
                    return cLen
                }
            }
        }
        return 0
    }

    private static func matchingRightNumberOrCodeTokens(_ words: [ASRResult.Word], against head: [ASRResult.Word]) -> Int {
        let maxCand = min(5, words.count)
        let maxHead = min(4, head.count)
        for hLen in stride(from: maxHead, through: 1, by: -1) {
            let headTexts = head.prefix(hLen).map(\.text)
            guard headTexts.contains(where: isNumberOrCodeToken) else { continue }
            for cLen in stride(from: maxCand, through: 1, by: -1) {
                let candTexts = words.suffix(cLen).map(\.text)
                if isEquivalentNumberOrCode(candTexts, headTexts) {
                    return cLen
                }
            }
        }
        return 0
    }

    /// True if `token` is a digit/number word, code (e.g. `NW-4-4729`, `v2.1`, `15%`),
    /// or `ProtectedSpan` (path, flag, CamelCase/dotted identifier, backticks).
    static func isNumberOrCodeToken(_ token: String) -> Bool {
        if !ProtectedSpanDetector.detect(in: token).isEmpty { return true }
        let trimmed = token.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "-_/")))
        guard !trimmed.isEmpty else { return false }
        if trimmed.unicodeScalars.contains(where: { ("0"..."9").contains($0) }) { return true }
        let lower = trimmed.lowercased()
        if RussianNumbers.isNumberWord(lower) || EnglishNumbers.isNumberWord(lower) { return true }
        // Multi-segment hyphenated uppercase code or code-like symbol token.
        if trimmed.contains("-"), trimmed.unicodeScalars.contains(where: \.properties.isUppercase) { return true }
        if trimmed.unicodeScalars.contains(where: { "%$€£₽¥#@&+=_/\\".unicodeScalars.contains($0) }) { return true }
        return false
    }

    private static func isEquivalentNumberOrCode(_ a: [String], _ b: [String]) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        guard a.contains(where: isNumberOrCodeToken) || b.contains(where: isNumberOrCodeToken) else { return false }
        let skelA = numberOrCodeSkeleton(a)
        let skelB = numberOrCodeSkeleton(b)
        guard !skelA.isEmpty, skelA == skelB else { return false }
        // Must contain at least one digit or code marker after normalization so ordinary words don't collide.
        return skelA.unicodeScalars.contains { ("0"..."9").contains($0) } || a.contains(where: isCodeToken) || b.contains(where: isCodeToken)
    }

    private static func isCodeToken(_ token: String) -> Bool {
        !ProtectedSpanDetector.detect(in: token).isEmpty
            || (token.contains("-") && token.unicodeScalars.contains(where: { ("0"..."9").contains($0) }))
    }

    private static let smallDigits: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4",
        "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
        "ноль": "0", "нуль": "0", "один": "1", "одна": "1", "одно": "1",
        "два": "2", "две": "2", "три": "3", "четыре": "4", "пять": "5",
        "шесть": "6", "семь": "7", "восемь": "8", "девять": "9",
    ]

    private static func numberOrCodeSkeleton(_ tokens: [String]) -> String {
        if tokens.count == 1 {
            let trimmed = tokens[0].trimmingCharacters(in: .punctuationCharacters).lowercased()
            if let digit = smallDigits[trimmed] { return digit }
        }
        let raw = tokens.joined(separator: " ")
        let written = EnglishNumbers.write(RussianNumbers.write(raw))
        var out = String.UnicodeScalarView()
        for scalar in written.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
            if scalar == "\u{0451}" {
                out.append("\u{0435}")
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Prevents an inserted boundary number word from fusing with an adjacent
    /// existing number word into a brand-new number neither reading produced.
    private static func createsInventedBoundaryNumber(
        left: [ASRResult.Word],
        inserted: [ASRResult.Word],
        right: [ASRResult.Word]
    ) -> Bool {
        if let lastLeft = left.last, let firstIns = inserted.first,
           isSpokenNumberWord(lastLeft.text), isSpokenNumberWord(firstIns.text),
           !LeadingEar.endsSentence(lastLeft.text) {
            let pair = "\(lastLeft.text) \(firstIns.text)"
            let written = EnglishNumbers.write(RussianNumbers.write(pair))
            let leftOnly = EnglishNumbers.write(RussianNumbers.write(lastLeft.text))
            let insOnly = EnglishNumbers.write(RussianNumbers.write(firstIns.text))
            if written != "\(leftOnly) \(insOnly)" { return true }
        }
        if let lastIns = inserted.last, let firstRight = right.first,
           isSpokenNumberWord(lastIns.text), isSpokenNumberWord(firstRight.text),
           !LeadingEar.endsSentence(lastIns.text) {
            let pair = "\(lastIns.text) \(firstRight.text)"
            let written = EnglishNumbers.write(RussianNumbers.write(pair))
            let insOnly = EnglishNumbers.write(RussianNumbers.write(lastIns.text))
            let rightOnly = EnglishNumbers.write(RussianNumbers.write(firstRight.text))
            if written != "\(insOnly) \(rightOnly)" { return true }
        }
        return false
    }

    private static func isSpokenNumberWord(_ token: String) -> Bool {
        let lower = token.trimmingCharacters(in: .punctuationCharacters).lowercased()
        guard !lower.isEmpty, !lower.unicodeScalars.contains(where: { ("0"..."9").contains($0) }) else { return false }
        return RussianNumbers.isNumberWord(lower) || EnglishNumbers.isNumberWord(lower)
    }

    private static func polishJoinEdges(
        _ words: [ASRResult.Word],
        leftWords: [ASRResult.Word],
        rightWords: [ASRResult.Word]
    ) -> [ASRResult.Word] {
        var result = words
        guard !result.isEmpty else { return result }

        // If continuing a sentence on the left, lowercase a plain slice-initial capital
        // while leaving "I", numbers, codes, protected spans, and multi-capital identifiers untouched.
        if let lastLeft = leftWords.last, !LeadingEar.endsSentence(lastLeft.text) {
            let firstText = result[0].text
            if canLowercaseSliceStart(firstText) {
                let lowered = LeadingEar.withSmallLetter(firstText)
                result[0] = ASRResult.Word(
                    text: lowered,
                    start: result[0].start,
                    end: result[0].end,
                    confidence: result[0].confidence
                )
            }
        }

        // If continuing a sentence on the right, drop a spurious lone trailing period
        // produced by the slice ending, leaving numbers, codes, ellipses, and abbreviations alone.
        if let firstRight = rightWords.first,
           firstRight.text.first(where: \.isLetter)?.isLowercase == true {
            let lastIndex = result.count - 1
            let lastText = result[lastIndex].text
            if lastText.hasSuffix("."), !lastText.hasSuffix(".."),
               !isNumberOrCodeToken(lastText),
               lastText.count > 2 {
                let stripped = String(lastText.dropLast())
                if EmptyTakeFallback.hasSpokenContent(stripped) {
                    result[lastIndex] = ASRResult.Word(
                        text: stripped,
                        start: result[lastIndex].start,
                        end: result[lastIndex].end,
                        confidence: result[lastIndex].confidence
                    )
                }
            }
        }

        return result
    }

    private static func canLowercaseSliceStart(_ word: String) -> Bool {
        guard !isNumberOrCodeToken(word),
              ProtectedSpanDetector.detect(in: word).isEmpty,
              let firstLetter = word.firstIndex(where: \.isLetter),
              word[firstLetter].isUppercase else {
            return false
        }
        let after = word.index(after: firstLetter)
        if word[after...].contains(where: \.isUppercase) { return false }
        let bare = word[firstLetter...].prefix(while: \.isLetter)
        if bare == "I" { return false }
        return true
    }

    private static func assignTimings(
        _ words: [ASRResult.Word],
        isTimed: Bool,
        stretch: Range<TimeInterval>,
        leftEnd: TimeInterval?,
        rightStart: TimeInterval?
    ) -> [ASRResult.Word] {
        guard !words.isEmpty else { return [] }
        let low = max(0, leftEnd.map { max($0, stretch.lowerBound) } ?? stretch.lowerBound)
        let high = max(low, rightStart.map { min($0, stretch.upperBound) } ?? stretch.upperBound)

        if isTimed {
            var cursor = low
            return words.map { word in
                let s = max(cursor, min(high, word.start))
                let e = max(s, min(high, word.end))
                cursor = s
                return ASRResult.Word(text: word.text, start: s, end: e, confidence: word.confidence)
            }
        }

        let weights = words.map { max(1, LeadingEar.letters(of: $0.text).count) }
        let total = Double(weights.reduce(0, +))
        let span = high - low
        var acc = 0.0
        return zip(words, weights).map { word, weight in
            let s = low + span * (acc / total)
            acc += Double(weight)
            let e = low + span * (acc / total)
            return ASRResult.Word(text: word.text, start: s, end: e, confidence: word.confidence)
        }
    }
}
