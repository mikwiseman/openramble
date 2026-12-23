import CoreText
import DictationCore
import SwiftUI

/// One paragraph of a take, however long: a lecture without a pause is one
/// paragraph of nine thousand words.
///
/// A long one is drawn in pieces of a dozen lines to forty, and a spoken word
/// draws one of them again and not the hour. A piece ends where the screen
/// ends a line, so it looks like one `Text`.
struct Paragraph: View, Equatable {
    /// With fewer words, about two screens, it is one `Text`.
    static let leastWords = 400

    let line: Reading.Line
    /// The width its lines are broken at.
    let width: CGFloat
    let player: AudioPlayer
    /// There is a sound to play a word from.
    let hasSound: Bool
    /// Under this no page is a page yet: iOS first lays one out as wide as the
    /// bar under it asks to be, and cutting an hour's text for that is half a
    /// second for nothing.
    private static let leastWidth: CGFloat = 200
    /// The width at which the screen broke the lines elsewhere than here.
    @State private var wholeAt: CGFloat?
    /// A width that small which stayed is the page's own.
    @State private var narrowAt: CGFloat?
    @Environment(\.font) private var font
    @Environment(\.fontResolutionContext) private var fontContext
    @Environment(\.lineSpacing) private var lineSpacing
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        if line.words.count >= Self.leastWords, width < Self.leastWidth, narrowAt != width {
            Color.clear.onAppear { narrowAt = width }
        } else {
            words
        }
    }

    @ViewBuilder private var words: some View {
        let pieces = self.pieces
        if pieces.count == 1 {
            SpokenLine(line: line, player: player, hasSound: hasSound)
        } else {
            // Not lazy: the page has to know how high the paragraph is, or a
            // word a search found is not where the page opens.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(pieces.dropLast()) { piece in
                    JoinsTheNext(spacing: lineSpacing) { text(piece) }
                }
                pieces.last.map(text)
            }
            // VoiceOver reads the paragraph, as it does a short one.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.words.joined(separator: " "))
        }
    }

    private func text(_ piece: Piece) -> some View {
        let height = piece.height, doubt = piece.doubt
        return SpokenLine(line: piece.words, after: piece.after, player: player, hasSound: hasSound)
            .onGeometryChange(for: Bool.self) { abs($0.size.height - height) > doubt } action: {
                if $0 { wholeAt = width }
            }
    }

    private var pieces: [Piece] {
        guard line.words.count >= Self.leastWords, wholeAt != width else { return [Piece(words: line)] }
        let set = (font ?? .body).resolve(in: fontContext).ctFont
        return Piece.cut(line, font: set, lineSpacing: lineSpacing, width: width, direction: direction)
    }

    nonisolated static func == (one: Paragraph, other: Paragraph) -> Bool {
        one.line == other.line && one.width == other.width && one.player === other.player && one.hasSound == other.hasSound
    }
}

/// Some lines of a long paragraph.
struct Piece: Identifiable {
    var id = 0
    /// The words, numbered as in the whole text. A long word that a line ends
    /// in is the last of one piece and the first of the next.
    var words: Reading.Line
    /// The space before the next piece, if a word ends here.
    var after = ""
    /// How high its lines are together, and how far a `Text` may be from that
    /// and still have the same lines.
    var height: CGFloat = 0
    var doubt: CGFloat = .infinity

    /// As few of these as come to whole points, so that a piece begins exactly
    /// where its first line stands in one `Text`. A line of Onest is 1.275 of
    /// its size high and the air under it 3 or 4.75: forty always do.
    static let lines = 12...40
    /// SwiftUI moves a word down to keep the last line of a short text
    /// company, and does not at the end of a long one.
    static let lastLines = 4
    /// Core Text sets a longer text by other rules, each letter a hair
    /// elsewhere. A piece is never so long.
    static let mostCharacters = 10_240

