import Foundation

/// One whispered English take, three listeners, one sentence.
///
/// Three sentences lie on the table: what Voice 5.1 heard with Voice Lock, what it
/// hears without it, and what the English model heard. Each listener then says of
/// every sentence how likely it is, and `choose` picks one. No sentence is made up
/// here: what comes out is one of the three, or nothing.
///
/// Chosen on 303 practice takes of 29 people who whisper on films, beside colleagues
/// and alone, in computed rooms (`research/sentence-team-2026-12`).
public enum SentenceTeam {
    /// All that is set by counting. The rest of the rule is in `choose`.
    public struct Setting: Sendable, Equatable {
        /// What the English model's opinion weighs beside the ear's.
        public var english: Double
        /// What every word is worth, or the shortest sentence would win for being short.
        public var word: Double
        /// So many of 100 letters have to be the same where two listeners agree.
        public var agreement: Double

        public init(english: Double, word: Double, agreement: Double) {
            (self.english, self.word, self.agreement) = (english, word, agreement)
        }

        public static let chosen = Setting(english: 1, word: 0.25, agreement: 65)
    }

    /// A sentence and how likely each listener finds it, as natural logarithms.
    public struct Sentence: Sendable, Equatable {
        public let text: String
        /// Voice 5.1 with Voice Lock, for the whole sentence. Nil where it can't tell.
        public let locked: Double?
        /// The same without Voice Lock.
        public let open: Double?
        /// The English model, for each word and for the end. Empty where it can't tell.
        public let english: [Double]

        public init(_ text: String, locked: Double?, open: Double?, english: [Double]) {
            (self.text, self.locked, self.open, self.english) = (text, locked, open, english)
        }
    }

    public struct Take: Sendable, Equatable {
        /// Voice 5.1 with Voice Lock, the English model, Voice 5.1 without the Lock.
        public let locked: Sentence, english: Sentence, open: Sentence
        /// How much the voice is the person's: the middle one of the take's 80 ms steps.
        public let likeness: Double

        public init(locked: Sentence, english: Sentence, open: Sentence, likeness: Double) {
            (self.locked, self.english, self.open, self.likeness) = (locked, english, open, likeness)
        }
    }

    /// Whether two sentences say the same, whatever their capitals and marks.
    public static func same(_ one: String, _ other: String) -> Bool {
        let words = words(one)
        return !words.isEmpty && words == self.words(other)
    }

    /// Below it nobody is there to be heard: an empty text of the Lock stands.
    static let stranger = 0.15

    /// The sentence of the take. An empty one is nobody.
    public static func choose(_ take: Take, by setting: Setting = .chosen) -> String {
        let near = take.likeness
        let lock = words(take.locked.text), english = words(take.english.text), open = words(take.open.text)
        if lock.isEmpty, near < stranger { return "" }
        if !lock.isEmpty, lock == english { return take.english.text }

        let count = Double(lock.count), own = lock.isEmpty ? nil : take.locked.locked
        let alike = letters(lock, english), openAlike = letters(open, english)
        // What the Lock thinks of the English sentence counts only where that has a chance.
        let other = lock.isEmpty || alike >= setting.agreement || (near >= 0.2 && openAlike + 10 >= setting.agreement)
            ? (english.isEmpty ? nil : take.english.locked) : nil
        let sure = Sureness(cost: own.map { -$0 / count } ?? .infinity)

        if let own, sure.isStrong, leavesWordsOut(english, of: lock), other.map({ $0 < own }) ?? true { return take.locked.text }
        if lock.isEmpty, near >= 0.3, other != nil { return take.english.text }

        let rejected = sure.isStrong && (other.map { $0 < (own ?? 0) - max(10, 0.7 * count) } ?? true)
        if !english.isEmpty, alike >= setting.agreement + (rejected ? 30 : 0),
           !isVetoed(take, lock: lock, english: english, own: own, other: other, sure: sure, rejected: rejected) {
            return take.english.text
        }
        if lock.isEmpty, near >= 0.2, other == nil, open.count >= 3, openAlike < 90,
           take.open.locked != nil, take.open.open != nil {
            return take.open.text
        }
        return ownOrOpen(take, lock: lock, english: english, open: open, sure: sure, by: setting)
    }

    // MARK: - The parts of the rule

    /// How sure the Lock is of its own sentence, by what a word of it costs.
    private struct Sureness {
        let cost: Double
        var isCredible: Bool { cost < 1.5 }
        var isStrong: Bool { cost < 1 }
        var isVeryStrong: Bool { cost < 0.5 }
    }

