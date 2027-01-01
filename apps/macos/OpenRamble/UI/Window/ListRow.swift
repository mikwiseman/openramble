import CoreText
import DictationCore
import SwiftUI

/// One thing that was said: a line of it, or the name of a recording, and under
/// it when, how, and where it went.
struct ListRow: View {
    /// From the edge of a table cell to the words, which stand 24 points from
    /// the edge of the window.
    static let inset: CGFloat = 8
    /// The words of a row have this much room.
    static let width = WindowShape.listWidth - 48

    let item: LibraryItem
    /// Where a search found its words.
    var passage: RecallPassage?
    var saysSeconds = false
    var state: AppState
    let window: WindowModel
    let player: RecordingPlayer
    let list: ListModel

    var body: some View {
        // One container round everything: a row that is always one view lets
        // the table count its rows without making them.
        VStack(alignment: .leading, spacing: RowFrame.gap) {
            switch item {
            case let .dictation(entry): dictation(entry)
            case let .recording(recording): self.recording(recording)
            }
        }
    }

    // MARK: - A dictation

    private func dictation(_ entry: HistoryEntry) -> some View {
        let words = RowWords(entry, passage: passage, isCovered: state.coverHistoryText)
        return VStack(alignment: .leading, spacing: RowFrame.gap) {
            if let marks = words.marks {
                MarkedWords(passage: marks).modifier(RowGrey(id: entry.id, window: window))
            } else {
                RowHead(words: words, covered: entry.text, id: entry.id, window: window)
            }
            RowFoot(words: words).modifier(RowGrey(id: entry.id, window: window))
        }
        .modifier(RowFrame(id: entry.id, date: entry.date, list: list))
        .contextMenu {
            Button {
                state.copyHistoryEntry(entry)
            } label: {
                MenuLabel(L10n.tr("Copy"), symbol: "doc.on.doc")
            }
            .disabled(entry.text.isEmpty)
            Button {
                state.setHistoryEntryKept(!entry.isKept, for: entry)
            } label: {
                MenuLabel(entry.isKept ? L10n.tr("Unpin") : L10n.tr("Pin"), symbol: "tray")
            }
            Divider()
            Button(role: .destructive) {
                window.delete([entry.id], in: state, player: player)
            } label: {
                MenuLabel(L10n.tr("Delete"), symbol: "trash")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.spokenName)
        .accessibilityValue(words.spokenValue)
    }

    // MARK: - A recording

    private func recording(_ recording: MeetingRecordingMetadata) -> some View {
        let importLine = importLine(for: recording.id)
        let words = RowWords(
            recording, passage: passage, isCovered: state.coverHistoryText,
            saysSeconds: saysSeconds, importLine: importLine
        )
        let isNaming = list.naming == recording.id
        return VStack(alignment: .leading, spacing: RowFrame.gap) {
            if isNaming {
                // Named again at once, it is another field and takes the caret.
                NameField(recording: recording, state: state, list: list, turn: list.turn).id(list.turn)
            } else {
                RowHead(words: words, covered: recording.title ?? "", id: recording.id, window: window)
            }
            if let marks = words.marks { MarkedWords(passage: marks).modifier(RowGrey(id: recording.id, window: window)) }
            if let importLine {
                Text(importLine)
                    .bauspiel(WindowType.tiny)
                    .modifier(RowGrey(id: recording.id, window: window))
                    .fixedSize(horizontal: false, vertical: true)
                if state.importActivity.transcribing == recording.id {
                    BlockProgress(fraction: state.importActivity.fraction)
                }
            } else {
                RowFoot(words: words).modifier(RowGrey(id: recording.id, window: window))
            }
            if let warning = words.warning { RowWarning(text: warning).modifier(RowGrey(id: recording.id, window: window)) }
        }
        // No gesture on a row, not even a simultaneous one for a double click:
        // before macOS 27 it takes the ordinary click from the list, and the
        // recording stays shut.
        .modifier(RowFrame(id: recording.id, date: recording.startedAt, list: list))
        .contextMenu {
            Button {
                list.beginNaming(recording, in: state)
            } label: {
                MenuLabel(L10n.tr("Rename…"), symbol: "pencil")
            }
            Divider()
            Button(role: .destructive) {
                window.delete([recording.id], in: state, player: player)
            } label: {
                MenuLabel(L10n.tr("Move to Trash"), symbol: "trash")
            }
        }
        .accessibilityElement(children: isNaming ? .contain : .ignore)
        .accessibilityLabel(words.spokenName)
        .accessibilityValue(words.spokenValue)
        .accessibilityAction(named: L10n.tr("Rename")) { list.beginNaming(recording, in: state) }
    }

    /// What an imported file says while its words are still coming.
    private func importLine(for id: UUID) -> String? {
        let activity = state.importActivity
        guard !activity.isIdle else { return nil }
        return RecordingsPlaceholder.importLine(for: id, activity: activity, isDictating: state.dictationState != .idle)
    }
}

// MARK: - The parts of a row

/// The room round the words, and what the whole row answers to.
private struct RowFrame: ViewModifier {
    /// Between the two lines of a row.
    static let gap: CGFloat = 2
    /// Above and below them. The table adds its own to this, and a row is 52 points high.
    static let room: CGFloat = 4

