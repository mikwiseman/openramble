import Foundation

/// A single recognized word with its time range in seconds from the start of a recording.
public struct WordTimestamp: Codable, Equatable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// Computes ~0.6s padded audio slices around a tapped word so the listener hears
/// the word cleanly in context before teaching a spelling correction.
public enum WordAudioSlice {
    /// Padding added before onset and after offset (0.30s each side ≈ 0.6s around a word).
    public static let defaultPadding: TimeInterval = 0.30
    /// Minimum slice length for instantaneous or zero-length word timestamps.
    public static let minimumSpan: TimeInterval = 0.60

    public static func range(
        start: TimeInterval,
        end: TimeInterval,
        duration: TimeInterval?,
        padding: TimeInterval = defaultPadding
    ) -> Range<TimeInterval> {
        let safeStart = max(0, start)
        let safeEnd = max(safeStart, end)
        var lower = max(0, safeStart - padding)
        var upper = safeEnd + padding
        if upper - lower < minimumSpan {
            let center = (safeStart + safeEnd) / 2.0
            lower = max(0, center - minimumSpan / 2.0)
            upper = lower + minimumSpan
        }
        if let duration, duration.isFinite, duration > 0 {
            upper = min(duration, upper)
            lower = min(lower, max(0, upper - 0.1))
        }
        return lower..<max(lower, upper)
    }

    /// Proportional word timestamp estimate inside an utterance or dictation span
    /// when exact per-word timestamps are not stored.
    public static func estimateWordRange(
        wordIndex: Int,
        in text: String,
        start: TimeInterval,
        end: TimeInterval
    ) -> Range<TimeInterval> {
        let words = WordFix.tokens(in: text)
        let safeStart = max(0, start)
        let safeEnd = max(safeStart, end)
        guard !words.isEmpty, safeEnd > safeStart else {
            return safeStart..<safeEnd
        }
        let clampedIndex = min(max(wordIndex, 0), words.count - 1)
        let weights = words.map { max(1, WordFix.stripPunctuation($0.text).core.count) }
        let total = Double(weights.reduce(0, +))
        let before = Double(weights.prefix(clampedIndex).reduce(0, +))
        let wordWeight = Double(weights[clampedIndex])
        let span = safeEnd - safeStart
        let wordStart = safeStart + span * (before / total)
        let wordEnd = safeStart + span * ((before + wordWeight) / total)
        return wordStart..<max(wordStart, wordEnd)
    }
}

/// Pure helpers for tapping a word in a transcript, stripping punctuation, and
/// rewriting one or all matching whole-word occurrences cleanly.
public enum WordFix {
    public struct Token: Equatable, Identifiable, Sendable {
        public let index: Int
        public let text: String
        public let range: Range<String.Index>
        public var id: Int { index }
    }

    public struct SplitWord: Equatable, Sendable {
        public let leading: String
        public let core: String
        public let trailing: String
    }

    public static func tokens(in text: String) -> [Token] {
        var result: [Token] = []
        var index = text.startIndex
        var wordIndex = 0
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace {
                index = text.index(after: index)
            }
            result.append(Token(index: wordIndex, text: String(text[start..<index]), range: start..<index))
            wordIndex += 1
        }
        return result
    }

    public static func stripPunctuation(_ token: String) -> SplitWord {
        let chars = Array(token)
        var start = 0
        var end = chars.count
        while start < end && !(chars[start].isLetter || chars[start].isNumber) {
            start += 1
        }
        while end > start && !(chars[end - 1].isLetter || chars[end - 1].isNumber) {
            end -= 1
        }
        return SplitWord(
            leading: String(chars[0..<start]),
            core: String(chars[start..<end]),
            trailing: String(chars[end..<chars.count])
        )
    }

    public static func occurrenceCount(of spoken: String, in text: String) -> Int {
        let needle = spoken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return 0 }
        return tokens(in: text).reduce(0) { count, token in
            stripPunctuation(token.text).core.lowercased() == needle ? count + 1 : count
        }
    }

    /// Whether fixing `heard` starts out as a rule for every later dictation.
    ///
    /// Only for a word that is no ordinary word, so a mishearing: a rule for
    /// "their" would change every "their" said from then on. The person can
    /// turn it on or off for any pair. The phones decide the same way.
    public static func teachesByDefault(heard: String, written: String, heardIsOrdinary: Bool) -> Bool {
        let written = written.trimmingCharacters(in: .whitespacesAndNewlines)
        return !heardIsOrdinary && !LittleWords.isLittle(heard) && !written.isEmpty && written != heard
    }

    /// Whether `spoken` is still the word at `index`. A text can be written anew
    /// while someone corrects a word of it.
    public static func stands(_ spoken: String, at index: Int, in text: String) -> Bool {
        let list = tokens(in: text)
        guard list.indices.contains(index) else { return false }
        if list[index].text == spoken { return true }
        let core = stripPunctuation(spoken).core
        return !core.isEmpty && stripPunctuation(list[index].text).core == core
    }

    /// Replaces the single word at `wordIndex`, preserving surrounding whitespace and punctuation.
    public static func rewrite(in text: String, wordIndex: Int, to replacement: String) -> String {
        let trimmed = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }
        let list = tokens(in: text)
        guard list.indices.contains(wordIndex) else { return text }
        let token = list[wordIndex]
        let split = stripPunctuation(token.text)
        var updated = text
        // For a standalone mark the editor offers the entire token for correction.
        let fixed = split.core.isEmpty ? trimmed : split.leading + trimmed + split.trailing
        updated.replaceSubrange(token.range, with: fixed)
        return updated
    }

    /// Replaces every whole-word case-insensitive match of `spoken`, preserving punctuation.
    public static func rewriteAll(in text: String, spoken: String, to replacement: String) -> String {
        let needle = spoken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmed = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, !trimmed.isEmpty else { return text }
        let matches = tokens(in: text).filter {
            stripPunctuation($0.text).core.lowercased() == needle
        }
        guard !matches.isEmpty else { return text }
        var updated = text
        for token in matches.reversed() {
            let split = stripPunctuation(token.text)
            updated.replaceSubrange(token.range, with: split.leading + trimmed + split.trailing)
        }
        return updated
    }
}
