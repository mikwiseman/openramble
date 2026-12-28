/// Writes "today", "tonight" and "tomorrow" as one word where the recognizer
/// left them in two: "help you to day", "to-night at eight", "To morrow we
/// start". Capital letters stay.
///
/// "To day" and "to night" can also be meant as they are: "from day to day",
/// "to day 3", "to night mode", "used to day shifts". So they are joined only
/// when the phrase ends there or goes on with one of `goesOn`, and never after
/// one of `takesTo`. "To morrow" is nothing else. English takes only.
///
/// Mirrors `core/ramble-text/src/split_time.rs`.
enum SplitTimeWords {
    static let secondParts: Set<String> = ["day", "night", "morrow"]

    /// The small words that follow "today" and "tonight" most in open talk.
    /// Without "to" and "in": "when it comes to day to day work", "to day in
    /// and day out".
    static let goesOn: Set<String> = [
        "i", "we", "and", "is", "so", "you", "but", "that", "the", "it", "with", "because", "as", "for", "on", "if", "are",
        "they", "what", "he", "this", "at", "was", "a", "or", "there", "which", "about", "just", "will", "my", "when",
        "she", "not", "have", "from", "where", "has", "than", "your",
    ]

    /// Words whose own "to" it is: "used to day", "gives way to night",
    /// "morning to night".
    static let takesTo: Set<String> = [
        "used", "forward", "way", "turn", "turns", "turned", "turning", "switch", "switched", "transition",
        "transitioning", "day", "night", "morning", "noon", "evening", "midnight", "dawn", "dusk", "sunrise", "sunset",
    ]

    private static let triggers = AsciiWords(secondParts)

    /// Whether one of these words is such a one in two: "to" and "night's", or "to-night".
    static func areSplit(_ words: [String]) -> Bool {
        func isSecond(_ word: some StringProtocol) -> Bool {
            secondParts.contains(String(word.hasSuffix("'s") || word.hasSuffix("’s") ? word.dropLast(2) : word[...]))
        }
        return words.indices.contains { index in
            words[index].hasPrefix("to-") && isSecond(words[index].dropFirst(3))
                || words[index] == "to" && index + 1 < words.count && isSecond(words[index + 1])
        }
    }

    /// The places of the pieces that say one of these phrases. Joined, a phrase
    /// would no longer be found, and its "Send it" would be taken for the command.
    private static func places(of phrases: [[String]], in items: [WrittenForms.Piece]) -> Set<Int> {
        guard !phrases.isEmpty else { return [] }
        let said = items.indices.flatMap { place in
            TextPipeline.bareWords(items[place].text).map { (place: place, word: $0) }
        }
        var places = Set<Int>()
        for phrase in phrases where !phrase.isEmpty && phrase.count <= said.count {
            for start in 0...(said.count - phrase.count) {
                let words = said[start..<(start + phrase.count)]
                if zip(words, phrase).allSatisfy({ $0.word == $1 }) { places.formUnion(words.map(\.place)) }
            }
        }
        return places
    }

    /// Join every split word in `text`, but none in a phrase that is saved as it
    /// stands (`saved`, in bare words).
    static func join(_ text: String, except saved: [[String]] = []) -> String {
        guard triggers.isIn(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        guard pieces.items.contains(where: { !$0.locked && CleanVerbatim.englishMarkers.contains($0.word) })
        else { return text }

        var changed = false
        let kept = places(of: saved, in: pieces.items)
        for index in pieces.items.indices.reversed() {
            guard let (written, count) = joined(pieces.items, at: index),
                  !(index..<(index + count)).contains(where: kept.contains) else { continue }
            pieces.items[index].text = written
            pieces.items.removeSubrange((index + 1)..<(index + count))
            changed = true
        }
        return changed ? pieces.rendered : text
    }

    /// The word that begins at `index`, and how many pieces it takes: two for
    /// "to day", one for "to-day".
    private static func joined(_ items: [WrittenForms.Piece], at index: Int) -> (written: String, count: Int)? {
        let first = items[index]
        guard !first.locked, first.word.hasPrefix("to") else { return nil }
        var (to, second, count) = (first.text, "", 1)
        if first.word == "to", first.tail.isEmpty, index + 1 < items.count,
           !items[index + 1].locked, items[index + 1].separator == " " {
            (second, count) = (items[index + 1].text, 2)
        } else if first.word.hasPrefix("to-") {
            (to, second) = (String(first.text.prefix(2)), String(first.text.dropFirst(3)))
        }

        let last = items[index + count - 1]
        var core = String(second.dropLast(last.tail.count))
        let isPossessive = core.hasSuffix("'s") || core.hasSuffix("’s")
        if isPossessive { core.removeLast(2) }
        // "talk to Day" is a name, and "To Day" may be one.
        guard secondParts.contains(core.lowercased()), core == core.lowercased() || to + core == (to + core).uppercased()
        else { return nil }
        let written = (to + second, count)
        if core.lowercased() == "morrow" { return written }

        if index > 0, items[index - 1].tail.isEmpty, takesTo.contains(items[index - 1].word) { return nil }
        // The next number may be in the next stretch: "from day four to day | five".
        if index >= 3, items[index - 3].word == "from", items[index - 2].word == core.lowercased(),
           items[index - 2].tail.isEmpty, items[index - 1].tail.isEmpty { return nil }
        let next = index + count
        guard !isPossessive, last.tail.isEmpty, next < items.count else { return written }
        // "we'll" goes on like "we". "to day and night" is not today.
        let word = items[next].word.prefix { $0.isLetter }
        let isPair = (word == "and" || word == "or") && next + 1 < items.count
            && secondParts.contains(items[next + 1].word)
        return goesOn.contains(String(word)) && !isPair ? written : nil
    }
}
