import AppKit
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// What you say and what Ramble writes for it: the names it spells the
/// person's way and the texts it writes for a short phrase, in one list.
struct DictionaryPage: View {
    var state: AppState
    @Bindable var window: WindowModel

    /// Put in order when the dictionary or the search changes, not on every
    /// drawing of the page.
    @State private var list = DictionaryList()
    @State private var query = ""
    @State private var fresh: [String] = []
    @State private var removal: DictionaryRemoval?
    /// How reading or saving a file went.
    @State private var news: String?

    var body: some View {
        PageScroll(spacing: 24) {
            head
            ForEach(problems, id: \.self) { ProblemNote($0) }
            // A dictionary that cannot be read is said already.
            if let news, !problems.contains(news) { ProblemNote(news) }
            DictionaryForm(
                draft: $window.dictionaryDraft,
                words: state.replacements,
                texts: state.snippets,
                isOpen: state.isDictionaryEditable || state.areSnippetsEditable,
                add: add
            )
            VStack(alignment: .leading, spacing: 12) {
                if list.hasSearch {
                    WellField(title: L10n.mac("Find a word"), text: $query)
                }
                if let removal { takenAway(removal) }
                content
            }
            SpokenCommands()
            DictionaryHabits(state: state)
        }
        .onChange(of: state.replacements, initial: true) { refresh() }
        .onChange(of: state.snippets) { refresh() }
        .onChange(of: query) { refresh() }
    }

    private var head: some View {
        HStack(spacing: 12) {
            PageTitle(L10n.tr("Dictionary"))
            Spacer(minLength: 0)
            MoreMenu(kind: .quiet) {
                Button(L10n.mac("Bring in words from a file…"), action: bringIn)
                    .disabled(!state.isDictionaryEditable)
                Button(L10n.mac("Save the words to a file…"), action: saveToFile)
                    .disabled(state.replacements.isEmpty && state.snippets.isEmpty)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if list.total == 0 {
            Text(L10n.mac("Add a name that Ramble gets wrong. Or a shortcut: say “my email”, and Ramble writes your email address."))
                .written(WindowType.lead, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if list.rows.isEmpty {
            Text(L10n.tr("Nothing found")).written(WindowType.text, Bauspiel.Palette.secondary)
        } else {
            // Hundreds of words: only the rows in sight are made.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(list.rows) { row in
                    DictionaryRow(row: row, canEdit: canEdit(row)) { part in remove(row, only: part) }
                }
            }
        }
    }

    private func takenAway(_ removal: DictionaryRemoval) -> some View {
        HStack(spacing: 12) {
            Text(removedLine(removal))
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .lineLimit(2)
            Button(L10n.mac("Undo")) { undo(removal) }.buttonStyle(.pill)
        }
    }

    private func removedLine(_ removal: DictionaryRemoval) -> String {
        let phrase = removal.words.first?.entry.spoken ?? removal.texts.first?.entry.trigger ?? ""
        return L10n.mac("Removed “%@”.", DictionaryDraft.glimpse(phrase))
    }

    /// Both stores can fail for the same reason, which is said once.
    private var problems: [String] {
        let all = [state.dictionaryProblem?.message, state.snippetsProblem?.message].compactMap { $0 }
        return all.count == 2 && all[0] == all[1] ? [all[0]] : all
    }

    private func canEdit(_ row: DictionaryList.Row) -> Bool {
        switch row.content {
        case .word: state.isDictionaryEditable
        case .text: state.areSnippetsEditable
        }
    }

    // MARK: What is done

    private func refresh() {
        list = DictionaryList(words: state.replacements, texts: state.snippets, fresh: fresh, query: query)
    }

    /// What went wrong, or nil.
    private func add(_ draft: DictionaryDraft) -> String? {
        guard let id = state.addToDictionary(draft) else {
            return state.lastNotice?.message ?? L10n.tr("Dictionary can't be edited")
        }
        fresh.removeAll { $0 == id }
        fresh.insert(id, at: 0)
        removal = nil
        news = nil
        // The row that was just made is in sight.
        query = ""
        refresh()
        return nil
    }

    private func remove(_ row: DictionaryList.Row, only part: UUID?) {
        let taken = DictionaryRemoval(row, only: part, words: state.replacements, texts: state.snippets)
        guard state.removeFromDictionary(taken) else {
            news = state.lastNotice?.message
            return
        }
        news = nil
        removal = taken
        AccessibilityNotification.Announcement(removedLine(taken)).post()
    }

    private func undo(_ taken: DictionaryRemoval) {
        guard state.putBack(taken) else {
            // The way back stays until it has worked.
            news = state.lastNotice?.message
            if let news { AccessibilityNotification.Announcement(news).post() }
            return
        }
        news = nil
        removal = nil
    }

    private func bringIn() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if let data = FileManager.default.contents(atPath: url.path) {
                state.importDictionary(from: data)
            } else {
                state.reportDictionaryFileProblem(L10n.tr("The file couldn't be opened."))
            }
            // Either way the app says how it went.
            tell(state.lastNotice?.message)
        }
    }

