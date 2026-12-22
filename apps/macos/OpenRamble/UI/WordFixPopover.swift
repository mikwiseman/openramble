import AppKit
import DictationCore
import NaturalLanguage
import SwiftUI

/// Wraps clickable word tokens cleanly across lines while preserving paragraph breaks.
struct WordFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 2

    /// A piece takes its own width. One wider than the whole line folds into
    /// it instead of pushing everything beside it out of the window.
    private func size(of piece: LayoutSubview, in width: CGFloat) -> CGSize {
        let own = piece.sizeThatFits(.unspecified)
        return own.width > width ? piece.sizeThatFits(ProposedViewSize(width: width, height: nil)) : own
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = size(of: subview, in: maxWidth)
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
            let size = size(of: subview, in: bounds.width)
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

/// One word put right by hand.
struct WordCorrection: Equatable {
    var wordIndex: Int
    var spoken: String
    var written: String
    /// Every place in this text, and not the clicked one alone.
    var replaceAll: Bool
    /// Every later dictation too: the pair goes into the dictionary.
    var always: Bool
}

/// Whether a word is one people write, by the Mac's own spelling dictionaries.
/// They are on the Mac, and nothing is sent anywhere.
@MainActor
enum OrdinaryWord {
    /// The language the text reads as, and the ones the person types in.
    static func languages(of text: String, or known: [String]) -> [String] {
        let read = NLLanguageRecognizer.dominantLanguage(for: text).map(\.rawValue)
        return ([read] + known).compactMap { $0 }
    }

    /// `true` for a word that is right in any of `languages`, and for one
    /// nobody here can judge: unsure must not become a rule.
    static func isOne(_ word: String, in languages: [String]) -> Bool {
        let checker = NSSpellChecker.shared
        let wanted = Set(languages.map { Locale.Language(identifier: $0).languageCode })
        let dictionaries = checker.availableLanguages.filter {
            wanted.contains(Locale.Language(identifier: $0).languageCode)
        }
        guard !dictionaries.isEmpty else { return true }
        return dictionaries.contains { dictionary in
            checker.checkSpelling(
                of: word, startingAt: 0, language: dictionary, wrap: false,
                inSpellDocumentWithTag: 0, wordCount: nil
            ).length == 0
        }
    }
}

/// Interactive transcript block: clicking any word plays its ~0.6s padded audio
/// slice and opens an inline Bauspiel popover to fix its spelling, here or for good.
struct ClickableWordText: View {
    let text: String
    let role: Bauspiel.Typography.Role
    var occurrenceSource: String?
    var hasAudio: Bool
    /// The languages the take may be in, for telling a word from a mishearing.
    var languages: () -> [String] = { [] }
    let onPlaySlice: (Int) -> Void
    let onCommit: (WordCorrection) -> Void

    /// What the popover needs to know about the clicked word. Asked at the
    /// click and not for every word drawn: each answer reads the whole text,
    /// and a long recording has thousands of words.
    private struct Clicked {
        let index: Int
        let occurrenceCount: Int
        let isOrdinary: Bool
    }

    @State private var hoveredIndex: Int?
    @State private var clicked: Clicked?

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
                    WordFlowLayout(horizontalSpacing: 0, verticalSpacing: 3) {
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
        let isSelected = clicked?.index == token.index
        let split = WordFix.stripPunctuation(token.text)
        let spoken = split.core.isEmpty ? token.text : split.core

        return Button {
            onPlaySlice(token.index)
            let whole = occurrenceSource ?? text
            clicked = Clicked(
                index: token.index,
                occurrenceCount: WordFix.occurrenceCount(of: spoken, in: whole),
                isOrdinary: OrdinaryWord.isOne(spoken, in: OrdinaryWord.languages(of: whole, or: languages()))
            )
        } label: {
            // The room on both sides is the space between two words.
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
            get: { clicked?.index == token.index },
            set: { if !$0 && clicked?.index == token.index { clicked = nil } }
        ), arrowEdge: .bottom) {
            WordFixForm(
                spoken: spoken,
                occurrenceCount: clicked?.occurrenceCount ?? 1,
                heardIsOrdinary: clicked?.isOrdinary ?? true,
                onReplay: hasAudio ? { onPlaySlice(token.index) } : nil,
                onCancel: { clicked = nil },
                onSave: { written, replaceAll, always in
                    onCommit(WordCorrection(
                        wordIndex: token.index, spoken: spoken, written: written,
                        replaceAll: replaceAll, always: always
                    ))
                    clicked = nil
                }
            )
        }
    }
}

/// The popover over a clicked word. A view of its own, so typing in it draws
/// it and not the whole transcript.
struct WordFixForm: View {
    let spoken: String
    let occurrenceCount: Int
    let heardIsOrdinary: Bool
    var onReplay: (() -> Void)?
    let onCancel: () -> Void
    let onSave: (_ written: String, _ replaceAll: Bool, _ always: Bool) -> Void

    @State private var written: String
    @State private var replaceAll = false
    /// What the person set, once they touched the switch.
    @State private var alwaysChoice: Bool?
    @FocusState private var isFieldFocused: Bool

    init(
        spoken: String,
        written: String? = nil,
        occurrenceCount: Int,
        heardIsOrdinary: Bool,
        onReplay: (() -> Void)?,
        onCancel: @escaping () -> Void,
        onSave: @escaping (_ written: String, _ replaceAll: Bool, _ always: Bool) -> Void
    ) {
        self.spoken = spoken
        self.occurrenceCount = occurrenceCount
        self.heardIsOrdinary = heardIsOrdinary
        self.onReplay = onReplay
        self.onCancel = onCancel
        self.onSave = onSave
        _written = State(initialValue: written ?? spoken)
    }

    /// Whether the fix also becomes a rule for later dictations. Follows the
    /// spelling as it is typed, until the person decides.
    private var always: Bool {
        alwaysChoice ?? WordFix.teachesByDefault(heard: spoken, written: written, heardIsOrdinary: heardIsOrdinary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let onReplay {
                    Button(action: onReplay) {
                        ToolIcon(symbol: "play.fill", size: 12)
                    }
                    .buttonStyle(IconBlockButtonStyle())
                    .help(L10n.tr("Hear this word"))
                    .accessibilityLabel(L10n.tr("Hear this word"))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("Fix this word"))
                        .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text(L10n.tr("Heard as “%@”", spoken))
                        .font(.small)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            TextField(L10n.tr("Preferred spelling"), text: $written)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit(save)

            choice(L10n.tr("Always write it this way"), Binding(get: { always }, set: { alwaysChoice = $0 }))

            if occurrenceCount > 1 {
                choice(L10n.tr("Fix it everywhere in this text (%@)", String(occurrenceCount)), $replaceAll)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.tr("Cancel"), action: onCancel)
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Button(L10n.tr("Save"), action: save)
                    .buttonStyle(InkButtonStyle())
                    .disabled(cleanWritten.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 268)
        .tint(Bauspiel.Palette.ink)
        .onAppear { isFieldFocused = true }
    }

    private func choice(_ title: String, _ isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.small)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(BlockSwitchStyle())
                .accessibilityLabel(title)
        }
    }

    private var cleanWritten: String {
        written.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        guard !cleanWritten.isEmpty else { return }
        onSave(cleanWritten, replaceAll, always)
    }
}
