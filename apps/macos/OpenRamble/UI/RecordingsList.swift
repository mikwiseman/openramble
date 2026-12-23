import AppKit
import DictationAudio
import DictationCore
import SwiftUI

/// Newest first, grouped by local day. The recording in progress stays pinned
/// above the archive. Dictations lead with their own words; recordings
/// wear a quiet rounded-square type emblem and tabular duration.
struct RecordingsList: View {
    var state: AppState
    @Binding var selection: Set<UUID>
    let days: [LibraryDay]
    /// What comes close to a search, the closest first.
    var similar: [LibraryItem] = []
    /// Where a search found its words, by item.
    var passages: [UUID: RecallPassage] = [:]
    var isTextCovered: Bool = true
    let onRename: (UUID, String?) -> Void
    let onDelete: (Set<UUID>) -> Void
    /// Plays or pauses the chosen item, and says whether there was a sound.
    var onPlay: () -> Bool = { false }
    @FocusState private var isListFocused: Bool
    @State private var keyboard = ListKeyboard()
    @State private var editingID: UUID?
    @State private var draftTitle = ""
    @FocusState private var focusedEditingID: UUID?

    var body: some View {
        List(selection: $selection) {
            if let live = state.liveRecording {
                LiveRecordingRow(state: state)
                    .tag(live.id)
                    .listRowSeparator(.hidden)
                    .selectionBlock(selection.contains(live.id))
            }
            ForEach(days) { day in
                Section {
                    ForEach(day.items) { item in row(item, in: day) }
                } header: {
                    heading(day.title)
                }
            }
            if !similar.isEmpty {
                Section {
                    ForEach(similar) { item in row(item, in: nil) }
                } header: {
                    heading(L10n.tr("Similar"))
                }
            }
        }
        .listStyle(.sidebar)
        .background(TableUnderTheList(keyboard: keyboard))
        // The arrows, Space, Return, Delete and ⌘C work from the first moment.
        .focused($isListFocused)
        .onAppear { isListFocused = true }
        // Held down it is still one press.
        .onKeyPress(keys: [.space], phases: [.down, .repeat]) { press in
            guard editingID == nil else { return .ignored }
            return press.phase == .repeat || onPlay() ? .handled : .ignored
        }
        .onKeyPress(.return) {
            guard editingID == nil else { return .ignored }
            guard selection.count == 1,
                  let id = selection.first,
                  let recording = state.recordings.first(where: { $0.id == id }) else { return .ignored }
            beginRenaming(recording)
            return .handled
        }
        .onDeleteCommand {
            guard editingID == nil else { return }
            onDelete(selection)
        }
        .onChange(of: focusedEditingID) { oldValue, newValue in
            guard let oldValue, newValue == nil, editingID == oldValue else { return }
            guard let recording = state.recordings.first(where: { $0.id == oldValue }) else {
                cancelRenaming()
                return
            }
            commitRenaming(recording)
        }
        .onChange(of: selection) { _, newSelection in
            guard let editingID, newSelection != [editingID],
                  let recording = state.recordings.first(where: { $0.id == editingID }) else { return }
            commitRenaming(recording)
            keyboard.giveToList()
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.small.weight(.semibold))
            .foregroundStyle(Bauspiel.Palette.grey)
            .textCase(nil)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    /// One view for each item, whatever its kind: the list then knows its
    /// length without making every row. A row reads for itself, so an import
    /// that goes on is drawn in its own row.
    private func row(_ item: LibraryItem, in day: LibraryDay?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Apart {
                switch item {
                case let .dictation(entry):
                    DictationRow(
                        entry: entry, isTextCovered: isTextCovered, passage: passages[entry.id],
                        sound: { state.historyAudioURL(for: entry) }
                    )
                case let .recording(recording):
                    recordingRow(recording, showsSeconds: day?.needsSeconds(for: recording) == true)
                }
            }
        }
        .tag(item.id)
        .listRowSeparator(.hidden)
        .selectionBlock(selection.contains(item.id))
        .contextMenu {
            switch item {
            case let .dictation(entry): dictationMenu(entry)
            case let .recording(recording): recordingMenu(recording)
            }
        }
    }

