import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// The person's own words and voice snippets: names the model should spell your
/// way, and short spoken triggers that expand into links, addresses, or templates.
///
/// Kept in the Mac's dictionary file format, so both can move as one file.
struct WordsView: View {
    @Environment(WordBook.self) private var book
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab: Tab = .words
    @State private var written = ""
    @State private var spoken = ""
    @State private var trigger = ""
    @State private var expansion = ""
    @State private var choosesFile = false
    @State private var message: String?
    @FocusState private var focus: Field?

    private enum Tab: String, CaseIterable, Identifiable {
        case words
        case snippets
        var id: Self { self }
        var title: String {
            switch self {
            case .words: String(localized: "Words")
            case .snippets: String(localized: "Snippets")
            }
        }
    }

    private enum Field {
        case written
        case spoken
        case trigger
        case expansion
    }

    var body: some View {
        let _ = Drawn.count("dictionary page")
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tab == .words ? "Dictionary" : "Voice snippets")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        tab == .words
                            ? "Save names and terms the way you want them written, or tap any word in a dictation to hear and fix it."
                            : "Say a short trigger phrase such as “my calendar” to expand it into a link, email, or template."
                    )
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Switcher(options: Tab.allCases.map { ($0, $0.title) }, selection: $tab, label: "Section")

                if tab == .words {
                    wordsEditor
                } else {
                    snippetsEditor
                }

                if let failure = message ?? book.failure {
                    Text(failure)
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Views of their own: a letter typed above works out neither.
                if tab == .words {
                    WordsList()
                } else {
                    SnippetsList()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background { NeutralSurface() }
        .announces(message ?? book.failure)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { choosesFile = true } label: {
                        Label { Text("Add from a File") } icon: { Image("il-folder") }
                    }
                    if !book.entries.isEmpty || !book.snippets.isEmpty {
                        ShareLink(
                            item: WordsFile(entries: book.entries, snippets: book.snippets),
                            preview: SharePreview("Ramble dictionary")
                        ) {
                            Label { Text("Share as a File") } icon: { Tool.image("il-share") }
                        }
                    }
                } label: {
                    Label { Text("More") } icon: { Image("il-more") }
                }
            }
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.json]) { result in
            switch result {
            case let .success(url): read(url)
            case let .failure(error): message = error.localizedDescription
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: book.entries)
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: book.snippets)
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: tab)
    }

    private var wordsEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            FieldBlock(focused: focus == .written) {
                TextField(
                    "Preferred spelling", text: $written,
                    prompt: Text("Preferred spelling").foregroundStyle(Bauspiel.Palette.secondary)
                )
                    .focused($focus, equals: .written)
                    .submitLabel(.next)
                    .autocorrectionDisabled()
                    .onSubmit { focus = .spoken }
            }
            FieldBlock(focused: focus == .spoken) {
                TextField(
                    "Heard as (optional)", text: $spoken,
                    prompt: Text("Heard as (optional)").foregroundStyle(Bauspiel.Palette.secondary)
                )
                    .focused($focus, equals: .spoken)
                    .submitLabel(.done)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit(addWord)
            }
            let spelling = written.trimmingCharacters(in: .whitespacesAndNewlines)
            let heard = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            let phrase = heard.isEmpty ? spelling : heard
            let key = phrase.lowercased()
            let current = book.entries.first { $0.spoken.lowercased() == key }
            saveButton(existing: current?.written,
                       unchanged: current?.spoken == phrase && current?.written == spelling,
                       empty: spelling.isEmpty, action: addWord)
        }
        .tint(Bauspiel.Palette.ink)
    }

    private var snippetsEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            FieldBlock(focused: focus == .trigger) {
                TextField(
                    "When I say, for example my calendar", text: $trigger,
                    prompt: Text("When I say, for example my calendar").foregroundStyle(Bauspiel.Palette.secondary)
                )
                    .focused($focus, equals: .trigger)
                    .submitLabel(.next)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { focus = .expansion }
            }
            FieldBlock(focused: focus == .expansion) {
                TextField(
                    "Insert exact text or link", text: $expansion,
                    prompt: Text("Insert exact text or link").foregroundStyle(Bauspiel.Palette.secondary), axis: .vertical
                )
                    .lineLimit(1...4)
                    .focused($focus, equals: .expansion)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.vertical, 11)
            }
            let phrase = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            let current = book.snippets.first { $0.trigger.lowercased() == phrase.lowercased() }
            saveButton(existing: current?.expansion,
                       unchanged: current?.trigger == phrase && current?.expansion == expansion,
                       empty: phrase.isEmpty || expansion.isEmpty, action: addSnippet)
        }
        .tint(Bauspiel.Palette.ink)
    }

    /// DictionaryTransfer updates an existing phrase case-insensitively.
    /// Show its current result before replacing it and explain an exact match.
    @ViewBuilder private func saveButton(
        existing: String?, unchanged: Bool, empty: Bool, action: @escaping () -> Void
    ) -> some View {
        if let existing, !unchanged {
            Text("“\(existing)”")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.secondary)
                .lineLimit(3)
        }
        let title: LocalizedStringKey = unchanged ? "Already saved" : existing == nil ? "Add" : "Update"
        Button(title, action: action)
            .buttonStyle(.ink)
            .disabled(empty || unchanged)
    }

    private func addWord() {
        guard book.add(spoken: spoken, written: written) else { return }
        written = ""
        spoken = ""
        message = nil
        focus = .written
    }

    private func addSnippet() {
        guard book.addSnippet(trigger: trigger, expansion: expansion) else { return }
        trigger = ""
        expansion = ""
        message = nil
        focus = .trigger
    }

    private func read(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let result = try book.merge(file: try LocalFile.read(url))
            message = Self.summary(added: result.added, updated: result.updated)
        } catch {
            message = error.localizedDescription
        }
    }

    static func summary(added: Int, updated: Int) -> String {
        switch (added, updated) {
        case (0, 0): String(localized: "Every entry in that file is already here.")
        case (_, 0): String(localized: "\(added) entries added.")
        case (0, _): String(localized: "\(updated) entries changed.")
        default: String(localized: "\(added) added, \(updated) changed.")
        }
    }
}

