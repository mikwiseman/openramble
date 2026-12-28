import Foundation

/// Custom replacement: how it is recognized → how it should be written.
///
/// This is why a dictionary is needed: the model does not know the names that the user
/// lives every day, and consistently writes “sentry” instead of “Sentry”.
public struct DictionaryReplacement: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    /// What the model heard.
    public var spoken: String
    /// What should appear in the text.
    public var written: String
    /// Whether to wait for case endings for the entry.
    ///
    /// A property of a record, not an inference from its letters. "Deploy" is a word he has
    /// “deploy” and “deploy”. “Komet” is not a word, but a recognition flaw: it has
    /// there are no cases, but there is a “comet”, which the inflected stem “comets-”
    /// ate along with the term. Measuring it was worth it: real Russian words in
    /// the kill radius of the set was 89, of which four families are ordinary speech.
    public var inflects: Bool
    /// Whether to keep the term away from the acoustic prompt.
    ///
    /// A property of a record, not a list in someone else's file. There are terms whose
    /// Cyrillic sound - a common Russian word: “deploy” catches “warm”,
    /// “Sentry” - “in the center”, “commit” - “comet”. Sees the similarity of the library
    /// through alphabets (`sim("center", Sentry) = 0.83`), and English
    /// The CTC model will always value the Latin term higher than the Cyrillic word by
    /// the same entry. Worse, the “center” in an honest Russian phrase and the “center” in
    /// in place of Sentry - the same text, and no threshold will separate them.
    /// Such terms remain in the dictionary of replacements, whose rules are not used in ordinary speech.
    /// touch (docs/benchmarks.md).
    ///
    /// Previously, this was a hardcoded list of three words in `VocabularyBoost`.
    /// A person’s own terms have never been included in it, but add your own
    /// he couldn't at all.
    public var noAcousticBoost: Bool
    /// Whether this spelling may be used as a fuzzy phonetic candidate.
    ///
    /// Exact decoder repairs are deliberately literal. Feeding a strange merged
    /// phrase into the fuzzy matcher widens its blast radius beyond the measured
    /// output it was added for. Personal replacements keep the historical `true`
    /// default.
    public var allowsPhoneticMatching: Bool

    /// This rule needs the neighbours of each occurrence before it can be used.
    public var needsWordContext: Bool {
        !LittleWords.guardedPositions(spoken: spoken, written: written).isEmpty
    }

    public init(
        id: UUID = UUID(),
        spoken: String,
        written: String,
        inflects: Bool = true,
        noAcousticBoost: Bool = false,
        allowsPhoneticMatching: Bool = true
    ) {
        self.id = id
        self.spoken = spoken
        self.written = written
        self.inflects = inflects
        self.noAcousticBoost = noAcousticBoost
        self.allowsPhoneticMatching = allowsPhoneticMatching
    }

    /// Your own analysis is needed because of `inflects` and `noAcousticBoost`: in dictionaries,
    /// there are no keys recorded before their appearance. The absence of `inflects` is
    /// “bends”, as it was; absence of `noAcousticBoost` - “boosts”,
    /// because it used to be a list, not a record, that solved it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        spoken = try container.decode(String.self, forKey: .spoken)
        written = try container.decode(String.self, forKey: .written)
        inflects = try container.decodeIfPresent(Bool.self, forKey: .inflects) ?? true
        noAcousticBoost = try container.decodeIfPresent(Bool.self, forKey: .noAcousticBoost) ?? false
        allowsPhoneticMatching = try container.decodeIfPresent(
            Bool.self,
            forKey: .allowsPhoneticMatching
        ) ?? true
    }
}

/// Applying a dictionary to recognized text.
public enum DictionaryReplacements {
    /// Replace all occurrences along word boundaries.
    ///
    /// Borders are required: without them, replacing “code” → “code” would turn
    /// "encoding" to "encoding". The input register is ignored because
    /// recognition does not guarantee its stability.
    ///
    /// There are two passes, and the order is important. First, an exact match with the cases -
    /// it is responsible for everything that is literally written in the dictionary. Then
    /// phonetic selection: it catches those spellings of the term that are in the dictionary
    /// no and cannot be, because the model writes the same word
    /// differently in different phrases. Measurement of both passes is in docs/benchmarks.md.
    /// The passes are split (`applyExact` + `applyPhonetic`) because between
    /// they are the detection of protected spans: exact replacement - explicit will
    /// human and goes before spans even exist, and the phonetic
    /// additional is a guess and must bypass spans. Order is the rule
    /// priority; There is no need to write separate precedent rules.
    public static func apply(
        _ replacements: [DictionaryReplacement],
        to text: String,
        phoneticMatching: Bool = true
    ) -> String {
        let exact = applyExact(replacements, to: text)
        guard phoneticMatching else { return exact }
        return applyPhonetic(replacements, to: exact, protecting: [])
    }