    @ViewBuilder
    private func dictationMenu(_ entry: HistoryEntry) -> some View {
        Button {
            state.copyHistoryEntry(entry)
        } label: {
            MenuLabel(L10n.tr("Copy"), symbol: "doc.on.doc")
        }
        .disabled(entry.text.isEmpty)

        Button {
            state.setHistoryEntryKept(!entry.isKept, for: entry)
        } label: {
            MenuLabel(
                entry.isKept ? L10n.tr("Unpin") : L10n.tr("Pin"),
                symbol: "tray"
            )
        }

        Divider()

        Button(role: .destructive) {
            onDelete([entry.id])
        } label: {
            MenuLabel(L10n.tr("Delete"), symbol: "trash")
        }
    }

    @ViewBuilder
    private func recordingMenu(_ recording: MeetingRecordingMetadata) -> some View {
        Button {
            beginRenaming(recording)
        } label: {
            MenuLabel(L10n.tr("Rename…"), symbol: "pencil")
        }
        Divider()
        Button(role: .destructive) {
            onDelete([recording.id])
        } label: {
            MenuLabel(L10n.tr("Move to Trash"), symbol: "trash")
        }
    }

    private func recordingRow(_ recording: MeetingRecordingMetadata, showsSeconds: Bool) -> some View {
        RecordingRow(
            recording: recording,
            showsSeconds: showsSeconds,
            passage: isTextCovered ? nil : passages[recording.id],
            isEditing: editingID == recording.id,
            editingTitle: $draftTitle,
            focusedEditingID: $focusedEditingID,
            // Return, Escape and another row give the keyboard back to the
            // list. A click elsewhere has chosen already where it goes.
            onCommit: {
                commitRenaming(recording)
                keyboard.giveToList()
            },
            onCancel: {
                cancelRenaming()
                keyboard.giveToList()
            },
            importLine: RecordingsPlaceholder.importLine(
                for: recording.id,
                activity: state.importActivity,
                isDictating: state.dictationState != .idle
            ),
            importFraction: state.importActivity.transcribing == recording.id
                ? state.importActivity.fraction
                : nil
        )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard editingID == nil else { return }
                beginRenaming(recording)
            }
            .accessibilityAction(named: L10n.tr("Rename")) { beginRenaming(recording) }
    }

    private func beginRenaming(_ recording: MeetingRecordingMetadata) {
        if let editingID, editingID != recording.id,
           let previous = state.recordings.first(where: { $0.id == editingID }) {
            commitRenaming(previous)
        }
        selection = [recording.id]
        draftTitle = recording.title ?? ""
        editingID = recording.id
        focusedEditingID = recording.id
    }

    private func commitRenaming(_ recording: MeetingRecordingMetadata) {
        onRename(recording.id, draftTitle)
        editingID = nil
        focusedEditingID = nil
    }

    private func cancelRenaming() {
        editingID = nil
        focusedEditingID = nil
    }
}

extension View {
    /// A selected row is a soft block with the 3 pt ink bar at its leading
    /// edge, whether or not the window is in front.
    func selectionBlock(_ isSelected: Bool) -> some View {
        // Keep 8 pt clear of the selection bar without shifting a row
        // when it is selected. Leading follows the sidebar in Hebrew.
        padding(.leading, 6)
            .listRowBackground(
                isSelected
                    ? SelectionBlock().padding(.horizontal, 10).padding(.vertical, 1)
                    : nil
            )
    }
}

/// The one that is chosen, or is being heard now.
struct SelectionBlock: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        shape
            // The sidebar is darker than the page in light and lighter in
            // dark, nearly as light as the soft block, which would vanish on
            // it. In dark the block steps up one.
            .fill(colorScheme == .dark ? Bauspiel.Palette.soft2 : Bauspiel.Palette.soft)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Bauspiel.Palette.ink)
                    .frame(width: Bauspiel.Line.selectionBar)
                    .padding(.vertical, 10)
                    .padding(.leading, 3)
            }
            .clipShape(shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
    }
}

/// Gives the keyboard to the list. `isListFocused` cannot do that after a
/// rename: the name field is inside the list, so the list counts as focused
/// already, and the keyboard is nowhere once the field is gone. Not a value the
/// list reads: asking draws no row again.
@MainActor
private final class ListKeyboard {
    weak var probe: TableUnderTheList.Probe?

    func giveToList() { probe?.takeKeyboard() }
}

