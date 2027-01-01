import Foundation

/// What the sound of a take says about whispering. It knows no words.
public struct WhisperedParts: Equatable, Sendable {
    /// From where to where it was whispered, in seconds.
    public var parts: [ClosedRange<TimeInterval>]
    /// Nothing in the take was said in an ordinary voice.
    public var isWhole: Bool

    public init(parts: [ClosedRange<TimeInterval>], isWhole: Bool) {
        self.parts = parts
        self.isWhole = isWhole
    }
}

/// The words of a dictation that were whispered, for the line under it.
///
/// The sound says when it was whispered, the recognizer when each word was said, and
/// the text on the page was cleaned since. Where the three don't fit together for sure
/// there is no note: one that names the wrong words is worse than none.
public struct WhisperNote: Equatable, Sendable {
    /// As they stand in the text, one for each whispered part.
    public let quotes: [String]
    /// The whole dictation was whispered.
    public let isWhole: Bool

    /// Matching happens right before the words go in. So many take a few milliseconds.
    static let mostWords = 2_000
    /// Of a longer dictation that was whispered as a whole only both ends are named: it stands
    /// right above the line.
    private static let shortest = 12, atEachEnd = 5

    public init?(text: String, words: [ASRResult.Word], sound: WhisperedParts) {
        guard words.count <= Self.mostWords, words.allSatisfy({ $0.start.isFinite && $0.end >= $0.start }) else { return nil }
        let said = words.map { (bare: Self.bare($0.text), middle: ($0.start + $0.end) / 2) }.filter { !$0.bare.isEmpty }
        let isWhispered = said.map { word in sound.parts.contains { $0.contains(word.middle) } }
        guard isWhispered.contains(true) else { return nil }
        let tokens = WordFix.tokens(in: text).map { (bare: Self.bare($0.text), range: $0.range) }.filter { !$0.bare.isEmpty }
        guard let first = tokens.first, let last = tokens.last, tokens.count <= Self.mostWords else { return nil }

        guard !sound.isWhole, isWhispered.contains(false) else {
            let all = Self.tidy(text[first.range.lowerBound..<last.range.upperBound])
            let parts = all.split(separator: " ")
            quotes = parts.count <= Self.shortest ? [all] : [
                parts.prefix(Self.atEachEnd).joined(separator: " ") + " … " + parts.suffix(Self.atEachEnd).joined(separator: " "),
            ]
            isWhole = true
            return
        }

        let places = Self.places(of: said.map(\.bare), in: tokens.map(\.bare))
        var found: [String] = []
        var start = 0
        while let from = isWhispered[start...].firstIndex(of: true) {
            let end = isWhispered[from...].firstIndex(of: false) ?? said.count
            guard let part = Self.part(from..<end, places: places, tokens: tokens.count) else { return nil }
            if let first = part.first, let last = part.last {
                found.append(Self.tidy(text[tokens[first].range.lowerBound..<tokens[last].range.upperBound]))
            }
            start = end
        }
        guard !found.isEmpty else { return nil }
        quotes = found
        isWhole = false
    }

    /// The text with the line under it. The text itself stays as it is, and whatever comes
    /// next begins below the line.
    ///
    /// An editor has a terminal too, and there a line break would run the words. So where
    /// dictations get no line breaks, this one stands behind them.
    public static func text(_ text: String, with line: String, in target: TargetApplication?) -> String {
        let gap = PromptModePolicy().mode(for: target) == .prose ? "\n" : " "
        let isApart = text.last.map { gap == " " ? $0.isWhitespace : $0.isNewline } ?? true
        return text + (isApart ? "" : gap) + line + gap
    }

    private static func bare(_ word: String) -> String {
        WordFix.stripPunctuation(word).core.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Where each spoken word stands in the text. Nil for one that isn't there any more.
    private static func places(of said: [String], in written: [String]) -> [Int?] {
        var gone = Set<Int>(), new = Set<Int>()
        for change in written.difference(from: said) {
            switch change {
            case let .remove(offset, _, _): gone.insert(offset)
            case let .insert(offset, _, _): new.insert(offset)
            }
        }
        var places = [Int?](repeating: nil, count: said.count)
        for (word, place) in zip(said.indices.filter { !gone.contains($0) }, written.indices.filter { !new.contains($0) }) {
            places[word] = place
        }
        return places
    }

    /// Where the spoken words of `part` stand in the text. Empty if nothing of them is left
    /// there, nil if a new word at its edge may stand for one inside or for one outside.
    private static func part(_ part: Range<Int>, places: [Int?], tokens: Int) -> Range<Int>? {
        let before = places[..<part.lowerBound].lastIndex { $0 != nil }
        let after = places[part.upperBound...].firstIndex { $0 != nil }
        let low = before.flatMap { places[$0] }.map { $0 + 1 } ?? 0
        let high = after.flatMap { places[$0] } ?? tokens
        /// Whether a spoken word that isn't in the text stood right outside.
        let lostBefore = (before ?? -1) + 1 < part.lowerBound
        let lostAfter = (after ?? places.count) > part.upperBound
        guard let first = places[part].firstIndex(where: { $0 != nil }), let last = places[part].lastIndex(where: { $0 != nil }),
              let begins = places[first], let ends = places[last] else {
            return low == high || !(lostBefore || lostAfter) ? low..<high : nil
        }
        /// New words at an edge belong to what was lost there, on one side of it.
        func edge(isNew: Bool, lostInside: Bool, lostOutside: Bool, tight: Int, wide: Int) -> Int? {
            guard isNew, lostInside else { return tight }
            return lostOutside ? nil : wide
        }
        guard let lower = edge(
            isNew: low < begins, lostInside: part.lowerBound < first, lostOutside: lostBefore, tight: begins, wide: low
        ), let upper = edge(
            isNew: ends + 1 < high, lostInside: last + 1 < part.upperBound, lostOutside: lostAfter, tight: ends + 1, wide: high
        ) else { return nil }
        return lower..<upper
    }

    /// On one line, without the signs of a list and without the comma or full stop at the end.
    private static func tidy(_ part: Substring) -> String {
        let lines = part.split(whereSeparator: \.isNewline).map { line -> String in
            let line = line.trimmingCharacters(in: .whitespaces)
            return ["- ", "* ", "• ", "– ", "— "].contains { line.hasPrefix($0) } ? String(line.dropFirst(2)) : line
        }
        var words = lines.filter { !$0.isEmpty }.joined(separator: " ")
        while let last = words.last, last.isWhitespace || ".,;:…–—".contains(last) { words.removeLast() }
        return words
    }
}