    /// Cuts a paragraph where Core Text, and so SwiftUI, breaks its lines. All
    /// pieces but the last have as many. A paragraph whose letters run both
    /// ways stays whole.
    static func cut(
        _ line: Reading.Line, font: CTFont, lineSpacing: CGFloat, width: CGFloat, direction: LayoutDirection
    ) -> [Piece] {
        let words = line.words, whole = [Piece(words: line)]
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let lines = Self.lines.first { count in
            let height = CGFloat(count) * (lineHeight + lineSpacing)
            return abs(height - height.rounded()) < 0.01
        }
        guard let lines, runsOnly(direction, words) else { return whole }
        // Where each piece ends, and how many lines it has.
        var parts: [(end: Place, lines: Int)] = []
        var start = Place(word: 0)
        let end = Place(word: words.count)
        // Core Text takes four hundred milliseconds for the lines of sixty
        // thousand characters at once, and twenty a piece at a time.
        var length = lines * 50
        while start != end {
            let ends = lineEnds(words, from: start, characters: length, font: font, width: max(width, 100))
            if ends.count >= lines, ends[lines - 1] != end {
                start = ends[lines - 1]
                parts.append((start, lines))
            } else if ends.last == end {
                start = end
                parts.append((end, ends.count))
            } else {
                length *= 2
                guard length <= mostCharacters else { return whole }
            }
        }
        if parts.count > 1, let last = parts.last, last.lines < lastLines {
            parts.removeLast()
            parts[parts.count - 1] = (last.end, lines + last.lines)
        }
        start = Place(word: 0)
        return parts.enumerated().map { number, part in
            defer { start = part.end }
            var held = Array(words[start.word..<part.end.word])
            if part.end.unit > 0 { held.append(String(words[part.end.word].utf16.prefix(part.end.unit)) ?? "") }
            if start.unit > 0 { held[0] = String(held[0].utf16.dropFirst(start.unit)) ?? "" }
            return Piece(
                id: number,
                words: Reading.Line(id: line.first + start.word, first: line.first + start.word, words: held),
                after: part.end.unit > 0 || part.end == end ? "" : " ",
                height: CGFloat(part.lines) * (lineHeight + lineSpacing) - lineSpacing,
                doubt: lineHeight / 2
            )
        }
    }

    /// Where a line ends: before a word, or so many UTF-16 units into it.
    private struct Place: Equatable {
        var word: Int
        var unit = 0
    }

    /// The end of every line. Without the last one, if the paragraph goes on
    /// after these characters: it is not full yet.
    private static func lineEnds(
        _ words: [String], from start: Place, characters: Int, font: CTFont, width: CGFloat
    ) -> [Place] {
        var text = ""
        var length = 0
        // Where each word begins in the text.
        var begins: [Int] = []
        var stop = start.word
        while stop < words.count, length < characters {
            var word = stop + 1 < words.count ? words[stop] + " " : words[stop]
            if stop == start.word { word = String(word.utf16.dropFirst(start.unit)) ?? word }
            begins.append(length)
            text += word
            length += word.utf16.count
            stop += 1
        }
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        let setter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ends: [Place] = []
        var place = 0
        var word = 0
        while place < length {
            place += max(1, CTTypesetterSuggestLineBreak(setter, place, Double(width)))
            while word + 1 < begins.count, begins[word + 1] <= place { word += 1 }
            let unit = place - begins[word] + (word == 0 ? start.unit : 0)
            ends.append(place == length ? Place(word: stop) : Place(word: start.word + word, unit: unit))
        }
        return stop < words.count ? ends.dropLast() : ends
    }

    /// Whether every letter runs as the page does. Where two directions meet,
    /// a mark at the edge of a text may stand on its other side.
    private static func runsOnly(_ direction: LayoutDirection, _ words: [String]) -> Bool {
        words.allSatisfy { word in
            word.unicodeScalars.allSatisfy { scalar in
                // Hebrew to Arabic, their older forms, and marks that turn the direction.
                let turns = switch scalar.value {
                case 0x0590...0x08FF, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069,
                     0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
                default: false
                }
                return direction == .rightToLeft ? turns || !scalar.properties.isAlphabetic : !turns
            }
        }
    }
}

/// Puts the next piece where the next line of one `Text` would stand. The
/// height of a `Text` is rounded up to a pixel; with the air under them, the
/// lines of a piece come to whole points.
private struct JoinsTheNext: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: (size.height + spacing).rounded(.down))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
    }
}

/// A line in ink as far as the voice has come: all of it without playback.
struct SpokenLine: View {
    let line: Reading.Line
    var after = ""
    let player: AudioPlayer
    let hasSound: Bool

    var body: some View {
        let inked = player.spoken.map { min(max($0 - line.first, 0), line.words.count) } ?? line.words.count
        ReaderLine(line: line, after: after, inked: inked, tappable: hasSound && player.timeline != nil).equatable()
    }
}

/// One line of a take. It draws again only when its own ink changes, so a
/// long take costs one line a word, not the whole page.
struct ReaderLine: View, Equatable {
    let line: Reading.Line
    /// The space at its end, if the paragraph goes on in the next `Text`.
    var after = ""
    let inked: Int
    let tappable: Bool

    private static let scheme = "openramble-word"

    var body: some View {
        let _ = Drawn.count("line")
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
        var run = AttributedString(start == end ? "" : words + (end < line.words.count ? " " : after))
        run.foregroundColor = color
        return run
    }

    /// The number of the word a tapped link stands for.
    static func word(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}
