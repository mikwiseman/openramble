import Foundation

/// A piece of text that a window shows, and what it is there.
///
/// Buttons, menus and tabs never become a piece: their words ("Reply",
/// "Archive") are the application's own and are nobody's name.
public struct WindowPiece: Sendable, Equatable {
    public enum Place: Int, Sendable, CaseIterable {
        /// The field that the dictation goes into.
        case field
        /// What stands in the window to be read.
        case text
        /// A row of a list beside it: other mails, people, files.
        case row
        /// The title of the window.
        case title
    }

    public let place: Place
    public let text: String

    public init(_ place: Place, _ text: String) {
        self.place = place
        self.text = text
    }
}

/// The names that stand in a window, so that one dictation spells them right.
///
/// Only a word that the language does not know can be a name here. The model
/// already writes "Mark", "Grace" and "Марина" by itself, and a list that held
/// them would put a capital on "mark" and "grace" where nobody meant a person.
/// So "Will Prescott" gives "Prescott", and "Reply", "Launch plan" and
/// "Product Hunt" give nothing.
///
/// Nor can a first name that everybody knows. "Ильдар" in the window made
/// "Ильдар" of a spoken "Эльдар", which the model had written right. On 1,761
/// recordings such names brought 21 of 304 new right names and 8 of 14 wrong
/// ones.
///
/// What Ramble wrote itself teaches nothing: its own misspelt name still stands
/// in the chat above, and as a taught word it would win over the right one.
/// Measured on English calls with both in the window: 89 of 220 names right,
/// 135 without the mistake, 76 with no names at all.
///
/// Pure and bounded: it reads at most `mostCharacters` and answers with at most
/// `limit` names, the nearest to the field first. Nothing is kept or logged.
public enum WindowNames {
    public static let mostNames = 100
    public static let mostCharacters = 60_000

    /// - Parameter own: What Ramble wrote lately, in any window. A name that
    ///   stands there between the same words is Ramble's own. Once the person
    ///   has corrected it, it is theirs and counts.
    public static func extract(
        from pieces: [WindowPiece], writtenByRamble own: [String] = [], limit: Int = mostNames
    ) -> [String] {
        guard limit > 0 else { return [] }
        let nearest = pieces.enumerated().sorted { one, other in
            let places = (one.element.place.rawValue, other.element.place.rawValue)
            guard places.0 == places.1 else { return places.0 < places.1 }
            // In a conversation the last words are the nearest; a list is read
            // from its top.
            return one.element.place == .row ? one.offset < other.offset : one.offset > other.offset
        }.map(\.element)

        let ramble = OwnWords(own)
        var left = mostCharacters
        var tokens: [Token] = []
        var candidates: [Token] = []
        for piece in nearest {
            guard left > 0 else { break }
            // The end of a field or a text is what was written last.
            let text = piece.text.count > left ? String(piece.text.suffix(left)) : piece.text
            left -= text.count
            let found = Self.tokens(of: text)
            tokens += found
            candidates += found.indices.filter { !ramble.wrote($0, of: found) }.map { found[$0] }
        }
        let window = Habits(tokens)

        var names: [String] = []
        var seen = Set<String>()
        for token in candidates {
            guard names.count < limit else { break }
            guard let name = name(in: token, window), seen.insert(name.lowercased()).inserted else { continue }
            names.append(name)
        }
        return names
    }

    /// What the recognizer gets to hear these names by.
    ///
    /// Not "SessionStore" and "OpenAI": it writes "session store" and "open AI"
    /// by itself, and the text steps join them. On its list "OpenAI" turned
    /// "your line is now open" into a company. Of 46 names in code, 37 come
    /// right with and without them. A Russian name comes with its other cases.
    public static func vocabulary(for names: [String]) -> [String] {
        let heard = names.filter { !isMadeOfOrdinaryWords($0) }
        return heard + heard.flatMap(RussianNameForms.others)
    }

    static func isMadeOfOrdinaryWords(_ name: String) -> Bool {
        guard isIdentifier(name) else { return false }
        var parts = name.split(whereSeparator: { "._-'’".contains($0) }).map(String.init)
        if parts.count > 1, let last = parts.last, fileEndings.contains(last) { parts.removeLast() }
        return parts.flatMap(humps).allSatisfy { part in
            part.count < 3 || part.allSatisfy { $0.isUppercase || $0.isNumber } || OrdinaryWords.isOrdinary(part.lowercased())
        }
    }

    /// "fetchUserHTTP2" is "fetch", "User", "HTTP2".
    private static func humps(_ word: String) -> [String] {
        let letters = Array(word)
        var parts: [String] = []
        var part = ""
        for (index, letter) in letters.enumerated() {
            let endsCapitals = index > 0 && letters[index - 1].isUppercase && letter.isUppercase
                && index + 1 < letters.count && letters[index + 1].isLowercase
            if letter.isUppercase, !part.isEmpty, part.last?.isUppercase != true || endsCapitals {
                parts.append(part)
                part = ""
            }
            part.append(letter)
        }
        return part.isEmpty ? parts : parts + [part]
    }

