import Foundation

/// The languages a person writes in, by what their device already knows.
///
/// A take of one to three words says little about its language, and about 3 in
/// 100 Russian and Ukrainian ones came out in another: "девять" as "Devite",
/// "Наталия" as "Наталія". Nobody is asked. The keyboards a person has added
/// say it, and the languages they chose for the system. The recognizer uses
/// them for close calls in takes of up to four words; see
/// `ore_session_set_languages`.
///
/// Every language more makes the recognizer more careful, so both lists count.
/// A language it can't write turns the help off, except Hebrew, which has a
/// model of its own; see `HebrewModelRule`.
public enum PersonLanguages {
    /// - Parameters:
    ///   - keyboards: the languages of every keyboard the person can switch to.
    ///   - preferred: the languages of the system, `Locale.preferredLanguages`.
    /// - Returns: codes such as "en" and "ru", each once. Empty when no
    ///   keyboard names a language: then nothing is known.
    public static func codes(keyboards: [String], preferred: [String]) -> [String] {
        let typed = Set(keyboards.compactMap(code))
        guard !typed.isEmpty else { return [] }
        return typed.union(preferred.compactMap(code)).sorted()
    }

    /// "pt" of "pt-BR". Nothing of "emoji" and "mul", which are keyboards for
    /// no language in particular.
    private static func code(_ language: String) -> String? {
        let first = language.lowercased().prefix { $0 != "-" && $0 != "_" }
        guard first.count == 2 || first.count == 3, first != "mul" else { return nil }
        return first == "iw" ? "he" : String(first)
    }
}
