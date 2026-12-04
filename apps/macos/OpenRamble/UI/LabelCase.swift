import Foundation

/// How the app's own short labels are written: lowercase, in the label face.
///
/// Names keep their capitals: a word written with a capital inside it
/// (OpenRamble, iPhone, AI), a letter that completes a chord (⌘V), and the few
/// plain names listed here. A label is a state or an action, never a sentence
/// in progress, so a trailing ellipsis goes too.
enum LabelCase {
    /// Names spelled like ordinary words.
    static let names: Set<String> = [
        "Mac", "Finder", "Spotlight", "Siri", "Apple", "Metal", "Sparkle",
        "English", "Russian", "Hebrew",
        "Zoom", "Slack", "Antigravity", "Claude", "Codex", "Voiceprint", "Voiceprints",
    ]

    /// Names of two words, each spelled like an ordinary word.
    static let phrases = ["OpenRamble Voice", "Clean Verbatim", "Edit Mode", "System Settings", "Apple Intelligence"]

    private static let chordSymbols: Set<Character> = ["⌘", "⌥", "⌃", "⇧"]

    static func text(_ label: String) -> String {
        var trimmed = Substring(label)
        while true {
            if trimmed.hasSuffix("…") {
                trimmed = trimmed.dropLast()
            } else if trimmed.hasSuffix("...") {
                trimmed = trimmed.dropLast(3)
            } else {
                break
            }
        }
        trimmed = trimmed.drop(while: { $0 == " " })
        while trimmed.last == " " { trimmed = trimmed.dropLast() }

        // A two-word name stands in as a mark no word contains, and comes back
        // as it was spelled.
        var marked = String(trimmed)
        var kept: [String] = []
        for phrase in phrases where marked.contains(phrase) {
            marked = marked.replacingOccurrences(of: phrase, with: "\u{E000}\(kept.count)\u{E001}")
            kept.append(phrase)
        }

        var result = ""
        var word = ""
        var previous: Character?
        var beforeWord: Character?
        func flush() {
            guard !word.isEmpty else { return }
            result += keepsCapitals(word, after: beforeWord) ? word : word.lowercased()
            word = ""
        }
        for character in marked {
            if character.isLetter || character.isNumber {
                if word.isEmpty { beforeWord = previous }
                word.append(character)
            } else {
                flush()
                result.append(character)
            }
            previous = character
        }
        flush()
        for (index, phrase) in kept.enumerated() {
            result = result.replacingOccurrences(of: "\u{E000}\(index)\u{E001}", with: phrase)
        }
        return result
    }

    private static func keepsCapitals(_ word: String, after previous: Character?) -> Bool {
        if names.contains(word) { return true }
        if word.dropFirst().contains(where: \.isUppercase) { return true }
        if word.count == 1, let previous, chordSymbols.contains(previous) { return true }
        return false
    }
}
