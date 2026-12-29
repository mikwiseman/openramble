import Foundation

/// Pure policy deciding whether a take with a whispered mark runs in Whisper
/// Mode, which second recognizer leads there, and which text is written.
///
/// - **Activation (no separate detector)**: over the quarter of the take that is
///   most like the person (the 80 ms steps with the highest long-window likeness
///   to either of their marks; a step without a voice is like nobody, 0), take
///   the mean likeness to the whispered mark minus the mean likeness to the
///   spoken mark. Strictly over `0.07`, with at least `0.36` to the whispered
///   mark itself, means the owner is whispering; under that only others talk.
///   (Loudness says nothing here: colleagues are as loud as a whisper.) Without
///   a whispered mark, whisper mode never runs and today's rules are untouched.
/// - **Leading in whisper mode**: the second model leads (English: `OreScribe`,
///   told whose voice to follow where it has the lesson for that; Russian: the
///   taught ear if present, else the ear). Voice 5.1's text is written instead
///   when the second model has under half of Voice 5.1's words.
/// - **Outside whisper mode**: today's rules stay to the letter; an unlocked
///   second model never leads outside whisper mode.
/// - **Audio**: the existing lift of quiet sound (`QuietTake`) stays unchanged.
///
/// All measured constants live in one place below. Both `spokenLong` and
/// `whisperedLong` are raw (unhandicapped) 20-step long-window cosine
/// likenesses from `ore_speaker`.
public enum WhisperMode {
    /// `(meanWhisperedLong - meanSpokenLong)` of the person's quarter must be
    /// strictly over this margin to enter whisper mode.
    public static let margin: Double = 0.07

    /// The person's quarter must be at least this much like the whispered mark to
    /// enter whisper mode.
    public static let minWhisperLikeness: Double = PersonsQuarter.leastLikeness

    /// Under so much likeness to both marks a whisper is nobody's in particular
    /// (`isUnlikeThePerson`). A colleague's whisper comes in beside a silent person, too, and the
    /// quarter most like the person is then like neither mark, while one of their own nearly
    /// always is, whether a lesson taught it or one dictation (`WhisperFromTake`).
    public static let leastLikeness: Double = 0.30

    /// Minimum word-count share the second model must reach relative to
    /// Voice 5.1 before leading; strictly under half keeps Voice 5.1's text
    /// (`secondWords * 2 < firstWords`).
    public static let minSecondWordShare: Double = 0.5

    /// Duration of one speaker likeness row (80 ms, matching `ore_speaker`).
    public static let stepSeconds: Double = 0.08

    /// One 80 ms row of raw long-window likenesses and loudness for a take.
    public struct Step: Sendable, Equatable, Codable {
        /// Raw (unhandicapped) long-window cosine likeness to the spoken mark.
        public let spokenLong: Float
        /// Raw (unhandicapped) long-window cosine likeness to the whispered mark.
        public let whisperedLong: Float
        /// Step loudness (e.g. relative log-RMS from FDDT column 2 or linear RMS).
        public let loudness: Float
        /// Whether the step passed the speaker voiced gate (FDDT column 3).
        public let isVoiced: Bool

        public init(spokenLong: Float, whisperedLong: Float, loudness: Float, isVoiced: Bool) {
            self.spokenLong = spokenLong
            self.whisperedLong = whisperedLong
            self.loudness = loudness
            self.isVoiced = isVoiced
        }
    }

    /// What the person's quarter of one take says.
    public struct Assessment: Sendable, Equatable, Codable {
        public let isActive: Bool
        public let meanSpokenLong: Double
        public let meanWhisperedLong: Double
        public let margin: Double
        public let personSteps: Int
        public let voicedSteps: Int

        public init(
            isActive: Bool,
            meanSpokenLong: Double,
            meanWhisperedLong: Double,
            margin: Double,
            personSteps: Int,
            voicedSteps: Int
        ) {
            self.isActive = isActive
            self.meanSpokenLong = meanSpokenLong
            self.meanWhisperedLong = meanWhisperedLong
            self.margin = margin
            self.personSteps = personSteps
            self.voicedSteps = voicedSteps
        }
    }

    /// Which second recognizer leads inside whisper mode.
    public enum Leader: String, Sendable, Equatable, Codable {
        /// English: `OreScribe`.
        case englishScribe
        /// Russian when the voice-taught ear (`OreLeadingEar`) is present.
        case russianTaughtEar
        /// Russian fallback when only the regular ear (`OreSecondEar`) is present.
        case russianEar
    }

