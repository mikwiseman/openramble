import Foundation

/// Third pass of the dictionary: a name in the spelling the recognizer gave it.
///
/// The recognizer hears "TestFlight" and writes "test flight", hears
/// "Antigravity" and writes "anti-gravity", hears "ElevenLabs" and writes
/// "11 labs". The letters are right; the spaces, the hyphen, the capitals and
/// the number are not. Take those away from both sides and the two are the
/// same string, so nobody has to teach each spelling by hand.
///
/// The Cyrillic pass before this one (`PhoneticMatching`) compares sounds. This
/// one compares letters, and only for names: written forms in Latin letters
/// that carry a capital. "rollback" is a word, and "roll back the release" must
/// stay a verb.
///
/// Two kinds of spelling, and they are not trusted equally:
///
/// - **One word** ("anti-gravity", "M-C-P", "11labs") is rewritten at once.
/// - **Separate words** ("test flight", "11 labs") can be ordinary speech: "the
///   first test flight lasted nine minutes". They are joined only with a
///   reason: the recognizer already gave them capitals ("Test Flight"), or
///   another word from the dictionary stands close by. The dictionary is what
///   a person talks about, so its words near a phrase say which reading is
///   meant. Without a reason the text stays as it was, which is what happened
///   before this pass existed.
///
/// A rule a person wrote ("test flight" → "TestFlight") is applied by the exact
/// pass before any of this, always: what was taught is not second-guessed.
enum NameSpelling {
    /// How many words in a row one name may occupy.
    private static let maximumWindow = 3

    /// The shortest word of a name written as separate words.
    ///
    /// English is held together by words of one and two letters, and they add up
    /// to names by accident: "to get her" has the letters of "Together". A
    /// number is exempt: "11" is never a function word.
    private static let minimumPart = 3

    /// How many words on each side may give a reason.
    private static let reach = 12

    private static let numberWords: [String: String] = [
        "0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six",
        "7": "seven", "8": "eight", "9": "nine", "10": "ten", "11": "eleven", "12": "twelve",
        "13": "thirteen", "14": "fourteen", "15": "fifteen", "16": "sixteen", "17": "seventeen",
        "18": "eighteen", "19": "nineteen", "20": "twenty",
    ]

    private struct Index {
        /// Squeezed spelling → how the dictionary writes the name.
        var names: [String: String] = [:]
        /// Every written form of the dictionary, in small letters.
        var known: Set<String> = []
    }

    static func apply(
        _ replacements: [DictionaryReplacement],
        to text: String,
        protecting spans: [ProtectedSpan],
        verifier: AcousticVerifier? = nil
    ) -> String {
        let index = makeIndex(replacements)
        guard !index.names.isEmpty, !text.isEmpty else { return text }

        let characters = Array(text)
        let protected = spans.map(\.range).filter { $0.lowerBound >= 0 && $0.upperBound <= characters.count }
        let words = wordRanges(in: characters)
        guard !words.isEmpty else { return text }
        // A protected word is never rewritten, but it still says what the talk
        // is about: "TestFlight" written right is itself a protected identifier.
        let open = words.map { word in !protected.contains { $0.overlaps(word) } }

        var result = ""
        var cursor = 0
        var start = 0

        while start < words.count {
            var matched = false
            var size = min(maximumWindow, words.count - start)

            while size >= 1 {
                if let written = lookup(start, size, words: words, open: open, in: characters, index: index) {
                    let raw = String(characters[words[start].lowerBound..<words[start + size - 1].upperBound])
                    let heardTokens = words[start..<(start + size)].map { String(characters[$0]).lowercased() }
                    if verifier?.accepts(raw: raw, candidate: written, heardWords: heardTokens, approxIndex: start) ?? true {
                        result.append(contentsOf: characters[cursor..<words[start].lowerBound])
                        result.append(written)
                        cursor = words[start + size - 1].upperBound
                        start += size
                        matched = true
                        break
                    }
                }
                size -= 1
            }

            if !matched { start += 1 }
        }

        result.append(contentsOf: characters[cursor...])
        return result
    }

    // MARK: - What to look for

    private static func makeIndex(_ replacements: [DictionaryReplacement]) -> Index {
        var index = Index()
        var ambiguous: Set<String> = []

        for replacement in replacements {
            let written = replacement.written
            guard !written.isEmpty else { continue }
            index.known.insert(written.lowercased())

            guard replacement.allowsPhoneticMatching, isName(written) else { continue }
            let key = squeezed(Array(written))
            if let existing = index.names[key], existing != written {
                ambiguous.insert(key)
            }
            index.names[key] = written
        }

        // One spelling for two different names is not a choice, but a guess.
        for key in ambiguous { index.names.removeValue(forKey: key) }
        return index
    }

