import Foundation

/// What the small network said of a finished take when it aimed the three
/// microphones (`OreKeeper`): how sure it is of each kind of sound, together 1.
public struct AimSigns: Sendable, Equatable {
    public let whisperBeside: Double
    public let whisperAlone: Double
    public let voiceBeside: Double
    public let voiceAlone: Double
    public let nobody: Double
    /// How many decibels of the loud part belong to the person. 0 is all of it.
    public let kept: Double

    public init?(_ values: [Double]) {
        guard values.count == 6, values.allSatisfy(\.isFinite), values[..<5].allSatisfy((0...1.000_001).contains) else { return nil }
        (whisperBeside, whisperAlone, voiceBeside) = (values[0], values[1], values[2])
        (voiceAlone, nobody, kept) = (values[3], values[4], values[5])
    }

    var whisper: Double { whisperBeside + whisperAlone }
    var alone: Double { whisperAlone + voiceAlone }
}

/// One English take of the aimed sound, read twice: by the first recognizer with
/// Voice Lock and by the second one, which writes better and knows no voices.
///
/// The rule and its numbers were chosen on practice takes and frozen on
/// 28 December 2026 before they were counted. They are not to be changed here.
public enum TwoReaders {
    public struct Word: Sendable, Equatable {
        public let text: String
        /// As sure as of the word's least certain piece that has a letter or a number.
        public let certainty: Double
        /// Seconds from the start of the take.
        public let start: Double
        public let end: Double

        public init(text: String, certainty: Double, start: Double, end: Double) {
            (self.text, self.certainty, self.start, self.end) = (text, certainty, start, end)
        }

        /// What two words are compared by.
        fileprivate var key: String {
            let kept = text.folding(options: .caseInsensitive, locale: nil)
                .filter { $0.isLetter || $0.isNumber || $0 == "_" }
            return kept.isEmpty ? text : kept
        }
        fileprivate var hasNumber: Bool {
            text.contains { "%$£€".contains($0) || $0.unicodeScalars.contains { $0.properties.numericType == .decimal } }
        }
        fileprivate var isWhole: Bool {
            (0...1).contains(certainty) && start >= 0 && end >= start && end.isFinite
        }
    }

    /// The first one's words, if it wrote `text` with nothing changed since and said of
    /// each how sure it was.
    static func words(_ words: [ASRResult.Word], of text: String) -> [Word]? {
        guard words.map(\.text) == text.split(whereSeparator: \.isWhitespace).map(String.init) else { return nil }
        let known = words.compactMap { word in
            word.letters.map { Word(text: word.text, certainty: $0.certainty, start: $0.first, end: max($0.first, $0.last)) }
        }
        return known.count == words.count ? known : nil
    }

    /// Who may read a take, decided before the second one is asked.
    public enum Route: Sendable, Equatable {
        /// Nobody speaks to the laptop.
        case mute
        /// The first one's text stands.
        case first
        /// The second one's counts, unless it lost words.
        case alone
        /// The first one wrote nothing. The second one may, where it is sure.
        case empty
        /// Both, word by word.
        case beside

        public var asksTheSecond: Bool { self == .alone || self == .empty || self == .beside }
    }

    public static func route(_ signs: AimSigns, first: [Word]) -> Route {
        if signs.nobody >= 0.5 { return .mute }
        if first.isEmpty { return signs.nobody < 0.01 && signs.kept >= -3 ? .empty : .first }
        if signs.alone >= 0.5 {
            return signs.whisper >= 0.01 || mean(first) < 0.97 ? .alone : .first
        }
        if signs.whisper < 0.5 || signs.nobody >= 0.01 { return .first }
        // Few words for so long a sound: the reader may have dropped speech.
        if signs.whisper < 0.985, signs.kept > -3, let last = first.last, last.end < 0.5 * Double(first.count) {
            return .first
        }
        return .beside
    }

    /// The words of the take, or nil where the first one's text stands as it is.
    /// An empty text is nobody.
    public static func text(_ signs: AimSigns, first: [Word], second: [Word]) -> String? {
        guard (first + second).allSatisfy(\.isWhole) else { return nil }
        switch route(signs, first: first) {
        case .mute: return ""
        case .first: return nil
        case .alone: return 2 * second.count >= first.count ? joined(second) : nil
        case .empty: return !second.isEmpty && median(second) >= 0.95 ? joined(second) : nil
        case .beside: return second.isEmpty ? nil : merged(signs, first, second)
        }
    }

    // MARK: - Word by word

    private typealias Pair = (first: Word?, second: Word?)