    /// First pass: exact match with cases.
    ///
    /// The literal rise of the previous body is a mutating and general accumulator, therefore
    /// replacements can be layered (a later rule rewrites what generated
    /// earlier). This behavior is fixed by tests and cannot be changed.
    static func applyExact(
        _ replacements: [DictionaryReplacement],
        to text: String
    ) -> String {
        guard !replacements.isEmpty, !text.isEmpty else { return text }

        var result = text
        var openings = Openings(of: result)
        // Long options first: otherwise "pull" will be replaced inside "pull request".
        let lengths = replacements.map { ($0, length: $0.spoken.count) }
        for (replacement, _) in lengths.sorted(by: { $0.length > $1.length }) {
            let spoken = replacement.spoken.trimmingCharacters(in: .whitespaces)
            guard openings.mayBegin(spoken) else { continue }
            let replaced = replaceWholeWords(
                of: spoken,
                with: replacement.written,
                inflected: replacement.inflects,
                in: result
            )
            if replaced != result {
                result = replaced
                openings = Openings(of: result)
            }
        }
        return result
    }

    /// Every place in a text where a match may begin.
    ///
    /// A person's dictionary has hundreds of entries and a text holds a few of
    /// them. The others are ruled out here: an expression made and searched for
    /// each of them took nearly all the time between the last word and the text.
    struct Openings {
        private var letters: [Unicode.Scalar] = []
        /// Where in `letters`, by the letter that stands there.
        private var places: [Unicode.Scalar: [Int]] = [:]

        init(of text: String) {
            var isInsideWord = false
            for scalar in text.unicodeScalars {
                let rough = Self.rough(scalar)
                if !isInsideWord, let first = rough.first { places[first, default: []].append(letters.count) }
                letters += rough
                isInsideWord = Self.isLetterOrNumber(scalar)
            }
        }

        /// `false` only when `spoken` is nowhere in the text.
        func mayBegin(_ spoken: String) -> Bool {
            // The first word: any white space may follow it.
            var word = spoken.prefix { !$0.isWhitespace }
            // An ending takes the place of the short i.
            if word.last == "\u{0439}" { word.removeLast() }
            // By characters, because `foldingYo` reads them so.
            let opening = word.flatMap { character in
                "\u{0435}\u{0451}\u{0415}\u{0401}".contains(character) ? ["\u{0435}"] : character.unicodeScalars.flatMap(Self.rough)
            }
            guard let first = opening.first else { return !spoken.isEmpty }
            return places[first]?.contains { letters[$0...].starts(with: opening) } ?? false
        }

        /// The same for any two letters that the expression takes for equal.
        private static func rough(_ scalar: Unicode.Scalar) -> [Unicode.Scalar] {
            // The capital sharp s is its own capital, and not SS.
            if scalar == "\u{1E9E}" { return ["s", "s"] }
            return scalar.properties.uppercaseMapping.lowercased().unicodeScalars.map { $0 == "\u{0451}" ? "\u{0435}" : $0 }
        }