    /// Latin letters, digits, spaces and hyphens, with a capital somewhere.
    ///
    /// The capital is what separates a name from a word. Any other sign
    /// ("Node.js", "C++") has no spelling this pass could take apart.
    private static func isName(_ written: String) -> Bool {
        guard let first = written.first, let last = written.last,
              isLetterOrDigit(first), isLetterOrDigit(last) else { return false }
        guard written.allSatisfy({ isLetterOrDigit($0) || $0 == " " || $0 == "-" }) else { return false }
        return written.contains { $0.isASCII && $0.isUppercase }
    }

    private static func isLetterOrDigit(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || isDigit(character))
    }

    private static func isDigit(_ character: Character) -> Bool {
        character >= "0" && character <= "9"
    }

    /// The letters and digits of a spelling, small, without spaces or hyphens,
    /// and with a number from 0 to 20 always as its word.
    ///
    /// The recognizer writes small numbers either way ("nine minutes", "9
    /// minutes"), so "11 labs" and "eleven labs" must come to the same string.
    private static func squeezed(_ text: some Sequence<Character>) -> String {
        var result = ""
        var digits = ""

        func closeNumber() {
            guard !digits.isEmpty else { return }
            result += numberWords[digits] ?? digits
            digits = ""
        }

        for character in text {
            if isDigit(character) {
                digits.append(character)
                continue
            }
            // A space or a hyphen ends a number: "7 11" is seven and eleven.
            closeNumber()
            if character == " " || character == "-" { continue }
            result += character.lowercased()
        }
        closeNumber()
        return result
    }

    // MARK: - Text parsing

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// The text's words: letters and digits, with hyphens inside.
    private static func wordRanges(in characters: [Character]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var index = 0

        while index < characters.count {
            guard isWordCharacter(characters[index]) else {
                index += 1
                continue
            }
            var end = index
            while true {
                while end < characters.count, isWordCharacter(characters[end]) { end += 1 }
                guard end + 1 < characters.count, characters[end] == "-",
                      isWordCharacter(characters[end + 1]) else { break }
                end += 1
            }
            ranges.append(index..<end)
            index = end
        }

        return ranges
    }

    /// Words that stand in a row with nothing but spaces between them: "test,
    /// flight" is two places of a phrase, not a name broken in two.
    private static func standTogether(
        _ window: ArraySlice<Range<Int>>,
        in characters: [Character]
    ) -> Bool {
        for (left, right) in zip(window, window.dropFirst()) {
            let gap = characters[left.upperBound..<right.lowerBound]
            guard !gap.isEmpty, gap.allSatisfy({ $0 == " " }) else { return false }
        }
        return true
    }

    /// How these words should be written, if they are in fact a name.
    private static func lookup(
        _ start: Int,
        _ size: Int,
        words: [Range<Int>],
        open: [Bool],
        in characters: [Character],
        index: Index
    ) -> String? {
        let window = words[start..<(start + size)]
        guard open[start..<(start + size)].allSatisfy({ $0 }) else { return nil }
        guard standTogether(window, in: characters) else { return nil }

        let whole = characters[words[start].lowerBound..<words[start + size - 1].upperBound]
        guard whole.allSatisfy(\.isASCII) else { return nil }
        guard let written = index.names[squeezed(whole)] else { return nil }
        // Capitals alone are for the exact pass to decide: "swift" is a word
        // even when the dictionary writes "Swift".
        guard String(whole).lowercased() != written.lowercased() else { return nil }

        if size == 1 {
            // A bare number is a number, whatever name spells like it.
            guard !whole.allSatisfy(isDigit) else { return nil }
            // A glued word is never split into the words of a name: it is
            // more often an address or a handle than a slip of the recognizer.
            if written.contains(" "), !whole.contains("-") { return nil }
            return written
        }

        for word in window {
            let part = characters[word]
            guard part.count >= minimumPart || part.allSatisfy(isDigit) else { return nil }
        }

        // A capital on the first word is how any sentence starts; a capital
        // further in is the recognizer saying it heard a name.
        let capitals = window.dropFirst().contains { characters[$0.lowerBound].isUppercase }
        guard capitals || hasKnownWordNearby(start, size, words: words, in: characters, index: index) else {
            return nil
        }
        return written
    }

    /// Whether a word of the dictionary stands within reach of the window: a
    /// written form as it is, or a name in a one-word spelling of its own
    /// ("anti-gravity builds go to test flight").
    private static func hasKnownWordNearby(
        _ start: Int,
        _ size: Int,
        words: [Range<Int>],
        in characters: [Character],
        index: Index
    ) -> Bool {
        let before = max(0, start - reach)..<start
        let after = (start + size)..<min(words.count, start + size + reach)

        for side in [before, after] {
            for first in side {
                let word = characters[words[first]]
                if word.allSatisfy(\.isASCII), !word.allSatisfy(isDigit), index.names[squeezed(word)] != nil {
                    return true
                }
                var phrase = ""
                for last in first..<min(side.upperBound, first + maximumWindow) {
                    if last > first {
                        guard standTogether(words[(last - 1)...last], in: characters) else { break }
                        phrase += " "
                    }
                    phrase += String(characters[words[last]]).lowercased()
                    if index.known.contains(phrase) { return true }
                }
            }
        }
        return false
    }
}
