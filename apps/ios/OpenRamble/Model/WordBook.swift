import DictationCore
import Foundation
import Observation

/// The person's own words: how each is heard, and how it should be written.
///
/// The same entries as the Mac's dictionary, applied by the same
/// `TextPipeline`, and kept in the file format the Mac exports
/// (`DictionaryTransfer`), so a dictionary moves between the two as a file:
/// AirDrop it, or save it to Files. It is kept in Application Support on this
/// iPhone, outside iCloud Backup like everything else the app keeps.
@MainActor
@Observable
final class WordBook {
    private(set) var entries: [DictionaryReplacement] = []
    /// The last failure to read or save, shown rather than swallowed.
    private(set) var failure: String?
    /// Told about every change, so recognition uses the new words at once.
    @ObservationIgnored var onChange: (([DictionaryReplacement]) -> Void)?

    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        load()
    }

    /// The book the app uses: Application Support/Words/words.json.
    static func standard() -> WordBook {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? URL.temporaryDirectory
        var folder = support.appending(path: "Words", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return WordBook(fileURL: folder.appending(path: "words.json"))
    }

    /// Adds a word, or changes how a word already in the book is written.
    /// Returns false when there is nothing to add.
    @discardableResult
    func add(spoken: String, written: String) -> Bool {
        let written = written.trimmingCharacters(in: .whitespacesAndNewlines)
        var spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        // "Write it this way" alone is enough: the word is heard as written.
        if spoken.isEmpty { spoken = written }
        guard !written.isEmpty else { return false }
        let merged = DictionaryTransfer.merge(
            existing: entries, imported: [DictionaryReplacement(spoken: spoken, written: written)]
        )
        guard merged.added + merged.updated > 0 else { return false }
        commit(merged.replacements)
        return true
    }

    func remove(_ id: DictionaryReplacement.ID) {
        guard entries.contains(where: { $0.id == id }) else { return }
        commit(entries.filter { $0.id != id })
    }

    /// Reads a dictionary file from the Mac, or from another iPhone, into the
    /// book. Nothing is removed: a word in both takes the file's spelling.
    func merge(file data: Data) throws -> DictionaryTransfer.MergeResult {
        let merged = DictionaryTransfer.merge(existing: entries, imported: try DictionaryTransfer.read(data))
        if merged.added + merged.updated > 0 { commit(merged.replacements) }
        return merged
    }

    /// The book as a file the Mac's Settings can import.
    func exported() throws -> Data {
        try DictionaryTransfer.export(entries)
    }

    private func commit(_ replacements: [DictionaryReplacement]) {
        entries = replacements
        do {
            try exported().write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            failure = nil
        } catch {
            failure = "Your words could not be saved: \(error.localizedDescription)"
        }
        onChange?(replacements)
    }

    private func load() {
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { return }
        do {
            entries = try DictionaryTransfer.read(data)
        } catch {
            // A book that cannot be read is moved aside, never overwritten.
            let aside = fileURL.deletingLastPathComponent()
                .appending(path: "words-unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            failure = "Your words could not be read and were set aside."
        }
    }
}
