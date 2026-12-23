import Foundation

/// How a person writes what Ramble would write another way.
///
/// Two Russian habits are right either way, so no rule can decide them: "еще"
/// or "ещё", and "Вы" or "вы" to one person. Ramble writes "ещё" and "вы". Of
/// 24 people whose public comments were counted, 12 never wrote ё; where the
/// habit was taken from their own texts, 57 of 480 other comments needed less
/// correcting and one needed more (`research/know-you-2026-12`).
///
/// It learns only from what the person typed or changed by hand, never from
/// what Ramble wrote, and it keeps four numbers and no words.
public struct WritingHabits: Codable, Equatable, Sendable {
    /// Words that are never spelled without ё, written with it and without.
    public private(set) var withYo = 0
    public private(set) var withoutYo = 0
    /// "Вы" and its forms inside a sentence, with a capital and without.
    public private(set) var largeYou = 0
    public private(set) var smallYou = 0

    public init() {}

    /// The person writes "еще", so Ramble does too.
    public var leavesYoOut: Bool { Self.isHabit(withoutYo, against: withYo) }
    /// The person writes "Вы" in the middle of a sentence, so Ramble does too.
    public var writesYouLarge: Bool { Self.isHabit(largeYou, against: smallYou) }

    /// Ten times at least, and nine of ten in one way: a person who writes
    /// both ways has no habit, and Ramble keeps to its own.
    private static func isHabit(_ count: Int, against other: Int) -> Bool {
        count + other >= 10 && count >= 9 * other
    }

    /// A word changed by hand says as much as five that were typed.
    private static let changedByHand = 5
    /// Above this many the older half is forgotten, so a new habit shows.
    private static let mostRemembered = 200

    /// Words the person typed themselves.
    public mutating func learn(typed text: String) {
        let seen = Seen(in: text)
        add(withYo: seen.withYo, withoutYo: seen.withoutYo, largeYou: seen.largeYou, smallYou: seen.smallYou)
    }

    /// What the person changed in words that Ramble wrote. What they left as
    /// it was says nothing: most people don't correct a ё.
    public mutating func learn(original: String, edited: String) {
        // Ramble starts every sentence with a capital, so a "вы" made large by
        // hand stood inside one, also where the word comes here alone.
        let before = Seen(in: original, alsoAtStarts: true), after = Seen(in: edited, alsoAtStarts: true)
        func turned(_ from: KeyPath<Seen, Int>, _ to: KeyPath<Seen, Int>) -> Int {
            Self.changedByHand * max(0, min(before[keyPath: from] - after[keyPath: from], after[keyPath: to] - before[keyPath: to]))
        }
        add(
            withYo: turned(\.withoutYo, \.withYo), withoutYo: turned(\.withYo, \.withoutYo),
            largeYou: turned(\.smallYou, \.largeYou), smallYou: turned(\.largeYou, \.smallYou)
        )
    }

    private mutating func add(withYo: Int, withoutYo: Int, largeYou: Int, smallYou: Int) {
        self.withYo += withYo
        self.withoutYo += withoutYo
        while self.withYo + self.withoutYo > Self.mostRemembered {
            self.withYo /= 2
            self.withoutYo /= 2
        }
        self.largeYou += largeYou
        self.smallYou += smallYou
        while self.largeYou + self.smallYou > Self.mostRemembered {
            self.largeYou /= 2
            self.smallYou /= 2
        }
    }

    // MARK: Counting

    /// What a text shows of the two habits.
    private struct Seen {
        var withYo = 0, withoutYo = 0, largeYou = 0, smallYou = 0

        init(in text: String, alsoAtStarts: Bool = false) {
            guard !CyrillicLanguage.isNotRussian(text) else { return }
            let items = WrittenForms.Pieces(text).items
            for index in items.indices where !items[index].locked {
                let piece = items[index].text
                for word in YoRestoration.cyrillicWords(in: piece) {
                    let bare = YoRestoration.fold(word)
                    guard YoRestoration.restoreWord(bare, taught: []) != bare else { continue }
                    if word == bare { withoutYo += 1 } else { withYo += 1 }
                }
                guard let word = YoRestoration.cyrillicWords(in: piece).first, piece.hasPrefix(word),
                      !piece.dropFirst(word.count).hasPrefix("-"),
                      WritingHabits.you.contains(word.lowercased()),
                      alsoAtStarts || Self.isInsideASentence(index, of: items)
                else { continue }
                if word.first?.isUppercase == true { largeYou += 1 } else { smallYou += 1 }
            }
        }

        /// At the start of a sentence, a line or a quotation a capital is no
        /// habit.
        private static func isInsideASentence(_ index: Int, of items: [WrittenForms.Piece]) -> Bool {
            guard index > 0, !items[index].separator.contains(where: \.isNewline),
                  let end = items[index - 1].text.last
            else { return false }
            return end.isLetter || end.isNumber || end == ","
        }
    }

    // MARK: Writing

    /// "вы" to one person, in all its forms.
    private static let you: Set<String> = [
        "вы", "вас", "вам", "вами", "ваш", "ваша", "ваше", "ваши", "вашего", "вашей", "вашем", "вашему", "вашим",
        "вашими", "ваших", "вашу",
    ]

    /// `text` with a capital on every "вы". A word joined to another by a
    /// hyphen ("по-вашему") stays, and so does text in backticks, a path or a
    /// link, and text that is not Russian.
    static func withLargeYou(_ text: String) -> String {
        guard !CyrillicLanguage.isNotRussian(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        for index in pieces.items.indices where !pieces.items[index].locked {
            let characters = Array(pieces.items[index].text)
            var result = characters
            var start = 0
            while start < characters.count {
                guard YoRestoration.isCyrillicLetter(characters[start]) else {
                    start += 1
                    continue
                }
                var end = start
                while end < characters.count, YoRestoration.isCyrillicLetter(characters[end]) { end += 1 }
                let isJoined = (start > 0 && characters[start - 1] == "-") || (end < characters.count && characters[end] == "-")
                if !isJoined, you.contains(String(characters[start..<end]).lowercased()), characters[start] == "в" {
                    result[start] = "В"
                }
                start = end
            }
            pieces.items[index].text = String(result)
        }
        return pieces.rendered
    }
}
