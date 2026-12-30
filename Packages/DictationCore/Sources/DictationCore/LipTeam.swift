import Foundation

/// The sentence of a whispered English take where the camera saw the person speak.
///
/// Three sentences lie on the table: what Voice 5.1 heard with Voice Lock, what the
/// English model heard, and what the lips seem to say. Where the English model has a
/// Voice Lock of its own, there is a fourth: what it hears while it follows the
/// person's voice. The lips and the English model say of each how likely it is, and
/// `choose` picks one. How much the ears count depends on the take: little where the
/// lips contradict them.
///
/// The form with three was chosen on 303 practice takes of 29 people who whisper on
/// films, then read once on 13 others: 4.6 wrong words of 100 beside colleagues, 7.3 with
/// the best way that has no camera (`research/lip-team-2026-12`). The fourth was added on
/// the practice takes alone: 7.0 instead of 8.8 beside colleagues.
public enum LipTeam {
    /// All that is set by counting. The rest of the rule is in `choose`.
    public struct Setting: Sendable, Equatable {
        /// What the lips' own opinion weighs.
        public var lips: Double
        /// What it costs to be far from what was heard.
        public var heard: Double
        /// What it costs to be longer or shorter than what the Lock and the lips have.
        public var length: Double
        /// What it costs to be far from what the English model heard of the person's voice,
        /// beside the other two readings. Nothing where it knows no voices.
        public var following: Double
        /// Whether a voice that isn't the person's makes the ears count less.
        public var asksTheVoice: Bool

        public init(lips: Double, heard: Double, length: Double, following: Double = 0, asksTheVoice: Bool = true) {
            (self.lips, self.heard, self.length) = (lips, heard, length)
            (self.following, self.asksTheVoice) = (following, asksTheVoice)
        }

        public static let three = Setting(lips: 0.2, heard: 1.25, length: 1)
        /// As `three`, where nobody knows whose voice it is.
        public static let somebodyNew = Setting(lips: 0.2, heard: 1.25, length: 1, asksTheVoice: false)
        public static let four = Setting(lips: 0.75, heard: 1.25, length: 4, following: 2, asksTheVoice: false)
    }

    /// How far two sentences are apart that have nothing to do with each other, and by how much the lips have to
    /// be better than the ears' own choice.
    private static let somebodyElses = 0.5, clearly = 0.25

    /// A sentence and how likely each of its words is, and its end, as natural
    /// logarithms. Empty where nobody can tell.
    public struct Sentence: Sendable, Equatable {
        public let text: String
        public let lips: [Double]
        public let english: [Double]

        public init(_ text: String, lips: [Double], english: [Double]) {
            (self.text, self.lips, self.english) = (text, lips, english)
        }
    }

    public enum Side: Sendable, Equatable {
        case english, following, locked, lips
    }

    /// Whose sentence it is. Nil where nobody has one.
    /// - Parameters:
    ///   - following: what the English model heard of the person's voice alone. Nil where it
    ///     knows no voices.
    ///   - likeness: how much the voice is the person's, the middle one of the take's 80 ms
    ///     steps.
    public static func choose(
        locked: Sentence, english: Sentence, lips: Sentence, following: Sentence? = nil, likeness: Double,
        by chosen: Setting? = nil
    ) -> Side? {
        let setting = chosen ?? (following == nil ? .three : .four)
        let lock = letters(locked.text), other = letters(english.text), seen = letters(lips.text)
        let own = following.map { letters($0.text) } ?? [], ownCost = cost(following?.lips ?? [])
        let lockCost = cost(locked.lips), otherCost = cost(english.lips), best = cost(lips.lips)
        // Lips that go round in circles are unsure, whatever they say of themselves.
        let ears = [locked, english] + (following.map { [$0] } ?? [])
        let circles = max(0, repetition(lips) - (ears.map(repetition).max() ?? 0))
        let doubt = 0.5 + best + 3 * circles
        let lengths = [lock.isEmpty ? seen.count : lock.count, seen.count].sorted()
        func excess(_ sentence: [Unicode.Scalar]) -> Double {
            let near = min(max(sentence.count, lengths[0]), lengths[1])
            let ratio = log(Double(sentence.count + 4) / Double(near + 4))
            return ratio * ratio
        }
        // How far the lips bear out a reader, and the reader the Lock.
        func evidence(_ sentence: [Unicode.Scalar], cost: Double) -> Double {
            1.4 - (cost - best) / doubt + 2 * (0.55 - distance(sentence, lock)) + 2 * (0.55 - distance(sentence, seen))
        }
        let owner = setting.asksTheVoice ? (likeness - 0.27) * 10 : 0
        let trustInEnglish = trust(evidence(other, cost: otherCost) - setting.length * excess(other) + owner)
        let trustInLock = trust(evidence(lock, cost: lockCost) + owner)
        let trustInOwn = following == nil ? 0 : trust(evidence(own, cost: ownCost) - setting.length * excess(own) + 0.5 + owner)

        /// What nobody has to ask about. The free reading writes a colleague's words now and then, and neither of
        /// the two that listen for the person heard anything like them. And lips that say one thing over and over.
        func isOut(_ side: Side) -> Bool {
            guard following != nil else { return false }
            let theirs = [lock, own].filter { !$0.isEmpty }
            return switch side {
            case .english: !theirs.isEmpty && theirs.allSatisfy { distance(other, $0) > somebodyElses }
            case .lips: circles > 0 && repetition(lips) >= 0.5 && [lock, own, other].contains { !$0.isEmpty }
                && [lock, own, other].allSatisfy { $0.isEmpty || distance(seen, $0) > somebodyElses }
            case .following, .locked: false
            }
        }
        // The lips have to know it clearly better than the ears.
        let heardAs = following.map { heardBesideOthers(locked: locked.text, english: english.text, following: $0.text) }

        var cheapest: (side: Side, price: Double)?
        for (side, letters, look, sentence) in [
            (Side.english, other, otherCost, english), (.following, own, ownCost, following ?? english),
            (.locked, lock, lockCost, locked), (.lips, seen, best, lips),
        ] where !letters.isEmpty && !isOut(side) {
            let visual = (setting.lips * look + 0.5 * distance(letters, seen)) / doubt
            let language = (0.05 + max(trustInEnglish, trustInOwn)) * cost(sentence.english.map { max(-12, $0) })
            var heard = 1.3 * trustInLock * distance(letters, lock) + 0.5 * trustInEnglish * distance(letters, other)
            heard += setting.following * trustInOwn * distance(letters, own)
            var price = visual + language + setting.heard * heard + setting.length * excess(letters)
            if side == heardAs { price -= clearly }
            if price < cheapest?.price ?? .infinity { cheapest = (side, price) }
        }
        return cheapest?.side
    }