    /// Which text source won.
    public enum Source: String, Sendable, Equatable, Codable {
        /// Outside whisper mode: today's rules run unchanged.
        case today
        /// Inside whisper mode: Voice 5.1's text is kept.
        case first
        /// Inside whisper mode: the second recognizer leads.
        case second
        /// Inside whisper mode: nothing is written (both empty).
        case empty
    }

    /// Why a decision was made.
    public enum Reason: String, Sendable, Equatable, Codable {
        case noWhisperedMark
        case noVoicedSteps
        /// Not like a whisper, or not like the owner's.
        case belowMargin
        case secondLed
        case firstKeptShortSecond
        case secondLedFromSilence
        case bothEmpty
    }

    /// Final decision of the pure whisper-mode policy.
    public struct Decision: Sendable, Equatable, Codable {
        public let isWhisperMode: Bool
        public let source: Source
        public let text: String
        public let reason: Reason
        public let assessment: Assessment

        public init(
            isWhisperMode: Bool,
            source: Source,
            text: String,
            reason: Reason,
            assessment: Assessment
        ) {
            self.isWhisperMode = isWhisperMode
            self.source = source
            self.text = text
            self.reason = reason
            self.assessment = assessment
        }
    }

    /// Builds `WhisperMode.Step` rows from an engine `[T][4]` FDDT buffer and
    /// matching `[T][prototypeCount]` raw long-window similarities.
    public static func steps(
        fromFDDT fddt: [Float],
        rawLongSimilarities: [Float],
        prototypeCount: Int,
        spokenIndex: Int = 0,
        whisperedIndex: Int
    ) -> [Step] {
        let count = fddt.count / 4
        guard count > 0,
              prototypeCount > 0,
              spokenIndex >= 0, spokenIndex < prototypeCount,
              whisperedIndex >= 0, whisperedIndex < prototypeCount,
              rawLongSimilarities.count >= count * prototypeCount else {
            return []
        }
        var out: [Step] = []
        out.reserveCapacity(count)
        for t in 0..<count {
            let fBase = t * 4
            let rBase = t * prototypeCount
            out.append(Step(
                spokenLong: rawLongSimilarities[rBase + spokenIndex],
                whisperedLong: rawLongSimilarities[rBase + whisperedIndex],
                loudness: fddt[fBase + 2],
                isVoiced: fddt[fBase + 3] > 0.0
            ))
        }
        return out
    }

    /// Evaluates whether the take is in whisper mode using the quarter of its
    /// 80 ms steps that is most like the person, whether by the whispered or by
    /// the spoken mark (steps exactly as like as the last one count, too).
    /// Without a single voiced step there is nobody to tell anything about.
    public static func assess(hasWhisperedMark: Bool, steps: [Step]) -> Assessment {
        guard hasWhisperedMark else {
            return Assessment(
                isActive: false,
                meanSpokenLong: 0,
                meanWhisperedLong: 0,
                margin: 0,
                personSteps: 0,
                voicedSteps: 0
            )
        }
        let heard = steps.filter {
            $0.spokenLong.isFinite && $0.whisperedLong.isFinite && $0.loudness.isFinite
        }
        let voicedSteps = heard.count { $0.isVoiced }
        guard voicedSteps > 0 else {
            return Assessment(
                isActive: false,
                meanSpokenLong: 0,
                meanWhisperedLong: 0,
                margin: 0,
                personSteps: 0,
                voicedSteps: 0
            )
        }
        let person = PersonsQuarter.places(in: heard.map { max($0.spokenLong, $0.whisperedLong) }).map { heard[$0] }
        let denom = Double(person.count)
        let meanSpoken = person.reduce(0.0) { $0 + Double($1.spokenLong) } / denom
        let meanWhispered = person.reduce(0.0) { $0 + Double($1.whisperedLong) } / denom
        let diff = meanWhispered - meanSpoken
        return Assessment(
            isActive: diff > Self.margin && meanWhispered >= Self.minWhisperLikeness,
            meanSpokenLong: meanSpoken,
            meanWhisperedLong: meanWhispered,
            margin: diff,
            personSteps: person.count,
            voicedSteps: voicedSteps
        )
    }

