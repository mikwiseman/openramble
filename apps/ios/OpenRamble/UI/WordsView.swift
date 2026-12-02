import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// The person's own words and voice snippets: names the model should spell your
/// way, and short spoken triggers that expand into links, addresses, or templates.
///
/// Kept in the Mac's dictionary file format so both words and snippets move
/// cleanly between Mac and iPhone via AirDrop or Files.
struct WordsView: View {
    @Environment(WordBook.self) private var book
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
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
            case .words: "Words"
            case .snippets: "Snippets"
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tab == .words ? "Your words" : "Voice snippets")
                        .font(Theme.display)
                        .tracking(-0.6)
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        tab == .words
                            ? "Teach OpenRamble a name or a term once. It listens for it, and writes it your way in every take."
                            : "Say a short trigger phrase such as “my calendar” to expand it into a link, e-mail, or template."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)

                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if tab == .words {
                    wordsEditorCard
                } else {
                    snippetsEditorCard
                }

                if let failure = message ?? book.failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }

                if tab == .words {
                    wordsListCard
                } else {
                    snippetsListCard
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Add from a File", systemImage: "square.and.arrow.down") { choosesFile = true }
                    if let file = try? book.exported(), !book.entries.isEmpty || !book.snippets.isEmpty {
                        ShareLink(
                            item: WordsFile(data: file),
                            preview: SharePreview("OpenRamble Dictionary")
                        ) {
                            Label("Share as a File", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.json]) { result in
            guard case let .success(url) = result else { return }
            read(url)
        }
        .userActivity(
            DictionarySyncLink.handoffActivityType,
            isActive: !book.entries.isEmpty || !book.snippets.isEmpty
        ) { activity in
            activity.title = "OpenRamble Dictionary"
            activity.isEligibleForHandoff = true
            if let payload = try? DictionarySyncLink.handoffPayload(book.entries, snippets: book.snippets) {
                activity.userInfo = ["bundle": payload]
            }
        }
        .animation(.smooth(duration: 0.3), value: book.entries)
        .animation(.smooth(duration: 0.3), value: book.snippets)
    }

    private var wordsEditorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("A word, written your way", text: $written)
                .font(Theme.words)
                .focused($focus, equals: .written)
                .submitLabel(.next)
                .autocorrectionDisabled()
                .onSubmit { focus = .spoken }

            Divider()

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                TextField("Heard as (if it comes out differently)", text: $spoken)
                    .font(.subheadline)
                    .focused($focus, equals: .spoken)
                    .submitLabel(.done)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit(addWord)
                Button("Add", action: addWord)
                    .font(.subheadline.weight(.semibold))
                    .disabled(written.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
            }
        }
    }

    private var snippetsEditorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("When I say (e.g. my calendar)", text: $trigger)
                .font(Theme.words)
                .focused($focus, equals: .trigger)
                .submitLabel(.next)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { focus = .expansion }

            Divider()

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                TextField("Insert exact text or link", text: $expansion, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .focused($focus, equals: .expansion)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Add", action: addSnippet)
                    .font(.subheadline.weight(.semibold))
                    .disabled(trigger.trimmingCharacters(in: .whitespaces).isEmpty || expansion.isEmpty)
            }
        }
        .padding(16)
        .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
            }
        }
    }

    @ViewBuilder
    private var wordsListCard: some View {
        if !book.entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                let reversed = Array(book.entries.reversed())
                ForEach(Array(reversed.enumerated()), id: \.element.id) { index, entry in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.written)
                                .font(Theme.words)
                            if entry.spoken.compare(entry.written, options: .caseInsensitive) != .orderedSame {
                                Text("heard as “\(entry.spoken)”")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            book.remove(entry.id)
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(entry.written)")
                    }
                    .padding(.vertical, 12)
                    .padding(.leading, 16)
                    .padding(.trailing, 6)

                    if index + 1 < reversed.count {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                }
            }
        }
    }

    @ViewBuilder
    private var snippetsListCard: some View {
        if !book.snippets.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                let reversed = Array(book.snippets.reversed())
                ForEach(Array(reversed.enumerated()), id: \.element.id) { index, snippet in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("“\(snippet.trigger)”")
                                .font(.subheadline.weight(.semibold))
                            Text(snippet.expansion)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        Spacer()
                        Button {
                            book.removeSnippet(snippet.id)
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(snippet.trigger)")
                    }
                    .padding(.vertical, 12)
                    .padding(.leading, 16)
                    .padding(.trailing, 6)

                    if index + 1 < reversed.count {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                }
            }
        }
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
        case (0, 0): "Every entry in that file is already here."
        case (_, 0): added == 1 ? "1 entry added." : "\(added) entries added."
        case (0, _): updated == 1 ? "1 entry changed." : "\(updated) entries changed."
        default: "\(added) added, \(updated) changed."
        }
    }
}

/// The dictionary and snippets as a file another OpenRamble can open.
struct WordsFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
            .suggestedFileName("OpenRamble Dictionary.json")
    }
}
