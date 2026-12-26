import Foundation

/// Writes the English pronoun "I" with a capital where the recognizer left it
/// small: "all the recognitions, i think", "i'm ready".
///
/// "i" is an ordinary word in other languages ("and" in Polish and Croatian,
/// "in" in Danish and Swedish, an article in Italian), so a bare one changes
/// only in a take with a word nothing but English writes, and never where it
/// names a variable ("for i in range", "the index i", "i, j"). The shortened
/// forms ("i'm", "i'll", "i've", "i'd") are English wherever they stand.
///
/// Mirrors `core/ramble-text/src/pronoun.rs`.
enum EnglishPronoun {
    /// Words that follow the pronoun and, in that place, are English only:
    /// "i want" can be nothing else, while "i love" is Danish as well.
    static let followers: Set<String> = [
        "am", "want", "wanted", "need", "needed", "can", "can't", "will", "won't", "had", "mean", "meant",
        "guess", "hope", "feel", "felt", "thought", "knew", "said", "tried", "went", "really", "agree",
        "didn't", "wouldn't", "shouldn't", "couldn't", "haven't", "wasn't",
    ]

    /// What the speaker does, in a take already known to be English.
    static let speakerVerbs: Set<String> = followers.union([
        "think", "know", "have", "was", "do", "don't", "did", "would", "could", "should", "just", "like", "love",
        "see", "saw", "get", "got", "say", "also",
    ])

    /// What follows a small "i" that was said twice, in an English take.
    static let doubledFollowers: Set<String> = speakerVerbs.union([
        "believe", "understand", "remember", "suppose", "wonder", "wish", "prefer", "use", "used", "go", "make", "made",
        "found", "asked", "never", "still", "only", "actually", "already", "might", "must", "may",
    ])

    /// Words before a letter that is a name, not the speaker: "the index i".
    static let namingWords: Set<String> = [
        "variable", "index", "letter", "counter", "column", "row", "the", "a", "an", "small", "lowercase",
    ]

    /// Words after a letter that is a name: "for i in range", "i equals zero".
    static let namedFollowers: Set<String> = ["in", "equals", "plus", "minus", "is", "from", "to"]

    static let shortenedEndings: Set<String> = ["m", "ll", "ve", "d"]

    static func capitalize(_ text: String) -> String {
        guard text.contains("i") else { return text }
        var chars = Array(text)
        let spans = ProtectedSpanDetector.detect(in: text)
        let words = Self.words(in: chars)
        let readsAsEnglish = words.contains { word in
            CleanVerbatim.englishMarkers.contains(word.text)
                && !spans.contains(where: { $0.range.contains(word.start) })
        }

        for (offset, word) in words.enumerated() where chars[word.start] == "i" {
            guard !spans.contains(where: { $0.range.contains(word.start) }) else { continue }
            if word.text != "i" {
                guard word.text.hasPrefix("i'"), shortenedEndings.contains(String(word.text.dropFirst(2))) else {
                    continue
                }
                chars[word.start] = "I"
                continue
            }
            guard standsAlone(chars, at: word.start) else { continue }
            let before = offset > 0 ? words[offset - 1] : nil
            let after = offset + 1 < words.count ? words[offset + 1] : nil
            let follows = after.map { followers.contains($0.text) } ?? false
            guard readsAsEnglish || follows else { continue }
            if let after {
                // "i, j and k": letters in a list.
                if after.text.count == 1, after.text != "a", after.text != "i" { continue }
                if namedFollowers.contains(after.text) { continue }
            }
            if let before, namingWords.contains(before.text),
               !(after.map { speakerVerbs.contains($0.text) } ?? false) {
                continue
            }
            chars[word.start] = "I"
        }
        return String(chars)
    }

    private struct Word {
        let start: Int
        /// Lowercased, with a straight apostrophe.
        let text: String
    }

    /// Runs of letters, digits and apostrophes.
    private static func words(in chars: [Character]) -> [Word] {
        var result: [Word] = []
        var index = 0
        while index < chars.count {
            guard isWordCharacter(chars[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < chars.count, isWordCharacter(chars[index]) || isApostrophe(chars[index]) { index += 1 }
            let text = String(chars[start..<index].map { isApostrophe($0) ? "'" : $0 }).lowercased()
            result.append(Word(start: start, text: text))
        }
        return result
    }

    /// Between spaces, marks or the ends of the text; not "i-th", "i/o", "i.e.".
    private static func standsAlone(_ chars: [Character], at index: Int) -> Bool {
        if index > 0 {
            let before = chars[index - 1]
            guard before.isWhitespace || "(\"“„«".contains(before) else { return false }
        }
        guard index + 1 < chars.count else { return true }
        let after = chars[index + 1]
        if after.isWhitespace { return true }
        guard ".,!?;:…)\"”»".contains(after) else { return false }
        return index + 2 >= chars.count || !isWordCharacter(chars[index + 2])
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "\u{2019}"
    }
}
