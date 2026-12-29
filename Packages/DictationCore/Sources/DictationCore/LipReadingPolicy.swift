import Foundation

/// Pure policy deciding when the Mac app captures and reads lips, and what
/// text is returned in every other case: today's text unchanged.
///
/// The feature is off and hidden:
/// - Never offers, bundles, or downloads weights. Only a local filesystem path
///   explicitly configured by a developer is accepted.
/// - Never opens the camera unless the platform is supported, the "My lips"
///   switch is on, and a valid local model file is present.
/// - Never reads lips in a quiet room (where lips hurt accuracy by +0.5 WER);
///   reads only when Job 0's acoustic gate reports a loud room or a whisper.
/// - On any failure, timeout, cancellation, missing face, or empty join,
///   returns today's text byte-for-byte unchanged.
public enum LipReadingPolicy {
    /// Post-key-up latency budget from CAMERA.md ("ready within 1 s after release").
    public static let defaultDeadline: Duration = .milliseconds(1_000)
    /// What the lip reader reads at once. Longer takes keep the ordinary transcript without lip
    /// assistance, whispers aside.
    public static let longestTakeSeconds: Double = 12
    /// A longer whisper is read stretch by stretch (`LipStretches`), as long as the English model
    /// hears it at once (`SecondEarSource.longestTake`).
    public static let longestWhisperSeconds: Double = 30
    /// Fixed lip weight from `files/scripts/graph.py` (`lam = 0.7`).
    public static let lipWeight: Double = LipJoin.lipWeight
    /// Fixed word bonus from `files/scripts/graph.py` (`bonus = 2.1`).
    public static let wordBonus: Double = LipJoin.wordBonus
    /// Local sibling filenames checked beside the lip reader's model for `ore_sync`
    /// weights. Nothing is ever offered or downloaded.
    public static let syncWeightsFileNames: [String] = ["ore_sync.bin", "bt_sync.bin"]

    /// Pure local candidate paths for `ore_sync` weights beside the lip reader's
    /// model file (same local parent directory; never URLs or downloads).
    public static func syncWeightsCandidates(beside modelPath: LocalModelPath) -> [LocalModelPath] {
        let directory = URL(fileURLWithPath: modelPath.path).deletingLastPathComponent()
        return syncWeightsFileNames.compactMap { fileName in
            LocalModelPath(directory.appending(path: fileName, directoryHint: .notDirectory).path)
        }
    }

    /// Classification supplied by sound-only Job 0 (`WhenToLook`) and
    /// optionally refined by `LipVoiceMatching` (`ore_sync`) when mouth
    /// movement reveals silent mouthing, whisper, or voiced speech.
    public enum AcousticCondition: String, Sendable, Equatable {
        case quiet
        case loudRoom
        case whisper
        case silentMouthing
        case speech
        case unknown

        public var warrantsLips: Bool {
            switch self {
            case .loudRoom, .whisper, .silentMouthing:
                return true
            case .quiet, .speech, .unknown:
                return false
            }
        }
    }

    /// Validated local filesystem path to a developer-supplied GGUF model.
    /// Rejects empty strings, relative paths, parent traversals (`..`), NUL
    /// bytes, and any URL scheme (`http://`, `https://`, `file://`, etc.).
    public struct LocalModelPath: Sendable, Equatable {
        public let path: String

        public init?(_ raw: String?) {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.hasPrefix("/"),
                  !trimmed.hasSuffix("/"),
                  !trimmed.contains("://"),
                  !trimmed.contains("\0") else {
                return nil
            }
            let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.contains("..") else { return nil }
            self.path = trimmed
        }
    }

    /// Static/environment inputs governing whether lip reading may run.
    public struct Configuration: Sendable, Equatable {
        public let isSwitchOn: Bool
        public let developerModelPath: String?
        public let isModelFilePresent: Bool
        public let isPlatformSupported: Bool
        public let isCameraBusyWithScreenRecording: Bool
        public let deadline: Duration
        public let allowLipsAloneWhenEarSilent: Bool

        public init(
            isSwitchOn: Bool = false,
            developerModelPath: String? = nil,
            isModelFilePresent: Bool = false,
            isPlatformSupported: Bool = false,
            isCameraBusyWithScreenRecording: Bool = false,
            deadline: Duration = LipReadingPolicy.defaultDeadline,
            allowLipsAloneWhenEarSilent: Bool = false
        ) {
            self.isSwitchOn = isSwitchOn
            self.developerModelPath = developerModelPath
            self.isModelFilePresent = isModelFilePresent
            self.isPlatformSupported = isPlatformSupported
            self.isCameraBusyWithScreenRecording = isCameraBusyWithScreenRecording
            self.deadline = deadline
            self.allowLipsAloneWhenEarSilent = allowLipsAloneWhenEarSilent
        }

