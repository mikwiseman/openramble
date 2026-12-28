import Foundation

/// What a dictionary entry that writes nothing takes out with its word.
///
/// Left alone, the marks around the word meet: ", напиши завтра" and "решили,,
/// что". The weaker of the two belonged only to the word and goes with it. The
/// end of the sentence before stays, and a mark beside a word that stays is
/// that word's own.
///
/// Mirrors `core/ramble-text/src/deletion.rs`.
enum DictionaryDeletion {
    /// Takes the word at `hit` out. `output` is what stands before it by now;
    /// the text goes on at the returned index.
    static func take(_ hit: Range<String.Index>, from text: String, after output: inout String) -> String.Index {
        let left = output.lastIndex { !isBlank($0) }
        let isAttached = left.map { output.index(after: $0) == output.endIndex } ?? false
        guard let before = left.map({ weight(of: output[$0], isAttached: isAttached) }) ?? edge else { return hit.upperBound }
        var right = hit.upperBound
        while right < text.endIndex, isBlank(text[right]) { right = text.index(after: right) }
        let after = right == text.endIndex ? edge : weight(of: text[right], isAttached: right == hit.upperBound)
        guard let after else { return hit.upperBound }

        if let left, before < after {
            if before < sentenceEnd {
                output.removeSubrange(left...)
                while let last = output.last, isBlank(last) { output.removeLast() }
            }
            return hit.upperBound
        }
        guard after < edge else { return hit.upperBound }
        right = text.index(after: right)
        // "Короче...", "Короче?!"
        while after == sentenceEnd, right < text.endIndex, weight(of: text[right], isAttached: true) == sentenceEnd {
            right = text.index(after: right)
        }
        return right
    }

    /// Whether a word right after `output` opens a sentence or a line.
    static func opensSentence(after output: String) -> Bool {
        guard let left = output.lastIndex(where: { !isBlank($0) }) else { return true }
        return weight(of: output[left], isAttached: output.index(after: left) == output.endIndex) ?? 0 >= sentenceEnd
    }

    /// `text` with a capital on its first word. "iPhone" and "wai.computer" keep theirs.
    static func capitalized(_ text: Substring) -> String {
        let blanks = text.prefix { $0.isWhitespace }
        let rest = text[blanks.endIndex...]
        var word = rest.prefix { !$0.isWhitespace }
        while let last = word.last, !last.isLetter { word.removeLast() }
        guard let first = word.first, word.allSatisfy({ $0.isLowercase || "-'\u{2019}".contains($0) }) else { return String(text) }
        return String(blanks) + first.uppercased() + String(rest.dropFirst())
    }

    private static let sentenceEnd = 4
    private static let edge = 5

    /// How much a mark holds, from a comma to the edge of the text, of a line or
    /// of a quote. `nil` is a word, or what belongs to one.
    private static func weight(of mark: Character, isAttached: Bool) -> Int? {
        if mark.isNewline { return edge }
        switch mark {
        case ",": return 1
        case "—", "–": return 2
        case "-": return isAttached ? nil : 2
        case ";", ":": return 3
        case ".", "!", "?", "…": return sentenceEnd
        case "(", ")", "«", "»", "„", "“", "”", "\"": return isAttached ? edge : nil
        default: return nil
        }
    }

    private static func isBlank(_ character: Character) -> Bool { character == " " || character == "\t" }
}
