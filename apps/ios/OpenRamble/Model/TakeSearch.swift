import Foundation

/// Finding a take by words the person remembers saying.
///
/// Every word typed must be in the take, in any order, whatever its capitals
/// or accents: "cafe monday" finds "On Monday we met at the Café". The answer
/// carries a few lines around the first place a word was found, with every
/// found word marked, because a list of whole takes would hide the match in a
/// long one.
enum TakeSearch {
    struct Hit: Equatable, Identifiable {
        let take: Take
        /// A stretch of the take's text around the first match, on one line.
        let snippet: String
        /// Where the typed words are in `snippet`, in order.
        let matches: [Range<String.Index>]

        var id: Take.ID { take.id }
    }

    /// The snippet begins at the start of the sentence holding the first
    /// match, unless that sentence began more than `sentence` characters
    /// earlier; then it begins at a word about `lead` characters before it.
    static let sentence = 120
    static let lead = 36
    /// How much of the take is shown after the first match.
    static let trail = 150

    static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The takes that hold every word of `query`, newest first.
    static func hits(for query: String, in takes: [Take]) -> [Hit] {
        let terms = terms(query)
        guard !terms.isEmpty else { return [] }
        return takes.reversed().compactMap { take in
            guard take.hasWords, take.voiceLockSuppressed != true else { return nil }
            var first: Range<String.Index>?
            for term in terms {
                guard let found = take.text.range(of: term, options: options) else { return nil }
                if let earliest = first, earliest.lowerBound <= found.lowerBound { continue }
                first = found
            }
            guard let first else { return nil }
            let snippet = snippet(of: take.text, around: first)
            return Hit(take: take, snippet: snippet, matches: ranges(of: terms, in: snippet))
        }
    }

    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    private static func snippet(of text: String, around match: Range<String.Index>) -> String {
        var start = sentenceStart(in: text, before: match.lowerBound)
        if text.distance(from: start, to: match.lowerBound) > sentence {
            start = text.index(match.lowerBound, offsetBy: -lead, limitedBy: text.startIndex) ?? text.startIndex
            // Begin at a whole word, not in the middle of one.
            while start > text.startIndex, start < match.lowerBound, !text[text.index(before: start)].isWhitespace {
                start = text.index(after: start)
            }
        }
        let end = text.index(match.upperBound, offsetBy: trail, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = text[start..<end]
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if start > text.startIndex, !text[text.index(before: start)].isWhitespace || !isSentenceStart(text, start) {
            snippet = "…" + snippet
        }
        if end < text.endIndex { snippet += "…" }
        return snippet
    }

    /// Where the sentence holding `index` begins: after the last full stop,
    /// question or exclamation mark and the space after it, or after a line break.
    private static func sentenceStart(in text: String, before index: String.Index) -> String.Index {
        var cursor = index
        while cursor > text.startIndex {
            let previous = text.index(before: cursor)
            if text[previous].isNewline { return cursor }
            if text[previous].isWhitespace, previous > text.startIndex,
               ".!?…".contains(text[text.index(before: previous)]) {
                return cursor
            }
            cursor = previous
        }
        return text.startIndex
    }

    private static func isSentenceStart(_ text: String, _ index: String.Index) -> Bool {
        sentenceStart(in: text, before: text.index(after: index)) == index
    }

    private static func ranges(of terms: [String], in snippet: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for term in terms {
            var from = snippet.startIndex
            while from < snippet.endIndex,
                  let range = snippet.range(of: term, options: options, range: from..<snippet.endIndex) {
                found.append(range)
                from = range.upperBound
            }
        }
        // In reading order, and never overlapping: "to" inside "tomorrow"
        // when both were typed.
        found.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in found {
            if let last = merged.last, range.lowerBound < last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
