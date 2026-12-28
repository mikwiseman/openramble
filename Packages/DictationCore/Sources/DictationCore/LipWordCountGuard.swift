import Foundation

/// Pure guard keeping the text without lips whenever the lips' text collapses
/// to fewer than half as many words as the text without lips, or to nothing but
/// hesitation while the text without lips says something.
///
/// Words are whitespace-separated tokens containing at least one letter or
/// digit, so stray punctuation or whitespace cannot mask a collapsed output.
public struct LipWordCountGuard: Sendable, Equatable {
    public struct Decision: Sendable, Equatable {
        public let allowsLips: Bool
        public let lipsWordCount: Int
        public let withoutLipsWordCount: Int

        public init(allowsLips: Bool, lipsWordCount: Int, withoutLipsWordCount: Int) {
            self.allowsLips = allowsLips
            self.lipsWordCount = lipsWordCount
            self.withoutLipsWordCount = withoutLipsWordCount
        }
    }

    public static let `default` = LipWordCountGuard()

    public init() {}

    /// Counts spoken words (whitespace-delimited tokens with at least one
    /// letter or digit) in one pass without heap allocations.
    public static func wordCount(in text: String) -> Int {
        var count = 0
        var hasWordScalar = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x80 {
                if v == 0x20 || (v >= 0x09 && v <= 0x0D) {
                    if hasWordScalar {
                        count += 1
                        hasWordScalar = false
                    }
                } else if !hasWordScalar,
                          (v >= 0x41 && v <= 0x5A)
                            || (v >= 0x61 && v <= 0x7A)
                            || (v >= 0x30 && v <= 0x39) {
                    hasWordScalar = true
                }
            } else if scalar.properties.isWhitespace {
                if hasWordScalar {
                    count += 1
                    hasWordScalar = false
                }
            } else if !hasWordScalar,
                      scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                hasWordScalar = true
            }
        }
        if hasWordScalar { count += 1 }
        return count
    }

    /// Whether, hesitations aside, `lipsText` says fewer than half as many
    /// words as `withoutLipsText`. Texts without a hesitation are left to the
    /// plain count.
    private static func isMostlyHesitation(_ lipsText: String, comparedWith withoutLipsText: String) -> Bool {
        let lips = CleanVerbatim.hesitationCount(lipsText)
        guard lips > 0 else { return false }
        let said = wordCount(in: lipsText) - lips
        let heard = wordCount(in: withoutLipsText) - CleanVerbatim.hesitationCount(withoutLipsText)
        return 2 * said < heard
    }

    /// Evaluates whether `lipsText` may replace `withoutLipsText`.
    ///
    /// Rejects `lipsText` when it has no words or strictly fewer than half as
    /// many words as `withoutLipsText` (`2 * lipsCount < withoutLipsCount`),
    /// counted with and without hesitations.
    public func evaluate(lipsText: String, withoutLipsText: String) -> Decision {
        let lipsCount = Self.wordCount(in: lipsText)
        let withoutLipsCount = Self.wordCount(in: withoutLipsText)
        let minAllowed = withoutLipsCount / 2 + withoutLipsCount % 2
        // Cleanup keeps a take of nothing but "um uh" as it was heard, so such
        // a reading arrives here with words and must not push a sentence out.
        let hesitationInsteadOfWords = Self.isMostlyHesitation(lipsText, comparedWith: withoutLipsText)
        let allowed = lipsCount > 0 && lipsCount >= minAllowed && !hesitationInsteadOfWords
        return Decision(
            allowsLips: allowed,
            lipsWordCount: lipsCount,
            withoutLipsWordCount: withoutLipsCount
        )
    }

    /// Convenience predicate matching `evaluate(lipsText:withoutLipsText:).allowsLips`.
    public func allows(lipsText: String, withoutLipsText: String) -> Bool {
        evaluate(lipsText: lipsText, withoutLipsText: withoutLipsText).allowsLips
    }

    /// Returns `lipsText` when allowed, otherwise `withoutLipsText` byte for byte.
    public func choose(lipsText: String, withoutLipsText: String) -> String {
        allows(lipsText: lipsText, withoutLipsText: withoutLipsText) ? lipsText : withoutLipsText
    }
}
