import DictationCore
import SwiftUI

/// "Hold [right ⌘] and speak. [MacBook Pro Microphone] hears [only you]."
///
/// What Ramble does, said in two sentences, and the words in ink are the
/// settings it does it with.
struct HomeSentence: View {
    var state: AppState
    let window: WindowModel
    let microphones: Microphones
    @Environment(\.windowShape) private var shape

    var body: some View {
        let role = shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence
        let hold = Sentence(L10n.mac("Hold %@ and speak."))
        let hears = Sentence(L10n.mac("%@ hears %@."))
        let key = HomeWords.key(state.hotkey.shortTitle, isFirst: hold.isFirst(0))
        let microphone = microphones.name ?? L10n.tr("Microphone")
        let who = state.isVoiceLockActive ? L10n.mac("only you") : L10n.mac("everyone")

        VStack(alignment: .leading, spacing: 0) {
            SentenceLine(sentence: hold, role: role, spoken: hold.spoken([state.hotkey.title])) { _ in
                KeyWord(state: state, name: key, role: role)
            }
            SentenceLine(sentence: hears, role: role, spoken: hears.spoken([microphone, who])) { slot in
                if slot == 0 {
                    MicrophoneWord(state: state, microphones: microphones, name: microphone, role: role)
                } else {
                    WhoWord(state: state, window: window, name: who, role: role)
                }
            }
        }
    }
}

/// One sentence: its own words are quiet, and the controls stand among them on
/// the same line of writing.
struct SentenceLine<Control: View>: View {
    let sentence: Sentence
    let role: WindowType.Role
    /// All of it at once, for a screen reader. The controls are read after it.
    let spoken: String
    var ink = Bauspiel.Palette.caption
    @ViewBuilder let control: (Int) -> Control

    var body: some View {
        SentenceLayout(role: role) {
            ForEach(Array(sentence.words.enumerated()), id: \.offset) { _, word in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    ForEach(Array(word.enumerated()), id: \.offset) { _, part in
                        switch part {
                        case let .text(text):
                            Text(verbatim: text)
                                .written(role, ink)
                                .fixedSize()
                                .accessibilityHidden(true)
                        case let .slot(slot):
                            control(slot)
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

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let widths = subviews.map { $0.sizeThatFits(offer($0, in: width)).width }
        let rows = SentenceLines.rows(of: widths, gap: gap, in: width)
        let longest = rows.map { length(of: $0, widths) }.max() ?? 0
        return CGSize(width: longest, height: role.lineHeight * CGFloat(rows.count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(offer($0, in: bounds.width)).width }
        var y = bounds.minY + baseline
        for row in SentenceLines.rows(of: widths, gap: gap, in: bounds.width) {
            var x = bounds.minX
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

/// Which microphone is used. "System default" follows whatever the Mac uses.
private struct MicrophoneWord: View {
    var state: AppState
    let microphones: Microphones
    let name: String
    let role: WindowType.Role

    var body: some View {
        SentenceWord(value: name, name: L10n.tr("Microphone"), role: role) {
            Picker(L10n.tr("Microphone"), selection: state.binding(\.inputDeviceUID)) {
                Text(L10n.tr("System default")).tag(String?.none)
                ForEach(microphones.all) { device in
                    Text(verbatim: device.name).tag(String?.some(device.uid))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        // The other one would be used from the next dictation on, and the
        // sentence says what hears now.
        .disabled(state.dictationState != .idle)
        .help(L10n.tr("Which input to record through. The system default follows whatever your Mac is using."))
    }
}

/// Whose words are written.
private struct WhoWord: View {
    var state: AppState
    let window: WindowModel
    let name: String
    let role: WindowType.Role

    var body: some View {
        SentenceWord(value: name, name: Setting.whoIsHeard.title, role: role) {
            Picker(Setting.whoIsHeard.title, selection: onlyMe) {
                Text(L10n.mac("Only me")).tag(true)
                Text(L10n.mac("Everyone here")).tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(!canTellVoices && !state.voiceLockEnabled)
            Divider()
            Button(L10n.mac("Teach it my voice…")) { window.go(to: .teachVoice) }
                .disabled(!canTellVoices)
        }
        .disabled(state.dictationState != .idle)
        .help(canTellVoices ? "" : L10n.mac("This Mac cannot tell voices apart."))
    }

    private var canTellVoices: Bool { state.isDiarizationModelAvailable }

    /// A voice nobody has taught yet needs the page for it, and so does the
    /// small model that tells voices apart. The page downloads it.
    private var onlyMe: Binding<Bool> {
        Binding(
            get: { state.isVoiceLockActive },
            set: { if state.writeOnlyMe($0) { window.go(to: .teachVoice) } }
        )
    }
}
