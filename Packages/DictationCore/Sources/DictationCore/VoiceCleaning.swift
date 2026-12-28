import Foundation

/// Decides when to start cleaning other voices out of a take and when to keep
/// the reading of the cleaned sound.
///
/// Pure numbers, no sound. Marks are row-major `[T][4]` 80 ms features from
/// `ore_speaker_build_fddt` (`[sim_short, sim_long, rel_energy, voiced]`).
///
/// These thresholds were chosen on one half of the validation clips and held on
/// the other. Do not change them.
public enum VoiceCleaning {
    /// Floats per 80 ms step in the FDDT mark array.
    public static let markStride = 4
    /// 4th mark (`voiced`) must exceed this to count a step as voiced.
    public static let voicedThreshold: Float = 0.5
    /// Fewest voiced steps (~1 s at 80 ms per step) before cleaning may start.
    public static let minimumVoicedSteps = 12
    /// 1st mark (`sim_short`) strictly below this counts as another voice.
    public static let otherVoiceLikenessThreshold: Float = 0.25
    /// Minimum share of voiced steps below `otherVoiceLikenessThreshold`.
    public static let minimumOtherVoiceShare: Double = 0.20
    /// Fewest words of the plain text the cleaned one must still have. The
    /// cleaner sometimes takes the person for the stranger: in 1,440 takes of
    /// 60 people it wiped out three whole sentences that had been read without
    /// a fault, and 23 words of a fourth. None of them kept a third.
    ///
    /// It holds in every take. Where only a stranger speaks it may bring their
    /// words back, but nothing we measure tells those takes apart: the voice in
    /// the plain words passes for the person's in 18 of 18 takes of the person
    /// and in 29 of 35 of a stranger alone. A lost sentence is worse.
    public static let minimumWordShare: Double = 0.5

    /// Counts of voiced steps and low-likeness voiced steps over an FDDT mark array.
    public struct MarksSummary: Sendable, Equatable {
        public let voicedSteps: Int
        public let otherVoiceSteps: Int

        public init(voicedSteps: Int, otherVoiceSteps: Int) {
            self.voicedSteps = max(0, voicedSteps)
            self.otherVoiceSteps = max(0, min(self.voicedSteps, otherVoiceSteps))
        }

        /// Fraction of voiced steps whose short-window likeness is under 0.25,
        /// or `nil` when there are no voiced steps.
        public var otherVoiceShare: Double? {
            guard voicedSteps > 0 else { return nil }
            return Double(otherVoiceSteps) / Double(voicedSteps)
        }

        /// Whether at least 12 voiced steps have been heard and at least 0.20
        /// of them have short-window likeness under 0.25.
        public var shouldStart: Bool {
            guard voicedSteps >= VoiceCleaning.minimumVoicedSteps,
                  let share = otherVoiceShare else {
                return false
            }
            return share >= VoiceCleaning.minimumOtherVoiceShare
        }

        /// Whether the share over the whole take is still at least 0.20
        /// (with at least 12 voiced steps).
        public var shouldClean: Bool {
            shouldStart
        }
    }

    /// Counts voiced steps (`mark[3] > 0.5`) and those whose short-window
    /// likeness is below 0.25 (`mark[0] < 0.25`). Malformed arrays whose length
    /// is not a multiple of 4 return an empty summary.
    public static func summarize(marks: [Float]) -> MarksSummary {
        guard !marks.isEmpty, marks.count.isMultiple(of: markStride) else {
            return MarksSummary(voicedSteps: 0, otherVoiceSteps: 0)
        }
        var voiced = 0
        var other = 0
        var index = 0
        while index < marks.count {
            let likeness = marks[index]
            let isVoiced = marks[index + 3]
            if isVoiced.isFinite, isVoiced > voicedThreshold, likeness.isFinite {
                voiced += 1
                if likeness < otherVoiceLikenessThreshold {
                    other += 1
                }
            }
            index += markStride
        }
        return MarksSummary(voicedSteps: voiced, otherVoiceSteps: other)
    }

    /// Whether the marks heard so far call for starting the voice cleaner.
    public static func shouldStart(marks: [Float]) -> Bool {
        summarize(marks: marks).shouldStart
    }

    /// Whether the cleaned reading replaces the plain one at the end of a take.
    ///
    /// True only when:
    /// - the whole take still has at least 12 voiced steps and a low-likeness
    ///   share of at least 0.20;
    /// - Voice 5.1 produced non-empty text for the plain sound;
    /// - Voice 5.1 produced non-empty text for the cleaned sound;
    /// - whole-take owner likeness in the cleaned sound is finite and no lower
    ///   than in the plain sound;
    /// - the cleaned text has at least half as many words as the plain one.
    public static func shouldUseCleaned(
        summary: MarksSummary,
        plainText: String,
        cleanedText: String,
        plainLikeness: Float?,
        cleanedLikeness: Float?
    ) -> Bool {
        guard summary.shouldClean else { return false }
        guard !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !cleanedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return isNearer(cleaned: cleanedLikeness, plain: plainLikeness)
            && keepsEnough(cleanedText: cleanedText, plainText: plainText)
    }

    /// Whether the cleaned text has at least half as many words as the plain one.
    /// Asked again when a refused stretch took some of its words.
    public static func keepsEnough(cleanedText: String, plainText: String) -> Bool {
        Double(wordCount(cleanedText)) >= minimumWordShare * Double(wordCount(plainText))
    }

    /// Whether the cleaned sound is no less like the owner than the plain one.
    /// Known before the cleaned sound is read, so a cleaning that failed costs
    /// nobody a reading.
    public static func isNearer(cleaned: Float?, plain: Float?) -> Bool {
        guard let plain, plain.isFinite, let cleaned, cleaned.isFinite else { return false }
        return cleaned >= plain
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// Convenience overload computing `MarksSummary` from the whole take's plain marks.
    public static func shouldUseCleaned(
        plainMarks: [Float],
        plainText: String,
        cleanedText: String,
        plainLikeness: Float?,
        cleanedLikeness: Float?
    ) -> Bool {
        shouldUseCleaned(
            summary: summarize(marks: plainMarks),
            plainText: plainText,
            cleanedText: cleanedText,
            plainLikeness: plainLikeness,
            cleanedLikeness: cleanedLikeness
        )
    }
}