        /// Default shipping state: off and hidden.
        public static let off = Configuration()
    }

    /// Machine-readable reason why today's text was kept (diagnostics carry
    /// reasons and counts only, never dictated words or user file names).
    public enum SkipReason: String, Sendable, Equatable {
        case platformUnsupported
        case switchOff
        case cameraInUseByScreenRecording
        case noDeveloperModelPath
        case invalidDeveloperModelPath
        case modelUnavailable
        case quietRoom
        case acousticsUnknown
        case languageUnsupported
        case takeTooLong
        /// Today's text was put together from several runs of the engine.
        case heardInPieces
        /// Voice Lock is on, and today's text was heard without it.
        case heardWithoutVoiceLock
        /// A word of today's text has no time, so its pictures can't be found.
        case wordsWithoutTimes
        case readerNotReady
        case noValidCrops
        case timedOut
        case cancelled
        case readerFailed
        case readerNonsense
        case joinEmpty
        /// The visible mouth did not match the sound and the owner's voice together.
        case mouthVoiceMismatch
        /// The lips agree with the ear.
        case sameWords
    }

    /// Whether the camera may turn on while the dictation key is held.
    public enum CaptureDecision: Sendable, Equatable {
        case capture
        case skip(SkipReason)
    }

    /// Whether the lip reader and lattice join should run for this take.
    public enum ReadDecision: Sendable, Equatable {
        case read(
            modelPath: LocalModelPath,
            lipWeight: Double,
            wordBonus: Double,
            deadline: Duration,
            allowLipsAloneWhenEarSilent: Bool = false
        )
        case keepToday(SkipReason)
    }

    /// Result returned by the asynchronous lip-reading + joining attempt.
    public enum LipReadingOutcome: Sendable, Equatable {
        case joined(text: String, lipsBest: String?)
        case timedOut
        case cancelled
        case failed
        case nonsense
        case emptyJoin
    }

    /// Final text selected for the take.
    public struct Resolution: Sendable, Equatable {
        public enum Source: String, Sendable, Equatable {
            case today
            case joined
            case lipsAlone
        }

        public let text: String
        public let source: Source
        public let skipReason: SkipReason?

        public init(text: String, source: Source, skipReason: SkipReason?) {
            self.text = text
            self.source = source
            self.skipReason = skipReason
        }
    }

