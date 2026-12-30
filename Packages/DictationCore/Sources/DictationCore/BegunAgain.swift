import Foundation

/// A dictation that begins with the last words of the one before it.
///
/// Somebody says half a sentence, stops, and says it again from its beginning. Those words stand there once: what is
/// written stays, and only what is new goes in behind it.
///
/// Only word for word, and four words at least. On public recordings three words, or a repeat with one word that
/// differs, repaired more, and also took away what was said twice on purpose.
public struct BegunAgain: Equatable, Sendable {
    /// What goes in.
    public let rest: String
    /// How many characters at the end of what is there go first: the full stop that the recognizer set where the
    /// person only stopped, and the space behind it. The new dictation knows what stands there.
    public let erasing: Int

    /// So many words have to be the same.
    static let fewest = 4
    private static let ends: Set<Character> = [" ", ".", ",", "!", "?", "…", ";", ":", "-", "–", "—"]

    public init(rest: String, erasing: Int) {
        (self.rest, self.erasing) = (rest, erasing)
    }

    /// - Parameter written: What stands right before the cursor, put there by Ramble.
    public init?(_ said: String, after written: String) {
        let old = Self.words(of: written), new = Self.words(of: said)
        // One word at least has to be new.
        let most = min(old.count, new.count - 1)
        guard most >= Self.fewest, let again = stride(from: most, through: Self.fewest, by: -1).first(where: {
            old.suffix($0).map(\.letters) == new.prefix($0).map(\.letters)
        }) else { return nil }
        // "No, no, no, no" and "0 0 0 0" are said like that.
        guard Set(new.prefix(again).map(\.letters)).count > 2 else { return nil }

        let end = new[again - 1].end
        // A line of its own begins like the one above it because somebody wants it to.
        guard !said[..<end].contains(where: \.isNewline) else { return nil }
        let left = written[old[old.count - 1].end...], right = said[end...]
        let common = zip(left, right).prefix { $0 == $1 }.count
        guard left.dropFirst(common).allSatisfy(Self.ends.contains) else { return nil }
        self.init(rest: String(right.dropFirst(common)), erasing: left.count - common)
    }

    /// The words, compared by their letters and figures alone, and where the last of these ends.
    private static func words(of text: String) -> [(letters: String, end: String.Index)] {
        text.split(whereSeparator: \.isWhitespace).compactMap { word in
            guard let last = word.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return nil }
            return (word.filter { $0.isLetter || $0.isNumber }.lowercased(), word.index(after: last))
        }
    }
}
