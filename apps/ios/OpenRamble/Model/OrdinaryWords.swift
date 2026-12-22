import NaturalLanguage
import UIKit

/// Whether a heard word is an ordinary word of the languages the person uses,
/// by the dictionaries iOS keeps on the device.
///
/// Fixing a word also teaches it: from then on it is always written the new
/// way. That is right for a name the engine does not know, and wrong for
/// "there" fixed to "their" once, so the fix of an ordinary word starts out
/// as a fix of this place only.
@MainActor
enum OrdinaryWords {
    /// `text` is the take the word is in: its language counts, and those of
    /// the person's keyboards. Without a dictionary for any of them the word
    /// counts as ordinary, because a rule nobody asked for is the worse mistake.
    static func contains(
        _ word: String,
        in text: String,
        keyboards: [String] = UITextInputMode.activeInputModes.compactMap(\.primaryLanguage)
    ) -> Bool {
        let dictionaries = dictionaries(for: word, in: text, keyboards: keyboards)
        guard !dictionaries.isEmpty else { return true }
        let checker = UITextChecker()
        // A capital at the start of a sentence does not make a name.
        return Set([word, word.lowercased()]).contains { form in
            let whole = NSRange(location: 0, length: (form as NSString).length)
            return dictionaries.contains {
                checker.rangeOfMisspelledWord(
                    in: form, range: whole, startingAt: 0, wrap: false, language: $0
                ).location == NSNotFound
            }
        }
    }

    /// The dictionaries to ask. A dictionary accepts any word in letters that
    /// are not its own, so only those of the word's script count.
    static func dictionaries(for word: String, in text: String, keyboards: [String]) -> [String] {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(2_000)))
        let spoken = recognizer.languageHypotheses(withMaximum: 2).filter { $0.value > 0.1 }.map(\.key.rawValue)
        let script = script(of: word)
        let languages = Set((spoken + keyboards).map(code)).filter { self.script(ofLanguage: $0) == script }
        return UITextChecker.availableLanguages.filter { languages.contains(code($0)) }
    }

    /// "en" of "en-US" and "en_GB".
    private static func code(_ language: String) -> String {
        String(language.prefix { $0 != "-" && $0 != "_" })
    }

    private enum Script { case latin, cyrillic, greek, hebrew }

    private static func script(of word: String) -> Script {
        for scalar in word.unicodeScalars {
            switch scalar.value {
            case 0x0370...0x03FF, 0x1F00...0x1FFF: return .greek
            case 0x0400...0x052F: return .cyrillic
            case 0x0590...0x05FF: return .hebrew
            default: continue
            }
        }
        return .latin
    }

    private static func script(ofLanguage code: String) -> Script {
        switch code {
        case "bg", "ru", "uk": .cyrillic
        case "el": .greek
        case "he": .hebrew
        default: .latin
        }
    }
}