/// The table under the list keeps selecting, by click and by key, and stops
/// painting its own highlight, so the rows can draw the selection block.
///
/// A click on a row takes the keyboard out of the search. macOS leaves it there,
/// and then Space is typed and ⌘C copies nothing.
private struct TableUnderTheList: NSViewRepresentable {
    let keyboard: ListKeyboard

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        keyboard.probe = probe
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private var clicks: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let clicks { NSEvent.removeMonitor(clicks) }
            clicks = nil
            guard window != nil else { return }
            clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                let number = event.windowNumber
                let point = event.locationInWindow
                MainActor.assumeIsolated { self?.click(at: point, inWindow: number) }
                return event
            }
            DispatchQueue.main.async { [weak self] in
                self?.tables.forEach { $0.selectionHighlightStyle = .none }
            }
        }

        /// One turn later, when the name field is gone.
        func takeKeyboard() {
            DispatchQueue.main.async { [weak self] in
                guard let table = self?.tables.first else { return }
                table.window?.makeFirstResponder(table)
            }
        }

        private func click(at point: NSPoint, inWindow number: Int) {
            guard let window, window.windowNumber == number, isSearching(in: window),
                  let table = tables.first,
                  window.contentView?.superview?.hitTest(point)?.isDescendant(of: table) == true else { return }
            let row = table.row(at: table.convert(point, from: nil))
            // The name of a day is a row of the table as well.
            guard row >= 0,
                  table.rowView(atRow: row, makeIfNecessary: false)?.isGroupRowStyle == false else { return }
            // After the click: a double click may have opened a name field.
            DispatchQueue.main.async { [weak self] in
                if self?.isSearching(in: window) == true { window.makeFirstResponder(table) }
            }
        }

        private func isSearching(in window: NSWindow) -> Bool {
            var view = window.firstResponder as? NSView
            while let candidate = view {
                if candidate is NSSearchField { return true }
                view = candidate.superview
            }
            return false
        }

        /// The nearest table: the list this probe sits behind.
        private var tables: [NSTableView] {
            var ancestor = superview
            while let view = ancestor {
                let found = Self.tables(in: view)
                if !found.isEmpty { return found }
                ancestor = view.superview
            }
            return []
        }

        private static func tables(in view: NSView) -> [NSTableView] {
            if let table = view as? NSTableView { return [table] }
            return view.subviews.flatMap(tables(in:))
        }
    }
}

/// The sentence leads. The second line uses only metadata already saved
/// with this take. Older entries can have just a date.
struct DictationRow: View {
    let entry: HistoryEntry
    var isTextCovered: Bool = true
    /// Where a search found its words.
    var passage: RecallPassage?
    /// Asked only by a row that is on the screen: it looks for a file.
    var sound: () -> URL? = { nil }

    private var time: String {
        entry.date.formatted(Date.FormatStyle.dateTime.hour().minute().locale(L10n.shared.language.locale))
    }

