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

    /// How far the same word may stand from its place in two recognitions. The
    /// engine times a word by its first sound and guesses its end.
    static let drift: TimeInterval = 1.2

    /// The words shown so far, in one line.
    public private(set) var text = ""
    /// The last word shown, without the mark after it.
    private var last = ""
    /// When it ended, on the clock of the take.
    private var end: TimeInterval = 0

    public init() {}

    /// Adds what was said after the last shown word, and says whether anything was.
    ///
    /// `words` carry times on the clock of the take. `cut` is where the audio
    /// ended when it ended in the middle of speech, and nil at a pause.
    @discardableResult
    public mutating func hear(_ words: [ASRResult.Word], cut: TimeInterval? = nil) -> Bool {
        let heard = words.filter { word in
            !Self.bare(word.text).isEmpty && cut.map { word.end <= $0 - Self.hold } ?? true
        }
        // The last shown word is found again by itself, and only where it was
        // heard differently this time, by the clock.
        let again = heard.indices.filter { Self.same(heard[$0].text, last) && abs(heard[$0].end - end) < Self.drift }
            .min { abs(heard[$0].end - end) < abs(heard[$1].end - end) }
        let new = heard[(again.map { $0 + 1 } ?? heard.firstIndex { ($0.start + $0.end) / 2 > end } ?? heard.endIndex)...]
        guard let newest = new.last else { return false }
        if let again { text += heard[again].text.dropFirst(last.count) }
        for word in new {
            if !text.isEmpty { text += " " }
            text += word.text
        }
        // The mark after the newest word is a guess until the next word is
        // heard: a sentence that goes on would lose its full stop again.
        last = Self.bare(newest.text)
        text.removeLast(newest.text.count - last.count)
        end = newest.end
        return true
    }

    private static func same(_ word: String, _ shown: String) -> Bool {
        !shown.isEmpty && bare(word).lowercased() == shown.lowercased()
    }

    /// A word without the marks after it; empty when it is only marks.
    private static func bare(_ word: String) -> String {
        String(word.reversed().drop { ".,!?…;:。、".contains($0) }.reversed())
    }
}