    let id: UUID
    let date: Date
    let list: ListModel

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Self.room)
            .padding(.horizontal, ListRow.inset)
            .contentShape(.rect)
            .onHover { isOver in
                if isOver { list.hovered = id } else if list.hovered == id { list.hovered = nil }
            }
            .help(date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: L10n.shared.language.locale)))
    }
}

/// The grey of everything small in a row. The block under the chosen one takes some of the light
/// behind it, so there it is a step stronger. It looks by itself, as `RowGround` does.
private struct RowGrey: ViewModifier {
    let id: UUID
    let window: WindowModel

    func body(content: Content) -> some View {
        content.foregroundStyle(Self.ink(isChosen: window.page.chosen.contains(id)))
    }

    static func ink(isChosen: Bool) -> Color { isChosen ? Bauspiel.Palette.ink3 : Bauspiel.Palette.secondary }
}

/// The first line. Covered, it is a bar about as long as the words.
private struct RowHead: View {
    let words: RowWords
    /// What the bar stands for.
    let covered: String
    let id: UUID
    let window: WindowModel
    @Environment(\.inkOfTheList) private var inkOfTheList

    /// The name of the chosen row doesn't step back, or it would be paler than its own time.
    private var ink: Color {
        let isChosen = window.page.chosen.contains(id)
        if words.isHeadQuiet { return RowGrey.ink(isChosen: isChosen) }
        return isChosen ? Bauspiel.Palette.ink : inkOfTheList
    }

    var body: some View {
        if let head = words.head {
            Text(WholeWords.of(head, in: ListRow.width))
                .written(WindowType.row, ink)
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            // As high as a line of words, so nothing moves when they are covered.
            Text(verbatim: " ")
                .written(WindowType.row)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Bauspiel.Palette.wellHi)
                        .frame(width: ListRow.width * ListIndex.coveredShare(of: covered), height: 8)
                }
                .accessibilityHidden(true)
        }
    }
}

/// A line that is too long ends after a whole word. The Mac would end it in the middle of one.
@MainActor
enum WholeWords {
    private static let font = OnestCascade.ctFont(Bauspiel.Typography.textFace, size: WindowType.row.size)

    static func of(_ line: String, in width: CGFloat) -> String {
        // No row holds as many letters as these.
        let head = String(line.prefix(90)), words = laid(head)
        guard self.width(of: words) > width else { return line }
        let room = Double(width - self.width(of: laid("…")))
        let count = CTTypesetterSuggestLineBreak(CTTypesetterCreateWithAttributedString(words as CFAttributedString), 0, room)
        let start = (head as NSString).substring(to: count)
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ",.;:–—-")))
        return start.isEmpty ? line : start + "…"
    }

    private static func laid(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    }

    private static func width(of text: NSAttributedString) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text as CFAttributedString), nil, nil, nil))
    }
}

/// The second line: when it was, and the app or the length.
private struct RowFoot: View {
    static let height: CGFloat = 16

    let words: RowWords

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Text(words.time)
                .fixedSize()
            HStack(spacing: 4) {
                if let symbol = words.placeSymbol { ToolIcon(symbol: symbol, size: 14) }
                Text(words.place ?? "")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            // Keep the length whole. A long app name can give way.
            .fixedSize(horizontal: words.placeSymbol != nil, vertical: false)
            .padding(.leading, 8)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .bauspiel(WindowType.tiny)
        .frame(height: Self.height)
    }
}

/// The recording ended badly, or a side of it was never heard.
private struct RowWarning: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            SignView(sign: .need, size: 12).padding(.top, 2)
            Text(text)
                .bauspiel(WindowType.tiny)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 1)
    }
}

/// The place a search found: its words in ink on a soft ground, and those round them paler. A
/// recording says when they were said, because it opens there.
private struct MarkedWords: View {
    let passage: RecallPassage

