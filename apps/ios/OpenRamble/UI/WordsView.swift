import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// The person's own words: a name, a product, a term the model does not know.
///
/// One line adds a word. "Heard as" is only for a word the model keeps
/// writing some other way. The list is the Mac's dictionary in the Mac's file
/// format, so it moves between the two as a file: share it from here, or open
/// the file the Mac exported.
struct WordsView: View {
    @Environment(WordBook.self) private var book
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var written = ""
    @State private var spoken = ""
    @State private var choosesFile = false
    @State private var message: String?
    @FocusState private var focus: Field?

    private enum Field {
        case written
        case spoken
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your words")
                        .font(Theme.display)
                        .tracking(-0.6)
                        .accessibilityAddTraits(.isHeader)
                    Text("Teach OpenRamble a name or a term once. It listens for it, and writes it your way in every take.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)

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
                            .onSubmit(add)
                        Button("Add", action: add)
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

                if let failure = message ?? book.failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }

                if !book.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        // Newest first, right under the field it was typed in.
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
                    if let file = try? book.exported(), !book.entries.isEmpty {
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
        .animation(.smooth(duration: 0.3), value: book.entries)
    }

    private func add() {
        guard book.add(spoken: spoken, written: written) else { return }
        written = ""
        spoken = ""
        message = nil
        focus = .written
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
        case (0, 0): "Every word in that file is already here."
        case (_, 0): added == 1 ? "1 word added." : "\(added) words added."
        case (0, _): updated == 1 ? "1 word changed." : "\(updated) words changed."
        default: "\(added) added, \(updated) changed."
        }
    }
}

/// The dictionary as a file another OpenRamble can open.
struct WordsFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
            .suggestedFileName("OpenRamble Dictionary.json")
    }
}