    private func saveToFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = L10n.tr("Ramble Dictionary")
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try state.exportedDictionary().write(to: url, options: .atomic)
                news = nil
            } catch {
                state.reportDictionaryFileProblem(
                    L10n.tr("The dictionary couldn't be exported: %@", String(describing: error.localizedDescription))
                )
                tell(state.lastNotice?.message)
            }
        }
    }

    private func tell(_ words: String?) {
        news = words
        removal = nil
        if let words { AccessibilityNotification.Announcement(words).post() }
    }
}

// MARK: - The form

/// "You say" → "Ramble writes". Return adds from either field.
private struct DictionaryForm: View {
    @Binding var draft: DictionaryDraft
    let words: [DictionaryReplacement]
    let texts: [VoiceSnippet]
    let isOpen: Bool
    /// Returns what went wrong.
    let add: (DictionaryDraft) -> String?

    enum Field: Hashable { case said, written }

    /// Add was pressed: only then is a missing field worth a sentence.
    @State private var isAsked = false
    @State private var problem: String?
    @FocusState private var focus: Field?

    var body: some View {
        let advice = draft.advice(words: words, texts: texts)
        VStack(alignment: .leading, spacing: 8) {
            DictionaryColumns(isTop: true) {
                DictionaryField(title: L10n.tr("You say"), text: $draft.said, lines: 1, place: .said, focus: $focus)
                    .onSubmit(submit)
                ToolIcon(symbol: "arrow.right", size: 18)
                    .foregroundStyle(Bauspiel.Palette.caption)
                    .frame(width: DictionaryColumns.arrow, height: WindowSize.field)
                DictionaryField(title: L10n.mac("Ramble writes"), text: $draft.written, lines: 8, place: .written, focus: $focus)
                    .onSubmit(submit)
                Button(L10n.tr("Add"), action: submit)
                    .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
            }
            if let sentence = problem ?? hint(advice) {
                Text(sentence)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(!isOpen)
        .onChange(of: draft) {
            isAsked = false
            problem = nil
        }
    }

    private func hint(_ advice: DictionaryDraft.Advice) -> String? {
        switch advice {
        case .empty: isAsked ? L10n.mac("Write what you say and what Ramble should write for it.") : nil
        case .needsWritten: isAsked ? L10n.mac("What should Ramble write for it?") : nil
        case .needsSaid: isAsked ? L10n.mac("What do you say for it?") : nil
        case .listens: L10n.mac("Ramble will listen for this word and spell it this way.")
        case .isThere: L10n.mac("This is already in the dictionary.")
        case let .changes(from): L10n.mac("Ramble writes “%@” for it now. Add changes that.", DictionaryDraft.glimpse(from))
        case .ready:
            LittleWords.isLittle(draft.cleanSaid)
                ? L10n.mac("Ramble uses this word only where it fits.")
                : nil
        }
    }

    private func submit() {
        let advice = draft.advice(words: words, texts: texts)
        guard advice.canAdd else {
            isAsked = true
            switch advice {
            case .needsWritten: focus = .written
            case .empty, .needsSaid: focus = .said
            case .isThere, .listens, .changes, .ready: break
            }
            announce(hint(advice))
            return
        }
        if let failure = add(draft) {
            problem = failure
            announce(failure)
            return
        }
        // Ready for the next one.
        draft = DictionaryDraft()
        focus = .said
    }

    private func announce(_ words: String?) {
        if let words { AccessibilityNotification.Announcement(words).post() }
    }
}

/// A well like `WellField` that the form can put the caret into, and that
/// grows with a text of several lines. Option-Return starts a new line.
private struct DictionaryField: View {
    let title: String
    @Binding var text: String
    let lines: Int
    let place: DictionaryForm.Field
    let focus: FocusState<DictionaryForm.Field?>.Binding

    var body: some View {
        field
            .textFieldStyle(.plain)
            .written(WindowType.text)
            .modifier(PaleHint(isEmpty: text.isEmpty))
            .focused(focus, equals: place)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: WindowSize.field)
            .background(Bauspiel.Palette.well, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
            .modifier(FocusRing(
                shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous),
                isShown: focus.wrappedValue == place
            ))
            .contentShape(.rect)
            .onTapGesture { focus.wrappedValue = place }
            .accessibilityLabel(title)
    }

    @ViewBuilder
    private var field: some View {
        let prompt: Text = Text(title).foregroundStyle(Bauspiel.Palette.caption)
        if lines > 1 {
            TextField(title, text: $text, prompt: prompt, axis: .vertical).lineLimit(1...lines)
        } else {
            TextField(title, text: $text, prompt: prompt)
        }
    }
}

// MARK: - A row

private struct DictionaryRow: View {
    let row: DictionaryList.Row
    let canEdit: Bool
    /// One way the word is said, or the whole row.
    let remove: (UUID?) -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        DictionaryColumns {
            Text(verbatim: row.said.joined(separator: ", "))
                .written(WindowType.text, Bauspiel.Palette.secondary)
                .lineLimit(2)
                .padding(.leading, 14)
            ToolIcon(symbol: "arrow.right", size: 16)
                .foregroundStyle(Bauspiel.Palette.edge)
                .frame(width: DictionaryColumns.arrow)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: row.written)
                    .written(WindowType.textStrong)
                    .lineLimit(2)
                if row.isTextOnly {
                    Text(L10n.tr("spelling only"))
                        .written(WindowType.small, Bauspiel.Palette.caption)
                        .fixedSize()
                        .help(L10n.tr("Changes only the spelling, not what Ramble hears"))
                }
            }
            .padding(.leading, 14)
            end
        }
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) { Hairline() }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .contextMenu { if canEdit { choices } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.said.joined(separator: ", "))
        .accessibilityValue(row.written)
        .accessibilityActions { if canEdit { choices } }
    }

    /// The button is always there for the keyboard, and seen when the pointer
    /// or the keyboard is on it.
    @ViewBuilder
    private var end: some View {
        if !canEdit {
            Color.clear.frame(width: WindowSize.pill, height: WindowSize.pill)
        } else if row.parts.isEmpty {
            Button { remove(nil) } label: { cross }
                .buttonStyle(.pill(.quiet, round: true))
                .focused($isFocused)
                .help(L10n.tr("Remove"))
        } else {
            Menu { choices } label: { cross }
                .menuStyle(.button)
                .buttonStyle(.pill(.quiet, round: true))
                .menuIndicator(.hidden)
                .fixedSize()
                .focused($isFocused)
                .help(L10n.tr("Remove"))
        }
    }

    private var cross: some View {
        ToolIcon(symbol: "xmark", size: 16)
            .foregroundStyle(isHovered || isFocused ? Bauspiel.Palette.caption : Color.clear)
    }

    @ViewBuilder
    private var choices: some View {
        if row.parts.isEmpty {
            Button(L10n.tr("Remove")) { remove(nil) }
        } else {
            ForEach(row.parts) { part in
                Button(L10n.tr("Remove variant “%@”", part.spoken)) { remove(part.id) }
            }
            Divider()
            Button(L10n.tr("Delete word “%@”", row.written)) { remove(nil) }
        }
    }
}

