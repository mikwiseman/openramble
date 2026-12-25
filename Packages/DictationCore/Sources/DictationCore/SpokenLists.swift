import Foundation

/// Turns explicit spoken bullet cues in prose mode into clean Markdown bullets.
///
/// Only runs when `mode == .prose` (Mail, Notes, Slack, browsers, docs) and never
/// in terminals or code editors where an unexpected newline can run a command.
/// Conservative by design: only unambiguous bullet cues ("new bullet", "bullet point",
/// "новый пункт", "буллет") trigger formatting, and text inside protected spans
/// (backticks, paths, flags) is never modified. The recognizer writes "буллет" as
/// "булет" or "bullet" too. The English word is a cue only before a Russian one.
public enum SpokenLists {
    private static let bulletCues: [String] = [
        "bullet point",
        "new bullet",
        "новый пункт",
        "буллет",
        "булет",
    ]
    // A quantity or a product like GitHub can precede the Russian word.
    // Require a capital after the first letter so "Bullet Journal" stays prose.
    private static let latinBullet = "bullet(?=[,:;.]?\\s+(?:(?:[0-9]+|(?-i:[A-Za-z]+[A-Z][A-Za-z]*))\\s+)?[а-яё])"

    static func opensLatinBullet(_ text: String) -> Bool {
        text.range(of: latinBullet, options: [.regularExpression, .anchored, .caseInsensitive]) != nil
    }

    public static func format(
        _ text: String,
        mode: PromptMode,
        protecting spans: [ProtectedSpan] = []
    ) -> String {
        guard mode == .prose, !text.isEmpty else { return text }

        let cuePattern = bulletCues
            .map { $0.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+") }
            .joined(separator: "|") + "|" + latinBullet
        // Match cue at start of text, after sentence punctuation, or after newline/colon,
        // optionally followed by a comma/colon/period and whitespace before the item text.
        let pattern = "(?:^|(?<=[.!?:\\n]))\\s*(?:" + cuePattern + ")[,:;.]?\\s+(?=\\S)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }

        let nsText = text as NSString
        let rawMatches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !rawMatches.isEmpty else { return text }

        let protectedNSRanges = utf16Ranges(for: spans, in: text)
        let matches = rawMatches.filter { match in
            !protectedNSRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
        }
        guard !matches.isEmpty else { return text }

        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let prefix = range.lowerBound == result.startIndex ? "- " : "\n- "
            // Capitalize the first character of the bullet item if it is lowercase.
            let afterCue = range.upperBound
            var replacement = prefix
            if afterCue < result.endIndex,
               !protectedNSRanges.contains(where: { NSLocationInRange(NSMaxRange(match.range), $0) }) {
                let firstChar = result[afterCue]
                let upper = String(firstChar).uppercased()
                if upper != String(firstChar) {
                    replacement += upper
                    let extendedRange = range.lowerBound..<result.index(after: afterCue)
                    result.replaceSubrange(extendedRange, with: replacement)
                    continue
                }
            }
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }

    private static func utf16Ranges(for spans: [ProtectedSpan], in text: String) -> [NSRange] {
        guard !spans.isEmpty else { return [] }
        let count = text.count
        return spans.compactMap { span in
            let lower = max(0, min(span.range.lowerBound, count))
            let upper = max(lower, min(span.range.upperBound, count))
            guard lower < upper else { return nil }
            let start = text.index(text.startIndex, offsetBy: lower)
            let end = text.index(text.startIndex, offsetBy: upper)
            return NSRange(start..<end, in: text)
        }
    }
}
