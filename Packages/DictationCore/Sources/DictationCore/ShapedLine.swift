/// A line of a shaped dictation. It is kept and copied as Markdown, so a list
/// arrives as a list in a note or an issue. On a page the same marks are drawn:
/// a box for a task, a dot for a point, a heavier line for a title.
///
/// The same rule as `apps/desktop/ui/shape.mjs`.
public struct ShapedLine: Equatable, Sendable {
    public enum Kind: Sendable { case title, point, task, text }

    public let kind: Kind
    /// Its words, without the mark.
    public let words: String

    public init(_ kind: Kind, _ words: String) {
        self.kind = kind
        self.words = words
    }

    private static let marks: [(start: String, kind: Kind)] = [("- [ ] ", .task), ("- ", .point), ("# ", .title)]

    public static func lines(of text: String) -> [ShapedLine] {
        text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map { line in
            let mark = marks.first { line.hasPrefix($0.start) }
            return ShapedLine(mark?.kind ?? .text, String(line.dropFirst(mark?.start.count ?? 0)))
        }
    }
}

extension String {
    /// Whether these words run from the right, by their first letter that has
    /// a direction (Unicode's own rule). A paragraph is aligned by its
    /// language, not by the interface's, so English stays at the left in
    /// Hebrew and Hebrew at the right in English.
    public var runsRightToLeft: Bool {
        for scalar in unicodeScalars {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF:
                if scalar.properties.isAlphabetic { return true }
            default:
                if scalar.properties.isAlphabetic { return false }
            }
        }
        return false
    }
}
