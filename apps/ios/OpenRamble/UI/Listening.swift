import CoreText
import SwiftUI

/// The words of a take that is still being spoken.
enum LivePage {
    /// Settled words in ink, the ones still being heard in grey.
    static func words(
        settled: String, tentative: String, ink: Color = Bauspiel.Palette.ink
    ) -> AttributedString {
        var kept = AttributedString(settled)
        kept.foregroundColor = ink
        var heard = AttributedString(space(settled, tentative) + tentative)
        heard.foregroundColor = Bauspiel.Palette.secondary
        return kept + heard
    }

    static func space(_ settled: String, _ tentative: String) -> String {
        settled.isEmpty || tentative.isEmpty ? "" : " "
    }
}

/// The words of a take that is still being spoken, or of a long file that is
/// still being written, as one text.
///
/// After half an hour they are thousands, and a few more come every few
/// seconds beside reeds that are drawn sixty times a second. The settled ones
/// keep the lines they have: only the last lines are laid out again.
struct LiveWords: View {
    let settled: String
    let tentative: String
    /// The width the lines are broken at.
    let width: CGFloat
    var ink = Bauspiel.Palette.ink
    @State private var lines = SettledLines()
    /// The width at which the screen broke the lines elsewhere than here.
    @State private var wholeAt: CGFloat?
    @Environment(\.font) private var font
    @Environment(\.fontResolutionContext) private var fontContext
    @Environment(\.lineSpacing) private var lineSpacing
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let set = (font ?? .body).resolve(in: fontContext).ctFont
        let kept = wholeAt == width ? [] : lines.kept(of: settled, as: SettledLines.Setting(
            font: set, lineSpacing: lineSpacing, width: width, direction: direction
        ))
        let end = kept.isEmpty ? settled : lines.end
        VStack(alignment: .leading, spacing: 0) {
            ForEach(kept) { piece in
                JoinsTheNext(spacing: lineSpacing) {
                    SettledText(piece: piece, ink: ink) { wholeAt = width }.equatable()
                }
            }
            Text(LivePage.words(settled: end, tentative: tentative, ink: ink))
        }
        // VoiceOver reads one text, as it is one.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: settled + LivePage.space(settled, tentative) + tentative))
        .accessibilityAddTraits(.isStaticText)
    }
}

private struct SettledText: View, Equatable {
    let piece: SettledLines.Kept
    let ink: Color
    /// It came out another height than its lines have.
    let differs: () -> Void

    var body: some View {
        let _ = Drawn.count("settled")
        let height = piece.height, doubt = piece.doubt
        Text(piece.text)
            .foregroundStyle(ink)
            .onGeometryChange(for: Bool.self) { abs($0.size.height - height) > doubt } action: { if $0 { differs() } }
    }

    nonisolated static func == (one: SettledText, other: SettledText) -> Bool {
        one.piece == other.piece && one.ink == other.ink
    }
}

/// The part of a growing text whose lines no longer change, in pieces. It
/// remembers them, so that new words cost the same after an hour as at first.
@MainActor
final class SettledLines {
    struct Kept: Identifiable, Equatable, Sendable {
        let id: Int
        let text: String
        /// How far the piece goes in the whole text, with the line's end.
        let source: String
        let height: CGFloat
        let doubt: CGFloat
    }

    /// What the lines depend on besides the words.
    struct Setting: Equatable {
        let font: CTFont
        let lineSpacing: CGFloat
        let width: CGFloat
        let direction: LayoutDirection
    }

    private var pieces: [Kept] = []
    private var setting: Setting?
    /// What comes after the pieces and is laid out with the words still heard.
    private(set) var end = ""

    func kept(of text: String, as setting: Setting) -> [Kept] {
        if setting != self.setting { pieces = [] }
        self.setting = setting
        // An earlier word may be cleaned up anew: what stands before it stays.
        var rest = text[...]
        let same = pieces.prefix { piece in
            guard rest.utf8.starts(with: piece.source.utf8) else { return false }
            rest = rest[rest.utf8.index(rest.startIndex, offsetBy: piece.source.utf8.count)...]
            return true
        }
        pieces.removeSubrange(same.endIndex...)
        // A paragraph has any number of lines. If they do not come to whole
        // points, the next one would not stand where it stands in one text.
        let whole = setting.lineSpacing == setting.lineSpacing.rounded()
        while whole, let stop = rest.firstIndex(of: "\n"), rest.index(after: stop) < rest.endIndex {
            let paragraph = rest[..<stop]
            for piece in cut(paragraph, setting) { keep(piece) }
            // The end of the paragraph belongs to its last piece.
            rest = rest[rest.index(after: stop)...]
        }
        for piece in cut(rest, setting).dropLast() {
            keep(piece)
            rest = rest[rest.utf8.index(rest.startIndex, offsetBy: piece.source.utf8.count)...]
        }
        end = String(rest)
        return pieces
    }

    private func keep(_ piece: Kept) {
        pieces.append(Kept(id: pieces.count, text: piece.text, source: piece.source, height: piece.height, doubt: piece.doubt))
    }

    /// The pieces of one paragraph. One whose words are not set apart by
    /// single spaces is shown as it is.
    private func cut(_ paragraph: Substring, _ setting: Setting) -> [Kept] {
        let words = paragraph.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let plain = words.allSatisfy { !$0.isEmpty && !$0.contains(where: \.isWhitespace) }
        guard plain, words.count >= Paragraph.leastWords else {
            // A blank line is as high as one with a word.
            return [Kept(id: 0, text: paragraph.isEmpty ? " " : String(paragraph), source: paragraph + "\n", height: 0, doubt: .infinity)]
        }
        let pieces = Piece.cut(
            Reading.Line(id: 0, first: 0, words: words), font: setting.font, lineSpacing: setting.lineSpacing,
            width: setting.width, direction: setting.direction
        )
        return pieces.enumerated().map { index, piece in
            let text = piece.words.words.joined(separator: " ") + (index + 1 < pieces.count ? " " : "")
            return Kept(
                id: 0, text: text, source: index + 1 < pieces.count ? text : text + "\n",
                height: piece.height, doubt: piece.doubt
            )
        }
    }
}