        /// What `[\p{L}\p{N}]` stands for in `pattern(for:)`.
        private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: true
            default: false
            }
        }
    }

    /// Second pass: phonetic selection outside of protected spans.
    ///
    /// An empty set of spans literally goes to the previous path, and not “to a new one”
    /// path with an empty filter." The matcher is greedy, its behavior is emergent, and
    /// Identity should rest on construction, not reasoning.
    static func applyPhonetic(
        _ replacements: [DictionaryReplacement],
        to text: String,
        protecting spans: [ProtectedSpan]
    ) -> String {
        guard !replacements.isEmpty, !text.isEmpty else { return text }
        guard !spans.isEmpty else { return PhoneticMatching.apply(replacements, to: text) }
        return PhoneticMatching.apply(replacements, to: text, protecting: spans)
    }

    static func replaceWholeWords(
        of needle: String,
        with replacement: String,
        inflected: Bool,
        in text: String
    ) -> String {
        // A Cyrillic spelling declines like the word it replaces, so the case
        // ending that was said stays on it. A Latin spelling does not: there the
        // ending goes, as it always has.
        let declining = inflected && isInflectable(needle)
            ? decliningStem(of: replacement, replacingShortI: needle.hasSuffix("\u{0439}"))
            : nil
        let expression = pattern(for: needle, inflected: inflected, capturingEnding: declining != nil)
        guard let regex = try? NSRegularExpression(pattern: expression, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let template = declining.map { NSRegularExpression.escapedTemplate(for: $0) + "$1" }
            ?? NSRegularExpression.escapedTemplate(for: replacement)
        let guarded = LittleWords.guardedPositions(spoken: needle, written: replacement)
        let deletes = replacement.isEmpty
        guard !guarded.isEmpty || deletes else {
            return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
        }
        var output = "", cursor = text.startIndex, changed = false, owesACapital = false
        for match in regex.matches(in: text, range: range) {
            guard let hit = Range(match.range, in: text), hit.lowerBound >= cursor,
                  !deletes || !LittleWords.touchesJoining(in: text, range: hit, deleting: true)
            else { continue }
            let words = text[hit].split(whereSeparator: \.isWhitespace)
            guard guarded.allSatisfy({ index in
                guard words.indices.contains(index) else { return false }
                let word = words[index]
                return LittleWords.allowsMatch(
                    spoken: String(word), written: replacement, in: text, range: word.startIndex..<word.endIndex
                )
            }) else { continue }
            let between = text[cursor..<hit.lowerBound]
            output += owesACapital ? DictionaryDeletion.capitalized(between) : String(between)
            if deletes {
                // The word that opened the sentence leaves its capital to the next one.
                owesACapital = DictionaryDeletion.opensSentence(after: output)
                    && (text[hit.lowerBound].isUppercase || owesACapital)
                cursor = DictionaryDeletion.take(hit, from: text, after: &output)
            } else {
                output.append(regex.replacementString(for: match, in: text, offset: 0, template: template))
                cursor = hit.upperBound
            }
            changed = true
        }
        guard changed else { return text }
        return output + (owesACapital ? DictionaryDeletion.capitalized(text[cursor...]) : String(text[cursor...]))
    }

    /// Consonants a Russian noun can end in before its case ending.
    private static let cyrillicConsonants: Set<String> = [
        "\u{0431}", "\u{0432}", "\u{0433}", "\u{0434}", "\u{0436}", "\u{0437}", "\u{043A}", "\u{043B}", "\u{043C}", "\u{043D}",
        "\u{043F}", "\u{0440}", "\u{0441}", "\u{0442}", "\u{0444}", "\u{0445}", "\u{0446}", "\u{0447}", "\u{0448}", "\u{0449}",
    ]

    /// What a case ending is attached to when the written form is itself Russian.
    ///
    /// A person teaches the dictionary a colleague's surname and then says it in
    /// the dative: the surname must come out in the dative too, not be put back
    /// in the nominative. So when the written form ends the way the spoken one
    /// does - in a consonant, or in the short i that the ending replaces - the
    /// ending that was said is kept. `nil` means the written form does not
    /// decline this way (a Latin term, a vowel, a soft sign), and the match is
    /// replaced whole, as before.
    ///
    /// `replacingShortI` says the spoken form ends in the short i, tested exactly
    /// as `pattern(for:)` tests it, so the two can never disagree about where
    /// the stem ends.
    static func decliningStem(of written: String, replacingShortI: Bool) -> String? {
        guard let last = written.last else { return nil }
        let lowered = last.lowercased()
        if replacingShortI {
            return lowered == "\u{0439}" ? String(written.dropLast()) : nil
        }
        return cyrillicConsonants.contains(lowered) ? written : nil
    }

    /// Case endings that Russian adds to a borrowed word.
    ///
    /// The list is closed and short on purpose: these are not “similar words”, but exactly those
    /// tails, due to which an exact match never works.
    static let endings = [
        "\u{0430}\u{043C}\u{0438}", "\u{044F}\u{043C}\u{0438}", "\u{043E}\u{0439}", "\u{0435}\u{0439}", "\u{043E}\u{043C}", "\u{0435}\u{043C}", "\u{043E}\u{0432}", "\u{0435}\u{0432}", "\u{0430}\u{043C}", "\u{044F}\u{043C}", "\u{0430}\u{0445}", "\u{044F}\u{0445}",
        "\u{0430}", "\u{0435}", "\u{0438}", "\u{044B}", "\u{0443}", "\u{044E}", "\u{044F}",
    ]

    /// Expression for finding a replacement in the text.
    ///
    /// The Russian word is inflected, but the Latin term is not. Man says
    /// “before release”, “in python”, “without downtime” and waits for “before release”,
    /// “in Python”, “without downtime” - replacement by exact match is not here
    /// never works. Therefore, case replacements are allowed in Cyrillic substitutions
    /// ending at the end.
    ///
    /// This does not apply to Latin substitutions: English terms in Russian speech do not
    /// bow, and the extra tail there would mean a different word.
    ///
    /// The letters "\u{0435}" and "\u{0451}" are one letter here. The model never writes the
    /// second, people write it in names ("\u{0421}\u{0435}\u{043C}\u{0451}\u{043D}"), and an entry that could
    /// not match what the model writes would be an entry that does nothing.
    static func pattern(for needle: String, inflected: Bool = true, capturingEnding: Bool = false) -> String {
        let leading = "(?<![\\p{L}\\p{N}])"
        let trailing = "(?![\\p{L}\\p{N}])"

        let words = needle.split(separator: " ").map(String.init)
        guard let last = words.last, inflected, isInflectable(needle) else {
            return leading + foldingYo(NSRegularExpression.escapedPattern(for: needle)) + trailing
        }

        // For words ending in “th”, the ending replaces the “th” itself: deployment → deployment, deployment.
        // Therefore, we cut it off and add it back to the list of tails - otherwise
        // the word itself would cease to coincide with itself.
        let hasShortI = last.hasSuffix("\u{0439}")
        let stem = hasShortI ? String(last.dropLast()) : last
        let tails = (hasShortI ? ["\u{0439}"] + Self.endings : Self.endings)
            .map { foldingYo(NSRegularExpression.escapedPattern(for: $0)) }
            .joined(separator: "|")

        let head = words.dropLast()
            .map { foldingYo(NSRegularExpression.escapedPattern(for: $0)) }
            .joined(separator: "\\s+")
        let prefix = head.isEmpty ? "" : head + "\\s+"

        return leading + prefix + foldingYo(NSRegularExpression.escapedPattern(for: stem))
            + (capturingEnding ? "(" : "(?:") + tails + ")?" + trailing
    }

    /// The same expression with "\u{0435}" and "\u{0451}" standing for each other.
    private static func foldingYo(_ expression: String) -> String {
        var folded = ""
        folded.reserveCapacity(expression.count)
        for character in expression {
            switch character {
            case "\u{0435}", "\u{0451}", "\u{0415}", "\u{0401}":
                folded += "[\u{0435}\u{0451}]"
            default:
                folded.append(character)
            }
        }
        return folded
    }

    /// Is it worth waiting for the case ending?
    ///
    /// Only for Cyrillic and only from four letters: short words have a tail
    /// is too often the beginning of another word.
    ///
    /// Words with a vowel (“figma” → “figme”) do not fall here, and this is deliberate.
    /// To catch them, you would have to cut off the final vowel - and then
    /// “centry” will become the stem “center”, and “in the center of the city” will become
    /// "in Sentry City". We take care of exactly this case with a separate test. Price -
    /// such a replacement is caught only in the form in which it is written; in
    /// the supplied set ends with six entries per vowel: “review”,
    /// “code review”, “cat review”, “sentry”, “centry”, “linty”.
    static func isInflectable(_ needle: String) -> Bool {
        guard let last = needle.split(separator: " ").last, last.count >= 4 else { return false }
        return needle.allSatisfy { character in
            // The hyphen is part of the term: the model writes “type script” in one word,
            // and only his tail bends anyway.
            character == " " || character == "-"
                || character.unicodeScalars.allSatisfy { (0x0400...0x04FF).contains($0.value) }
        }
    }
}
