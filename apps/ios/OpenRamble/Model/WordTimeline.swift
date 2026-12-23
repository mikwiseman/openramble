import DictationCore
import Foundation

/// A word the engine heard and when, in seconds from the start of the take.
struct TimedWord: Codable, Equatable, Sendable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
}

/// A take's text as a reader meets it: lines of words.
///
/// Playback counts words across the whole text, so each line knows the number
/// of its first word. A blank line is kept: it is the air between paragraphs.
enum Reading {
    struct Line: Equatable, Identifiable, Sendable {
        /// The line's place in the text.
        let id: Int
        /// The number of this line's first word, counting from zero across the text.
        let first: Int
        let words: [String]
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func lines(_ text: String) -> [Line] {
        var lines: [Line] = []
        var count = 0
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            lines.append(Line(id: index, first: count, words: words))
            count += words.count
        }
        return lines
    }

    /// The word a number stands for.
    static func word(_ index: Int, in lines: [Line]) -> String? {
        guard index >= 0, let line = lines.last(where: { !$0.words.isEmpty && $0.first <= index }) else { return nil }
        let offset = index - line.first
        return offset < line.words.count ? line.words[offset] : nil
    }

    /// The first word of the first paragraph that says which way it runs.
    static func opening(of lines: [Line]) -> String {
        lines.first { !$0.words.isEmpty }?.words
            .first { $0.unicodeScalars.contains(where: \.properties.isAlphabetic) } ?? ""
    }

    /// `WordsSize.for`, which counts letters up to 600: it has to see no more
    /// of an hour's sixty thousand.
    static func size(of text: String) -> WordsSize {
        WordsSize.for(String(text.prefix(601)))
    }

    /// `WordFix.occurrenceCount` in a text that is cut into words already.
    /// Only words that begin with the same letter are stripped and compared.
    static func count(of spoken: String, in lines: [Line]) -> Int {
        let needle = spoken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return 0 }
        return lines.reduce(0) { count, line in
            line.words.reduce(count) { count, word in
                guard let first = word.first(where: { $0.isLetter || $0.isNumber }),
                      needle.hasPrefix(first.lowercased()) else { return count }
                return WordFix.stripPunctuation(word).core.lowercased() == needle ? count + 1 : count
            }
        }
    }
}

/// When each word a take shows was spoken.
///
/// The words a person reads are not the words the engine heard. Hesitations
/// are gone, a spoken address is written as one word, and the person may have
/// corrected a word by hand. So the shown words are matched to the heard ones
/// in order, each to the nearest heard word that reads the same, and a word
/// with no match takes its time from its neighbours. When too little matches
/// there is no timeline at all: a page that lights the wrong words is worse
/// than one that lights none.
struct WordTimeline: Equatable, Sendable {
    /// When each shown word begins, in order. Never decreases.
    let starts: [TimeInterval]
    /// When each shown word ends, in order. Never less than its start.
    let ends: [TimeInterval]

    /// How far ahead a shown word may look for the heard word it came from.
    /// Wide enough to step over a run of removed hesitations or a spoken
    /// address; narrow enough that a common word does not match a far one.
    static let reach = 12
    /// At least this share of the shown words must be found among the heard.
    static let leastMatched = 0.5

    init?(shown: [String], heard: [TimedWord]) {
        guard !shown.isEmpty, !heard.isEmpty else { return nil }
        let heardKeys = heard.map { Self.key($0.text) }
        var times = [TimeInterval?](repeating: nil, count: shown.count)
        var rawEnds = [TimeInterval?](repeating: nil, count: shown.count)
        var next = 0
        var readable = 0
        var matched = 0
        for (index, word) in shown.enumerated() {
            let key = Self.key(word)
            guard !key.isEmpty else { continue }
            readable += 1
            let limit = min(heard.count, next + Self.reach)
            guard next < limit, let found = (next..<limit).first(where: { heardKeys[$0] == key }) else { continue }
            times[index] = heard[found].start
            rawEnds[index] = max(heard[found].start, heard[found].end)
            next = found + 1
            matched += 1
        }
        guard readable > 0, Double(matched) >= Double(readable) * Self.leastMatched else { return nil }
        let filledStarts = Self.filled(times, end: heard[heard.count - 1].end)
        starts = filledStarts
        let lastEnd = heard[heard.count - 1].end
        ends = filledStarts.indices.map { idx in
            if let explicit = rawEnds[idx] { return max(filledStarts[idx], explicit) }
            let nextStart = idx + 1 < filledStarts.count ? filledStarts[idx + 1] : lastEnd
            return max(filledStarts[idx], nextStart)
        }
    }

    /// The times of a take's words as they are on the page now, read from its
    /// file in the store's folder and matched off the main thread.
    static func of(_ text: String, heardIn folder: URL, take id: Take.ID) async -> WordTimeline? {
        await Task.detached(priority: .userInitiated) {
            // The file `TakeStore.setTimes` writes.
            let file = folder.appending(path: "\(id.uuidString).json")
            guard let data = FileManager.default.contents(atPath: file.path),
                  let heard = try? JSONDecoder().decode([TimedWord].self, from: data) else { return nil }
            return WordTimeline(shown: Reading.words(text), heard: heard)
        }.value
    }

    /// How many of the shown words have begun by `time`.
    func spoken(by time: TimeInterval) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Where to play from to hear the word at `index`.
    func start(of index: Int) -> TimeInterval {
        starts[min(max(index, 0), starts.count - 1)]
    }

    /// ~0.6s padded audio slice around the word at `index`.
    func slice(of index: Int, duration: TimeInterval?) -> Range<TimeInterval> {
        let clamped = min(max(index, 0), starts.count - 1)
        return WordAudioSlice.range(start: starts[clamped], end: ends[clamped], duration: duration)
    }

    /// Letters and digits only, in lower case: "Years." and "years" are one word.
    static func key(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Gives every word without a time one between its neighbours', evenly.
    private static func filled(_ times: [TimeInterval?], end: TimeInterval) -> [TimeInterval] {
        var result = [TimeInterval](repeating: 0, count: times.count)
        var previousIndex = -1
        var previousTime: TimeInterval = 0
        var index = 0
        while index < times.count {
            guard times[index] == nil else {
                previousTime = max(previousTime, times[index] ?? 0)
                result[index] = previousTime
                previousIndex = index
                index += 1
                continue
            }
            var after = index
            while after < times.count, times[after] == nil { after += 1 }
            // The run index..<after has no times; it lies between
            // `previousTime` and the next known time, or the take's end.
            let nextTime = max(previousTime, after < times.count ? (times[after] ?? end) : end)
            let steps = Double(after - previousIndex)
            for gap in index..<after {
                result[gap] = previousTime + (nextTime - previousTime) * Double(gap - previousIndex) / steps
            }
            index = after
        }
        return result
    }
}
