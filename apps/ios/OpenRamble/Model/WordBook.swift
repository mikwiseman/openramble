import DictationCore
import Foundation
import Observation

/// The person's own words and voice snippets.
///
/// Kept in the same portable JSON envelope as the Mac's dictionary
/// (`DictionaryTransfer`), so both words and snippets move between Mac and
/// iPhone as one file via AirDrop or Files. Stored in Application Support
/// outside iCloud Backup.
@MainActor
@Observable
final class WordBook {
    private(set) var entries: [DictionaryReplacement] = []
    private(set) var snippets: [VoiceSnippet] = []
    /// The last failure to read or save, shown rather than swallowed.
    private(set) var failure: String?
    /// Told about every change, so recognition and cleanup use the new entries at once.
    @ObservationIgnored var onChange: (([DictionaryReplacement], [VoiceSnippet]) -> Void)?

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
        commit(merged.replacements, snippets: snippets)
        return true
    }

    func remove(_ id: DictionaryReplacement.ID) {
        remove(ids: [id])
    }

    func remove(ids: Set<DictionaryReplacement.ID>) {
        guard !ids.isEmpty else { return }
        let remaining = entries.filter { !ids.contains($0.id) }
        guard remaining.count != entries.count else { return }
        commit(remaining, snippets: snippets)
    }

    /// Adds or updates a voice snippet (spoken trigger → exact expansion).
    @discardableResult
    func addSnippet(trigger: String, expansion: String) -> Bool {
        let trigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trigger.isEmpty, !expansion.isEmpty else { return false }
        let merged = DictionaryTransfer.mergeSnippets(
            existing: snippets, imported: [VoiceSnippet(trigger: trigger, expansion: expansion)]
        )
        guard merged.added + merged.updated > 0 else { return false }
        commit(entries, snippets: merged.snippets)
        return true
    }

    func removeSnippet(_ id: VoiceSnippet.ID) {
        guard snippets.contains(where: { $0.id == id }) else { return }
        commit(entries, snippets: snippets.filter { $0.id != id })
    }

    /// Reads a dictionary file from the Mac, or from another iPhone, into the
    /// book. Nothing is removed: entries in both take the file's version.
    func merge(file data: Data) throws -> DictionaryTransfer.MergeResult {
        merge(bundle: try DictionaryTransfer.readBundle(data))
    }

    /// Merges an already-decoded dictionary + snippets bundle (from a file,
    /// `openramble://dictionary` link, or Continuity Handoff).
    func merge(bundle: DictionaryTransfer.BundleContent) -> DictionaryTransfer.MergeResult {
        let mergedWords = DictionaryTransfer.merge(existing: entries, imported: bundle.replacements)
        let mergedSnippets = DictionaryTransfer.mergeSnippets(existing: snippets, imported: bundle.snippets)
        if mergedWords.added + mergedWords.updated + mergedSnippets.added + mergedSnippets.updated > 0 {
            commit(mergedWords.replacements, snippets: mergedSnippets.snippets)
        }
        return DictionaryTransfer.MergeResult(
            replacements: mergedWords.replacements,
            added: mergedWords.added + mergedSnippets.added,
            updated: mergedWords.updated + mergedSnippets.updated
        )
    }

    /// The book (words and snippets) as a file the Mac's Settings can import.
    func exported() throws -> Data {
        try DictionaryTransfer.export(entries, snippets: snippets)
    }

    private func commit(_ replacements: [DictionaryReplacement], snippets updatedSnippets: [VoiceSnippet]) {
        entries = replacements
        snippets = updatedSnippets
        do {
            try exported().write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            failure = nil
        } catch {
            failure = String(localized: "Your words could not be saved: \(error.localizedDescription)")
        }
        onChange?(replacements, updatedSnippets)
    }

    private func load() {
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { return }
        do {
            let bundle = try DictionaryTransfer.readBundle(data)
            entries = bundle.replacements
            snippets = bundle.snippets
        } catch {
            // A book that cannot be read is moved aside, never overwritten.
            let aside = fileURL.deletingLastPathComponent()
                .appending(path: "words-unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            failure = String(localized: "Your words could not be read and were set aside.")
        }
    }
}
