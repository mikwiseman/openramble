import Foundation

/// The sentence of a whispered English take where the camera saw the person speak.
///
/// Three sentences lie on the table: what Voice 5.1 heard with Voice Lock, what the
/// English model heard, and what the lips seem to say. The lips and the English
/// model say of each how likely it is, and `choose` picks one. How much the ears
/// count depends on the take: little where the lips contradict them, or where the
/// voice isn't the person's.
///
/// Chosen on 303 practice takes of 29 people who whisper on films, then read once on 13
/// others: 4.6 wrong words of 100 beside colleagues, 7.3 with the best way that has no
/// camera (`research/lip-team-2026-12`).
public enum LipTeam {
    /// All that is set by counting. The rest of the rule is in `choose`.
    public struct Setting: Sendable, Equatable {
        /// What the lips' own opinion weighs.
        public var lips: Double
        /// What it costs to be far from what was heard.
        public var heard: Double
        /// What it costs to be longer or shorter than what the Lock and the lips have.
        public var length: Double

        public init(lips: Double, heard: Double, length: Double) {
            (self.lips, self.heard, self.length) = (lips, heard, length)
        }

        public static let chosen = Setting(lips: 0.2, heard: 1.25, length: 1)
    }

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

    public enum Side: Sendable, Equatable, CaseIterable {
        case english, locked, lips
    }

    /// Whose sentence it is. Nil where nobody has one.
    /// - Parameter likeness: how much the voice is the person's, the middle one of the
    ///   take's 80 ms steps.
    public static func choose(
        locked: Sentence, english: Sentence, lips: Sentence, likeness: Double, by setting: Setting = .chosen
    ) -> Side? {
        let lock = letters(locked.text), other = letters(english.text), seen = letters(lips.text)
        let lockCost = cost(locked.lips), otherCost = cost(english.lips), best = cost(lips.lips)
        // Lips that go round in circles are unsure, whatever they say of themselves.
        let circles = max(0, repetition(lips) - max(repetition(locked), repetition(english)))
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
        let owner = (likeness - 0.27) * 10
        let trustInEnglish = trust(evidence(other, cost: otherCost) - setting.length * excess(other) + owner)
        let trustInLock = trust(evidence(lock, cost: lockCost) + owner)

        var chosen: (side: Side, price: Double)?
        for (side, letters, look, sentence) in [
            (Side.english, other, otherCost, english), (.locked, lock, lockCost, locked), (.lips, seen, best, lips),
        ] where !letters.isEmpty {
            let visual = (setting.lips * look + 0.5 * distance(letters, seen)) / doubt
            let language = (0.05 + trustInEnglish) * cost(sentence.english.map { max(-12, $0) })
            let heard = 1.3 * trustInLock * distance(letters, lock) + 0.5 * trustInEnglish * distance(letters, other)
            let price = visual + language + setting.heard * heard + setting.length * excess(letters)
            if price < chosen?.price ?? .infinity { chosen = (side, price) }
        }
        return chosen?.side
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
    private static func repetition(_ sentence: Sentence) -> Double {
        let words = words(sentence.text)
        guard words.count > 1 else { return 0 }
        return 1 - Double(Set(zip(words, words.dropFirst()).map { [$0, $1] }).count) / Double(words.count - 1)
    }

    /// How many letters have to change, of the longer one's: 0 for the same, 1 for nothing in common.
    private static func distance(_ one: [Unicode.Scalar], _ other: [Unicode.Scalar]) -> Double {
        1 - LipJoin.normalizedLevenshteinSimilarity(one, other)
    }
}
