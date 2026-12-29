import AppKit
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// What you say and what Ramble writes for it: the names it spells the person's way and the texts
/// it writes for a short phrase, in one list. A click on a row puts it into the two fields.
struct DictionaryPage: View {
    var state: AppState
    @Bindable var window: WindowModel

    /// Put in order when the dictionary or the search changes, not on every
    /// drawing of the page.
    @State private var list = DictionaryList()
    @State private var query = ""
    @State private var fresh: [String] = []
    @State private var removal: DictionaryRemoval?
    /// The row that stands in the fields to be changed.
    @State private var edited: DictionaryList.Row?
    /// What stood in the fields before it, not added yet.
    @State private var parked = DictionaryDraft()
    /// How reading or saving a file went.
    @State private var news: String?
    @Environment(\.accessibilityReduceMotion) private var still

    private static let top = "dictionary-top"

    var body: some View {
        ScrollViewReader { proxy in
            PageScroll(spacing: 24) {
                head.id(Self.top)
                ForEach(problems, id: \.self) { ProblemNote($0) }
                // A dictionary that cannot be read is said already.
                if let news, !problems.contains(news) { ProblemNote(news) }
                DictionaryForm(
                    draft: $window.dictionaryDraft,
                    words: state.replacements.filter { edited?.has($0) != true },
                    texts: state.snippets.filter { edited?.has($0) != true },
                    isOpen: state.isDictionaryEditable || state.areSnippetsEditable,
                    edited: edited,
                    cancelKey: window.key(.cancelAction),
                    save: save,
                    remove: { if let edited { remove(edited, only: nil) } },
                    cancel: stopEditing
                )
                VStack(alignment: .leading, spacing: 12) {
                    if list.hasSearch {
                        WellField(title: L10n.mac("Find a word"), text: $query)
                    }
                    if let removal { takenAway(removal) }
                    content(proxy)
                }
                WhatYouCanSay(state: state)
                DictionaryHabits(state: state)
            }
        }
        .onChange(of: state.replacements, initial: true) { refresh() }
        .onChange(of: state.snippets) { refresh() }
        .onChange(of: query) { refresh() }
        // The fields keep what was not added yet, and never half of a change.
        .onDisappear(perform: stopEditing)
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
    private func content(_ proxy: ScrollViewProxy) -> some View {
        if list.total == 0 {
            Text(L10n.mac("Add a name that Ramble gets wrong. Or a shortcut: say “my email”, and Ramble writes your email address."))
                .written(WindowType.lead, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if list.rows.isEmpty {
            Text(L10n.tr("Nothing found")).written(WindowType.text, Bauspiel.Palette.secondary)
        } else {
            SettingsBlock {
                // Hundreds of words: only the rows in sight are made.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list.rows) { row in
                        DictionaryRow(
                            row: row, canEdit: canEdit(row), isEdited: edited?.id == row.id,
                            edit: { edit(row, proxy) }, remove: { part in remove(row, only: part) }
                        )
                    }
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
        .environment(\.pillsLieFlat, true)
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

    private func edit(_ row: DictionaryList.Row, _ proxy: ScrollViewProxy) {
        if edited == nil { parked = window.dictionaryDraft }
        edited = row
        removal = nil
        window.dictionaryDraft = row.draft
        // The fields are at the top, and the row can be far below them.
        withAnimation(still ? nil : Bauspiel.Motion.move) { proxy.scrollTo(Self.top, anchor: .top) }
    }

    private func stopEditing() {
        guard edited != nil else { return }
        edited = nil
        window.dictionaryDraft = parked
        parked = DictionaryDraft()
    }

    private func refresh() {
        list = DictionaryList(words: state.replacements, texts: state.snippets, fresh: fresh, query: query)
    }

    /// What went wrong, or nil.
    private func save(_ draft: DictionaryDraft) -> String? {
        let saved = if let edited {
            state.changeInDictionary(edited, to: draft)
        } else {
            state.addToDictionary(draft)
        }
        guard let id = saved else {
            return state.lastNotice?.message ?? L10n.tr("Dictionary can't be edited")
        }
        if edited == nil { window.dictionaryDraft = DictionaryDraft() } else { stopEditing() }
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
        stopEditing()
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

/// "You say" → "Ramble writes". Return saves from either field.
private struct DictionaryForm: View {
    @Binding var draft: DictionaryDraft
    /// What the dictionary has besides the row that is being changed.
    let words: [DictionaryReplacement]
    let texts: [VoiceSnippet]
    let isOpen: Bool
    /// Without a row to change, what stands here is added.
    let edited: DictionaryList.Row?
    let cancelKey: KeyboardShortcut?
    /// Returns what went wrong.
    let save: (DictionaryDraft) -> String?
    let remove: () -> Void
    let cancel: () -> Void

    enum Field: Hashable { case said, written }

    /// The button was pressed: only then is a missing field worth a sentence.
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
                if edited == nil {
                    Button(L10n.tr("Add"), action: submit)
                        .buttonStyle(.pill(advice.canAdd ? .ink : .soft, height: WindowSize.pillLarge))
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            if let edited {
                FlowRow {
                    Button(L10n.tr("Save"), action: submit)
                        .buttonStyle(.pill(advice.canAdd && draft != edited.draft ? .ink : .soft))
                    Button(L10n.tr("Remove"), action: remove).buttonStyle(.pill)
                    Button(L10n.tr("Cancel"), action: cancel)
                        .buttonStyle(.pill(.quiet))
                        .keyboardShortcut(cancelKey)
                }
                .padding(.top, 4)
            }
            if let sentence = problem ?? hint(advice) {
                Text(sentence)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // One line with the fields, and flat as they are.
        .environment(\.pillsLieFlat, true)
        .disabled(!isOpen)
        .onChange(of: draft) {
            isAsked = false
            problem = nil
        }
        .onChange(of: edited?.id) { _, id in if id != nil { focus = .written } }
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
        if let edited, draft == edited.draft { return cancel() }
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
        if let failure = save(draft) {
            problem = failure
            announce(failure)
            return
        }
        // Ready for the next one.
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
            .padding(.horizontal, DictionaryColumns.inset)
            .padding(.vertical, 12)
            .frame(minHeight: WindowSize.field)
            .background(Bauspiel.Palette.well, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
            .modifier(ContrastEdge(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous)))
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

/// One word or text of the person. A click puts it into the fields.
private struct DictionaryRow: View {
    let row: DictionaryList.Row
    let canEdit: Bool
    let isEdited: Bool
    let edit: () -> Void
    /// One way the word is said, or the whole row.
    let remove: (UUID?) -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: edit) { words }
            .buttonStyle(.plain)
            .disabled(!canEdit)
            .background { RowGlow(isShown: isEdited || isHovered && canEdit, isStrong: isEdited) }
            .overlay(alignment: .bottom) { Hairline().padding(.horizontal, DictionaryColumns.inset) }
            .focused($isFocused)
            .modifier(FocusRing(shape: RowGlow.ring, isShown: isFocused))
            .onHover { isHovered = $0 }
            .contextMenu { if canEdit { choices } }
            .accessibilityLabel(row.said.joined(separator: ", "))
            .accessibilityValue(row.written)
            .accessibilityAddTraits(isEdited ? .isSelected : [])
            .accessibilityActions { if canEdit { choices } }
    }

    private var words: some View {
        DictionaryColumns {
            Text(verbatim: row.said.joined(separator: ", "))
                .written(WindowType.text, Bauspiel.Palette.secondary)
                .lineLimit(2)
                .padding(.leading, DictionaryColumns.inset)
            ToolIcon(symbol: "arrow.right", size: 16)
                .foregroundStyle(Bauspiel.Palette.caption)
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
            .padding(.leading, DictionaryColumns.inset)
            Color.clear.frame(width: DictionaryColumns.inset, height: 0)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(.rect)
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
    /// From the edge of a field, and of the block of rows, to its words.
    static let inset: CGFloat = 16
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

    /// Add is wider than the end of a row, so the columns do not ask about it.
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

/// One quiet row that opens what everybody can say. These are not the person's own words, and
/// they do not look like them.
private struct WhatYouCanSay: View {
    var state: AppState
    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        SettingsBlock {
            DoorRow(
                title: L10n.mac("What you can say"), hint: L10n.mac("New lines, lists and taking something back"),
                isOpen: isOpen
            ) {
                withAnimation(still ? nil : Bauspiel.Motion.move) { isOpen.toggle() }
            }
            if isOpen { sentences.transition(.opacity) }
        }
    }

    private var sentences: some View {
        VStack(alignment: .leading, spacing: 16) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 12) {
                line(L10n.tr("“Scratch that”"), L10n.mac("Deletes what you just said"))
                line(L10n.tr("“New line”"), L10n.mac("Starts a new line"))
                line(L10n.tr("“New paragraph”"), L10n.mac("Starts a new paragraph"))
                line(L10n.tr("“Bullet point”"), L10n.mac("Adds a bullet point"))
                line(L10n.tr("“Send it”"), L10n.mac("Presses Return, in the apps you choose"))
                ForEach(MainSwitch.allCases.filter { state.has($0) }) { one in
                    line(quoted(one.saying(turnsOn: true)), one.howToTurnOff())
                }
            }
            Text(L10n.tr("These work when you speak English or Russian. So does leaving out “um” and repeated words."))
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DictionaryColumns.inset)
    }

    private func line(_ said: String, _ done: String) -> some View {
        GridRow {
            Text(verbatim: said).written(WindowType.text).fixedSize()
            Text(verbatim: done)
                .written(WindowType.text, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func quoted(_ words: String) -> String {
        let locale = L10n.shared.language.locale
        return (locale.quotationBeginDelimiter ?? "“") + words + (locale.quotationEndDelimiter ?? "”")
    }
}

// MARK: - What Ramble learns by itself

private struct DictionaryHabits: View {
    var state: AppState

    var body: some View {
        SettingsBlock {
            Group {
                SwitchRow(title: L10n.mac("Learn from the words I correct"), isOn: state.binding(\.learnFromEdits))
                SwitchRow(
                    title: L10n.mac("Read the text where I dictate, to spell names right"),
                    hint: L10n.tr("Off unless you turn it on. Ramble reads only the text field you are dictating into, and only on this Mac."),
                    isOn: state.binding(\.useFieldContext)
                )
            }
            .padding(.horizontal, DictionaryColumns.inset)
        }
    }
}