    private var appName: String? {
        guard let name = entry.appName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    private var duration: TimeInterval? {
        guard let seconds = entry.durationSeconds, seconds.isFinite, seconds > 0,
              seconds < Double(Int.max) else { return nil }
        return max(1, seconds.rounded())
    }

    private var coveredBarFractions: (CGFloat, CGFloat) {
        let count = max(12, min(90, entry.text.count))
        let first = CGFloat(0.45 + Double(count) / 180.0)
        let second = CGFloat(max(0.24, first * 0.62))
        return (min(0.92, first), min(0.72, second))
    }

    /// When, how long and where to. Over covered words the time leads.
    private var facts: some View {
        HStack(spacing: 5) {
            Text(time)
                .bauspiel(isTextCovered ? Bauspiel.Typography.label : Bauspiel.Typography.meta)
                .foregroundStyle(isTextCovered ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                .fixedSize()
            if let duration {
                Text("·")
                Text(RecordingTime.brief(duration))
                    .fixedSize()
            }
            if entry.isKept {
                ToolIcon(symbol: "tray", size: 12)
            }
            if let appName {
                Text("·")
                Text(appName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
        }
        .bauspiel(Bauspiel.Typography.meta)
        .foregroundStyle(Bauspiel.Palette.grey)
    }

    /// The line stands on the ground of the letters and adds no height. All
    /// lines begin at one edge, and where the name of the app would be cut the
    /// line gives way.
    private func facts(beside sound: URL) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                facts
                Spacer(minLength: 10)
                Color.clear
                    .frame(width: Self.lineWidth, height: 0)
                    .overlay(alignment: .bottomLeading) {
                        LineSignature(id: entry.id, file: sound, height: 14).frame(width: Self.lineWidth).opacity(0.5)
                    }
            }
            facts
        }
    }

    static let lineWidth = 70.0

    private var coveredBars: some View {
        GeometryReader { proxy in
            let bars = coveredBarFractions
            VStack(alignment: .leading, spacing: 5) {
                Capsule()
                    .fill(Bauspiel.Palette.soft3)
                    .frame(width: max(48, proxy.size.width * bars.0), height: 8)
                Capsule()
                    .fill(Bauspiel.Palette.soft3)
                    .frame(width: max(32, proxy.size.width * bars.1), height: 8)
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    var body: some View {
        let sound = sound()
        VStack(alignment: .leading, spacing: 5) {
            if isTextCovered {
                facts
                if let sound { LineSignature(id: entry.id, file: sound, height: 22) } else { coveredBars }
            } else {
                if let passage {
                    FoundWords(passage: passage)
                } else {
                    Text(entry.text.isEmpty ? entry.wordlessTitle : entry.text)
                        .bauspiel(Bauspiel.Typography.body)
                        .foregroundStyle(entry.text.isEmpty ? Bauspiel.Palette.grey : Bauspiel.Palette.ink)
                        .lineLimit(1)
                }
                if let sound { facts(beside: sound) } else { facts }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .help(entry.date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: L10n.shared.language.locale)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("Dictation"))
        .accessibilityValue(accessibilityValue)
    }

    /// The user is browsing History. Give enough of the sentence to tell
    /// adjacent takes apart without reading a long transcript on each move.
    /// When History is covered, never leak the dictated words to VoiceOver.
    var accessibilityValue: String {
        let date = entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.shared.language.locale))
        let words: String = if isTextCovered {
            L10n.tr("Covered dictation")
        } else {
            passage?.text ?? (entry.text.isEmpty ? entry.wordlessTitle : String(entry.text.prefix(120)))
        }
        let length = duration.map { RecordingTime.spoken($0) }
        return [words, date, length, appName, entry.isKept ? L10n.tr("Kept") : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// The lines a search found, its words on ink. A recording says when they
/// were said, because it opens there.
struct FoundWords: View {
    let passage: RecallPassage

    private var words: AttributedString {
        var line = AttributedString()
        var cursor = passage.text.startIndex
        for match in passage.matches {
            line += AttributedString(passage.text[cursor..<match.lowerBound])
            var word = AttributedString(passage.text[match])
            word.foregroundColor = Bauspiel.Palette.onInk
            word.backgroundColor = Bauspiel.Palette.ink
            line += word
            cursor = match.upperBound
        }
        return line + AttributedString(passage.text[cursor...])
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let start = passage.startSeconds {
                Text(RecordingTime.clock(start))
                    .bauspiel(Bauspiel.Typography.meta)
                    .monospacedDigit()
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize()
            }
            Text(words)
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RecordingRow: View {
    let recording: MeetingRecordingMetadata
    var showsSeconds = false
    /// Where a search found its words, and when they were said.
    var passage: RecallPassage?
    var isEditing = false
    var editingTitle: Binding<String>? = nil
    var focusedEditingID: FocusState<UUID?>.Binding? = nil
    var onCommit: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var importLine: String? = nil
    var importFraction: Double? = nil

    private var startTime: String {
        let format = Date.FormatStyle.dateTime.hour().minute().locale(L10n.shared.language.locale)
        return recording.startedAt.formatted(showsSeconds ? format.second() : format)
    }

    private var warning: String? {
        RecordingsPlaceholder.endNote(for: recording.endReason)
            ?? RecordingsPlaceholder.degradedNote(for: recording)
    }

    private var symbol: String {
        if recording.captureKind == .screen { return "rectangle.inset.filled" }
        if recording.isImported { return "waveform" }
        return recording.isMeeting ? "person.2.fill" : "mic.fill"
    }

    private var kind: String { RecordingsPlaceholder.kind(of: recording) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RowDisc(symbol: symbol)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if isEditing, let editingTitle, let focusedEditingID {
                        TextField(
                            L10n.tr("Recording name"),
                            text: editingTitle,
                            prompt: Text(RecordingTime.moment(recording.startedAt))
                        )
                        .textFieldStyle(.plain)
                        .bauspiel(Bauspiel.Typography.label)
                        .focused(focusedEditingID, equals: recording.id)
                        .onSubmit { onCommit?() }
                        .onExitCommand { onCancel?() }
                        .accessibilityLabel(L10n.tr("Recording name"))
                    } else {
                        Text(recording.title ?? kind)
                            .bauspiel(Bauspiel.Typography.label)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(RecordingTime.clock(recording.duration))
                        .font(.small.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize()
                }

                Text(importLine ?? startTime)
                    .font(.small)
                    .monospacedDigit()
                    .foregroundStyle(importLine != nil ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                    .lineLimit(1)

                if let passage, !passage.matches.isEmpty {
                    FoundWords(passage: passage)
                        .padding(.top, 2)
                }

                if let fraction = importFraction {
                    BlockProgress(fraction: fraction)
                        .padding(.top, 2)
                }

                if let warning {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        SignView(sign: .need, size: 12)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                        Text(warning)
                            .font(.small)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .lineLimit(3)
                    }
                    .padding(.top, 1)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .help(recording.startedAt.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: L10n.shared.language.locale)))
        .accessibilityElement(children: isEditing ? .contain : .ignore)
        .accessibilityLabel(RecordingTime.title(of: recording))
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        var parts = [
            kind,
            RecordingTime.spoken(recording.duration),
            recording.startedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.shared.language.locale)),
        ]
        if let importLine { parts.append(importLine) }
        if let passage, !passage.matches.isEmpty { parts.append(passage.text) }
        if let note = RecordingsPlaceholder.endNote(for: recording.endReason) { parts.append(note) }
        if let note = RecordingsPlaceholder.degradedNote(for: recording) { parts.append(note) }
        return parts.joined(separator: ", ")
    }
}

struct LiveRecordingRow: View {
    var state: AppState

    var body: some View {
        HStack(spacing: 9) {
            StateGlyphView(glyph: state.meetingState == .paused ? .silent : .listening, size: 16)

            LabelText(state.meetingState == .paused ? L10n.tr("Paused") : L10n.tr("Recording"))
                .foregroundStyle(Bauspiel.Palette.ink)

            Spacer(minLength: 6)

            Text(RecordingTime.clock(state.liveDuration))
                .bauspiel(Bauspiel.Typography.timer)
                .foregroundStyle(Bauspiel.Palette.ink)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Recording, paused") : L10n.tr("Recording"))
        .accessibilityValue(RecordingTime.spoken(state.liveDuration))
    }
}

/// Both physical audio sources stay legible while browsing an older recording.
struct LiveLevelMeters: View {
    let levels: @MainActor () -> MeetingCapture.Levels
    let isPaused: Bool
    let showsOthers: Bool
    let othersDegraded: Bool
    var youDegraded: Bool = false
    @State private var you = ReedMotion(size: .capsule, seed: 3)
    @State private var others = ReedMotion(size: .capsule, seed: 5)

    var body: some View {
        HStack(spacing: 16) {
            meter(L10n.tr("You"), you, ink: isPaused ? Bauspiel.Palette.ink : Bauspiel.Palette.live, degraded: youDegraded) {
                levels().microphone
            }
            if showsOthers {
                meter(L10n.tr("Others"), others, ink: Bauspiel.Palette.ink, degraded: othersDegraded) { levels().system }
            }
        }
        .accessibilityHidden(true)
    }

    /// Your voice is red; the other side is ink. A side that is not arriving
    /// wears the needs-you sign beside its name, not a colour on its line.
    private func meter(
        _ title: String, _ reeds: ReedMotion, ink: Color, degraded: Bool, peak: @escaping @MainActor () -> Float
    ) -> some View {
        HStack(spacing: 6) {
            if degraded {
                SignView(sign: .need, size: 16)
            }
            LabelText(LabelCase.text(title), role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize()
            ReedsView(motion: reeds, phase: isPaused ? .paused : .listening, ink: ink) { ReedField.loudness(peak: peak()) }
                .frame(width: ReedsView.small.width, height: ReedsView.small.height)
        }
    }
}
