import Foundation

/// The names in a message that the person copied. Whoever answers it by voice may say them, so the recognizer listens for them.
///
/// Only a word that the language does not know can be a name here. The model already writes "Mark", "Grace" and
/// "Марина" by itself, and a list that held them would put a capital on "mark" and "grace" where nobody meant a
/// person. So "Will Prescott" gives "Prescott", and "Reply", "Launch plan" and "Product Hunt" give nothing.
///
/// Nor can a first name that everybody knows: "Ильдар" on the list made "Ильдар" of a spoken "Эльдар", which the
/// model had written right. Nor a word with a figure in it, or with a capital in the middle: that is as likely a
/// password as a name.
///
/// Pure and bounded. Nothing is kept or logged.
public enum NamesInText {
    static let mostCharacters = 20_000
    /// So many words in a line make it a sentence. A single name, a password, a link or a row of figures is none.
    static let fewestWords = 4
    /// Names and their cases. The person's own words and those of a project need room as well.
    static let mostOnTheList = 150

    /// What the recognizer listens for: the names, and Russian ones in their other cases, too.
    ///
    /// - Parameter own: What Ramble wrote lately. A name that stands there between the same words is Ramble's own, and
    ///   may be misspelt. Once the person has corrected it, it is theirs and counts.
    public static func hints(from text: String, writtenByRamble own: [String] = []) -> [String] {
        let names = names(in: text, writtenByRamble: own)
        return Array((names + names.flatMap(RussianNameForms.others)).prefix(mostOnTheList))
    }

    static func names(in text: String, writtenByRamble own: [String] = []) -> [String] {
        let text = String(text.prefix(mostCharacters))
        guard holdsASentence(text), !speaksOfASecret(text) else { return [] }
        let tokens = tokens(of: text), habits = Habits(tokens)
        let found = tokens.indices.filter { isName(tokens[$0], habits) }
        guard !found.isEmpty else { return [] }
        let ramble = OwnWords(own)
        var seen = Set<String>()
        return found.filter { !ramble.wrote($0, of: tokens) && seen.insert(tokens[$0].lower).inserted }.map { tokens[$0].text }
    }