    private var words: AttributedString {
        var line = AttributedString()
        var cursor = passage.text.startIndex
        for match in passage.matches {
            line += AttributedString(passage.text[cursor..<match.lowerBound])
            var word = AttributedString(passage.text[match])
            word.font = WindowType.row.font(weight: .medium)
            word.foregroundColor = Bauspiel.Palette.ink
            word.backgroundColor = Bauspiel.Palette.wellHi
            line += word
            cursor = match.upperBound
        }
        return line + AttributedString(passage.text[cursor...])
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let start = passage.startSeconds {
                Text(RecordingTime.clock(start))
                    .bauspiel(WindowType.tiny)
                    .fixedSize()
            }
            Text(words)
                .bauspiel(WindowType.row)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The name of a recording, written where it stands.
private struct NameField: View {
    let recording: MeetingRecordingMetadata
    var state: AppState
    @Bindable var list: ListModel
    let turn: Int
    @FocusState private var isFocused: Bool

    var body: some View {
        let title = L10n.tr("Recording name")
        TextField(
            title, text: $list.name,
            prompt: Text(RecordingTime.moment(recording.startedAt)).foregroundStyle(Bauspiel.Palette.secondary)
        )
        .textFieldStyle(.plain)
        .written(WindowType.row)
        .modifier(PaleHint(isEmpty: list.name.isEmpty))
        .focused($isFocused)
        .onSubmit { finish() }
        .onExitCommand { list.cancelNaming() }
        // A click anywhere else keeps the name, as in the Finder.
        .onChange(of: isFocused) { _, isWriting in if !isWriting { finish() } }
        // So does folding the list away, or turning to another tab.
        .onDisappear(perform: finish)
        .accessibilityLabel(title)
        // A field takes the caret only once it is in the window.
        .onAppear { DispatchQueue.main.async { isFocused = true } }
    }

    private func finish() { list.finishNaming(turn, in: state) }
}

// MARK: - The running recording

/// The recording that runs now, and since when. How long it runs already is on
/// the Record button right under the list.
struct LiveRow: View {
    var state: AppState
    let window: WindowModel
    let id: UUID
    let started: Date
    @Environment(\.inkOfTheList) private var ink

    var body: some View {
        let isPaused = state.meetingState == .paused
        let title = state.meetingState == .stopping
            ? L10n.tr("Saving")
            : isPaused ? L10n.tr("Paused") : L10n.tr("Recording")
        VStack(alignment: .leading, spacing: RowFrame.gap) {
            HStack(spacing: 8) {
                LiveDot(isOn: state.meetingState == .recording, size: 8)
                Text(title).written(WindowType.row, window.page.chosen.contains(id) ? Bauspiel.Palette.ink : ink).lineLimit(1)
            }
            Text(RowWords.time(of: started))
                .bauspiel(WindowType.tiny)
                .modifier(RowGrey(id: id, window: window))
                .frame(height: RowFoot.height)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, RowFrame.room)
        .padding(.horizontal, ListRow.inset)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPaused ? L10n.tr("Recording, paused") : title)
        .accessibilityValue(RecordingTime.moment(started))
    }
}

/// Red while the microphone is open, and only the ring of it while it is not.
struct LiveDot: View {
    let isOn: Bool
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(isOn ? Bauspiel.Brand.dot : .clear)
            .overlay {
                if !isOn { Circle().strokeBorder(Bauspiel.Palette.caption, lineWidth: size > 10 ? 2 : 1.5) }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - What a search finds beside

/// A setting, or a word of the dictionary: a click goes there.
struct FindRow: View {
    let find: ListFind
    let window: WindowModel
    let list: ListModel
    @FocusState private var isFocused: Bool
    @Environment(\.inkOfTheList) private var ink

    var body: some View {
        Button {
            window.open(find)
            window.putListAway()
        } label: {
            HStack(spacing: 8) {
                Text(find.title)
                    .written(WindowType.button, ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Text(find.place)
                    .written(WindowType.tiny, Bauspiel.Palette.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, ListRow.inset)
            .frame(height: WindowSize.row)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous), isShown: isFocused))
        .onHover { isOver in
            if isOver { list.hoveredFind = find } else if list.hoveredFind == find { list.hoveredFind = nil }
        }
        .accessibilityElement(children: .combine)
    }
}

extension WindowModel {
    func open(_ find: ListFind) {
        switch find {
        case let .setting(setting): openSettings(setting.group, at: setting)
        case .word: go(to: .dictionary)
        }
    }
}

// MARK: - What lies under a row

/// The chosen row lies on a quiet block, the one under the pointer on a fainter one.
struct RowBlock: View {
    let isChosen: Bool
    let isHovered: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: WindowSize.rowRadius, style: .continuous)
        shape
            .fill(isChosen ? Bauspiel.Palette.wellHi : isHovered ? Bauspiel.Palette.well : .clear)
            .overlay {
                if isChosen, contrast == .increased {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
    }
}

/// It looks by itself whether its row is chosen, so an arrow key draws the two
/// rows that change.
struct RowGround: View {
    let id: UUID
    let window: WindowModel
    let list: ListModel

    var body: some View {
        RowBlock(isChosen: window.page.chosen.contains(id), isHovered: list.hovered == id)
            .padding(.horizontal, 12)
            .padding(.vertical, 1.5)
    }
}

struct FindGround: View {
    let find: ListFind
    let list: ListModel

    var body: some View {
        RowBlock(isChosen: false, isHovered: list.hoveredFind == find)
            .padding(.horizontal, 12)
            .padding(.vertical, 1.5)
    }
}
