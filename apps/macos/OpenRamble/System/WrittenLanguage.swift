import DictationCore
import Foundation
import NaturalLanguage

/// The language a dictation is labelled with in History: the one its words are in.
/// The keyboard that is on says nothing about what was said. It only helps where the
/// words are too few to tell, or in a language the system doesn't know.
enum WrittenLanguage {
    static func code(of text: String, keyboards: KeyboardLanguages) -> String? {
        let known = [keyboards.current].compactMap { $0 } + keyboards.enabled
        guard let script = script(of: text, preferring: known.map(Self.script(ofLanguage:))) else { return known.first }
        let near = known.filter { Self.script(ofLanguage: $0) == script }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = AppLanguage.allCases.map { NLLanguage($0.rawValue) }
        recognizer.processString(text)
        guard let (read, share) = recognizer.languageHypotheses(withMaximum: 1).first else { return near.first }
        // It takes "да" for Bulgarian. A short text has no more to go by than its letters,
        // and where no keyboard has them either, no label is better than a wrong one.
        guard share >= 0.8, text.filter(\.isLetter).count >= 16 else { return near.first }
        if near.contains(where: { base($0) == read.rawValue }) { return read.rawValue }
        return near.first { unreadable.contains(base($0)) && read != .english } ?? read.rawValue
    }

    /// Languages of ours that the system takes for a neighbour.
    private static let unreadable: Set<String> = ["et", "lt", "lv", "mt", "sl"]

    private static func base(_ code: String) -> String {
        Locale.Language(identifier: code).languageCode?.identifier ?? code
    }

    private enum Script: CaseIterable { case latin, cyrillic, greek, hebrew }

    private static func script(ofLanguage code: String) -> Script {
        switch base(code) {
        case "ru", "uk", "bg": .cyrillic
        case "el": .greek
        case "he", "iw": .hebrew
        default: .latin
        }
    }

    /// The letters most of the text is in. Ties follow keyboard preference
    /// (current keyboard first, then enabled keyboards), then deterministic case order.
    private static func script(of text: String, preferring order: [Script]) -> Script? {
        var counts: [Script: Int] = [:]
        for letter in text.unicodeScalars where letter.properties.isAlphabetic {
            switch letter.value {
            case 0x0370...0x03FF, 0x1F00...0x1FFF: counts[.greek, default: 0] += 1
            case 0x0400...0x04FF: counts[.cyrillic, default: 0] += 1
            case 0x0590...0x05FF: counts[.hebrew, default: 0] += 1
            case ..<0x0250, 0x1E00...0x1EFF: counts[.latin, default: 0] += 1
            default: break
            }
        }
        guard let highest = counts.values.max() else { return nil }
        for script in order where counts[script] == highest { return script }
        return Script.allCases.first { counts[$0] == highest }
    }
}
