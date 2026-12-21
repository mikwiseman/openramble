import DictationCore
import SwiftUI

/// Wraps clickable word tokens cleanly across lines while preserving paragraph breaks.
struct WordFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                widest = max(widest, x - horizontalSpacing)
                x = 0
                y += lineHeight + verticalSpacing
                lineHeight = 0
            }
            x += size.width + horizontalSpacing
            lineHeight = max(lineHeight, size.height)
        }
        widest = max(widest, max(0, x - horizontalSpacing))
        return CGSize(width: maxWidth.isFinite ? max(widest, maxWidth) : widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + verticalSpacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(size)
            )
            x += size.width + horizontalSpacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// Interactive transcript block: clicking any word plays its ~0.6s padded audio
/// slice and opens an inline Bauspiel popover to fix spelling and teach the dictionary.
struct ClickableWordText: View {
    let text: String
    let role: Bauspiel.Typography.Role
    var occurrenceSource: String?
    var hasAudio: Bool
    let onPlaySlice: (Int) -> Void
    let onCommit: (_ wordIndex: Int, _ spoken: String, _ written: String, _ replaceAll: Bool) -> Void

    @State private var hoveredIndex: Int?
    @State private var activeIndex: Int?
    @State private var draftWritten = ""
    @State private var replaceAll = false
    @FocusState private var isFieldFocused: Bool

    private var lines: [(id: Int, tokens: [WordFix.Token])] {
        let allTokens = WordFix.tokens(in: text)
        let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var cursor = 0
        return rawLines.enumerated().map { lineIdx, rawLine in
            let count = rawLine.split(whereSeparator: \.isWhitespace).count
            let end = min(allTokens.count, cursor + count)
            let slice = Array(allTokens[cursor..<end])
            cursor = end
            return (lineIdx, slice)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines, id: \.id) { line in
                if line.tokens.isEmpty {
                    Color.clear.frame(height: 8)
                } else {
                    WordFlowLayout(horizontalSpacing: 5, verticalSpacing: 3) {
                        ForEach(line.tokens) { token in
                            wordButton(token)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func wordButton(_ token: WordFix.Token) -> some View {
        let isHovered = hoveredIndex == token.index
        let isSelected = activeIndex == token.index
        let split = WordFix.stripPunctuation(token.text)
        let spoken = split.core.isEmpty ? token.text : split.core
        let totalOccurrences = WordFix.occurrenceCount(of: spoken, in: occurrenceSource ?? text)

        return Button {
            onPlaySlice(token.index)
            draftWritten = spoken
            replaceAll = totalOccurrences > 1
            activeIndex = token.index
            isFieldFocused = true
        } label: {
            Text(token.text)
                .bauspiel(role)
                .foregroundStyle(Bauspiel.Palette.ink)
                .padding(.horizontal, 2)
                .padding(.vertical, 0.5)
                .background(
                    isSelected
                        ? Bauspiel.Palette.soft3
                        : (isHovered ? Bauspiel.Palette.soft2 : .clear),
                    in: RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredIndex = hovering ? token.index : (hoveredIndex == token.index ? nil : hoveredIndex)
        }
        .help(hasAudio ? L10n.tr("Click to hear and fix this word") : L10n.tr("Click to fix this word"))
        .popover(isPresented: Binding(
            get: { activeIndex == token.index },
            set: { if !$0 && activeIndex == token.index { activeIndex = nil } }
        ), arrowEdge: .bottom) {
            popoverContent(
                wordIndex: token.index,
                spoken: spoken,
                occurrenceCount: totalOccurrences
            )
        }
    }

    private func popoverContent(wordIndex: Int, spoken: String, occurrenceCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if hasAudio {
                    Button {
                        onPlaySlice(wordIndex)
                    } label: {
                        ToolIcon(symbol: "play.fill", size: 12)
                    }
                    .buttonStyle(IconBlockButtonStyle())
                    .help(L10n.tr("Replay word clip"))
                    .accessibilityLabel(L10n.tr("Replay word clip"))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("Fix word"))
                        .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text(L10n.tr("Heard as “%@”", spoken))
                        .font(.small)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            TextField(L10n.tr("Preferred spelling"), text: $draftWritten)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit { commit(wordIndex: wordIndex, spoken: spoken) }

            if occurrenceCount > 1 {
                Toggle(
                    L10n.tr("Rewrite all %@ matches", String(occurrenceCount)),
                    isOn: $replaceAll
                )
                .toggleStyle(BlockSwitchStyle(showsLabel: true))
                .font(.small)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.tr("Cancel")) {
                    activeIndex = nil
                }
                .buttonStyle(QuietButtonStyle())

                Button(L10n.tr("Save & fix")) {
                    commit(wordIndex: wordIndex, spoken: spoken)
                }
                .buttonStyle(InkButtonStyle())
                .disabled(draftWritten.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 268)
        .tint(Bauspiel.Palette.ink)
    }

    private func commit(wordIndex: Int, spoken: String) {
        let trimmed = draftWritten.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onCommit(wordIndex, spoken, trimmed, replaceAll)
        activeIndex = nil
    }
}
