import SwiftUI

/// A line in ink as far as the voice has come: all of it without playback.
struct SpokenLine: View {
    let line: Reading.Line
    let player: AudioPlayer
    let hasSound: Bool

    var body: some View {
        let inked = player.spoken.map { min(max($0 - line.first, 0), line.words.count) } ?? line.words.count
        ReaderLine(line: line, inked: inked, tappable: hasSound && player.timeline != nil).equatable()
    }
}

/// One line of a take. It draws again only when its own ink changes, so a
/// long take costs one line a word, not the whole page.
struct ReaderLine: View, Equatable {
    let line: Reading.Line
    let inked: Int
    let tappable: Bool

    private static let scheme = "openramble-word"

    var body: some View {
        let _ = Drawn.note("line")
        Text(attributed)
            .fixedSize(horizontal: false, vertical: true)
            // VoiceOver reads the line as a sentence, not as a list of links.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.words.joined(separator: " "))
    }

    /// One run for the ink and one for the grey. A link for every word is
    /// dear, so there are none while no word can be tapped.
    private var attributed: AttributedString {
        guard tappable else { return run(0, inked, Bauspiel.Palette.ink) + run(inked, line.words.count, Bauspiel.Palette.grey) }
        var result = AttributedString()
        for offset in line.words.indices {
            var word = run(offset, offset + 1, offset < inked ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
            word.link = URL(string: "\(Self.scheme):\(line.first + offset)")
            result.append(word)
        }
        return result
    }

    private func run(_ start: Int, _ end: Int, _ color: Color) -> AttributedString {
        let words = line.words[start..<end].joined(separator: " ")
        var run = AttributedString(end < line.words.count && start < end ? words + " " : words)
        run.foregroundColor = color
        return run
    }

    /// The number of the word a tapped link stands for.
    static func word(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}