/// What is said, the arrow, what is written and what ends the line: the form
/// and the rows under it have the same columns.
struct DictionaryColumns: Layout {
    static let arrow: CGFloat = 20
    private static let gap: CGFloat = 12
    /// The written side is wider: it can be a whole address, and what ends the
    /// line stands in it.
    private static let share: CGFloat = 1.4

    /// The form grows downward and keeps its button beside the first line.
    var isTop = false

    private struct Part {
        let x: CGFloat
        let size: CGSize
    }

    /// Add is wider than the cross of a row, so the columns do not ask about it.
    static func widths(in width: CGFloat, end: CGFloat) -> [CGFloat] {
        let free = max(0, width - arrow - gap * 3)
        let said = free / (1 + share)
        return [said, arrow, max(0, free - said - end), end]
    }

    private func arrange(_ subviews: Subviews, in width: CGFloat) -> [Part] {
        guard subviews.count == 4 else { return [] }
        let widths = Self.widths(in: width, end: subviews[3].sizeThatFits(.unspecified).width)
        var parts: [Part] = []
        var x: CGFloat = 0
        for (view, width) in zip(subviews, widths) {
            let height = view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            parts.append(Part(x: x, size: CGSize(width: width, height: height)))
            x += width + Self.gap
        }
        return parts
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let asked = proposal.width ?? 640
        let width = asked.isFinite ? asked : 640
        let height = arrange(subviews, in: width).map(\.size.height).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, part) in zip(subviews, arrange(subviews, in: bounds.width)) {
            let y = isTop ? bounds.minY : bounds.midY - part.size.height / 2
            view.place(at: CGPoint(x: bounds.minX + part.x, y: y), proposal: ProposedViewSize(part.size))
        }
    }
}

