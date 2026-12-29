import Foundation

/// A whisper in Italian, German, French or Spanish.
///
/// The second recognizer for English knows these as well and hears a whisper in them
/// better than the first one, which writes an Italian one in Greek letters now and then,
/// and a French one as English that nobody said. So its text can't say which language to
/// ask for. Nobody has to: the second one hears the language by itself. The rule looks at
/// what came back, and where that is in none of the four, everything goes on as without it.
///
/// Then it reads once more and is told that language. Its lesson for the person's voice was
/// given in English, and with that a French whisper came back half in English. Where the
/// first one wrote one of the person's languages, it is told that one at once.
public struct WhisperTongue: Sendable {
    /// Those in which it was measured. It writes something for every other language, too.
    public static let languages: Set<String> = ["de", "es", "fr", "it"]
    /// All that the second one can write.
    static let known = languages.union(["el", "en", "nl", "pl", "pt"])

    /// What the second one hears for the person alone, by what the Lock knows of these samples.
    /// Without a `language` it finds that out by itself.
    public typealias Reader = @Sendable (
        _ samples: [Float], _ first: String, _ voice: LeadingEarSource.Voice, _ language: String?
    ) async -> String?
    /// The language of a text such as "it", where the system is sure of it: one of `among`,
    /// or any at all where that is empty.
    public typealias Judge = @Sendable (_ text: String, _ among: Set<String>) -> String?

    /// The languages of the person's keyboards and system (`PersonLanguages`). Empty: nobody knows.
    let personal: Set<String>
    let judge: Judge
    let read: Reader

    public init(personal: Set<String>, judge: @escaping Judge, read: @escaping Reader) {
        (self.personal, self.judge, self.read) = (personal, judge, read)
    }

    /// Whether a whisper may be in one of the four, by what the first one wrote.
    /// - Parameter hasRussian: a second recognizer for Russian is here, so the person speaks it.
    func mayAsk(about first: String, hasRussian: Bool) -> Bool {
        let speaksOne = !personal.isDisjoint(with: Self.languages)
        guard TaughtEnglish.hasWords(first) else {
            // Nothing says that it isn't in a language the second one doesn't know.
            return speaksOne && personal.isSubset(of: Self.known) && !hasRussian
        }
        guard SecondEar.isLatinText(first) else {
            return speaksOne && isForeign(first) && !(hasRussian && SecondEar.hasRussianLetter(first))
        }
        guard let language = sure(first) else { return speaksOne }
        if Self.languages.contains(language) { return true }
        // Its English may be invented. Another language the person has is most likely right.
        return speaksOne && (language == "en" || !personal.contains(language))
    }

    /// The language to tell it at once: the first one wrote it, and the person has it.
    func language(toTellAbout first: String) -> String? {
        sure(first).flatMap { Self.languages.contains($0) && personal.contains($0) ? $0 : nil }
    }

    /// The language to tell it, after `heard` came back without one.
    func language(toTellAfter heard: String, for first: String) -> String? {
        guard TaughtEnglish.hasWords(heard) else { return nil }
        if let language = spoken(in: heard) { return mayBe(language, for: first) ? language : nil }
        // Half in one and half in another. A person with one of the four means that one.
        let own = personal.intersection(Self.languages)
        return own.count == 1 && sure(first) != "en" ? own.first : nil
    }

    /// Whether `heard` may stand in for `first`: it is in one of the four, and the person
    /// has that language, or the first one heard it as well. A `first` in letters the person
    /// doesn't write is wrong for sure. It gives way to all that they could have said.
    func accepts(_ heard: String, for first: String, seconds: Double) -> Bool {
        guard EnglishEyesRule.says(heard, seconds: seconds) else { return false }
        let language = spoken(in: heard)
        guard isStray(first) else { return language.map { mayBe($0, for: first) } == true }
        return SecondEar.isLatinText(heard) && language.map { $0 == "en" || personal.contains($0) } != false
    }

    /// Whether `text` is in letters the person doesn't write, not only a word or two of it.
    func isStray(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        return isForeign(text) && 2 * words.count { !SecondEar.isLatinText(String($0)) } >= words.count
    }

    /// Whether `text` has Greek or Cyrillic letters, and none of the person's languages has.
    private func isForeign(_ text: String) -> Bool {
        guard !personal.isEmpty, !SecondEar.isLatinText(text) else { return false }
        return SecondEar.hasRussianLetter(text) ? personal.isDisjoint(with: Self.cyrillic) : !personal.contains("el")
    }

    /// Whether `text` is in one of the four.
    func isOne(_ text: String) -> Bool { spoken(in: text).map(Self.languages.contains) == true }

    private func mayBe(_ language: String, for first: String) -> Bool {
        Self.languages.contains(language) && (personal.contains(language) || sure(first) == language)
    }

    /// A few words don't say which language they are in, unless there are few to choose from.
    private func spoken(in text: String) -> String? {
        sure(text) ?? (personal.isEmpty ? nil : judge(text, personal.intersection(Self.known).union(["en"])))
    }

    private func sure(_ text: String) -> String? {
        SecondEar.saysItsLanguage(text) ? judge(text, []) : nil
    }

    /// Languages that the first one writes in the letters Russian has.
    private static let cyrillic: Set<String> = ["ba", "be", "bg", "kk", "ky", "mk", "mn", "ru", "sr", "tg", "tt", "uk"]
}

extension DictationController {
    /// A whisper as the second one hears it in Italian, German, French or Spanish, or
    /// nothing where it is in none of them, or where nobody tries that.
    nonisolated static func whisperedTongue(
        in samples: [Float], first: String, voice: LeadingEarSource.Voice, source: SecondEarSource,
        scope: TakeScope, until end: ContinuousClock.Instant, door: SecondReadingDoor
    ) async -> String? {
        guard let tongue = source.tongue, samples.count <= SecondEarSource.longestTake, door.allowsAll(of: samples.indices),
              tongue.mayAsk(about: first, hasRussian: source.leading != nil || source.readers[.russian] != nil) else { return nil }
        let seconds = Double(samples.count) / 16_000
        func reading(in language: String?) async -> String? {
            let left = ContinuousClock.now.duration(to: end)
            guard left > .zero else { return nil }
            return await scope.inTime(upTo: left) { await tongue.read(samples, first, voice, language) }
        }
        var texts: [String] = []
        var language = tongue.language(toTellAbout: first)
        if language == nil, let heard = await reading(in: nil) {
            language = tongue.language(toTellAfter: heard, for: first)
            texts = [heard]
        }
        if let language, let told = await reading(in: language) { texts.insert(told, at: 0) }
        texts.removeAll { !tongue.accepts($0, for: first, seconds: seconds) }
        // Told the language, it may miss most of a whisper that it heard whole without.
        let words = WhisperMode.wordCount(of: first)
        return (texts.first { 2 * WhisperMode.wordCount(of: $0) >= words } ?? texts.first)
            .flatMap { door.admit(untimed: $0, heard: samples.indices) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