    // MARK: - Words

    struct Token {
        let text: String
        let lower: String
        let startsSentence: Bool
        /// A capital, then only small letters: "Oisin", "Белокопытова".
        let isCapitalized: Bool
    }

    static func tokens(of text: String) -> [Token] {
        var tokens: [Token] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var starts = true
            for word in line.split(whereSeparator: \.isWhitespace) {
                defer { starts = word.last.map { ".!?…:;•".contains($0) } ?? starts }
                // An address or an assignment is no place for a name, and may
                // hold a secret.
                if word.contains("://") || word.contains("=") || word.contains("@") && !word.hasPrefix("@") { continue }
                var first = true
                for part in word.split(whereSeparator: { !isPartOfWord($0) }) {
                    for clean in named(part) {
                        tokens.append(Token(
                            text: clean, lower: clean.lowercased(), startsSentence: starts && first,
                            isCapitalized: isCapitalized(clean)
                        ))
                        first = false
                    }
                }
            }
        }
        return tokens
    }

    private static func isPartOfWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "_.-'’".contains(character)
    }

    /// A word without its punctuation and its "'s". A name with a dot stays
    /// whole only when it is a file ("billing.ts"); "session.findUnique" is two.
    private static func named(_ part: Substring) -> [String] {
        let bare = part.trimmingCharacters(in: edges)
        guard bare.count >= 2 else { return [] }
        guard bare.contains(".") else { return [withoutPossessive(bare)] }
        let pieces = bare.split(separator: ".").map(String.init)
        // People say the file without its ending as well.
        if pieces.count == 2, fileEndings.contains(pieces[1]) { return isIdentifier(pieces[0]) ? pieces.dropLast() + [bare] : [bare] }
        return pieces.map(withoutPossessive).filter { $0.count >= 2 }
    }

    private static func withoutPossessive(_ word: String) -> String {
        for ending in ["'s", "’s"] where word.hasSuffix(ending) { return String(word.dropLast(2)) }
        return word
    }

    private static let edges = CharacterSet(charactersIn: "_.-'’")
    private static let fileEndings: Set<String> = [
        "ts", "tsx", "js", "jsx", "py", "swift", "rs", "go", "rb", "java", "kt", "c", "h", "cpp", "cs", "php", "sql",
        "sh", "json", "yml", "yaml", "toml", "md", "html", "css", "txt", "csv", "xml", "lock", "env",
    ]

    // MARK: - Ramble's own words

    /// Finds a word again by the words on its two sides, so a line that the
    /// window breaks elsewhere, or a text the person went on writing, is known.
    struct OwnWords {
        private var places: [String: [(before: String?, after: String?)]] = [:]

        init(_ texts: [String]) {
            for text in texts {
                let words = WindowNames.tokens(of: text).map(\.lower)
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

    // MARK: - How this window writes

    /// What the words of a window say about each other.
    struct Habits {
        /// Words that also stand there in small letters: ordinary ones.
        let small: Set<String>
        /// The window's language is one whose ordinary words Ramble knows.
        let isKnown: (latin: Bool, cyrillic: Bool)
        /// Capitals inside sentences are no sign of a name: German, a headline.
        let isFullOfCapitals: Bool

        init(_ tokens: [Token]) {
            var small = Set<String>()
            var latin = (known: 0, all: 0)
            var inside = (capitals: 0, all: 0)
            var other = false
            for token in tokens {
                if !token.startsSentence, token.text.count >= 3 {
                    inside.all += 1
                    if token.isCapitalized { inside.capitals += 1 }
                }
                guard token.text == token.lower else { continue }
                small.insert(token.lower)
                // A name in code ("order_items") says nothing about the language.
                guard token.lower.count >= 3, !WindowNames.isIdentifier(token.text),
                      let letter = token.lower.unicodeScalars.first else { continue }
                if letter.isASCII {
                    latin.all += 1
                    if OrdinaryWords.english.contains(token.lower) { latin.known += 1 }
                } else if !other, CyrillicLanguage.isNotRussian(token.lower) {
                    other = true
                }
            }
            self.small = small
            // With hardly a word to judge by, a window is a list of names.
            isKnown = (latin.all < 5 || latin.known * 10 >= latin.all * 6, !other)
            isFullOfCapitals = inside.all >= 20 && inside.capitals * 3 > inside.all
        }
    }

    // MARK: - Is it a name?

    private static func name(in token: Token, _ window: Habits) -> String? {
        let text = token.text
        guard (3...40).contains(text.count), text.contains(where: \.isLetter), !looksSecret(text) else { return nil }
        if isIdentifier(text) { return text }
        guard !window.small.contains(token.lower) else { return nil }
        if isAcronym(text) { return OrdinaryWords.isOrdinary(token.lower) ? nil : text }
        guard token.isCapitalized, !OrdinaryWords.isOrdinary(token.lower), !OrdinaryWords.isFirstName(token.lower) else { return nil }
        let isKnown = token.lower.unicodeScalars.first?.isASCII == true ? window.isKnown.latin : window.isKnown.cyrillic
        // Where the ordinary words are not known, only a capital inside a
        // sentence speaks for a name, and not even that in German.
        guard isKnown || !token.startsSentence && !window.isFullOfCapitals else { return nil }
        return text
    }

    /// "SessionStore", "order_items", "billing.ts", "Битрикс24".
    static func isIdentifier(_ text: String) -> Bool {
        if text.contains(".") || text.contains("_") { return true }
        var last: Character?
        for character in text {
            if let last, last.isLowercase, character.isUppercase { return true }
            if let last, last.isLetter, character.isNumber, text.count >= 4, text.first?.isUppercase == true { return true }
            last = character
        }
        return false
    }

    private static func isAcronym(_ text: String) -> Bool {
        (3...5).contains(text.count) && text.allSatisfy { $0.isUppercase || $0.isNumber }
            && text.filter(\.isUppercase).count >= 2
    }

    /// One capital at the front, and at most one more after a hyphen or an
    /// apostrophe: "Oisin", "Al-Masri", "O'Hara", "Кош-Агач".
    static func isCapitalized(_ text: String) -> Bool {
        let parts = text.split(whereSeparator: { "-'’".contains($0) })
        guard let first = parts.first, first.first?.isUppercase == true, first.count >= 2 || parts.count > 1 else { return false }
        return parts.allSatisfy { part in part.dropFirst().allSatisfy(\.isLowercase) }
    }

    /// A key, a hash or a number of an order: long, with figures in it.
    static func looksSecret(_ text: String) -> Bool {
        let figures = text.filter(\.isNumber).count
        return figures >= 3 && text.count >= 12 || figures * 2 > text.count
    }
}

/// Which words of English and Russian are ordinary, small letters or not.
enum OrdinaryWords {
    static func isOrdinary(_ lower: String) -> Bool {
        let parts = lower.split(separator: "-").map(String.init)
        return parts.allSatisfy { part in
            guard let letter = part.unicodeScalars.first else { return true }
            if letter.isASCII { return part.count < 3 || english.contains(part) || DevTermPack.shared.commonWords.contains(part) }
            guard CyrillicLanguage.isRussianLetter(letter) else { return false }
            return RussianWords.common.contains(Array(part.replacingOccurrences(of: "ё", with: "е").utf16))
        }
    }

    /// "rachel", "эльдару": a first name that many people have. Built by
    /// `scripts/build_first_names.py`.
    static func isFirstName(_ lower: String) -> Bool {
        lower.split(separator: "-").allSatisfy { firstNames.contains($0.replacingOccurrences(of: "ё", with: "е")) }
    }

    static let english = EnglishWords.load("en-words")
    private static let firstNames = EnglishWords.load("first-names")
}

/// A Bloom filter over the lower case words of SCOWL up to size 50. It can
/// call a rare name ordinary (about one in a hundred), which leaves the name as
/// it was heard; it never calls an ordinary word a name. Built by
/// `scripts/build_en_words.py` in the form of `ru-words.bloom`.
struct EnglishWords: Sendable {
    private let bits: [UInt8]
    private let size: UInt64
    private let probes: UInt64

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 9, bytes.prefix(4).elementsEqual("RUW1".utf8) else { return nil }
        probes = UInt64(bytes[4])
        size = (0..<4).reduce(0) { $0 | UInt64(bytes[5 + $1]) << (8 * UInt64($1)) }
        bits = Array(bytes.dropFirst(9))
        guard size > 0, UInt64(bits.count) * 8 >= size else { return nil }
    }

    /// Without the list every word is ordinary, so no word becomes a name.
    private init() { bits = [0xFF]; size = 8; probes = 1 }

    static func load(_ list: String) -> EnglishWords {
        guard let url = Bundle.module.url(forResource: list, withExtension: "bloom"),
              let data = try? LocalFile.read(url), let words = EnglishWords(data) else { return EnglishWords() }
        return words
    }

    func contains(_ word: String) -> Bool {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in word.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        let first = hash & 0xFFFF_FFFF
        let step = hash >> 32 | 1
        return (0..<probes).allSatisfy { probe in
            let place = (first + probe * step) % size
            return bits[Int(place >> 3)] & (1 << UInt8(place & 7)) != 0
        }
    }
}