    /// The English one wrote the same without a word here and there.
    private static func leavesWordsOut(_ english: [String], of lock: [String]) -> Bool {
        guard lock.count > english.count else { return false }
        let shared = common(lock, english)
        return shared == english.count && ratio(shared, lock.count, english.count) > 90
    }

    /// Whether the Lock refuses a sentence that has enough of the same letters.
    private static func isVetoed(
        _ take: Take, lock: [String], english: [String], own: Double?, other: Double?, sure: Sureness, rejected: Bool
    ) -> Bool {
        if rejected, sure.isVeryStrong, english.count + 2 < lock.count { return true }
        guard let other else {
            return !lock.isEmpty && take.likeness < 0.3
                && ratio(common(lock, english), lock.count, english.count) < 35
        }
        guard let own else { return false }
        if take.likeness < 0.25, other < own - Double(lock.count) - 2 { return true }
        guard sure.isStrong, other < own - 1 else { return false }
        return sum(take.locked.english) >= sum(take.english.english) - 1
    }

    /// No two agree: the sentence with the Lock against the one without it.
    private static func ownOrOpen(
        _ take: Take, lock: [String], english: [String], open: [String], sure: Sureness, by setting: Setting
    ) -> String {
        var weight = setting.english, word = setting.word
        // The two readings of the ear trust each other the more, the more they are alike.
        var trust = min(1, max(0, (letters(lock, open) - 50) / 30))
        if lock.isEmpty {
            trust = take.likeness < 0.3 ? 1 : 0
            if take.likeness < 0.3 { (weight, word) = (0.6 * weight, 0) }
        } else if sure.isStrong {
            trust *= 0.25
        }
        var best: (value: Double, text: String)?
        // Of two ways to write the same words the English model's is the nicer one.
        let other = open == english ? take.english : take.open
        for (words, sentence) in [(lock, take.locked)] + (open == lock ? [] : [(open, other)]) {
            let count = Double(words.count)
            guard !words.isEmpty, let locked = sentence.locked,
                  take.likeness >= 0.25 || words.count <= lock.count + 2,
                  !sure.isVeryStrong || words.count + 2 >= lock.count else { continue }
            var value = locked + word * count
            if sure.isCredible, words == lock { value += 2 }
            if sure.isStrong, lock.count == open.count { value -= 1.5 * abs(count - Double(lock.count)) }
            // A colleague can go on after the person has stopped.
            if !sure.isCredible, (4..<max(4, english.count)).contains(words.count),
               english.prefix(words.count - 1) == words.dropLast() {
                value += 2 * count
            }
            if trust > 0, let without = sentence.open { value += trust * max(-4, min(4, (without - locked) / 2)) }
            // Neither one odd word nor all of them together decide alone.
            if !sentence.english.isEmpty {
                value += weight * max(-5, count + sum(sentence.english.map { max(-6, $0) }))
            }
            if value > best?.value ?? -.infinity { best = (value, sentence.text) }
        }
        return best?.text ?? ""
    }

    // MARK: - Comparing

    /// Small letters and no marks: another way in which the ear may know a sentence.
    public static func plain(_ text: String) -> String {
        let small = text.lowercased().replacing("\u{2019}", with: "'").unicodeScalars.map { scalar -> Character in
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "'" ? Character(scalar) : " "
        }
        return String(small).split(separator: " ").joined(separator: " ")
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).flatMap { LipJoin.spoken(String($0)) }
    }

    /// How many of 100 letters are the same, wherever one word ends and the next begins.
    private static func letters(_ one: [String], _ other: [String]) -> Double {
        let one = Array(one.joined().unicodeScalars), other = Array(other.joined().unicodeScalars)
        return one.isEmpty || other.isEmpty ? 0 : ratio(common(one, other), one.count, other.count)
    }

    private static func ratio(_ common: Int, _ one: Int, _ other: Int) -> Double {
        one + other == 0 ? 100 : 200 * Double(common) / Double(one + other)
    }

    /// The most that stands in both in the same order.
    private static func common<Item: Equatable>(_ one: [Item], _ other: [Item]) -> Int {
        var row = [Int](repeating: 0, count: other.count + 1)
        for item in one {
            var corner = 0
            for index in other.indices {
                let above = row[index + 1]
                row[index + 1] = item == other[index] ? corner + 1 : max(above, row[index])
                corner = above
            }
        }
        return row[other.count]
    }

    private static func sum(_ values: [Double]) -> Double { values.reduce(0, +) }
}
