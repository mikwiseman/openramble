import Foundation

/// Numbers-only summary of what `VoiceCleaning` would do across a batch of
/// recorded dictations.
///
/// Structurally carries only integer counts — never a word, transcript, or file
/// name — so callers can inspect real dictations without leaking any text or
/// path.
public struct VoiceCleaningCounts: Sendable, Equatable {
    /// Total recordings evaluated.
    public var takes: Int
    /// Recordings with non-empty plain text whose marks cross `VoiceCleaning.shouldClean`
    /// (`>= 12` voiced steps and share of `< 0.25` steps `>= 0.20`).
    public var wouldClean: Int
    /// Recordings where `VoiceCleaning.shouldUseCleaned` accepted the cleaned reading.
    public var cleanedCounted: Int
    /// Subset of `cleanedCounted` where four or more words in a row of the plain
    /// text are gone in the cleaned reading.
    public var lostFourOrMoreWords: Int
    /// Recordings skipped because audio could not be read, was shorter than 512
    /// samples, or failed plain recognition.
    public var skipped: Int

    public init(
        takes: Int = 0,
        wouldClean: Int = 0,
        cleanedCounted: Int = 0,
        lostFourOrMoreWords: Int = 0,
        skipped: Int = 0
    ) {
        self.takes = takes
        self.wouldClean = wouldClean
        self.cleanedCounted = cleanedCounted
        self.lostFourOrMoreWords = lostFourOrMoreWords
        self.skipped = skipped
    }

    /// Updates counts for one evaluated take.
    public mutating func record(
        summary: VoiceCleaning.MarksSummary,
        plainText: String,
        cleanedText: String?,
        plainLikeness: Float?,
        cleanedLikeness: Float?
    ) {
        takes += 1
        let hasPlain = !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasPlain, summary.shouldClean else { return }
        wouldClean += 1
        guard let cleanedText,
              VoiceCleaning.shouldUseCleaned(
                  summary: summary,
                  plainText: plainText,
                  cleanedText: cleanedText,
                  plainLikeness: plainLikeness,
                  cleanedLikeness: cleanedLikeness
              ) else {
            return
        }
        cleanedCounted += 1
        if VoiceCleaningAudit.hasLostWordRun(plain: plainText, cleaned: cleanedText) {
            lostFourOrMoreWords += 1
        }
    }

    /// Numbers-only report line set. Never emits a word, transcript, or path.
    public func formatted() -> String {
        var lines = [
            "takes: \(takes)",
            "would_clean: \(wouldClean)",
            "cleaned_counted: \(cleanedCounted)",
            "lost_four_or_more_words: \(lostFourOrMoreWords)",
        ]
        if skipped > 0 {
            lines.append("skipped: \(skipped)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Pure helpers for auditing voice-cleaning runs without keeping or printing
/// any text or file names.
public enum VoiceCleaningAudit {
    /// Default threshold for flagging dropped owner speech ("four or more words
    /// in a row of the plain text are gone").
    public static let minimumLostRun = 4

    /// Returns the length of the longest contiguous run of normalized words in
    /// `plain` that are unmatched in `cleaned` under `SecondEar`'s word
    /// normalization (lowercase letters/digits, `ё` folded to `е`, punctuation
    /// ignored) and longest-common-block alignment (`SecondEar.steps`).
    public static func longestLostWordRun(plain: String, cleaned: String) -> Int {
        let old = SecondEar.plainWords(in: plain).map(\.letters)
        guard !old.isEmpty else { return 0 }
        let new = SecondEar.plainWords(in: cleaned).map(\.letters)
        guard !new.isEmpty else { return old.count }

        let steps = SecondEar.steps(from: old, to: new)
        var longest = 0
        for step in steps where !step.same {
            if step.old.count > longest {
                longest = step.old.count
            }
        }
        return longest
    }

    /// True when `minimumRun` (default 4) or more words in a row of `plain`
    /// do not appear in order in `cleaned`.
    public static func hasLostWordRun(
        plain: String,
        cleaned: String,
        minimumRun: Int = minimumLostRun
    ) -> Bool {
        guard minimumRun > 0 else { return true }
        return longestLostWordRun(plain: plain, cleaned: cleaned) >= minimumRun
    }
}