    private static func holdsASentence(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { line in
            line.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isLetter) }.count >= fewestWords
        }
    }

    /// "The temporary password is Zephyrine": then every word may be the secret.
    private static func speaksOfASecret(_ text: String) -> Bool {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).contains { word in secrets.contains(where: word.hasPrefix) }
    }

    private static let secrets = [
        "password", "passcode", "passphrase", "passwort", "secret", "credential", "token", "login", "apikey", "contraseña",
        "парол", "секрет", "токен", "логин", "пинкод",
    ]

    // MARK: - Words

    private struct Token {
        let text: String
        let lower: String
    }

    private static func tokens(of text: String) -> [Token] {
        // An address, a path, a key or an assignment is no place for a name.
        text.split(whereSeparator: \.isWhitespace).filter { !$0.contains(where: { "=@/\\_+".contains($0) }) }.flatMap { word in
            word.split(whereSeparator: { !$0.isLetter && !$0.isNumber && !"-'’".contains($0) }).compactMap { part in
                let bare = withoutPossessive(part.trimmingCharacters(in: CharacterSet(charactersIn: "-'’")))
                return bare.count >= 2 ? Token(text: bare, lower: bare.lowercased()) : nil
            }
        }
    }

    private static func withoutPossessive(_ word: String) -> String {
        for ending in ["'s", "’s"] where word.hasSuffix(ending) { return String(word.dropLast(2)) }
        return word
    }

    // MARK: - Ramble's own words

    /// Finds a word again by the words on its two sides, so a line that is broken
    /// elsewhere, or a text the person went on writing, is known.
    private struct OwnWords {
        private var places: [String: [(before: String?, after: String?)]] = [:]

        init(_ texts: [String]) {
            for text in texts {
                let words = NamesInText.tokens(of: text).map(\.lower)
                for (index, word) in words.enumerated() {
                    places[word, default: []].append((
                        index > 0 ? words[index - 1] : nil, index + 1 < words.count ? words[index + 1] : nil
                    ))
                }
            }
        }

        func wrote(_ index: Int, of tokens: [Token]) -> Bool {
            guard let own = places[tokens[index].lower] else { return false }
            let before = index > 0 ? tokens[index - 1].lower : nil
            let after = index + 1 < tokens.count ? tokens[index + 1].lower : nil
            return own.contains { place in
                // A dictation of one word is known only where it stands alone.
                guard place.before != nil || place.after != nil else { return before == nil && after == nil }
                return (place.before == nil || place.before == before) && (place.after == nil || place.after == after)
            }
        }
    }

    // MARK: - Is it a name?

    /// What the words in small letters say about a text.
    private struct Habits {
        /// Who writes "energy" as well does not mean a company with "Energy".
        let small: Set<String>
        /// The ordinary words of the language are known. Of any other language every noun and every "Merci" would be a name.
        let isKnown: (latin: Bool, cyrillic: Bool)

        init(_ tokens: [Token]) {
            small = Set(tokens.lazy.filter { $0.text == $0.lower }.map(\.lower))
            let words = small.filter { $0.count >= 3 }
            let latin = words.filter { $0.unicodeScalars.allSatisfy(\.isASCII) }
            let russian = words.filter { $0.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter) }
            let isRussian = !russian.isEmpty && !russian.contains(where: CyrillicLanguage.isNotRussian)
            let english = latin.filter(EnglishWords.common.contains)
            // "Договор у Larkfield" is a Russian text.
            isKnown = (latin.isEmpty ? isRussian : english.count * 10 >= latin.count * 6, isRussian)
        }
    }

    private static func isName(_ token: Token, _ habits: Habits) -> Bool {
        guard isCapitalized(token.text), (3...40).contains(token.text.count), !habits.small.contains(token.lower),
              !isOrdinary(token.lower), !isFirstName(token.lower) else { return false }
        let letters = token.lower.unicodeScalars.filter(\.properties.isAlphabetic)
        return letters.allSatisfy(\.isASCII) && habits.isKnown.latin
            || letters.allSatisfy(CyrillicLanguage.isRussianLetter) && habits.isKnown.cyrillic
    }

    /// A capital, then only small letters: "Oisin", "Белокопытова", "Al-Masri", "O'Hara", but not "Don't".
    private static func isCapitalized(_ text: String) -> Bool {
        text.split(whereSeparator: { "-'’".contains($0) }).allSatisfy { part in
            part.first?.isUppercase == true && part.dropFirst().allSatisfy(\.isLowercase)
        }
    }

    /// The names of products that Ramble brings along are among them: "Qwen" sounds like "queen", and
    /// `DevTermPack` knows where it may stand.
    private static func isOrdinary(_ lower: String) -> Bool {
        lower.split(separator: "-").allSatisfy { part in
            guard let letter = part.unicodeScalars.first else { return true }
            let part = String(part)
            if letter.isASCII {
                return part.count < 3 || EnglishWords.common.contains(part) || DevTermPack.shared.commonWords.contains(part)
                    || DevTermPack.shared.byWrittenLower[part] != nil
            }
            guard CyrillicLanguage.isRussianLetter(letter) else { return false }
            return RussianWords.common.contains(Array(part.replacingOccurrences(of: "ё", with: "е").utf16))
        }
    }

    /// "rachel", "эльдару": a first name that many people have. Built by
    /// `scripts/build_first_names.py`.
    private static func isFirstName(_ lower: String) -> Bool {
        lower.split(separator: "-").allSatisfy { firstNames.contains($0.replacingOccurrences(of: "ё", with: "е")) }
    }

    private static let firstNames = EnglishWords.load("first-names")
}