    private static func isSame(_ pair: Pair) -> Bool {
        guard let one = pair.first, let two = pair.second else { return false }
        return one.key == two.key
    }

    private static func merged(_ signs: AimSigns, _ first: [Word], _ second: [Word]) -> String? {
        let pairs = aligned(first, second), same = pairs.map(isSame)
        let count = Double(same.filter { $0 }.count)
        let agreement = count / Double(max(first.count, second.count)), coverage = count / Double(first.count)
        guard agreement >= 0.4 else { return nil }
        let secondLeads: Bool
        if mean(first) < 0.96 {
            secondLeads = true
        } else if signs.kept <= -1 {
            guard coverage >= 0.8 else { return nil }
            secondLeads = true
        } else {
            guard agreement >= 0.8 else { return nil }
            secondLeads = false
        }

        var words: [Word] = [], from = 0
        while from < pairs.count {
            if same[from] {
                if let word = pairs[from].first { words.append(word) }
                from += 1
                continue
            }
            let to = same[from...].firstIndex(of: true) ?? pairs.count
            let one = pairs[from..<to].compactMap(\.first), two = pairs[from..<to].compactMap(\.second)
            let takesSecond = takesSecond(
                one, two, secondLeads: secondLeads, coverage: coverage,
                before: from == 0 ? nil : pairs[from - 1].first, after: to == pairs.count ? nil : pairs[to].first
            )
            words += takesSecond ? two : one
            from = to
        }
        return joined(words)
    }

    /// Whether the second one's words stand in a stretch where the two disagree.
    /// `before` and `after` are the first one's words on which they agree again.
    private static func takesSecond(
        _ one: [Word], _ two: [Word], secondLeads: Bool, coverage: Double, before: Word?, after: Word?
    ) -> Bool {
        // A number that is wrong costs more than a word that is.
        if (one + two).contains(where: \.hasNumber) { return false }
        guard !two.isEmpty else { return secondLeads && least(one) < 0.95 }
        guard !one.isEmpty else {
            if let before, two[0].start < before.end - 0.4 { return false }
            if let after, two[two.count - 1].end > after.start + 0.4 { return false }
            if before != nil, after != nil { return mean(two) >= 0.5 }
            return secondLeads && (two.count < 3 || coverage >= 0.9) && mean(two) >= 0.9
        }
        if two.count > one.count + 2 { return false }
        if secondLeads {
            return mean(two) >= 0.3 && !(one.count >= 3 && least(one) >= 0.8 && least(one) > least(two))
        }
        return least(two) >= 0.5 && least(two) >= least(one) - (one.count >= 2 ? 0.2 : 0)
    }

    /// Levenshtein. Of equal ways a pair goes before a word of the first alone, and
    /// that before one of the second alone.
    private static func aligned(_ first: [Word], _ second: [Word]) -> [Pair] {
        let one = first.map(\.key), two = second.map(\.key)
        var cost = [Array(0...two.count)]
        for i in 1...max(1, one.count) where i <= one.count {
            var row = [i]
            for j in two.indices {
                row.append(min(cost[i - 1][j] + (one[i - 1] == two[j] ? 0 : 1), cost[i - 1][j + 1] + 1, row[j] + 1))
            }
            cost.append(row)
        }
        var (i, j) = (one.count, two.count), pairs: [Pair] = []
        while i > 0 || j > 0 {
            if i > 0, j > 0, cost[i][j] == cost[i - 1][j - 1] + (one[i - 1] == two[j - 1] ? 0 : 1) {
                (i, j) = (i - 1, j - 1)
                pairs.append((first[i], second[j]))
            } else if i > 0, cost[i][j] == cost[i - 1][j] + 1 {
                i -= 1
                pairs.append((first[i], nil))
            } else {
                j -= 1
                pairs.append((nil, second[j]))
            }
        }
        return pairs.reversed()
    }

    private static func joined(_ words: [Word]) -> String { words.map(\.text).joined(separator: " ") }
    private static func least(_ words: [Word]) -> Double { words.map(\.certainty).min() ?? 0 }
    private static func mean(_ words: [Word]) -> Double {
        words.isEmpty ? 0 : words.map(\.certainty).reduce(0, +) / Double(words.count)
    }
    private static func median(_ words: [Word]) -> Double {
        let sorted = words.map(\.certainty).sorted(), half = sorted.count / 2
        guard !sorted.isEmpty else { return 0 }
        return sorted.count.isMultiple(of: 2) ? (sorted[half - 1] + sorted[half]) / 2 : sorted[half]
    }
}
