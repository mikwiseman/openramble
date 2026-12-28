#if RAMBLE_CLEANUP_TRIAL
import DictationCore
import Foundation

/// An explicit request on one saved dictation. A draft does not become a shape, a lesson or a paste.
struct CleanupReview: Identifiable {
    let id: UUID
    private let edit: RepairPreview

    var original: String { edit.original }
    var draft: String? { edit.proposal }
    var operation: RepairPreview.Operation { edit.operation }

    static func available(_ entry: HistoryEntry, covered: Bool, shaped: Bool) -> Bool {
        guard !covered, !shaped, entry.isOtherVoice != true, entry.isUnfinished != true,
              entry.text.utf8.prefix(2049).count <= 2048 else { return false }
        return !entry.text.allSatisfy(\.isWhitespace)
    }

    init?(_ entry: HistoryEntry, covered: Bool, shaped: Bool) {
        guard Self.available(entry, covered: covered, shaped: shaped) else { return nil }
        id = entry.id
        edit = SpokenRepair.preview(entry.text, enabled: true, reviewingSavedText: true)
    }

    /// Continued, corrected, covered or deleted dictations invalidate the sheet.
    func matches(_ entry: HistoryEntry?, covered: Bool, shaped: Bool) -> Bool {
        guard let entry, entry.id == id, Self.available(entry, covered: covered, shaped: shaped) else {
            return false
        }
        return entry.text.utf8.elementsEqual(original.utf8)
    }

    /// Only a click on Copy draft reaches the app's existing concealed, host-only writer.
    func copy(ifCurrent entry: HistoryEntry?, covered: Bool, shaped: Bool, write: (String) -> Bool) -> Bool {
        guard let draft, matches(entry, covered: covered, shaped: shaped) else { return false }
        return write(draft)
    }
}

/// The private experiment has its own words and falls back to English.
struct CleanupWords {
    private final class Anchor {}
    private static let bundles = LanguageBundles(in: Bundle(for: Anchor.self))
    let language: AppLanguage

    init(language: AppLanguage = L10n.shared.language) {
        self.language = language
    }

    private func read(_ key: String) -> String {
        Self.bundles[language]?.localizedString(forKey: key, value: key, table: "Cleanup") ?? key
    }

    var menu: String { read("Review weekday change…") }
    var title: String { read("Weekday change") }
    var source: String { read("In history") }
    var draft: String { read("Draft") }
    var copy: String { read("Copy draft") }
    var close: String { read("Close") }
    var unchanged: String { read("No weekday correction found.") }
    var preserved: String { read("Your history stays as it is.") }
}
#endif