    /// Decides at key-down whether the camera may be opened at all.
    public static func shouldCapture(_ config: Configuration) -> CaptureDecision {
        guard config.isPlatformSupported else { return .skip(.platformUnsupported) }
        guard config.isSwitchOn else { return .skip(.switchOff) }
        guard !config.isCameraBusyWithScreenRecording else {
            return .skip(.cameraInUseByScreenRecording)
        }
        guard let rawPath = config.developerModelPath,
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .skip(.noDeveloperModelPath)
        }
        guard LocalModelPath(rawPath) != nil else {
            return .skip(.invalidDeveloperModelPath)
        }
        guard config.isModelFilePresent else {
            return .skip(.modelUnavailable)
        }
        return .capture
    }

    /// Returns `true` if `text` contains any Cyrillic letter (Russian, Ukrainian,
    /// Belarusian, Bulgarian, Serbian, Macedonian, or extended Cyrillic).
    public static func containsCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isCyrillicLetter)
    }

    private static func isCyrillicLetter(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        let inCyrillicBlock =
            (0x0400...0x04FF).contains(v)
            || (0x0500...0x052F).contains(v)
            || (0x2DE0...0x2DFF).contains(v)
            || (0xA640...0xA69F).contains(v)
            || (0x1C80...0x1C8F).contains(v)
            || (0x1E030...0x1E08F).contains(v)
        return inCyrillicBlock && scalar.properties.isAlphabetic
    }

    private static func isLatinScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x0000...0x024F).contains(v)
            || (0x1E00...0x1EFF).contains(v)
            || (0x0300...0x036F).contains(v)
    }

    /// Checks whether `todayText` is eligible for the English-only lip reader.
    /// Any Cyrillic or other non-Latin letter immediately returns `false`.
    /// For utterances of at least 4 words, `isEnglishDetector` (when supplied)
    /// confirms English rather than another Latin-script language; for shorter
    /// utterances, an active non-English keyboard layout declines lip reading.
    public static func isEnglishSupported(
        todayText: String,
        keyboardLanguage: String? = nil,
        isEnglishDetector: ((String) -> Bool)? = nil
    ) -> Bool {
        let trimmed = todayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !containsCyrillic(trimmed) else { return false }
        guard trimmed.unicodeScalars.allSatisfy({ !$0.properties.isAlphabetic || isLatinScalar($0) }) else {
            return false
        }
        let wordCount = trimmed.split(whereSeparator: \.isWhitespace).count
        if wordCount >= 4, let isEnglishDetector {
            return isEnglishDetector(trimmed)
        }
        if let keyboardLanguage {
            let normalized = keyboardLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalized.isEmpty {
                return normalized == "en" || normalized.hasPrefix("en-") || normalized.hasPrefix("en_")
            }
        }
        return true
    }

    /// Decides whether to run lip reading and lattice joining for a completed take.
    ///
    /// `isLanguageSupported` has no default value on purpose so a caller cannot
    /// accidentally allow non-English speech through. Any Cyrillic letter in
    /// `todayText` unconditionally keeps today's text.
    public static func shouldRead(
        config: Configuration,
        acoustics: AcousticCondition,
        isReaderReady: Bool,
        hasValidCrops: Bool,
        isLanguageSupported: Bool,
        todayText: String
    ) -> ReadDecision {
        if case let .skip(reason) = shouldCapture(config) {
            return .keepToday(reason)
        }
        guard let modelPath = LocalModelPath(config.developerModelPath) else {
            return .keepToday(.invalidDeveloperModelPath)
        }
        switch acoustics {
        case .quiet, .speech:
            return .keepToday(.quietRoom)
        case .unknown:
            return .keepToday(.acousticsUnknown)
        case .loudRoom, .whisper, .silentMouthing:
            break
        }
        guard isLanguageSupported, !containsCyrillic(todayText) else {
            return .keepToday(.languageUnsupported)
        }
        guard isReaderReady else {
            return .keepToday(.readerNotReady)
        }
        guard hasValidCrops else {
            return .keepToday(.noValidCrops)
        }
        guard config.deadline > .zero else {
            return .keepToday(.timedOut)
        }
        return .read(
            modelPath: modelPath,
            lipWeight: lipWeight,
            wordBonus: wordBonus,
            deadline: config.deadline,
            allowLipsAloneWhenEarSilent: config.allowLipsAloneWhenEarSilent
        )
    }

    /// Validates that a lip-joined English string is plausible rather than
    /// corrupted/hallucinated nonsense from a broken reader.
    ///
    /// Rejects: empty/whitespace, NUL/control/replacement characters, undecoded
    /// model tokens (`<unk>`, `</s>`, raw SentencePiece `▁`), Cyrillic or other
    /// non-Latin letters, runaway word repetitions, wild word-count explosion or
    /// collapse relative to `todayText`, symbol soup, and vowel-less gibberish
    /// tokens not present in `todayText`.
    public static func isPlausibleJoinedText(_ joined: String, forTodayText today: String) -> Bool {
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !containsCyrillic(trimmed) else { return false }

        // Reject control chars (other than space/newline/tab), replacement char,
        // raw SentencePiece marker, and undecoded special-token angle brackets.
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if v == 0 || v == 0xFFFD || v == 0x2581 { return false }
            if scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\t" {
                return false
            }
            if scalar.properties.isAlphabetic && !isLatinScalar(scalar) {
                return false
            }
        }
        if trimmed.contains("<") && trimmed.contains(">") {
            return false
        }

        // Reject symbol soup (> 50% non-alphanumeric when today's text wasn't).
        let nonSpace = trimmed.unicodeScalars.filter { !$0.properties.isWhitespace }
        guard !nonSpace.isEmpty else { return false }
        let alphaNum = nonSpace.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil }
        guard !alphaNum.isEmpty else { return false }
        let todayNonSpace = today.unicodeScalars.filter { !$0.properties.isWhitespace }
        let todayAlphaNum = todayNonSpace.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil }
        if alphaNum.count * 2 < nonSpace.count && todayAlphaNum.count * 2 >= max(1, todayNonSpace.count) {
            return false
        }

        let joinedWords = normalizedWords(trimmed)
        guard !joinedWords.isEmpty else { return false }
        let heardWords = normalizedWords(today)
        let heardSet = Set(heardWords)

        // Character length sanity against today's text.
        let todayTrimmed = today.trimmingCharacters(in: .whitespacesAndNewlines)
        if !todayTrimmed.isEmpty {
            let maxChars = max(todayTrimmed.count * 3, todayTrimmed.count + 40)
            if trimmed.count > maxChars { return false }
        }

        // Word-count bounds against today's ear text.
        if !heardWords.isEmpty {
            let maxWords = max(heardWords.count * 2 + 2, heardWords.count + 6)
            if joinedWords.count > maxWords { return false }
            guard LipWordCountGuard.default.allows(lipsText: trimmed, withoutLipsText: today) else {
                return false
            }
        }

        // Reject runaway word repetitions (>= 4 consecutive identical words not in todayText).
        if maxConsecutiveRepeat(in: joinedWords) >= 4 && maxConsecutiveRepeat(in: heardWords) < 4 {
            return false
        }

        // Reject abnormally long novel tokens or consonant-mash gibberish not in todayText.
        let vowels: Set<Unicode.Scalar> = ["a", "e", "i", "o", "u", "y"]
        for word in joinedWords where !heardSet.contains(word) {
            if word.count > 32 { return false }
            let letters = word.unicodeScalars.filter { $0.properties.isAlphabetic }
            if letters.count >= 5 && !letters.contains(where: vowels.contains) {
                return false
            }
        }

        return true
    }

    private static func normalizedWords(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let cleaned = String(raw.unicodeScalars.filter {
                $0.properties.isAlphabetic || $0.properties.numericType != nil
            }).lowercased()
            return cleaned.isEmpty ? nil : cleaned
        }
    }

    private static func maxConsecutiveRepeat(in words: [String]) -> Int {
        var best = 0
        var run = 0
        var prev: String?
        for w in words {
            if w == prev {
                run += 1
            } else {
                prev = w
                run = 1
            }
            if run > best { best = run }
        }
        return best
    }

    /// Produces the final text for the take. In every skipped, failed, timed-out,
    /// cancelled, Cyrillic, nonsense, or empty case, returns `todayText` unchanged.
    ///
    /// When `allowLipsAloneWhenEarSilent` is `nil` (the default), the flag carried
    /// by `ReadDecision.read` (from `Configuration.allowLipsAloneWhenEarSilent`) is
    /// used directly; an explicit non-nil argument overrides it for callers/tests.
    public static func resolve(
        todayText: String,
        decision: ReadDecision,
        outcome: LipReadingOutcome?,
        allowLipsAloneWhenEarSilent: Bool? = nil
    ) -> Resolution {
        if containsCyrillic(todayText) {
            return Resolution(text: todayText, source: .today, skipReason: .languageUnsupported)
        }
        let decisionAllowsLipsAlone: Bool
        switch decision {
        case let .keepToday(reason):
            return Resolution(text: todayText, source: .today, skipReason: reason)
        case let .read(_, _, _, _, allowFromDecision):
            decisionAllowsLipsAlone = allowFromDecision
        }
        guard let outcome else {
            return Resolution(text: todayText, source: .today, skipReason: .readerFailed)
        }
        let effectiveAllowLipsAlone = allowLipsAloneWhenEarSilent ?? decisionAllowsLipsAlone
        switch outcome {
        case .timedOut:
            return Resolution(text: todayText, source: .today, skipReason: .timedOut)
        case .cancelled:
            return Resolution(text: todayText, source: .today, skipReason: .cancelled)
        case .failed:
            return Resolution(text: todayText, source: .today, skipReason: .readerFailed)
        case .nonsense:
            return Resolution(text: todayText, source: .today, skipReason: .readerNonsense)
        case .emptyJoin:
            return Resolution(text: todayText, source: .today, skipReason: .joinEmpty)
        case let .joined(rawJoined, rawLipsBest):
            let joined = rawJoined.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else {
                return Resolution(text: todayText, source: .today, skipReason: .joinEmpty)
            }
            let heard = todayText.split(whereSeparator: \.isWhitespace)
            guard joined.split(whereSeparator: \.isWhitespace) != heard else {
                return Resolution(text: todayText, source: .today, skipReason: .sameWords)
            }
            if effectiveAllowLipsAlone,
               let rawLipsBest {
                let seen = rawLipsBest.trimmingCharacters(in: .whitespacesAndNewlines)
                let seenCount = seen.split(whereSeparator: \.isWhitespace).count
                if !seen.isEmpty,
                   3 * heard.count < seenCount,
                   isPlausibleJoinedText(seen, forTodayText: seen) {
                    return Resolution(text: seen, source: .lipsAlone, skipReason: nil)
                }
            }
            guard isPlausibleJoinedText(joined, forTodayText: todayText) else {
                return Resolution(text: todayText, source: .today, skipReason: .readerNonsense)
            }
            return Resolution(text: joined, source: .joined, skipReason: nil)
        }
    }
}
