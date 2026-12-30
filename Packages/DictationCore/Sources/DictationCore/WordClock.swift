import Foundation

/// When each word of a dictation was said.
///
/// The engine's words are kept with their times, but the text on the page was
/// cleaned and may be corrected, so it has other words in places. Those that
/// are the same in both take their time, and the ones between share the time
/// between by their length.
public struct WordClock: Equatable, Sendable {
    public private(set) var spans: [Range<TimeInterval>]

    /// How far ahead the same word is looked for. Further away it is another
    /// place in the sentence.
    private static let reach = 8

    public init(text: String, stored: [WordTimestamp], duration: TimeInterval) {
        func bare(_ word: String) -> String { WordFix.stripPunctuation(word).core.lowercased() }
        let words = WordFix.tokens(in: text).map { bare($0.text) }
        let heard = stored.map { bare($0.text) }

        var known = [Range<TimeInterval>?](repeating: nil, count: words.count)
        var next = 0
        var last = 0.0
        for (at, word) in words.enumerated() where !word.isEmpty {
            guard let same = (next..<min(heard.count, next + Self.reach)).first(where: { heard[$0] == word }) else { continue }
            let start = max(last, stored[same].start)
            let end = max(start, stored[same].end)
            known[at] = start..<end
            last = end
            next = same + 1
        }

        spans = []
        var at = 0
        while at < words.count {
            if let span = known[at] {
                spans.append(span)
                at += 1
                continue
            }
            let after = known[at...].firstIndex { $0 != nil } ?? words.count
            let start = spans.last?.upperBound ?? 0
            let end = max(start, after < words.count ? known[after]?.lowerBound ?? start : duration)
            let sizes = words[at..<after].map { Double(max(1, $0.count)) }
            let whole = sizes.reduce(0, +)
            var gone = 0.0
            for size in sizes {
                let from = start + (end - start) * gone / whole
                gone += size
                spans.append(from..<max(from, start + (end - start) * gone / whole))
            }
            at = after
        }
    }

    /// How many words have been begun at `time`.
    public func heard(at time: TimeInterval) -> Int {
        var low = 0
        var high = spans.count
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].lowerBound <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// When a word begins.
    public func start(of word: Int) -> TimeInterval? {
        spans.indices.contains(word) ? spans[word].lowerBound : nil
    }

    /// The sound of one word, with a little room around it.
    public func slice(of word: Int, duration: TimeInterval?) -> Range<TimeInterval>? {
        guard spans.indices.contains(word) else { return nil }
        return WordAudioSlice.range(start: spans[word].lowerBound, end: spans[word].upperBound, duration: duration)
    }
}