/// The words, the newest first. Only the rows on the screen are made.
struct WordsList: View {
    @Environment(WordBook.self) private var book

    var body: some View {
        let groups = Array(DictionaryWordGroup.group(book.entries).reversed())
        if !groups.isEmpty {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(groups) { group in
                    ListRow(
                        remove: "Remove \(group.written)",
                        action: { book.remove(ids: Set(group.entries.map(\.id))) }
                    ) {
                        Text(group.written)
                            .typeset(Bauspiel.Typography.words)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        if !group.variants.isEmpty {
                            let heard = group.variants.map { String(localized: "“\($0.spoken)”") }
                                .joined(separator: ", ")
                            Text("Heard as \(heard)")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

/// The voice snippets, the newest first.
struct SnippetsList: View {
    @Environment(WordBook.self) private var book

    var body: some View {
        if !book.snippets.isEmpty {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(book.snippets.reversed()) { snippet in
                    ListRow(remove: "Remove \(snippet.trigger)", action: { book.removeSnippet(snippet.id) }) {
                        Text("“\(snippet.trigger)”")
                            .typeset(Bauspiel.Typography.label)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        Text(snippet.expansion)
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                            .lineLimit(3)
                    }
                }
            }
        }
    }
}

/// One entry: its words, and a grey cross that removes it.
struct ListRow<Content: View>: View {
    let remove: LocalizedStringKey
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        let _ = Drawn.count("dictionary row")
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: action) {
                Image("ic-close-16")
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(remove)
        }
        .padding(.vertical, 8)
    }
}

/// The dictionary and snippets as a file another OpenRamble can open, written
/// when it is shared and not whenever the page is drawn.
struct WordsFile: Transferable {
    let entries: [DictionaryReplacement]
    let snippets: [VoiceSnippet]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { file in
            try DictionaryTransfer.export(file.entries, snippets: file.snippets)
        }
            .suggestedFileName("Ramble Dictionary.json")
    }
}
