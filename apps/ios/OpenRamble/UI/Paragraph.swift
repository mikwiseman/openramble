import CoreText
import DictationCore
import SwiftUI

/// One paragraph of a take, however long: a lecture without a pause is one
/// paragraph of nine thousand words.
///
/// A long one is drawn in pieces of a dozen lines, each made when it comes to
/// the screen, so opening it makes a few of them and a spoken word draws one.
/// A piece ends where the screen ends a line, so it looks like one `Text`.
struct Paragraph: View, Equatable {
    /// With fewer words, about 24 lines on an iPhone, it is one `Text` as it is.
    static let leastWords = 150

    let line: Reading.Line
    /// The width its lines are broken at.
    let width: CGFloat
    let player: AudioPlayer
    /// There is a sound to play a word from.
    let hasSound: Bool
    /// The width at which the screen broke the lines elsewhere than here.
    @State private var wholeAt: CGFloat?
    @Environment(\.font) private var font
    @Environment(\.fontResolutionContext) private var fontContext
    @Environment(\.lineSpacing) private var lineSpacing
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let pieces = self.pieces
        if pieces.count == 1 {
            SpokenLine(line: line, player: player, hasSound: hasSound)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(pieces.dropLast()) { piece in
                        JoinsTheNext(spacing: lineSpacing) { text(piece, goesOn: true) }
                    }
                }
                // Not in the lazy stack, which rounds its height up to a
                // whole point: what follows would stand lower.
                pieces.last.map { text($0, goesOn: false) }
            }
            // VoiceOver reads the paragraph, as it does a short one.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.words.joined(separator: " "))
        }
    }

    private func text(_ piece: Piece, goesOn: Bool) -> some View {
        let height = piece.height, doubt = piece.doubt
        return SpokenLine(line: piece.words, goesOn: goesOn, player: player, hasSound: hasSound)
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

/// A few lines of a long paragraph.
struct Piece: Identifiable {
    /// The words, numbered as in the whole text.
    var words: Reading.Line
    /// How high its lines are together, and how far a `Text` may be from that
    /// and still have the same lines.
    var height: CGFloat = 0
    var doubt: CGFloat = .infinity

    var id: Int { words.first }

    /// Twelve lines, and always a multiple of four: a line is a whole number
    /// of points and the air under it 4.75, so every piece begins on a whole
    /// point, where its first line stands in the whole paragraph.
    static let lines = 12
    /// SwiftUI moves a word down to keep the last line of a short text
    /// company, and does not at the end of a long one.
    static let lastLines = 4

    /// Cuts a paragraph where Core Text, and so SwiftUI, breaks its lines.
    static func cut(
        _ line: Reading.Line, font: CTFont, lineSpacing: CGFloat, width: CGFloat, direction: LayoutDirection
    ) -> [Piece] {
        let words = line.words
        let rightToLeft = words.first { $0.contains(where: \.isLetter) }?.runsRightToLeft ?? false
        let oneWay = runsOnly(direction, words)
        let lineHeight = CTFontGetAscent(font).rounded() + CTFontGetDescent(font).rounded() + CTFontGetLeading(font).rounded()
        let fourLines = 4 * (lineHeight + lineSpacing)
        guard fourLines == fourLines.rounded() else { return [Piece(words: line)] }
        // The first word after each piece, and how many lines the piece has.
        var parts: [(end: Int, lines: Int)] = []
        var start = 0
        // Core Text takes four hundred milliseconds for the lines of sixty
        // thousand characters at once, and seventeen a piece at a time.
        var length = 600
        while start < words.count {
            let ends = lineEnds(words, from: start, characters: length, font: font, width: max(width, 100))
            let place = ends.indices.first { index in
                guard index + 1 >= lines, (index + 1).isMultiple(of: 4), let end = ends[index], end < words.count else { return false }
                return oneWay || canPart(words[end - 1], words[end], rightToLeft: rightToLeft)
            }
            if let place, let end = ends[place] {
                parts.append((end, place + 1))
                length = words[start..<end].reduce(0) { $0 + $1.utf16.count + 1 } * 3 / 2
                start = end
            } else if ends.last == words.count {
                parts.append((words.count, ends.count))
                start = words.count
            } else {
                length *= 2
            }
        }
        if parts.count > 1, let last = parts.last, last.lines < lastLines {
            parts.removeLast()
            parts[parts.count - 1] = (last.end, parts[parts.count - 1].lines + last.lines)
        }
        start = 0
        return parts.map { part in
            defer { start = part.end }
            return Piece(
                words: Reading.Line(id: line.first + start, first: line.first + start, words: Array(words[start..<part.end])),
                height: CGFloat(part.lines) * (lineHeight + lineSpacing) - lineSpacing,
                doubt: lineHeight / 2
            )
        }
    }

    /// The number of the word after each line, `nil` where a line ends inside
    /// a word. Without the last line, if the paragraph goes on after these
    /// characters: it is not full yet.
    private static func lineEnds(
        _ words: [String], from first: Int, characters: Int, font: CTFont, width: CGFloat
    ) -> [Int?] {
        var text = ""
        var length = 0
        var after: [Int: Int] = [:]
        var stop = first
        while stop < words.count, length < characters {
            let word = stop + 1 < words.count ? words[stop] + " " : words[stop]
            text += word
            length += word.utf16.count
            stop += 1
            after[length] = stop
        }
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        let setter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ends: [Int?] = []
        var place = 0
        while place < length {
            place += max(1, CTTypesetterSuggestLineBreak(setter, place, Double(width)))
            ends.append(after[place])
        }
        return stop < words.count ? ends.dropLast() : ends
    }

    /// Whether every letter runs as the page does. Then a paragraph can be cut
    /// after any line and its pieces are equally high, so that the lazy stack
    /// knows its whole height and a found word is where it was.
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

    /// Whether a line can end here and a `Text` too. A mark or a figure at the
    /// edge of a text may stand on its other side where two directions meet.
    private static func canPart(_ before: String, _ after: String, rightToLeft: Bool) -> Bool {
        [before.last, after.first].allSatisfy { letter in
            guard let letter, letter.isLetter else { return false }
            return String(letter).runsRightToLeft == rightToLeft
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
    var goesOn = false
    let player: AudioPlayer
    let hasSound: Bool

    var body: some View {
        let inked = player.spoken.map { min(max($0 - line.first, 0), line.words.count) } ?? line.words.count
        ReaderLine(line: line, goesOn: goesOn, inked: inked, tappable: hasSound && player.timeline != nil).equatable()
    }
}

/// One line of a take. It draws again only when its own ink changes, so a
/// long take costs one line a word, not the whole page.
struct ReaderLine: View, Equatable {
    let line: Reading.Line
    /// The same paragraph goes on in the next `Text`.
    var goesOn = false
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
        var run = AttributedString(start < end && (goesOn || end < line.words.count) ? words + " " : words)
        run.foregroundColor = color
        return run
    }

    /// The number of the word a tapped link stands for.
    static func word(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}