// MARK: - What Ramble understands without being taught

/// The commands in the columns of the list, because they are the same thing:
/// something is said and Ramble does something for it.
private struct SpokenCommands: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.tr("Spoken commands"))
                .written(WindowType.textStrong)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.tr("These work when you speak English or Russian. So does leaving out “um” and repeated words."))
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
                .padding(.bottom, 8)
            command(L10n.tr("“Scratch that”"), L10n.mac("Deletes what you just said"))
            command(L10n.tr("“New line”"), L10n.mac("Starts a new line"))
            command(L10n.tr("“New paragraph”"), L10n.mac("Starts a new paragraph"))
            command(L10n.tr("“Bullet point”"), L10n.mac("Adds a bullet point"))
            command(L10n.tr("“Send it”"), L10n.mac("Presses Return, in the apps you choose"))
        }
    }

    private func command(_ said: String, _ done: String) -> some View {
        DictionaryColumns {
            Text(verbatim: said)
                .written(WindowType.text, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 14)
            ToolIcon(symbol: "arrow.right", size: 16)
                .foregroundStyle(Bauspiel.Palette.edge)
                .frame(width: DictionaryColumns.arrow)
            Text(verbatim: done)
                .written(WindowType.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 14)
            Color.clear.frame(width: WindowSize.pill, height: 0)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - What Ramble learns by itself

private struct DictionaryHabits: View {
    var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SwitchRow(title: L10n.mac("Learn from the words I correct"), isOn: state.binding(\.learnFromEdits))
            SwitchRow(
                title: L10n.mac("Read the text where I dictate, to spell names right"),
                isOn: state.binding(\.useFieldContext)
            )
            Text(L10n.tr("Off unless you turn it on. Ramble reads only the text field you are dictating into, and only on this Mac."))
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
    }
}