    /// The marks a take is read with, once it is known whether the owner whispers in it.
    ///
    /// Spoken aloud, it is read by the other marks alone. In a whisper the whispered mark counts
    /// as much as the spoken one: its handicap keeps strangers out as long as nobody knows who is
    /// there, and behind this door it only took the owner's own words.
    public static func marks(_ marks: [VoiceLockPrototype], isActive: Bool) -> [VoiceLockPrototype] {
        guard isActive else { return marks.filter { $0.slot != .whispered } }
        return marks.map {
            var mark = $0
            if mark.slot == .whispered { mark.handicap = 0 }
            return mark
        }
    }

    /// Whether a take that is known to be a whisper is like neither mark of the person. Without
    /// a voice in it there is nobody to tell anything about.
    public static func isUnlikeThePerson(_ steps: [Step]) -> Bool {
        let person = assess(hasWhisperedMark: true, steps: steps)
        return person.voicedSteps > 0 && max(person.meanSpokenLong, person.meanWhisperedLong) < leastLikeness
    }

    /// Selects which second recognizer leads inside whisper mode for `language`.
    /// English uses `OreScribe`; Russian uses the taught ear if present, else the ear.
    public static func leader(
        for language: SecondEar.Language,
        hasEnglishScribe: Bool,
        hasRussianTaughtEar: Bool,
        hasRussianEar: Bool
    ) -> Leader? {
        switch language {
        case .english:
            return hasEnglishScribe ? .englishScribe : nil
        case .russian:
            if hasRussianTaughtEar { return .russianTaughtEar }
            return hasRussianEar ? .russianEar : nil
        }
    }

    /// Counts spoken words (whitespace-delimited tokens containing at least one
    /// letter or digit, ignoring bare punctuation).
    public static func wordCount(of text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).reduce(0) { count, token in
            let hasWordChar = token.unicodeScalars.contains { scalar in
                // As `char::is_alphanumeric` in Rust, so "Ⓐ" is a word to both.
                switch scalar.properties.generalCategory {
                case .decimalNumber, .letterNumber, .otherNumber: return true
                default: return scalar.properties.isAlphabetic
                }
            }
            return count + (hasWordChar ? 1 : 0)
        }
    }

    /// Applies the full whisper-mode decision rule to Voice 5.1's text and the
    /// chosen second recognizer's text.
    ///
    /// Outside whisper mode (`!hasWhisperedMark`, no voiced steps, or not the
    /// owner's whisper), returns `.today` so callers execute existing rules to
    /// the letter without letting an unlocked second model lead.
    public static func decide(
        hasWhisperedMark: Bool,
        steps: [Step],
        firstText: String,
        secondText: String?
    ) -> Decision {
        guard hasWhisperedMark else {
            return Decision(
                isWhisperMode: false,
                source: .today,
                text: firstText,
                reason: .noWhisperedMark,
                assessment: assess(hasWhisperedMark: false, steps: steps)
            )
        }
        let assessment = assess(hasWhisperedMark: true, steps: steps)
        guard assessment.voicedSteps > 0 else {
            return Decision(
                isWhisperMode: false,
                source: .today,
                text: firstText,
                reason: .noVoicedSteps,
                assessment: assessment
            )
        }
        guard assessment.isActive else {
            return Decision(
                isWhisperMode: false,
                source: .today,
                text: firstText,
                reason: .belowMargin,
                assessment: assessment
            )
        }

        let firstWords = wordCount(of: firstText)
        let cleanedSecond = (secondText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let secondWords = wordCount(of: cleanedSecond)

        if firstWords == 0 {
            if secondWords == 0 {
                return Decision(
                    isWhisperMode: true,
                    source: .empty,
                    text: "",
                    reason: .bothEmpty,
                    assessment: assessment
                )
            }
            return Decision(
                isWhisperMode: true,
                source: .second,
                text: cleanedSecond,
                reason: .secondLedFromSilence,
                assessment: assessment
            )
        }

        if secondWords * 2 < firstWords {
            return Decision(
                isWhisperMode: true,
                source: .first,
                text: firstText,
                reason: .firstKeptShortSecond,
                assessment: assessment
            )
        }

        return Decision(
            isWhisperMode: true,
            source: .second,
            text: cleanedSecond,
            reason: .secondLed,
            assessment: assessment
        )
    }
}
