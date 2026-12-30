import DictationCore
import SwiftUI

/// "Hold [right ⌘], talk, let go."
///
/// What Ramble does, said in one sentence. Everything else it arranges by itself, but
/// for the two switches below.
struct HomeSentence: View {
    var state: AppState
    @Environment(\.windowShape) private var shape
    /// How long it is in one line and in its full size, and how much room there is.
    @State private var line: CGFloat?
    @State private var room: CGFloat?

    var body: some View {
        let full = shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence
        let role = full.resized(to: SentenceLines.size(full.size, ofOneLine: line, in: room))
        let hold = Sentence(L10n.mac("Hold %@, talk, let go."))
        let key = HomeWords.key(state.hotkey.shortTitle, isFirst: hold.isFirst(0))
        SentenceLine(
            sentence: hold, role: role, spoken: hold.spoken([state.hotkey.title]),
            ink: Bauspiel.Palette.ink, isCentred: true, besideControl: KeyFace.air(role.size)
        ) { _ in
            KeyWord(state: state, name: key, role: role)
        }
        // Only to be measured. `ViewThatFits` would make another key of it, which may be held down.
        .background {
            SentenceLine(
                sentence: hold, role: full, spoken: "", isCentred: true, besideControl: KeyFace.air(full.size)
            ) { _ in
                KeyFace(name: key, size: full.size, isDown: false, isHovered: false)
            }
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { long in withoutMoving { line = long } }
            .hidden()
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { wide in withoutMoving { room = wide } }
    }
}

private extension WindowType.Role {
    func resized(to size: CGFloat) -> Self {
        Self(face: face, size: size, lineHeight: lineHeight * size / self.size, tracking: tracking, tabular: tabular)
    }
}

/// For what a page measures of itself: it opens with it, so nothing moves.
@MainActor
func withoutMoving(_ change: () -> Void) {
    var how = Transaction()
    how.disablesAnimations = true
    withTransaction(how, change)
}

/// One sentence: its own words are quiet, and the controls stand among them on
/// the same line of writing.
struct SentenceLine<Control: View>: View {
    let sentence: Sentence
    let role: WindowType.Role
    /// All of it at once, for a screen reader. The controls are read after it.
    let spoken: String
    var ink = Bauspiel.Palette.secondary
    var isCentred = false
    /// Between a control with an edge and the letters or the comma that belong to the same word.
    var besideControl: CGFloat = 0
    @ViewBuilder let control: (Int) -> Control

    var body: some View {
        SentenceLayout(role: role, isCentred: isCentred) {
            ForEach(Array(sentence.words.enumerated()), id: \.offset) { _, word in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    ForEach(Array(word.enumerated()), id: \.offset) { place, part in
                        switch part {
                        case let .text(text):
                            Text(verbatim: text)
                                .written(role, ink)
                                .fixedSize()
                                .accessibilityHidden(true)
                        case let .slot(slot):
                            control(slot)
                                .padding(.leading, place > 0 ? besideControl : 0)
                                .padding(.trailing, place < word.count - 1 ? besideControl : 0)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }
}

/// Words one after another in lines of one height, on one baseline. A control
/// that is taller than the words does not push the lines apart.
struct SentenceLayout: Layout {
    let role: WindowType.Role
    /// A shorter line stands in the middle of the longest, and no word stands alone in the last.
    var isCentred = false

    /// A space in Onest is 0.27 of the size, and the letters stand a little
    /// closer than drawn.
    private var gap: CGFloat { role.size * (0.27 + role.tracking) }
    /// From the top of a line to its baseline: Onest reaches 0.97 of the size
    /// up and 0.305 down, and the rest of the line is shared above and below.
    private var baseline: CGFloat { (role.lineHeight - role.size * 1.275) / 2 + role.size * 0.97 }

    /// Each word at its own width, or as wide as the line if it is longer.
    private func offer(_ word: LayoutSubview, in width: CGFloat) -> ProposedViewSize {
        word.sizeThatFits(.unspecified).width <= width ? .unspecified : ProposedViewSize(width: width, height: nil)
    }

    /// The words of a line and the spaces between them.
    private func length(of row: [Int], _ widths: [CGFloat]) -> CGFloat {
        row.reduce(gap * CGFloat(row.count - 1)) { $0 + widths[$1] }
    }

    /// The numbers of the words in each line.
    private func rows(of widths: [CGFloat], in width: CGFloat) -> [[Int]] {
        func rows(_ width: CGFloat) -> [[Int]] { SentenceLines.rows(of: widths, gap: gap, in: width) }
        guard isCentred else { return rows(width) }
        let line = length(of: Array(widths.indices), widths)
        return rows(EvenLines.width(in: width, ofOneLine: line) { role.lineHeight * CGFloat(rows($0).count) })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let widths = subviews.map { $0.sizeThatFits(offer($0, in: width)).width }
        let rows = rows(of: widths, in: width)
        let longest = rows.map { length(of: $0, widths) }.max() ?? 0
        return CGSize(width: longest, height: role.lineHeight * CGFloat(rows.count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(offer($0, in: bounds.width)).width }
        var y = bounds.minY + baseline
        for row in rows(of: widths, in: bounds.width) {
            var x = bounds.minX + (isCentred ? max(0, bounds.width - length(of: row, widths)) / 2 : 0)
            for index in row {
                let size = offer(subviews[index], in: bounds.width)
                let up = subviews[index].dimensions(in: size)[VerticalAlignment.firstTextBaseline]
                subviews[index].place(at: CGPoint(x: x, y: y - up), anchor: .topLeading, proposal: size)
                x += widths[index] + gap
            }
            y += role.lineHeight
        }
    }
}

/// Puts one group a little above the middle of the page, and at its top when it has no room there.
struct AboveTheMiddle: Layout {
    let page: CGFloat
    let top: CGFloat
    let under: CGFloat
    /// It stands as if it were as tall as this.
    var standsAs: CGFloat?
    /// How much of that comes and goes.
    var passing: CGFloat = 0

    private func start(of height: CGFloat) -> CGFloat {
        HomeLayout.start(of: standsAs ?? height, passing: passing, in: page, top: top, under: under)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let group = subviews.first else { return .zero }
        let size = group.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: max(page, start(of: size.height) + size.height + under))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let group = subviews.first else { return }
        let offer = ProposedViewSize(width: bounds.width, height: nil)
        let height = group.sizeThatFits(offer).height
        group.place(at: CGPoint(x: bounds.midX, y: bounds.minY + start(of: height)), anchor: .top, proposal: offer)
    }
}

// MARK: - A word that can be changed

/// A word of the sentence with a line under it: a click opens what it can be
/// instead. The word itself is drawn as text, so it stands on the line like the
/// words beside it, and the menu lies over it.
struct SentenceWord<Items: View>: View {
    let value: String
    /// What the word stands for, for a screen reader.
    let name: String
    let role: WindowType.Role
    @ViewBuilder let items: () -> Items
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(verbatim: value)
            .written(role)
            // The name of a microphone can be longer than the sheet is wide.
            .lineLimit(1)
            .truncationMode(.middle)
            .underlined(role, isLit: isEnabled && (isHovered || isFocused))
            .accessibilityHidden(true)
            .overlay {
                Menu(content: items) {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .focused($isFocused)
                .modifier(FocusRing(shape: .rect(cornerRadius: 6), isShown: isFocused))
                .accessibilityLabel(name)
                .accessibilityValue(value)
            }
            .onHover { isHovered = $0 }
    }
}
