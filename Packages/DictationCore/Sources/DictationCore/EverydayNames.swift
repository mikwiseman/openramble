import Foundation

/// Gives a capital to the names of everyday apps that the recognizer left
/// small: "save it in telegram", "my mac", "using their google account".
///
/// Only the case changes, and only where the ordinary word can't be meant: "a
/// telegram from Paris", "an ancient codex", "just google it" and "mac and
/// cheese" stay. In doubt the word stays small; `ContextTermResolver` still
/// gives a capital to names that technical words around them prove.
///
/// Mirrors `core/ramble-text/src/everyday_names.rs`.
enum EverydayNames {
    /// Nothing else has these names.
    static let always: [String: String] = [
        "whatsapp": "WhatsApp", "instagram": "Instagram", "youtube": "YouTube", "linkedin": "LinkedIn",
        "github": "GitHub", "reddit": "Reddit", "tiktok": "TikTok", "facebook": "Facebook",
    ]

    /// Also ordinary words, so the word before has to show the name.
    static let guarded: [String: String] = [
        "telegram": "Telegram", "codex": "Codex", "android": "Android", "twitter": "Twitter", "google": "Google",
    ]

    /// A name follows these without an article: "from codex", "open telegram".
    static let leads: Set<String> = [
        "in", "on", "from", "to", "with", "via", "into", "through", "for", "about", "and", "or", "use", "using",
        "open", "check", "ask", "like", "than", "remove",
    ]

    /// Whose account it is: "my google account".
    static let owners: Set<String> = ["my", "your", "our", "their", "his", "her"]

    /// What only an app or a phone has: "android app".
    static let things: Set<String> = [
        "account", "accounts", "app", "apps", "phone", "phones", "version", "versions", "user", "users", "device",
        "devices", "build", "builds",
    ]

    /// After "google" these make it a verb: "to google it".
    static let objects: Set<String> = [
        "it", "this", "that", "them", "him", "her", "me", "us", "you", "for", "how", "what", "whether", "why", "where",
        "who", "when", "which", "a", "an", "the", "some", "something", "my", "your", "their", "our", "his",
    ]

    /// After these "mac" is the number of a network card.
    static let networkWords: Set<String> = ["address", "addresses", "layer", "filter", "filtering"]

    /// `taught` is what the person's own dictionary writes: a word that is
    /// small in it stays small.
    static func capitalize(_ text: String, taught: [String] = []) -> String {
        let chars = Array(text)
        let words = Self.words(in: chars)
        guard words.contains(where: { isAName($0.text) }) else { return text }
        let small = Set(taught.flatMap { $0.split { !isWordCharacter($0) }.map(String.init) })
        let spans = ProtectedSpanDetector.detect(in: text)
        let readsAsEnglish = words.contains {
            CleanVerbatim.englishMarkers.contains($0.text) || SpelledLetters.english.contains($0.text) || $0.isCyrillic
        }
        var result = "", cursor = 0
        for (index, word) in words.enumerated() where isAName(word.text) && !small.contains(word.text) {
            let said = String(chars[word.range])
            // The first word of a sentence has its first capital already.
            guard said == word.text || (guarded[word.text] == nil && said == word.text.prefix(1).uppercased() + word.text.dropFirst()),
                  standsAlone(chars, word.range),
                  !spans.contains(where: { $0.range.contains(word.range.lowerBound) })
            else { continue }
            let before = index > 0 && follows(chars, words[index - 1], word) ? words[index - 1] : nil
            let after = index + 1 < words.count && follows(chars, word, words[index + 1]) ? words[index + 1] : nil
            var end = word.range.upperBound
            let written: String
            if let name = always[word.text] {
                written = name
            } else if word.text == "product" {
                guard let after, after.text == "hunt", !small.contains(after.text), standsAlone(chars, after.range),
                      String(chars[after.range]) == "hunt"
                else { continue }
                (written, end) = ("Product Hunt", after.range.upperBound)
            } else {
                let isFood = words[index...].prefix(3).contains { $0.text == "cheese" }
                guard readsAsEnglish, !isFood, isMeant(word.text, before: before, after: after) else { continue }
                written = guarded[word.text] ?? "Mac"
            }
            result += String(chars[cursor..<word.range.lowerBound]) + written
            cursor = end
        }
        return cursor == 0 ? text : result + String(chars[cursor...])
    }

    private static func isAName(_ word: String) -> Bool {
        always[word] != nil || guarded[word] != nil || word == "mac" || word == "product"
    }

    private static func isMeant(_ name: String, before: Word?, after: Word?) -> Bool {
        let next = after?.text ?? ""
        switch name {
        case "mac":
            // "a big mac", "the mac address".
            return !networkWords.contains(next) && before?.text != "big"
        case "google":
            if things.contains(next) { return true }
            guard let before, !objects.contains(next) else { return false }
            return owners.contains(before.text) || (leads.contains(before.text) && !["to", "and", "or"].contains(before.text))
        default:
            if name == "codex", next == "form" { return false }
            if things.contains(next) { return true }
            guard let before else { return false }
            return leads.contains(before.text) || before.isCyrillic
        }
    }

    private struct Word {
        let range: Range<Int>
        /// Lowercased.
        let text: String
        var isCyrillic: Bool { text.unicodeScalars.first.map { ("\u{0430}"..."\u{0451}").contains($0) } ?? false }
    }

    /// Runs of letters and digits.
    private static func words(in chars: [Character]) -> [Word] {
        var result: [Word] = []
        var index = 0
        while index < chars.count {
            guard isWordCharacter(chars[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < chars.count, isWordCharacter(chars[index]) { index += 1 }
            result.append(Word(range: start..<index, text: String(chars[start..<index]).lowercased()))
        }
        return result
    }

    /// Nothing but spaces between the two.
    private static func follows(_ chars: [Character], _ first: Word, _ second: Word) -> Bool {
        chars[first.range.upperBound..<second.range.lowerBound].allSatisfy { $0 == " " }
    }

    /// No part of an address, a path or a longer name: not "telegram.org",
    /// "codex-cli", "@android" or "mac's".
    private static func standsAlone(_ chars: [Character], _ range: Range<Int>) -> Bool {
        if range.lowerBound > 0 {
            let before = chars[range.lowerBound - 1]
            guard before.isWhitespace || "(\"\u{201C}\u{201E}\u{00AB}".contains(before) else { return false }
        }
        guard range.upperBound < chars.count else { return true }
        let after = chars[range.upperBound]
        if after.isWhitespace { return true }
        guard ".,!?;:\u{2026})\"\u{201D}\u{00BB}".contains(after) else { return false }
        return range.upperBound + 1 >= chars.count || !isWordCharacter(chars[range.upperBound + 1])
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}
