import Foundation

/// The words of a running take, put down so that they can be read calmly.
///
/// Pure: what the engine heard goes in, the text to show comes out. A take is
/// recognized many times while it is spoken, and the engine writes the same
/// sound a little differently each time: "cs", then "C. S.", then "cs" again.
/// None of that is worth a jump in front of somebody who is thinking. So a word
/// that is shown stays as it is, and every later recognition only adds the
/// words that were said after the last one shown.
///
/// What is shown is not what is inserted. The take is recognized once more when
/// it ends, on its own path, and that text knows nothing of this one.
public struct CalmWords: Sendable, Equatable {
    /// A word that ended less than this before a cut through speech may be half
    /// a word. It waits for the next recognition, which hears all of it.
    public static let hold: TimeInterval = 0.5

    /// The words shown so far, in one line.
    public private(set) var text = ""
    /// When the last shown word ended, on the clock of the take.
    private var end: TimeInterval = 0
    /// The last word shown, without the mark after it.
    private var last = ""

    public init() {}

    /// Adds what was said after the last shown word, and says whether anything was.
    ///
    /// `words` carry times on the clock of the take. `cut` is where the audio
    /// ended when it ended in the middle of speech, and nil at a pause.
    @discardableResult
    public mutating func hear(_ words: [ASRResult.Word], cut: TimeInterval? = nil) -> Bool {
        let whole = words.filter { !$0.text.isEmpty && (cut == nil || $0.end <= cut! - Self.hold) }
        guard let first = whole.firstIndex(where: { ($0.start + $0.end) / 2 > end }) else { return false }
        if first > 0, !last.isEmpty, Self.bare(whole[first - 1].text) == last {
            text += whole[first - 1].text.dropFirst(last.count)
        }
        for word in whole[first...] {
            if !text.isEmpty { text += " " }
            text += word.text
        }
        end = whole[whole.count - 1].end
        // The mark after the newest word is a guess until the next word is
        // heard: a sentence that goes on would lose its full stop again.
        last = Self.bare(whole[whole.count - 1].text)
        text.removeLast(whole[whole.count - 1].text.count - last.count)
        return true
    }

    /// A word without the marks after it.
    private static func bare(_ word: String) -> String {
        let bare = word.reversed().drop { ".,!?…;:。、".contains($0) }.reversed()
        return bare.isEmpty ? word : String(bare)
    }
}