    /// Whose sentence it is beside others where the lips have no say. The reading that
    /// follows the person's voice knows whose words they are, and the free one writes
    /// better where the two hear nearly the same.
    static func heardBesideOthers(locked: String, english: String, following: String) -> Side {
        let own = following.split(whereSeparator: \.isWhitespace).count
        if own == 0 { return .locked }
        if isNearly(english, following) { return .english }
        return 2 * own >= locked.split(whereSeparator: \.isWhitespace).count ? .following : .locked
    }

    /// The same where Ramble was taught no voice and follows a whisper (`LastWhisper`). The free
    /// reading writes down everybody it hears, up to three colleagues, so a far shorter one can
    /// be right. But of a short sentence nothing may be lost: with less than half of the words
    /// it has to be a sentence itself, and never less than a quarter.
    static func heardFromSomebodyNew(free: String, following: String) -> Side {
        let own = following.split(whereSeparator: \.isWhitespace).count
        let all = free.split(whereSeparator: \.isWhitespace).count
        if own == 0 { return .locked }
        if isNearly(free, following) { return .english }
        return 2 * own >= all || own >= 5 && 4 * own >= all ? .following : .locked
    }

    /// Whether at most one word in four of `sentence` would have to change to get the other.
    static func isNearly(_ other: String, _ sentence: String) -> Bool {
        let one = words(sentence), other = words(other)
        return !one.isEmpty && 4 * changes(from: one, to: other) <= one.count
    }

    /// How many words have to be put in, left out or replaced.
    private static func changes(from one: [String], to other: [String]) -> Int {
        var row = Array(0...other.count)
        for word in one {
            var corner = row[0]
            row[0] += 1
            for index in other.indices {
                let new = min(corner + (word == other[index] ? 0 : 1), row[index] + 1, row[index + 1] + 1)
                (corner, row[index + 1]) = (row[index + 1], new)
            }
        }
        return row[other.count]
    }

    /// What a word costs in the middle. 7 where nobody can tell.
    private static func cost(_ chances: [Double]) -> Double {
        chances.isEmpty ? 7 : -chances.reduce(0, +) / Double(chances.count)
    }

    private static func trust(_ evidence: Double) -> Double { 1 / (1 + exp(min(50, -evidence))) }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).flatMap { LipJoin.spoken(String($0)) }
    }

    static func letters(_ text: String) -> [Unicode.Scalar] {
        Array(words(text).joined().unicodeScalars)
    }

    /// How much two sentences sound the same: 1 for all letters, 0 for none or no sentence.
    static func agreement(_ one: String, _ other: String) -> Double {
        let one = letters(one), other = letters(other)
        return one.isEmpty || other.isEmpty ? 0 : 1 - distance(one, other)
    }

    /// How many of its pairs of words a sentence has said before, from 0 to 1.
    private static func repetition(_ sentence: Sentence) -> Double { repetition(words(sentence.text)) }

    static func repetition(_ words: [String]) -> Double {
        guard words.count > 1 else { return 0 }
        return 1 - Double(Set(zip(words, words.dropFirst()).map { [$0, $1] }).count) / Double(words.count - 1)
    }

    /// How many letters have to change, of the longer one's: 0 for the same, 1 for nothing in common.
    static func distance(_ one: [Unicode.Scalar], _ other: [Unicode.Scalar]) -> Double {
        1 - LipJoin.normalizedLevenshteinSimilarity(one, other)
    }
}
