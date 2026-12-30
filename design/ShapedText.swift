import DictationCore
import SwiftUI

/// A shaped dictation on a page: its Markdown marks drawn as a box, a dot or a
/// heavier line, with the words hanging beside them. Copy keeps the Markdown.
struct ShapedText: View {
    let text: String
    let role: Bauspiel.Typography.Role
    /// The marks grow with the words.
    @ScaledMetric private var scale = 1.0

    private var size: CGFloat { role.size * scale }

    var body: some View {
        // The alignment closure below is not on the main actor, so it takes the
        // number and not the view.
        let size = self.size
        let lines = ShapedLine.lines(of: text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { at, line in
                HStack(alignment: .firstTextBaseline, spacing: size * 0.55) {
                    if isInList(line) {
                        mark(line.kind)
                            .frame(width: size * 0.9)
                            // Beside the middle of the first line's small letters.
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + size * 0.33 }
                            .accessibilityHidden(true)
                    }
                    words(line)
                }
                .padding(.top, at == 0 ? 0 : size * (isClose(line, to: lines[at - 1]) ? 0.55 : 1.1))
            }
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.layoutDirection, text.runsRightToLeft ? .rightToLeft : .leftToRight)
    }

    private func isInList(_ line: ShapedLine) -> Bool { line.kind == .task || line.kind == .point }

    /// The points of a list stand together, and a title over its own words. Two paragraphs are seen
    /// to be two.
    private func isClose(_ line: ShapedLine, to last: ShapedLine) -> Bool {
        last.kind == .title || isInList(line) && isInList(last)
    }

    @ViewBuilder
    private func mark(_ kind: ShapedLine.Kind) -> some View {
        if kind == .task {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(Bauspiel.Palette.grey, lineWidth: 1.5)
                .frame(width: size * 0.9, height: size * 0.9)
        } else {
            Circle()
                .fill(Bauspiel.Palette.grey)
                .frame(width: size * 0.32, height: size * 0.32)
        }
    }

    @ViewBuilder
    private func words(_ line: ShapedLine) -> some View {
        let words = Text(line.words)
            #if os(macOS)
            .bauspiel(role)
            #else
            .typeset(role)
            #endif
            .fixedSize(horizontal: false, vertical: true)
        if line.kind == .title {
            words.environment(\.legibilityWeight, .bold).accessibilityAddTraits(.isHeader)
        } else {
            words
        }
    }
}
