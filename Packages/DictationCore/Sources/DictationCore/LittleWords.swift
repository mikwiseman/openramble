import Foundation

/// Very short words and common English and Russian function words need
/// evidence from the sentence before a spelling correction can apply.
enum LittleWords {
    static func isLittle(_ spoken: String) -> Bool {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        return (trimmed.allSatisfy(\.isLetter) && trimmed.count <= 2) || isListed(trimmed)
    }

    static func isListed(_ word: String) -> Bool {
        let key = fold(word)
        return listed.contains(key)
    }

    /// A learned rule can include unchanged neighbours. Check the word it
    /// changes, wherever that word occurs in the phrase.
    static func guardedPositions(spoken: String, written: String) -> [Int] {
        if isLittle(spoken) { return [0] }
        guard spoken.contains(where: \.isWhitespace) else { return [] }
        let before = spoken.split(whereSeparator: \.isWhitespace)
        let after = written.split(whereSeparator: \.isWhitespace)
        if before.count == after.count {
            // A whole name such as "The The" or "Hmm Labs" has no unchanged
            // neighbour. An acronym can still change "I" even in "The AI".
            let hasContext = zip(before, after).contains { $0 == $1 }
            return before.indices.filter {
                before[$0] != after[$0] && (hasContext || after[$0].dropFirst().contains(where: \.isUppercase))
                    && isLittle(String(before[$0]))
            }
        }
        // One little word may expand into several. A whole phrase that
        // contracts to a name ("open a" → "OpenAI") has no such slot.
        guard after.count > before.count else { return [] }
        let index = zip(before, after).prefix { $0 == $1 }.count
        guard index < before.count, isLittle(String(before[index])) else { return [] }
        let rest = before.dropFirst(index + 1)
        return after.suffix(rest.count).elementsEqual(rest) ? [index] : []
    }

    /// True only when local grammar excludes the ordinary reading. In doubt, `false`.
    static func allowsMatch(spoken: String, written: String, in text: String, range: Range<String.Index>) -> Bool {
        guard !touchesJoining(in: text, range: range) else { return false }
        let key = fold(spoken.trimmingCharacters(in: .whitespacesAndNewlines))
        let prev = neighbor(before: true, of: range, in: text).map(fold)
        let next = neighbor(before: false, of: range, in: text).map(fold)
        if prev == key { return false }

        let listed = isListed(key)
        if !listed, key.count == 2 {
            if written.isEmpty { return true }
            if prev == nil, next == nil, !hasVowel(key),
               text.trimmingCharacters(in: .whitespacesAndNewlines).count == text[range].count { return true }
            if isASCII(key), let prev, isCyrillic(prev), next.map(isCyrillic) ?? true { return true }
        }
        if let prev, englishDeterminers.contains(prev), (!listed && key.count == 2) || englishTargets.contains(key) {
            // "the I in ITEM" names a letter.
            if key == "i", let next, next == "in" || englishFirstPersonVerbs.contains(next) { return false }
            if key == "it", let next, englishThirdPersonVerbs.contains(next) { return false }
            return true
        }
        if englishCrossScript.contains(key), let prev, let next, isCyrillic(prev), isCyrillic(next) { return true }
        if russianPrepositions.contains(key), let prev {
            return russianOblique.contains(prev) || (next == nil && russianNeuter.contains(prev))
        }
        return false
    }

    private static func touchesJoining(in text: String, range: Range<String.Index>) -> Bool {
        if range.lowerBound > text.startIndex, "'’-/.".contains(text[text.index(before: range.lowerBound)]) { return true }
        guard range.upperBound < text.endIndex else { return false }
        let after = text[range.upperBound]
        if "'’-/".contains(after) { return true }
        if after == "." {
            let next = text.index(after: range.upperBound)
            return next < text.endIndex && (text[next].isLetter || text[next].isNumber)
        }
        return false
    }

    private static func neighbor(before: Bool, of range: Range<String.Index>, in text: String) -> String? {
        var cursor = before ? range.lowerBound : range.upperBound, sawSpace = false
        while before ? cursor > text.startIndex : cursor < text.endIndex {
            let step = before ? text.index(before: cursor) : cursor
            guard text[step] == " " || text[step] == "\t" else { break }
            sawSpace = true
            cursor = before ? step : text.index(after: cursor)
        }
        guard sawSpace else { return nil }
        let edge = cursor
        while before ? cursor > text.startIndex : cursor < text.endIndex {
            let step = before ? text.index(before: cursor) : cursor
            guard text[step].isLetter || text[step].isNumber else { break }
            cursor = before ? step : text.index(after: cursor)
        }
        let slice = before ? cursor..<edge : edge..<cursor
        return slice.isEmpty ? nil : String(text[slice])
    }

    private static func fold(_ word: String) -> String { word.lowercased().replacing("ё", with: "е").replacing("’", with: "'") }
    private static func isASCII(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { (0x61...0x7A).contains($0.value) } }
    private static func isCyrillic(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) } }
    private static func hasVowel(_ s: String) -> Bool { s.contains { "aeiouyаеиоуыэюя".contains($0) } }
    private static let englishDeterminers: Set<String> = ["a", "an", "every", "its", "my", "our", "the", "their", "your"]
    private static let englishTargets: Set<String> = ["he", "him", "i", "it", "me", "or", "she", "them", "they", "us", "we", "you"]
    private static let englishCrossScript: Set<String> = ["i", "it", "us"]
    private static let englishFirstPersonVerbs: Set<String> = [
        "am", "believe", "can", "could", "did", "do", "feel", "got", "had", "have", "hope", "know", "like", "love",
        "made", "may", "mean", "might", "must", "need", "said", "see", "shall", "should", "think", "want", "was", "went", "will", "wish", "would",
    ]
    private static let englishThirdPersonVerbs: Set<String> = [
        "can", "could", "did", "does", "got", "had", "has", "is", "looks", "makes", "may", "might", "must", "needs", "runs", "seems", "should", "was", "will", "works", "would",
    ]
    private static let russianPrepositions: Set<String> = ["без", "в", "для", "за", "из", "к", "на", "над", "от", "по", "под", "при", "про", "с", "у", "через"]
    private static let russianOblique: Set<String> = [
        "вашего", "вашем", "вашему", "вашим", "локального", "моего", "моем", "моему", "моим", "нашего", "нашем", "нашему", "нашим",
        "нового", "новом", "новому", "новым", "облачного", "отечественного", "планового", "российского", "свободного", "своего", "своем", "своему",
    ]
    private static let russianNeuter: Set<String> = ["ваше", "локальное", "мое", "наше", "новое", "облачное", "отечественное", "плановое", "российское", "свое"]

    private static let listed: Set<String> = {
        guard let url = Bundle.module.url(forResource: "little-words", withExtension: "txt"),
              let data = try? LocalFile.read(url) else { return [] }
        return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init))
    }()
}
